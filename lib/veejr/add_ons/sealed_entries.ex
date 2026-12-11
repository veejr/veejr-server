defmodule Veejr.AddOns.SealedEntries do
  @moduledoc """
  Owner-only encrypted entries for a personal add-on page.

  Each entry is a single envelope the owner's browser sealed to their own
  public key, so the server stores only ciphertext. Because entries are
  ordinary envelopes they travel with account exports and are resealed during
  key rotation like any other owner-only item. Their kinds are listed in
  `Veejr.Messaging.Envelope.private_kinds/0`, which keeps them out of every
  messaging surface.

  `Veejr.AddOns.Diary` and `Veejr.AddOns.Links` are the callers; each fixes
  the kind, a thread prefix, and how large one sealed entry may be.
  """

  import Ecto.Query

  alias Veejr.Accounts.{Scope, User}
  alias Veejr.{Messaging, Repo}
  alias Veejr.Messaging.Envelope

  @doc """
  One page of entries, newest first, and the cursor for the next page (or nil).
  """
  def page(%Scope{user: user}, kind, cursor, page_size) do
    entries = owned_entries(user, kind)

    with {:ok, page} <- before(entries, cursor) do
      {visible, rest} =
        page
        |> order_by([entry], desc: entry.id)
        |> limit(^(page_size + 1))
        |> Repo.all()
        |> Enum.split(page_size)

      {:ok, Enum.map(visible, &present(&1, user)),
       if(rest != [], do: List.last(visible).public_id)}
    end
  end

  @doc "Every entry, oldest first, up to `limit`."
  def list(%Scope{user: user}, kind, limit) do
    user
    |> owned_entries(kind)
    |> order_by([entry], asc: entry.id)
    |> limit(^limit)
    |> Repo.all()
    |> Enum.map(&present(&1, user))
  end

  @doc "How many entries the owner has of `kind`."
  def count(%Scope{user: user}, kind) do
    user |> owned_entries(kind) |> Repo.aggregate(:count)
  end

  @doc """
  Inserts a new entry, or replaces the ciphertext of the owner's entry named
  by `params["id"]`.
  """
  def save(scope, kind, thread_prefix, max_bytes, params)

  def save(
        %Scope{user: user},
        kind,
        thread_prefix,
        max_bytes,
        %{"ciphertext" => ciphertext, "nonce" => nonce} = params
      )
      when is_binary(ciphertext) and byte_size(ciphertext) >= 1 and
             byte_size(ciphertext) <= max_bytes and
             is_binary(nonce) and byte_size(nonce) == 32 do
    with {:ok, <<_::binary-size(24)>>} <- Base.decode64(nonce),
         {:ok, <<_::binary-size(16), _::binary>>} <- Base.decode64(ciphertext) do
      Repo.transact(
        fn ->
          case Repo.get(User, user.id) do
            %User{public_key: key, suspended_at: nil} = current
            when is_binary(key) and key == user.public_key ->
              save_entry(current, kind, thread_prefix, params["id"], ciphertext, nonce)

            _ ->
              {:error, :stale_keys}
          end
        end,
        mode: :immediate
      )
    else
      _ -> {:error, :invalid_entry}
    end
  end

  def save(_, _, _, _, _), do: {:error, :invalid_entry}

  @doc "Deletes one of the owner's entries."
  def delete(%Scope{user: user}, kind, id) when is_binary(id) do
    case user
         |> owned_entries(kind)
         |> where([entry], entry.public_id == ^id)
         |> Repo.delete_all() do
      {1, _} -> :ok
      _ -> {:error, :not_found}
    end
  end

  def delete(_, _, _), do: {:error, :not_found}

  defp save_entry(user, kind, thread_prefix, nil, ciphertext, nonce) do
    id = :crypto.strong_rand_bytes(16) |> Base.url_encode64(padding: false)
    thread = ["#{thread_prefix}:#{id}"]

    %Envelope{
      kind: kind,
      sender_id: user.id,
      recipient_id: user.id,
      public_id: id,
      batch_id: id,
      sender_public_key: user.public_key,
      participants: Jason.encode!(thread),
      thread_key: Messaging.conversation_key(thread),
      ciphertext: ciphertext,
      nonce: nonce
    }
    |> Repo.insert()
  end

  defp save_entry(user, kind, _thread_prefix, id, ciphertext, nonce) when is_binary(id) do
    case Repo.get_by(owned_entries(user, kind), public_id: id) do
      nil ->
        {:error, :not_found}

      entry ->
        entry
        |> Ecto.Changeset.change(
          ciphertext: ciphertext,
          nonce: nonce,
          sender_public_key: user.public_key,
          resealed: false,
          edited_at: DateTime.utc_now(:second)
        )
        |> Repo.update()
    end
  end

  defp save_entry(_, _, _, _, _, _), do: {:error, :invalid_entry}

  defp owned_entries(%User{id: id}, kind) do
    from(entry in Envelope,
      where: entry.kind == ^kind and entry.sender_id == ^id and entry.recipient_id == ^id
    )
  end

  defp before(query, nil), do: {:ok, query}

  defp before(query, cursor) when is_binary(cursor) do
    case Repo.one(from(entry in query, where: entry.public_id == ^cursor, select: entry.id)) do
      nil -> {:error, :invalid_cursor}
      id -> {:ok, where(query, [entry], entry.id < ^id)}
    end
  end

  defp before(_, _), do: {:error, :invalid_cursor}

  defp present(entry, user) do
    %{
      id: entry.public_id,
      ciphertext: entry.ciphertext,
      nonce: entry.nonce,
      peer_key: Messaging.peer_key(entry, user)
    }
  end
end
