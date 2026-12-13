defmodule Veejr.Federation do
  @moduledoc """
  Instance-to-instance protocol. The community server and personal instances
  are peers speaking exactly this — there is no special role.

  ## Trust model

  Every federation write is signed with the sending instance's Ed25519 key
  and verified by `VeejrWeb.FederationAuth` against the peer key pinned on
  first contact (`Veejr.Federation.Peers`). Handlers additionally require the
  payload's origin claim (`from.username` + `from.authority`) to match the
  authority whose signature was verified — a signed request from B cannot
  speak for users of C. User identity is never taken from payloads either:
  the receiving instance calls back to the claimed authority's public
  directory (`/api/directory/:username`) and uses *that* public key, pinned
  on first contact. Impersonating `alice@A` therefore requires controlling A
  (or its DNS/TLS), not just sending a request. Envelope URLs are likewise
  constructed from the pinned authority and the envelope's public id, never
  accepted from a payload.

  ## Delivery model

  Envelope ciphertext stays on the sender's instance. The recipient's
  instance stores only a content-free stub + notification; ciphertext is
  fetched from the origin only after the recipient explicitly requests it.
  A declined message never leaves the sender's server.
  """

  require Logger

  import Ecto.Query

  alias Veejr.Accounts.User
  alias Veejr.Federation.{Client, Peers}
  alias Veejr.Repo
  alias Veejr.Social.Address

  ## Remote users

  @doc """
  Finds or creates the local row for a remote user, verifying against their
  home instance's directory (callback verification + key pinning).

  Returns `{:error, :key_changed}` if the directory now reports a different
  key than the one pinned earlier — never silently swap encryption keys.
  """
  def ensure_remote_user(username, authority) do
    with :ok <- Peers.allow(authority),
         {:ok, entry} <- Client.get_json(authority, "/api/directory/#{username}") do
      case Repo.get_by(User, username: username, host: authority) do
        nil ->
          create_remote_user(username, authority, entry)

        %User{public_key: pinned} = user when pinned == nil ->
          user
          |> Ecto.Changeset.change(public_key: entry["public_key"])
          |> Repo.update()
          |> sync_remote_profile(entry)

        %User{public_key: pinned} = user ->
          if pinned == entry["public_key"] do
            sync_remote_profile({:ok, user}, entry)
          else
            Logger.warning("federation: pinned key mismatch for #{username}@#{authority}")
            {:error, :key_changed}
          end
      end
    end
  end

  defp create_remote_user(username, authority, entry) do
    %User{}
    |> Ecto.Changeset.change(
      [
        email: "remote+#{username}@#{String.replace(authority, ":", ".")}.invalid",
        username: username,
        host: authority,
        public_key: entry["public_key"]
      ] ++ remote_profile_attrs(entry)
    )
    |> Ecto.Changeset.unique_constraint(:username, name: :users_username_host_index)
    |> Repo.insert()
    |> case do
      {:ok, user} -> {:ok, user}
      # raced with another request creating the same remote user
      {:error, _} -> {:ok, Repo.get_by!(User, username: username, host: authority)}
    end
  end

  defp sync_remote_profile({:ok, user}, entry) do
    user |> Ecto.Changeset.change(remote_profile_attrs(entry)) |> Repo.update()
  end

  defp sync_remote_profile(error, _entry), do: error

  defp remote_profile_attrs(entry) do
    avatar_url = entry["avatar_url"]
    has_avatar = entry["has_avatar"] == true or is_binary(avatar_url)

    version =
      entry["avatar_version"] || avatar_version_from_url(avatar_url) ||
        if(has_avatar, do: 1, else: 0)

    [display_name: entry["display_name"], has_avatar: has_avatar, avatar_version: version]
  end

  defp avatar_version_from_url(url) when is_binary(url) do
    url
    |> URI.parse()
    |> Map.get(:query)
    |> URI.decode_query()
    |> Map.get("v")
    |> case do
      nil ->
        nil

      value ->
        case Integer.parse(value) do
          {version, ""} when version > 0 -> version
          _ -> nil
        end
    end
  rescue
    _ -> nil
  end

  defp avatar_version_from_url(_), do: nil

  ## Outgoing deliveries

  def deliver_friend_request(%User{host: nil} = from, %User{host: authority} = to)
      when is_binary(authority) do
    post(authority, "/api/federation/friend_request", %{
      from: %{username: from.username, authority: Veejr.instance_authority()},
      to: to.username
    })
  end

  def deliver_friend_response(%User{host: nil} = from, %User{host: authority} = to, action)
      when is_binary(authority) and action in ["accepted", "declined"] do
    queue_delivery(authority, "/api/federation/friend_response", %{
      from: %{username: from.username, authority: Veejr.instance_authority()},
      to: to.username,
      action: action
    })
  end

  ## Calls — synchronous signaling relay. A call is now or never, so these
  ## POST directly instead of going through the retry outbox.

  @doc "Rings a remote callee's instance. Synchronous so the caller learns immediately."
  def deliver_call_invite(call, %User{host: nil} = caller, %User{host: authority} = callee)
      when is_binary(authority) do
    post(authority, "/api/federation/call_invite", %{
      from: %{username: caller.username, authority: Veejr.instance_authority()},
      to: callee.username,
      call_id: call.public_id
    })
  end

  @doc "Relays a joined/declined/busy/ended/disconnected call state change to the peer instance."
  def deliver_call_update(authority, call, event) when is_binary(authority) do
    post(authority, "/api/federation/call_update", %{
      call_id: call.public_id,
      event: event
    })
  end

  @doc "Relays one sealed signaling payload to the peer instance."
  def deliver_call_signal(authority, call, ciphertext, nonce) when is_binary(authority) do
    post(authority, "/api/federation/call_signal", %{
      call_id: call.public_id,
      ciphertext: ciphertext,
      nonce: nonce
    })
  end

  @doc "Durably mirrors a scheduled-call creation or state change to a remote friend."
  def deliver_call_schedule(
        schedule,
        %User{host: nil} = organizer,
        %User{host: authority} = invitee,
        event
      )
      when is_binary(authority) and event in ["scheduled", "updated", "cancelled", "started"] do
    payload = %{
      from: %{username: organizer.username, authority: Veejr.instance_authority()},
      to: invitee.username,
      schedule_id: schedule.public_id,
      event: event
    }

    payload =
      case event do
        "scheduled" ->
          Map.merge(payload, %{
            scheduled_for: DateTime.to_iso8601(schedule.scheduled_for),
            reminder_minutes: schedule.reminder_minutes,
            note: schedule.note
          })

        "updated" ->
          Map.put(payload, :note, schedule.note)

        "cancelled" ->
          Map.put(payload, :cancellation_reason, schedule.cancellation_reason)

        _ ->
          payload
      end

    queue_delivery(authority, "/api/federation/call_schedule", payload)
  end

  def deliver_call_schedule(_schedule, %User{}, %User{host: nil}, _event), do: :ok

  @doc "Durably delivers a participant-authored scheduled-call cancellation."
  def deliver_call_schedule_cancellation(
        schedule,
        %User{host: nil} = canceller,
        %User{host: authority} = recipient
      )
      when is_binary(authority) do
    queue_delivery(authority, "/api/federation/call_schedule", %{
      from: %{username: canceller.username, authority: Veejr.instance_authority()},
      to: recipient.username,
      schedule_id: schedule.public_id,
      event: "cancelled",
      cancellation_reason: schedule.cancellation_reason
    })
  end

  def deliver_call_schedule_cancellation(_schedule, %User{}, %User{host: nil}), do: :ok

  def handle_machine_invite(p, peer), do: receive_invite(p, peer, "owner")
  def handle_call_invite(p, peer), do: receive_invite(p, peer, nil)

  defp receive_invite(
         %{
           "from" => %{"username" => username, "authority" => authority},
           "to" => to,
           "call_id" => call_id
         },
         verified_authority,
         mode
       )
       when is_binary(call_id) do
    with :ok <- validate_origin(username, authority, verified_authority),
         {:ok, remote} <- ensure_remote_user(username, authority),
         %User{host: nil} = local <-
           Veejr.Accounts.get_user_by_username(to) || {:error, :unknown_recipient} do
      Veejr.Calls.receive_remote_invite(remote, local, call_id, mode)
    end
  end

  defp receive_invite(_, _, _), do: {:error, :bad_request}

  def handle_call_update(%{"call_id" => call_id, "event" => event}, verified_authority)
      when is_binary(call_id) do
    Veejr.Calls.receive_remote_update(call_id, verified_authority, event)
  end

  def handle_call_update(_, _), do: {:error, :bad_request}

  def handle_call_signal(
        %{"call_id" => call_id, "ciphertext" => ciphertext, "nonce" => nonce},
        verified_authority
      )
      when is_binary(call_id) do
    Veejr.Calls.receive_remote_signal(call_id, verified_authority, ciphertext, nonce)
  end

  def handle_call_signal(_, _), do: {:error, :bad_request}

  def handle_call_schedule(
        %{
          "from" => %{"username" => username, "authority" => authority},
          "to" => to,
          "schedule_id" => schedule_id,
          "event" => "scheduled",
          "scheduled_for" => scheduled_for,
          "reminder_minutes" => reminder_minutes
        } = params,
        verified_authority
      )
      when is_binary(schedule_id) do
    with :ok <- validate_origin(username, authority, verified_authority),
         {:ok, remote} <- ensure_remote_user(username, authority),
         %User{host: nil} = local <-
           Veejr.Accounts.get_user_by_username(to) || {:error, :unknown_recipient} do
      Veejr.Calls.receive_remote_schedule(remote, local, schedule_id, %{
        "scheduled_for" => scheduled_for,
        "reminder_minutes" => reminder_minutes,
        "note" => params["note"]
      })
    end
  end

  def handle_call_schedule(
        %{"schedule_id" => schedule_id, "event" => "updated"} = params,
        verified_authority
      )
      when is_binary(schedule_id) do
    Veejr.Calls.receive_remote_schedule_note_update(schedule_id, verified_authority, %{
      "note" => params["note"]
    })
  end

  def handle_call_schedule(
        %{
          "from" => %{"username" => username, "authority" => authority},
          "to" => to,
          "schedule_id" => schedule_id,
          "event" => "cancelled"
        } = params,
        verified_authority
      )
      when is_binary(schedule_id) do
    with :ok <- validate_origin(username, authority, verified_authority),
         {:ok, remote_canceller} <- ensure_remote_user(username, authority),
         %User{host: nil} = local_recipient <-
           Veejr.Accounts.get_user_by_username(to) || {:error, :unknown_recipient} do
      Veejr.Calls.receive_remote_schedule_cancellation(
        schedule_id,
        verified_authority,
        remote_canceller,
        local_recipient,
        %{"cancellation_reason" => params["cancellation_reason"]}
      )
    end
  end

  def handle_call_schedule(
        %{"schedule_id" => schedule_id, "event" => event},
        verified_authority
      )
      when is_binary(schedule_id) and event in ["cancelled", "started"] do
    Veejr.Calls.receive_remote_schedule_update(schedule_id, verified_authority, event)
  end

  def handle_call_schedule(_, _), do: {:error, :bad_request}

  # A peer speaks only for its own users, and no instance has this many
  # people friends with one peer's users in a single heartbeat.
  @max_presence_entries 200
  # Envelope ids per read-receipt report, in either direction.
  @max_receipt_ids 500

  ## Presence — synchronous, best-effort, never queued.
  #
  # Presence is even more perishable than a call invite: an update the outbox
  # redelivers six hours later is not late, it is false. A peer that is down
  # is simply not told, and its copy of our users decays to `:unknown` when
  # the TTL we sent lapses.

  @doc """
  Tells one peer the current state of the local users its people are friends
  with. One request per peer, carrying every affected user.

  A 404 means the peer predates this endpoint, so it is parked for an hour
  rather than posted to on every transition — instances upgrade on their own
  schedule and heterogeneous versions are the normal case here.
  """
  def deliver_presence(authority, entries) when is_binary(authority) and is_list(entries) do
    if entries != [] and Veejr.Presence.peer_supported?(authority) do
      payload = %{
        from: %{authority: Veejr.instance_authority()},
        ttl: Veejr.Presence.ttl_seconds(),
        users: entries
      }

      with :ok <- Peers.allow(authority) do
        case Client.post_json(authority, "/api/federation/presence", payload) do
          {:ok, _body} ->
            Veejr.Presence.mark_peer_supported(authority)
            :ok

          {:error, {:http, 404}} ->
            Veejr.Presence.mark_peer_unsupported(authority)
            {:error, :unsupported}

          {:error, reason} ->
            # Expected and unremarkable: peers go down. Debug, not warning —
            # presence must not fill the log of a well-run instance.
            Logger.debug("federation: presence to #{authority} failed: #{inspect(reason)}")
            {:error, reason}
        end
      end
    else
      :ok
    end
  end

  @doc """
  Records a peer's presence assertions about its own users.

  The signature already proves which authority is speaking, and an instance
  may only speak for its own users, so the payload's origin claim has to
  match the verified authority — exactly the rule every other handler
  applies. Users we have never heard of are ignored rather than created:
  presence is not a reason to materialise an account, and a contact nobody
  here is friends with is nobody's business.
  """
  def handle_presence(
        %{"from" => %{"authority" => authority}, "users" => users} = params,
        verified_authority
      )
      when is_list(users) do
    with true <- authority == verified_authority || {:error, :origin_mismatch} do
      ttl = presence_ttl(params["ttl"]) || Veejr.Presence.ttl_seconds()

      # Each entry costs a lookup, so a peer does not get to choose how much
      # work one request is worth.
      users
      |> Enum.take(@max_presence_entries)
      |> Enum.each(&apply_presence_entry(&1, verified_authority, ttl))

      {:ok, :accepted}
    end
  end

  def handle_presence(_, _), do: {:error, :bad_request}

  defp apply_presence_entry(
         %{"username" => username, "state" => wire_state} = entry,
         authority,
         default_ttl
       )
       when is_binary(username) do
    with {:ok, presence} <- Veejr.Presence.cast_state(wire_state),
         %User{id: id} <- Repo.get_by(User, username: username, host: authority),
         [_ | _] = friend_ids <- Veejr.Social.local_friend_ids(id) do
      Veejr.Presence.put_remote(
        id,
        presence,
        presence_ttl(entry["ttl"]) || default_ttl,
        friend_ids
      )
    else
      _ -> :ok
    end
  end

  defp apply_presence_entry(_entry, _authority, _ttl), do: :ok

  defp presence_ttl(ttl) when is_integer(ttl) and ttl > 0, do: ttl
  defp presence_ttl(_), do: nil

  @doc """
  Queues a content-free envelope announcement for the remote recipient's
  instance. Only a row insert happens here, so this is safe inside the send
  transaction; the caller kicks `Veejr.Federation.Outbox` after commit and
  the outbox retries unreachable peers automatically.
  """
  def enqueue_notify(%User{host: nil} = sender, envelope, %User{host: authority} = recipient)
      when is_binary(authority) do
    Veejr.Federation.Outbox.enqueue(authority, "/api/federation/notify", %{
      from: %{username: sender.username, authority: Veejr.instance_authority()},
      to: recipient.username,
      kind: envelope.kind,
      public_id: envelope.public_id
    })
  end

  defp post(authority, path, payload) do
    with :ok <- Peers.allow(authority) do
      case Client.post_json(authority, path, payload) do
        {:ok, _body} ->
          :ok

        {:error, reason} = error ->
          Logger.warning("federation: POST #{authority}#{path} failed: #{inspect(reason)}")
          error
      end
    end
  end

  @doc """
  Tells every instance hosting a friend of `user` that their key changed.
  Receivers hold the new key as *pending* until a human confirms it.
  """
  def announce_key_update(%User{host: nil} = user) do
    hosts =
      user
      |> Veejr.Social.list_friends()
      |> Enum.map(& &1.host)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    for host <- hosts do
      queue_delivery(host, "/api/federation/key_update", %{
        from: %{username: user.username, authority: Veejr.instance_authority()},
        public_key: user.public_key
      })
    end

    :ok
  end

  @doc "Notifies remote friends that a local user has moved to a new authority."
  def announce_account_move(%User{host: nil} = user, new_authority) do
    hosts =
      user
      |> Veejr.Social.list_friends()
      |> Enum.map(& &1.host)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    announce_account_move(user, new_authority, hosts)
  end

  def announce_account_move(%User{host: nil} = user, new_authority, hosts) do
    Enum.each(hosts, fn host ->
      queue_delivery(host, "/api/federation/account_move", %{
        from: %{username: user.username, authority: Veejr.instance_authority()},
        new_authority: new_authority
      })
    end)

    :ok
  end

  # Enqueue-and-kick for fire-and-forget deliveries made outside a send
  # transaction (friend responses, key updates, account moves). Blocked
  # peers are dropped silently, matching the previous behavior.
  defp queue_delivery(authority, path, payload) do
    with :ok <- Veejr.Federation.Outbox.enqueue(authority, path, payload) do
      Veejr.Federation.Outbox.kick()
    end
  end

  @doc "Handles a signed address-change notice for an existing remote friend."
  def handle_account_move(
        %{
          "from" => %{"username" => username, "authority" => old_authority},
          "new_authority" => new_authority
        },
        verified_authority
      ) do
    with :ok <- validate_origin(username, old_authority, verified_authority),
         %User{} = old_contact <-
           Repo.get_by(User, username: username, host: old_authority) ||
             {:error, :unknown_recipient},
         true <- has_local_friend?(old_contact) || {:error, :not_friends},
         {:ok, replacement} <- ensure_remote_user(username, new_authority),
         true <- replacement.public_key == old_contact.public_key || {:error, :key_changed},
         {:ok, summary} <- Veejr.Social.relocate_contact(old_contact, replacement) do
      {:ok, summary}
    end
  end

  def handle_account_move(_, _), do: {:error, :bad_request}

  defp has_local_friend?(contact) do
    contact
    |> Veejr.Social.list_friends()
    |> Enum.any?(&is_nil(&1.host))
  end

  @doc "Handles a key-change announcement from a verified peer."
  def handle_key_update(
        %{
          "from" => %{"username" => username, "authority" => authority},
          "public_key" => new_key
        },
        verified_authority
      )
      when is_binary(new_key) do
    with :ok <- validate_origin(username, authority, verified_authority),
         %User{} = remote <-
           Repo.get_by(User, username: username, host: authority) || {:error, :unknown_recipient} do
      cond do
        remote.public_key == new_key ->
          {:ok, :unchanged}

        true ->
          remote
          |> Ecto.Changeset.change(pending_public_key: new_key)
          |> Repo.update()
      end
    end
  end

  def handle_key_update(_, _), do: {:error, :bad_request}

  @doc """
  Queues a report to `authority` that local `reader` read the listed envelopes
  its users sent. Only a row insert, like `enqueue_notify/3`; the caller kicks
  the outbox. Readers with read receipts off are never reported.
  """
  def enqueue_read_receipts(%User{host: nil} = reader, authority, public_ids, read_at)
      when is_binary(authority) and is_list(public_ids) do
    if reader.read_receipts do
      public_ids
      |> Enum.chunk_every(@max_receipt_ids)
      |> Enum.each(fn ids ->
        Veejr.Federation.Outbox.enqueue(authority, "/api/federation/read_receipt", %{
          from: %{username: reader.username, authority: Veejr.instance_authority()},
          public_ids: ids,
          read_at: DateTime.to_iso8601(read_at)
        })
      end)
    end

    :ok
  end

  @doc """
  Handles a verified peer's report that one of its users read envelopes this
  instance sent them. The reader must be a known contact on the speaking
  instance, and only copies addressed to that reader are touched — see
  `Veejr.Messaging.apply_remote_read_receipts/3`.
  """
  def handle_read_receipt(
        %{
          "from" => %{"username" => username, "authority" => authority},
          "public_ids" => public_ids,
          "read_at" => read_at
        },
        verified_authority
      )
      when is_binary(username) and is_list(public_ids) and is_binary(read_at) do
    with :ok <- validate_origin(username, authority, verified_authority),
         {:ok, read_at, _offset} <- DateTime.from_iso8601(read_at),
         %User{} = reader <-
           Repo.get_by(User, username: username, host: authority) || {:error, :unknown_recipient} do
      ids = Enum.take(public_ids, @max_receipt_ids)
      read_at = DateTime.truncate(read_at, :second)
      {:ok, Veejr.Messaging.apply_remote_read_receipts(reader, ids, read_at)}
    else
      {:error, reason} when is_atom(reason) or is_tuple(reason) -> {:error, reason}
      _ -> {:error, :bad_request}
    end
  end

  def handle_read_receipt(_, _), do: {:error, :bad_request}

  @doc """
  Fetches the ciphertext of a remote envelope from its origin instance. The
  URL is built from the pinned sender host — never from request payloads.
  """
  def fetch_envelope_content(%{public_id: public_id, sender: %User{host: authority}})
      when is_binary(authority) do
    with :ok <- Peers.allow(authority),
         {:ok, body} <-
           Client.get_json(
             authority,
             "/api/envelopes/#{URI.encode(public_id, &URI.char_unreserved?/1)}"
           ),
         %{"ciphertext" => ct, "nonce" => nonce} when is_binary(ct) and is_binary(nonce) <- body do
      {:ok, ct, nonce}
    else
      %{} -> {:error, :malformed}
      error -> error
    end
  end

  @doc """
  Fetches encrypted attachment bytes for a local recipient through their own
  instance, keeping the browser request same-origin.

  The origin inside the encrypted payload is never used as a request target.
  It must exactly match the canonical URL of an instance that sent this user
  an envelope; the request is then built from that stored, pinned authority.
  """
  def fetch_attachment(%User{id: user_id}, origin, public_id)
      when is_binary(origin) and is_binary(public_id) do
    authority =
      from(e in Veejr.Messaging.Envelope,
        join: sender in User,
        on: sender.id == e.sender_id,
        where: e.recipient_id == ^user_id and not is_nil(sender.host),
        distinct: true,
        select: sender.host
      )
      |> Repo.all()
      |> Enum.find(&(Client.base_url(&1) == String.trim_trailing(origin, "/")))

    with authority when is_binary(authority) <- authority,
         :ok <- Peers.allow(authority),
         {:ok, body} <- Client.get_blob(authority, public_id, Veejr.Messaging.max_blob_size()) do
      {:ok, body}
    else
      nil -> {:error, :unknown_origin}
      error -> error
    end
  end

  def fetch_attachment(%User{}, _origin, _public_id), do: {:error, :invalid_attachment}

  ## Incoming handlers (called by FederationController)
  #
  # `verified_authority` is the peer whose signature the FederationAuth plug
  # checked. Payload origin claims must match it — a signed request from B
  # cannot speak for users of C.

  def handle_friend_request(
        %{
          "from" => %{"username" => username, "authority" => authority},
          "to" => to
        },
        verified_authority
      )
      when is_binary(username) and is_binary(authority) and is_binary(to) do
    with :ok <- validate_origin(username, authority, verified_authority),
         {:ok, remote} <- ensure_remote_user(username, authority),
         %User{host: nil} = local <-
           Veejr.Accounts.get_user_by_username(to) || {:error, :unknown_recipient} do
      Veejr.Social.receive_remote_friend_request(remote, local)
    end
  end

  def handle_friend_request(_, _), do: {:error, :bad_request}

  def handle_friend_response(
        %{
          "from" => %{"username" => username, "authority" => authority},
          "to" => to,
          "action" => action
        },
        verified_authority
      )
      when action in ["accepted", "declined"] do
    with :ok <- validate_origin(username, authority, verified_authority),
         {:ok, remote} <- ensure_remote_user(username, authority),
         %User{host: nil} = local <-
           Veejr.Accounts.get_user_by_username(to) || {:error, :unknown_recipient} do
      Veejr.Social.receive_remote_friend_response(remote, local, action)
    end
  end

  def handle_friend_response(_, _), do: {:error, :bad_request}

  def handle_notify(
        %{
          "from" => %{"username" => username, "authority" => authority},
          "to" => to,
          "kind" => kind,
          "public_id" => public_id
        },
        verified_authority
      )
      when is_binary(public_id) do
    with :ok <- validate_origin(username, authority, verified_authority),
         {:ok, remote} <- ensure_remote_user(username, authority),
         %User{host: nil} = local <-
           Veejr.Accounts.get_user_by_username(to) || {:error, :unknown_recipient},
         true <- Veejr.Social.friends?(remote.id, local.id) || {:error, :not_friends} do
      Veejr.Messaging.receive_remote_notify(remote, local, kind, public_id)
    end
  end

  def handle_notify(_, _), do: {:error, :bad_request}

  # The claimed origin must be a well-formed remote address AND the same
  # authority whose signature was verified on this request.
  defp validate_origin(username, authority, verified_authority) do
    with true <- authority == verified_authority || {:error, :origin_mismatch},
         {:remote, _, _} <- Address.parse("#{username}@#{authority}") do
      :ok
    else
      {:error, :origin_mismatch} -> {:error, :origin_mismatch}
      _ -> {:error, :bad_request}
    end
  end
end
