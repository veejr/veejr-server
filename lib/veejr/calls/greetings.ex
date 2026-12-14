defmodule Veejr.Calls.Greetings do
  @moduledoc """
  Private encrypted audio and per-friend grants. One published and at most
  one pending upload per owner. The prior version stays live until activation.
  """
  alias Veejr.Repo
  alias Veejr.Accounts.Scope
  alias Veejr.Calls.Machine

  def enabled?,
    do:
      Machine.enabled?() and
        Application.get_env(
          :veejr,
          :personal_greetings,
          System.get_env("VEEJR_PERSONAL_GREETINGS") == "1"
        )

  @owner_sql """
  SELECT u.greeting_revision,u.greeting_recipient_count,u.public_key,u.username,u.greeting_version,v.audio_b64,v.ciphertext,v.nonce,v.owner_key
  FROM users u LEFT JOIN greeting_versions v ON v.owner_id=u.id AND v.version=u.greeting_version
  WHERE u.id=?1 AND u.host IS NULL AND u.suspended_at IS NULL
  """

  @stage_sql """
  INSERT INTO greeting_versions(owner_id,version,owner_key,audio_b64,ciphertext,nonce)
  SELECT id,?2,?3,?4,?5,?6 FROM users WHERE id=?1 AND public_key=?3 AND greeting_revision=?7
  AND host IS NULL AND suspended_at IS NULL AND NOT EXISTS(SELECT 1 FROM greeting_versions WHERE version=?2)
  """

  @grants_sql """
  INSERT INTO greeting_grants(version,recipient_id,friendship_id,recipient_key,ciphertext,nonce)
  SELECT v.version,f.id,f.friendship_id,f.public_key,json_extract(p.value,'$.ciphertext'),json_extract(p.value,'$.nonce')
  FROM json_each(?3) p JOIN (SELECT u.id,u.username,u.host,u.public_key,f.id AS friendship_id
  FROM friendships f JOIN users u ON u.id=CASE WHEN f.requester_id=?1 THEN f.addressee_id ELSE f.requester_id END
  WHERE (f.requester_id=?1 OR f.addressee_id=?1) AND f.status='accepted'
  AND u.public_key IS NOT NULL AND u.pending_public_key IS NULL AND u.suspended_at IS NULL) f ON f.id=CAST(json_extract(p.value,'$.id') AS INTEGER)
  AND f.public_key=json_extract(p.value,'$.public_key')
  JOIN greeting_versions v ON v.owner_id=?1 AND v.version=?2
  JOIN users u ON u.id=v.owner_id AND u.public_key=v.owner_key
  WHERE v.version IS NOT u.greeting_version AND v.created_at>unixepoch()-86400
  ON CONFLICT(version,recipient_id) DO UPDATE SET ciphertext=excluded.ciphertext,nonce=excluded.nonce,recipient_key=excluded.recipient_key,friendship_id=excluded.friendship_id
  """

  @activate_sql """
  UPDATE users SET greeting_version=?2,greeting_recipient_count=(SELECT count(*) FROM greeting_grants WHERE version=?2),greeting_revision=greeting_revision+1
  WHERE id=?1 AND greeting_revision=?3 AND greeting_version IS NOT ?2
  AND EXISTS (SELECT 1 FROM greeting_versions v WHERE v.owner_id=?1 AND v.version=?2
  AND v.owner_key=users.public_key AND v.created_at>unixepoch()-86400)
  AND NOT EXISTS (SELECT 1 FROM (SELECT u.id,u.username,u.host,u.public_key,f.id AS friendship_id
  FROM friendships f JOIN users u ON u.id=CASE WHEN f.requester_id=?1 THEN f.addressee_id ELSE f.requester_id END
  WHERE (f.requester_id=?1 OR f.addressee_id=?1) AND f.status='accepted'
  AND u.public_key IS NOT NULL AND u.pending_public_key IS NULL AND u.suspended_at IS NULL) f LEFT JOIN greeting_grants g ON g.version=?2
  AND g.recipient_id=f.id AND g.recipient_key=f.public_key AND g.friendship_id=f.friendship_id
  WHERE g.recipient_id IS NULL)
  """

  @reset_sql """
  UPDATE users SET greeting_version=NULL,greeting_recipient_count=0,greeting_revision=greeting_revision+1 WHERE id=?1 AND greeting_revision=?2
  """

  @cleanup_sql """
  DELETE FROM greeting_versions WHERE owner_id=?1 AND version IS NOT (SELECT greeting_version FROM users WHERE id=?1)
  AND (SELECT greeting_revision FROM users WHERE id=?1)=?2
  """

  @read_sql """
  SELECT v.version,v.audio_b64,g.ciphertext,g.nonce FROM users owner
  JOIN greeting_versions v ON v.owner_id=owner.id AND owner.public_key=v.owner_key AND owner.greeting_version=v.version
  JOIN greeting_grants g ON g.version=v.version AND g.recipient_id=?2
  JOIN (SELECT u.id,u.username,u.host,u.public_key,f.id AS friendship_id
  FROM friendships f JOIN users u ON u.id=CASE WHEN f.requester_id=?1 THEN f.addressee_id ELSE f.requester_id END
  WHERE (f.requester_id=?1 OR f.addressee_id=?1) AND f.status='accepted'
  AND u.public_key IS NOT NULL AND u.pending_public_key IS NULL AND u.suspended_at IS NULL) f ON f.id=g.recipient_id AND g.recipient_key=f.public_key AND f.friendship_id=g.friendship_id
  WHERE owner.id=?1 AND owner.machine_enabled=1 AND owner.suspended_at IS NULL
  """

  @purge_sql """
  DELETE FROM greeting_versions WHERE created_at<=unixepoch()-86400 AND NOT EXISTS
  (SELECT 1 FROM users WHERE id=owner_id AND greeting_version=version)
  """

  @prune_sql """
  DELETE FROM greeting_versions WHERE owner_id=?1 AND version IS NOT ?2
  AND version IS NOT (SELECT greeting_version FROM users WHERE id=?1)
  AND EXISTS(SELECT 1 FROM greeting_versions WHERE owner_id=?1 AND version=?2 AND version IS NOT (SELECT greeting_version FROM users WHERE id=?1))
  """

  @stats_sql """
  SELECT count(*) FROM greeting_grants WHERE version=?1
  """

  @contacts_sql """
  SELECT f.id,f.username,f.host,f.public_key,g.recipient_id IS NOT NULL AS shared FROM (SELECT u.id,u.username,u.host,u.public_key,f.id AS friendship_id
  FROM friendships f JOIN users u ON u.id=CASE WHEN f.requester_id=?1 THEN f.addressee_id ELSE f.requester_id END
  WHERE (f.requester_id=?1 OR f.addressee_id=?1) AND f.status='accepted'
  AND u.public_key IS NOT NULL AND u.pending_public_key IS NULL AND u.suspended_at IS NULL) f
  LEFT JOIN greeting_grants g ON g.version=?2 AND g.recipient_id=f.id AND g.recipient_key=f.public_key AND g.friendship_id=f.friendship_id
  """

  defp valid?(v), do: is_binary(v) and Regex.match?(~r/\A[A-Za-z0-9_-]{22}\z/, v)

  defp bytes?(text, min, max) when is_binary(text) and byte_size(text) <= div(max + 2, 3) * 4 do
    case Base.decode64(text) do
      {:ok, raw} -> byte_size(raw) in min..max and Base.encode64(raw) == text
      _ -> false
    end
  end

  defp bytes?(_, _, _), do: false
  defp sealed?(%{"ciphertext" => c, "nonce" => n}), do: bytes?(c, 17, 4096) and bytes?(n, 24, 24)
  defp sealed?(_), do: false

  def packet(%{"version" => v, "audio_b64" => a, "grant" => g}) do
    if valid?(v) and bytes?(a, 17, 262_144) and sealed?(g),
      do: %{version: v, audio_b64: a, grant: Map.take(g, ~w(ciphertext nonce))}
  end

  def packet(_), do: nil

  # Archive only the owner's copy. A move changes the bound handle and
  # requires a new publication on the destination home.
  def export_copy(%Scope{user: %{id: id}}) do
    case Repo.query!(@owner_sql, [id]).rows do
      [[_, _, _, name, version, audio, ciphertext, nonce, key]] when is_binary(key) ->
        %{
          owner: "@#{name}@#{Veejr.instance_authority()}",
          owner_key: key,
          version: version,
          audio_b64: audio,
          grant: %{ciphertext: ciphertext, nonce: nonce}
        }

      _ ->
        nil
    end
  end

  def current(%Scope{user: %{id: id}}) do
    with [[revision, expected, key, name, version, a, c, n, saved_key]] when is_binary(key) <-
           Repo.query!(@owner_sql, [id]).rows do
      friends = Repo.query!(@contacts_sql, [id, version]).rows
      [[total]] = Repo.query!(@stats_sql, [version]).rows

      %{
        revision: revision,
        owner: "@#{name}@#{Veejr.instance_authority()}",
        owner_key: key,
        changed_key: version != nil and saved_key != key,
        current:
          if(saved_key == key,
            do: %{version: version, audio_b64: a, grant: %{"ciphertext" => c, "nonce" => n}}
          ),
        refresh:
          version != nil and
            (expected != total or total != length(friends) or
               Enum.any?(friends, fn [_, _, _, _, s] -> s == 0 end)),
        friends:
          for [uid, username, host, pk, _] <- friends do
            %{
              id: to_string(uid),
              handle: "@#{username}@#{host || Veejr.instance_authority()}",
              public_key: pk
            }
          end
      }
    else
      _ -> nil
    end
  end

  def save(%Scope{user: user}, action, params) do
    Repo.transaction(fn -> write(user, action, params) end, mode: :immediate)
  end

  defp write(%{id: id, public_key: key}, :stage, %{"owner_key" => key, "revision" => rev} = p)
       when is_binary(key) and is_integer(rev) and rev >= 0 do
    case packet(p) do
      nil ->
        Repo.rollback(:invalid)

      %{version: v, audio_b64: audio, grant: g} ->
        expect_one(@stage_sql, [id, v, key, audio, g["ciphertext"], g["nonce"], rev])
        Repo.query!(@prune_sql, [id, v])
        :ok
    end
  end

  defp write(%{id: id}, :grants, %{"version" => v, "grants" => page})
       when is_list(page) and length(page) in 1..25 do
    unless valid?(v) and
             Enum.all?(page, fn p ->
               sealed?(p) and is_binary(p["id"]) and Regex.match?(~r/\A[1-9]\d{0,15}\z/, p["id"]) and
                 bytes?(p["public_key"], 32, 32)
             end) and length(Enum.uniq_by(page, & &1["id"])) == length(page),
           do: Repo.rollback(:invalid)

    data = Jason.encode!(page)
    if byte_size(data) > 160_000, do: Repo.rollback(:invalid)

    if Repo.query!(@grants_sql, [id, v, data]).num_rows != length(page),
      do: Repo.rollback(:conflict)

    :ok
  end

  defp write(%{id: id}, action, %{"revision" => r} = p)
       when action in [:activate, :reset] and is_integer(r) and r >= 0 do
    cond do
      action == :reset -> expect_one(@reset_sql, [id, r])
      valid?(p["version"]) -> expect_one(@activate_sql, [id, p["version"], r])
      true -> Repo.rollback(:invalid)
    end

    Repo.query!(@cleanup_sql, [id, r + 1])
    :ok
  end

  defp write(_, _, _), do: Repo.rollback(:invalid)

  defp expect_one(sql, args) do
    if Repo.query!(sql, args).num_rows != 1, do: Repo.rollback(:conflict)
  end

  def sweep, do: Repo.query!(@purge_sql, [])

  def read(owner, caller) do
    case Repo.query!(@read_sql, [owner, caller]).rows do
      [[v, a, c, n]] -> %{version: v, audio_b64: a, grant: %{"ciphertext" => c, "nonce" => n}}
      _ -> nil
    end
  end
end
