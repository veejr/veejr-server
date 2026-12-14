defmodule Veejr.Calls.Machine do
  @moduledoc """
  The recipient home alone resolves a negotiated ring. A mirror only applies
  authenticated decisions. sync_at is the durable retry/alarm for that row.
  """
  import Ecto.Query
  alias Veejr.{Repo, Social, Calls}
  alias Veejr.Accounts.{User, Scope}
  alias Veejr.Calls.{Call, CallParticipant}
  alias Veejr.Federation.{Client, Peers}

  @states %{
    "accepted" => "accepted",
    "busy" => "declined",
    "declined" => "declined",
    "timeout" => "missed",
    "cancelled" => "cancelled"
  }
  def enabled?,
    do:
      Application.get_env(
        :veejr,
        :answering_machine,
        System.get_env("VEEJR_ANSWERING_MACHINE") == "1"
      )

  alias Veejr.Calls.Greetings

  def inbox?,
    do:
      enabled?() and
        Application.get_env(
          :veejr,
          :voicemail_inbox,
          System.get_env("VEEJR_VOICEMAIL_INBOX") == "1"
        )

  def extensions do
    cond do
      Greetings.enabled?() -> %{answering_machine: 1, answering_machine_greetings: 1}
      enabled?() -> %{answering_machine: 1}
      true -> %{}
    end
  end

  def now, do: System.system_time(:second)
  def expiry(%Call{ring_deadline: n}) when is_integer(n), do: n
  def expiry(call), do: DateTime.to_unix(call.inserted_at) + 60

  def settings(%Scope{user: user}) do
    u = Repo.get!(User, user.id)

    %{
      enabled: u.machine_enabled,
      ring_seconds: u.machine_seconds,
      offer_on_busy: u.machine_busy,
      greeting: "standard",
      revision: u.machine_revision
    }
  end

  def update(
        %Scope{user: user} = scope,
        %{
          "enabled" => on,
          "ring_seconds" => seconds,
          "offer_on_busy" => busy,
          "revision" => rev,
          "greeting" => "standard"
        } = attrs
      )
      when map_size(attrs) == 5 and is_boolean(on) and is_boolean(busy) and
             seconds in [15, 30, 45, 60] and is_integer(rev) and rev >= 0 and rev < 2_147_483_647 do
    case Repo.update_all(from(u in User, where: u.id == ^user.id and u.machine_revision == ^rev),
           set: [machine_enabled: on, machine_seconds: seconds, machine_busy: busy],
           inc: [machine_revision: 1]
         ) do
      {1, _} -> {:ok, settings(scope)}
      _ -> {:error, :conflict}
    end
  end

  def update(_, _), do: {:error, :invalid}

  def mode(%User{host: nil}), do: if(enabled?(), do: "local")

  def mode(%User{host: host}) do
    with true <- enabled?(),
         :ok <- Peers.allow(host),
         {:ok,
          %{
            "host" => ^host,
            "public_key" => key,
            "federation_extensions" => %{"answering_machine" => 1}
          }} <- Client.get_json(host, "/api/instance") do
      if Peers.signing_key(host) == {:ok, key}, do: "mirror", else: :blocked
    else
      {:error, :peer_blocked} -> :blocked
      _ -> nil
    end
  end

  def deadline(%User{machine_enabled: true, machine_seconds: s}), do: now() + s
  def deadline(_), do: now() + 60
  def find(id), do: Repo.get_by(Call, public_id: id) |> Repo.preload([:caller, :callee])

  defp policy(call, reason) do
    u = call.callee

    enabled?() and u.machine_enabled and
      (reason == "timeout" or (reason == "busy" and u.machine_busy)) and
      allowed?(call)
  end

  defp allowed?(c) do
    Enum.all?([c.caller, c.callee], fn u ->
      is_binary(u.public_key) and is_nil(u.pending_public_key) and is_nil(u.suspended_at)
    end) and Social.friends?(c.caller_id, c.callee_id)
  end

  def offer(%Scope{user: user}, id) do
    case find(id) do
      %Call{caller_id: uid} = c when uid == user.id ->
        with true <-
               enabled?() and not c.cancel_requested and is_integer(c.offer_until) and
                 c.offer_until > now() and allowed?(c),
             true <- still_allowed?(c) do
          {:ok,
           %{
             available: true,
             friend_id: to_string(c.callee_id),
             call_id: id,
             reason: c.decision,
             offer_until: c.offer_until,
             greeting: "standard"
           }}
        else
          {:error, _} -> {:error, :unavailable}
          _ -> {:ok, %{available: false}}
        end

      _ ->
        {:error, :not_found}
    end
  end

  def greeting(%Scope{user: user}, id) do
    with true <- Greetings.enabled?(),
         %Call{caller_id: uid} = c when uid == user.id <- find(id),
         true <- live_offer?(c) do
      case c.ring_mode do
        "local" ->
          owner_greeting(c)

        "mirror" ->
          case post(c.callee.host, "greeting", c, %{}) do
            {:ok, body} -> Greetings.packet(body)
            _ -> nil
          end

        _ ->
          nil
      end
    else
      _ -> nil
    end
  end

  defp live_offer?(c),
    do:
      not c.cancel_requested and is_integer(c.offer_until) and c.offer_until > now() and
        allowed?(c)

  defp owner_greeting(c) do
    if policy(c, c.decision), do: Greetings.read(c.callee_id, c.caller_id)
  end

  defp still_allowed?(%Call{ring_mode: "local"} = c), do: policy(c, c.decision)

  defp still_allowed?(%Call{ring_mode: "mirror"} = c) do
    with {:ok, reply} <- post(c.callee.host, "status", c, %{}) do
      reply["offer_allowed"] == true and reply["snapshot"] == snapshot(c)
    end
  end

  defp still_allowed?(_), do: false

  def snapshot(c) do
    %{
      "call_id" => c.public_id,
      "revision" => if(c.decision, do: 1, else: 0),
      "expires_at" => c.ring_deadline,
      "decision" => c.decision || "ringing",
      "decided_at" => c.decided_at,
      "offer_until" => c.offer_until
    }
  end

  defp post(host, op, c, extra) do
    with :ok <- Peers.allow(host),
         {:ok, %{"ok" => true} = body} <-
           Client.post_json(
             host,
             "/api/federation/am_" <> op,
             Map.merge(%{v: 1, call_id: c.public_id}, extra)
           ) do
      {:ok, body}
    else
      _ -> {:error, :unavailable}
    end
  end

  def invite(c) do
    body = %{
      from: %{username: c.caller.username, authority: Veejr.instance_authority()},
      to: c.callee.username,
      issued_at: now()
    }

    case post(c.callee.host, "invite", c, body) do
      {:ok, %{"snapshot" => s}} -> apply_snapshot(c, s)
      _ -> query(c, "status")
    end
  end

  defp query(c, op) do
    with {:ok, %{"snapshot" => s}} <- post(c.callee.host, op, c, %{}) do
      apply_snapshot(c, s, op == "cancel")
    else
      _ -> {:error, :unavailable}
    end
  end

  def handle(op, %{"v" => 1, "call_id" => id} = params, peer)
      when is_binary(id) and byte_size(id) == 22 do
    if Regex.match?(~r/^[a-zA-Z0-9_-]+$/, id) do
      inbound(op, params, peer, find(id))
    else
      {:error, :bad_request}
    end
  end

  def handle(_, _, _), do: {:error, :bad_request}

  defp inbound("greeting", _, peer, %Call{ring_mode: "owner", caller: %{host: peer}} = c) do
    with true <- Greetings.enabled?() and live_offer?(c),
         %{} = payload <- owner_greeting(c) do
      {:ok, payload}
    else
      _ -> {:error, :bad_request}
    end
  end

  defp inbound(
         "invite",
         %{"from" => %{"username" => name, "authority" => peer}, "to" => to, "issued_at" => at} =
           p,
         peer,
         nil
       )
       when is_binary(name) and is_binary(to) and is_integer(at) do
    with true <- enabled?() and abs(now() - at) <= 30,
         {:ok, _} <- Veejr.Federation.handle_machine_invite(p, peer) do
      inbound("invite", p, peer, find(p["call_id"]))
    else
      false -> {:error, :bad_request}
      error -> error
    end
  end

  defp inbound(
         "result",
         %{"snapshot" => %{"revision" => 1} = s},
         peer,
         %Call{ring_mode: "mirror", callee: %{host: peer}} = c
       ) do
    with {:ok, _} <- apply_snapshot(c, s), do: {:ok, %{}}
  end

  defp inbound(op, p, peer, %Call{ring_mode: "owner", caller: %{host: peer}} = c)
       when op in ["invite", "status", "cancel"] do
    if op == "invite" and
         (p["from"] != %{"username" => c.caller.username, "authority" => peer} or
            p["to"] != c.callee.username) do
      {:error, :conflict}
    else
      decision = if op == "cancel", do: "cancelled", else: "timeout"
      {:ok, updated} = resolve(c, decision, false)

      {:ok,
       %{
         snapshot: snapshot(updated),
         offer_allowed:
           is_integer(updated.offer_until) and updated.offer_until > now() and
             policy(updated, updated.decision)
       }}
    end
  end

  defp inbound("cancel", %{"call_id" => id} = p, peer, nil) do
    # Serialize with invite creation so either the owner sees the cancellation
    # or we observe the newly created owner and resolve it normally.
    {:ok, call} =
      Repo.transaction(
        fn ->
          case find(id) do
            nil ->
              if enabled?() do
                Repo.insert_all(
                  "call_cancel_tombstones",
                  [%{authority: peer, public_id: id, expires_at: now() + 86_400}],
                  on_conflict: :nothing
                )
              end

              nil

            c ->
              c
          end
        end,
        mode: :immediate
      )

    if call, do: inbound("cancel", p, peer, call), else: {:error, :unknown_recipient}
  end

  defp inbound(_, _, _, nil), do: {:error, :unknown_recipient}
  defp inbound(_, _, _, _), do: {:error, :origin_mismatch}

  def cancelled_before_invite?(peer, id) do
    now = now()

    Repo.exists?(
      from(t in "call_cancel_tombstones",
        where: t.authority == ^peer and t.public_id == ^id and t.expires_at > ^now
      )
    )
  end

  defp apply_snapshot(c, s, cancel_reply \\ false)

  defp apply_snapshot(
         c,
         %{
           "call_id" => id,
           "revision" => rev,
           "decision" => d,
           "expires_at" => deadline,
           "decided_at" => at,
           "offer_until" => until_time
         } = s,
         cancel_reply
       )
       when id == c.public_id and is_integer(deadline) and deadline > 0 and
              deadline < 4_000_000_000 do
    commit(
      c,
      fn row ->
        cond do
          row.ring_mode != "mirror" ->
            :conflict

          row.ring_deadline != nil and row.ring_deadline != deadline ->
            :conflict

          row.decision != nil ->
            if rev == 0 or s == snapshot(row), do: :same, else: :conflict

          row.state != "ringing" ->
            :conflict

          # A delayed result must not clear the pending cancel retry. Wait
          # for its signed response, then end an already answered call.
          row.cancel_requested and d == "accepted" and not cancel_reply ->
            :conflict

          rev == 0 and d == "ringing" and is_nil(at) and is_nil(until_time) and
              deadline <= now() + 90 ->
            {:pending, deadline}

          rev == 1 and Map.has_key?(@states, d) and is_integer(at) and at <= now() + 30 and
            at >= deadline - 60 and
            ((d == "timeout" and at >= deadline) or (d != "timeout" and at < deadline)) and
              (is_nil(until_time) or
                 (d in ["busy", "timeout"] and is_integer(until_time) and until_time == at + 300)) ->
            {d, deadline, at, until_time}

          true ->
            :conflict
        end
      end,
      false
    )
  end

  defp apply_snapshot(_, _, _), do: {:error, :bad_request}

  def resolve(c, action, notify \\ true) do
    commit(
      c,
      fn row ->
        at = now()

        cond do
          row.state != "ringing" or row.decision != nil ->
            :same

          row.ring_mode not in ["local", "owner"] ->
            :conflict

          at >= row.ring_deadline ->
            at = row.ring_deadline
            {"timeout", at, at, if(policy(row, "timeout"), do: at + 300)}

          action == "timeout" ->
            :same

          true ->
            {action, row.ring_deadline, at, if(policy(row, action), do: at + 300)}
        end
      end,
      notify
    )
  end

  defp commit(c, decide, notify) do
    result =
      Repo.transaction(
        fn ->
          row = find(c.public_id)

          case decide.(row) do
            :conflict ->
              Repo.rollback(:conflict)

            :same ->
              {row, false}

            {:pending, deadline} ->
              {save(row,
                 ring_deadline: deadline,
                 sync_at: if(row.cancel_requested, do: now(), else: deadline)
               ), false}

            {d, deadline, at, until_time} ->
              updated =
                save(row,
                  state: Map.fetch!(@states, d),
                  decision: d,
                  ring_deadline: deadline,
                  decided_at: at,
                  offer_until: until_time,
                  sync_at: if(row.ring_mode == "owner", do: now() + 3)
                )

              time = DateTime.utc_now(:second)

              if d == "accepted" do
                Repo.update_all(
                  from(p in CallParticipant,
                    where: p.call_id == ^row.id and p.user_id == ^row.callee_id
                  ),
                  set: [state: "joined", joined_at: time]
                )
              else
                Repo.update_all(from(p in CallParticipant, where: p.call_id == ^row.id),
                  set: [state: "left", left_at: time]
                )

                state = if d == "timeout", do: "missed", else: d

                if d != "cancelled",
                  do:
                    Repo.update_all(
                      from(p in CallParticipant,
                        where: p.call_id == ^row.id and p.user_id == ^row.callee_id
                      ),
                      set: [state: state]
                    )
              end

              {updated, true}
          end
        end,
        mode: :immediate
      )

    case result do
      {:ok, {call, true}} ->
        if notify and call.ring_mode == "owner", do: deliver(call)

        unless call.cancel_requested and call.state == "accepted",
          do: Calls.publish_resolution(call)

        {:ok, call}

      {:ok, {call, false}} ->
        {:ok, call}

      error ->
        error
    end
  end

  defp save(row, attrs), do: row |> Ecto.Changeset.change(attrs) |> Repo.update!()

  def cancel(%Call{ring_mode: "mirror"} = c) do
    Repo.update_all(from(x in Call, where: x.id == ^c.id and x.state == "ringing"),
      set: [cancel_requested: true, sync_at: now() + 3]
    )

    query(c, "cancel")
  end

  def cancel(c) do
    Repo.update_all(from(x in Call, where: x.id == ^c.id and x.state == "ringing"),
      set: [cancel_requested: true]
    )

    resolve(c, "cancelled")
  end

  defp deliver(c) do
    if match?({:ok, _}, post(c.caller.host, "result", c, %{snapshot: snapshot(c)})) do
      save(c, sync_at: nil)
    end
  end

  def tick do
    t = now()

    Repo.all(
      from(c in Call,
        where:
          (c.state == "ringing" and c.ring_mode in ["local", "owner"] and c.ring_deadline <= ^t) or
            c.sync_at <= ^t,
        limit: 100,
        preload: [:caller, :callee]
      )
    )
    |> Enum.each(fn c ->
      cond do
        c.ring_mode == "mirror" or c.decision != nil ->
          {n, _} =
            Repo.update_all(from(r in Call, where: r.id == ^c.id and r.sync_at <= ^t),
              set: [sync_at: t + 5]
            )

          if n == 1,
            do: Task.Supervisor.start_child(Veejr.TaskSupervisor, fn -> reconcile(c, t) end)

        true ->
          resolve(c, "timeout", false)
      end
    end)
  end

  defp reconcile(c, t) do
    cond do
      c.ring_mode == "owner" and t > c.decided_at + 60 ->
        save(c, sync_at: nil)

      c.ring_mode == "owner" ->
        deliver(c)

      t > (c.ring_deadline || DateTime.to_unix(c.inserted_at) + 60) + 60 ->
        {n, _} =
          Repo.update_all(from(r in Call, where: r.id == ^c.id and r.state == "ringing"),
            set: [state: "failed", sync_at: nil]
          )

        if n == 1, do: Calls.publish_resolution(%{c | state: "failed"})

      true ->
        case query(c, if(c.cancel_requested, do: "cancel", else: "status")) do
          {:ok, %Call{decision: "accepted", cancel_requested: true}} ->
            Calls.end_call(c.caller, c.public_id)

          _ ->
            :ok
        end
    end
  end
end
