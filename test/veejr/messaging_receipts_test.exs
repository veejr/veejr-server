defmodule Veejr.MessagingReceiptsTest do
  use Veejr.DataCase, async: false

  import Veejr.AccountsFixtures

  alias Veejr.{Accounts, Federation, Messaging, Repo, Social}
  alias Veejr.Accounts.User
  alias Veejr.Federation.Outbox
  alias Veejr.Federation.Outbox.Delivery
  alias Veejr.Messaging.{Envelope, Notification}

  @remote_host "remote.example"

  describe "one-to-one receipts" do
    test "a message moves from sent to delivered to read, and the sender hears of each" do
      %{sender: sender, recipient: recipient} = pair()
      Messaging.subscribe(sender)

      batch_id = send_message(sender, [recipient])
      assert stage(sender, batch_id) == :sent

      assert Messaging.mark_all_delivered(recipient) == 1
      assert_receive {:veejr_receipts, [^batch_id]}
      assert stage(sender, batch_id) == :delivered

      accept_all(recipient)
      :ok = Messaging.mark_conversation_read(recipient, thread_key(recipient))
      assert_receive {:veejr_receipts, [^batch_id]}

      assert [%{read_at: %DateTime{}, delivered_at: %DateTime{}}] =
               Messaging.receipts_for(sender, [batch_id])[batch_id]

      assert stage(sender, batch_id) == :read
    end

    test "delivery is stamped once, and only on the recipient's own copies" do
      %{sender: sender, recipient: recipient} = pair()
      batch_id = send_message(sender, [recipient])
      copy = Repo.get_by!(Envelope, batch_id: batch_id, recipient_id: recipient.id)
      self_copy = Repo.get_by!(Envelope, batch_id: batch_id, recipient_id: sender.id)

      # The sender cannot mark someone else's copy, nor their own self-copy.
      assert Messaging.mark_envelopes_delivered(sender, [copy.id, self_copy.id]) == 0
      assert Messaging.mark_envelopes_delivered(recipient, [copy.id]) == 1
      assert Messaging.mark_envelopes_delivered(recipient, [copy.id]) == 0
    end

    test "reading implies delivery" do
      %{sender: sender, recipient: recipient} = pair()
      batch_id = send_message(sender, [recipient])
      accept_all(recipient)
      Repo.update_all(Envelope, set: [delivered_at: nil])

      :ok = Messaging.mark_conversation_read(recipient, thread_key(recipient))
      assert [%{delivered_at: %DateTime{}}] = Messaging.receipts_for(sender, [batch_id])[batch_id]
    end

    test "a request that is not accepted can be delivered but not read" do
      %{sender: sender, recipient: recipient} = pair()
      batch_id = send_message(sender, [recipient])
      [envelope] = Repo.all(from(e in Envelope, where: e.recipient_id == ^recipient.id))

      assert {:ok, 0} = Messaging.mark_envelopes_read(recipient, [envelope.public_id])
      assert Messaging.mark_all_delivered(recipient) == 1
      assert stage(sender, batch_id) == :delivered
    end

    test "a scheduled message is not delivered before it goes out" do
      %{sender: sender, recipient: recipient} = pair()

      {:ok, batch_id, []} =
        Messaging.send_batch(sender, "message", copies(sender, [recipient]),
          deliver_at: DateTime.add(DateTime.utc_now(:second), 3600)
        )

      assert Messaging.mark_all_delivered(recipient) == 0
      assert stage(sender, batch_id) == :sent
    end
  end

  describe "group receipts" do
    test "each recipient is reported separately" do
      sender = user_with_keys("group_sender")
      bob = user_with_keys("group_bob")
      carol = user_with_keys("group_carol")
      befriend(sender, bob)
      befriend(sender, carol)

      batch_id = send_message(sender, [bob, carol])
      Messaging.mark_all_delivered(bob)
      Messaging.mark_all_delivered(carol)
      accept_all(bob)
      :ok = Messaging.mark_conversation_read(bob, thread_key(bob))

      receipts = Messaging.receipts_for(sender, [batch_id])[batch_id]
      assert Enum.map(receipts, & &1.recipient.username) == ["group_bob", "group_carol"]
      assert [%{read_at: %DateTime{}}, %{read_at: nil, delivered_at: %DateTime{}}] = receipts
      assert Messaging.receipt_stage(receipts) == :delivered
    end
  end

  describe "the read-receipts setting" do
    test "a recipient with it off is never shown as having read" do
      %{sender: sender, recipient: recipient} = pair()
      {:ok, recipient} = Accounts.set_read_receipts(recipient, false)
      batch_id = send_message(sender, [recipient])
      accept_all(recipient)
      :ok = Messaging.mark_conversation_read(recipient, thread_key(recipient))

      assert [%{read_at: nil, delivered_at: %DateTime{}}] =
               Messaging.receipts_for(sender, [batch_id])[batch_id]
    end

    test "it is mutual: a sender with it off sees no reads either" do
      %{sender: sender, recipient: recipient} = pair()
      {:ok, sender} = Accounts.set_read_receipts(sender, false)
      batch_id = send_message(sender, [recipient])
      accept_all(recipient)
      :ok = Messaging.mark_conversation_read(recipient, thread_key(recipient))

      assert [%{read_at: nil}] = Messaging.receipts_for(sender, [batch_id])[batch_id]
    end
  end

  describe "messages sent before receipts existed" do
    test "report nothing, but still clear the unread count" do
      %{sender: sender, recipient: recipient} = pair()
      batch_id = send_message(sender, [recipient])
      Repo.update_all(Envelope, set: [tracks_receipts: false])
      accept_all(recipient)

      assert Messaging.mark_all_delivered(recipient) == 0
      assert {:ok, 1} = Messaging.mark_conversations_read(recipient, [thread_key(recipient)])
      assert Messaging.receipts_for(sender, [batch_id]) == %{}

      [summary] = Messaging.list_conversation_summaries(recipient)
      assert summary.unread_count == 0
    end
  end

  describe "across instances" do
    test "a peer accepting the announcement marks the remote copy delivered" do
      sender = user_with_keys("fed_sender")
      carol = remote_user("carol")
      befriend_remote(sender, carol)
      batch_id = send_message(sender, [carol])
      assert stage(sender, batch_id) == :sent

      Req.Test.stub(Veejr.FederationStub, fn conn -> Req.Test.json(conn, %{ok: true}) end)
      assert {1, 0} = Outbox.process_due()
      assert stage(sender, batch_id) == :delivered
    end

    test "a peer's read receipt marks only the copies sent to its user" do
      sender = user_with_keys("fed_reader_sender")
      bob = user_with_keys("fed_bob")
      befriend(sender, bob)
      carol = remote_user("carol")
      befriend_remote(sender, carol)
      batch_id = send_message(sender, [bob, carol])
      ids = batch_id |> copies_of() |> Enum.map(& &1.public_id)

      payload = %{
        "from" => %{"username" => "carol", "authority" => @remote_host},
        "public_ids" => ids,
        "read_at" => "2026-12-08T10:00:00Z"
      }

      assert {:ok, 1} = Federation.handle_read_receipt(payload, @remote_host)

      read =
        batch_id |> copies_of() |> Enum.filter(& &1.read_at) |> Enum.map(& &1.recipient_id)

      assert read == [carol.id]

      # Another instance cannot speak for carol.
      assert {:error, :origin_mismatch} =
               Federation.handle_read_receipt(payload, "other.example")
    end

    test "reading a remote sender's message reports it to their instance" do
      reader = user_with_keys("fed_local_reader")
      carol = remote_user("carol")
      envelope = remote_message(carol, reader)

      :ok = Messaging.mark_conversation_read(reader, envelope.thread_key)

      assert [delivery] = Repo.all(Delivery)
      assert delivery.authority == @remote_host
      assert delivery.path == "/api/federation/read_receipt"

      assert %{"public_ids" => [public_id], "from" => %{"username" => "fed_local_reader"}} =
               Jason.decode!(delivery.payload)

      assert public_id == envelope.public_id
    end

    test "a reader with read receipts off reports nothing" do
      reader = user_with_keys("fed_private_reader")
      {:ok, reader} = Accounts.set_read_receipts(reader, false)
      envelope = remote_message(remote_user("carol"), reader)

      :ok = Messaging.mark_conversation_read(reader, envelope.thread_key)
      assert Repo.all(Delivery) == []
    end
  end

  ## Helpers

  defp stage(sender, batch_id) do
    case Messaging.receipts_for(sender, [batch_id]) do
      %{^batch_id => receipts} -> Messaging.receipt_stage(receipts)
      _ -> :none
    end
  end

  defp send_message(sender, recipients) do
    {:ok, batch_id, _} = Messaging.send_batch(sender, "message", copies(sender, recipients))
    batch_id
  end

  defp copies(sender, recipients) do
    [%{"recipient_id" => sender.id, "ciphertext" => "self", "nonce" => "n"}] ++
      Enum.map(recipients, &%{"recipient_id" => &1.id, "ciphertext" => "ct", "nonce" => "n"})
  end

  defp copies_of(batch_id) do
    Repo.all(from(e in Envelope, where: e.batch_id == ^batch_id))
  end

  defp accept_all(user) do
    for notification <- Messaging.list_pending_notifications(user) do
      {:ok, _} = Messaging.accept_notification(user, notification.id)
    end
  end

  defp thread_key(user) do
    [summary] = Messaging.list_conversation_summaries(user)
    summary.key
  end

  defp pair do
    sender = user_with_keys("receipt_sender")
    recipient = user_with_keys("receipt_recipient")
    befriend(sender, recipient)
    %{sender: sender, recipient: recipient}
  end

  defp user_with_keys(username) do
    user = user_fixture(%{username: username})

    {:ok, user} =
      Accounts.setup_user_keys(user, %{
        "public_key" => Base.encode64("pub-" <> username),
        "enc_secret_key" => Base.encode64("wrapped-" <> username),
        "key_salt" => Base.encode64("salt"),
        "key_nonce" => Base.encode64("nonce")
      })

    user
  end

  defp remote_user(username) do
    %User{}
    |> Ecto.Changeset.change(
      email: "remote+#{username}@#{@remote_host}.invalid",
      username: username,
      host: @remote_host,
      public_key: Base.encode64("pub-remote-" <> username)
    )
    |> Repo.insert!()
  end

  # An accepted message from a remote sender, as `receive_remote_notify/4`
  # leaves it once its content has been fetched.
  defp remote_message(remote_sender, local_recipient) do
    participants = [Social.Address.handle(remote_sender)]
    public_id = "remote-#{System.unique_integer([:positive])}"

    envelope =
      Repo.insert!(%Envelope{
        public_id: public_id,
        batch_id: public_id,
        sender_id: remote_sender.id,
        recipient_id: local_recipient.id,
        kind: "message",
        ciphertext: "ct",
        nonce: "n",
        thread_key: Messaging.conversation_key(participants),
        participants: Jason.encode!(participants)
      })

    Repo.insert!(%Notification{
      envelope_id: envelope.id,
      user_id: local_recipient.id,
      state: "accepted"
    })

    envelope
  end

  defp befriend_remote(local, remote) do
    %Social.Friendship{}
    |> Ecto.Changeset.change(requester_id: local.id, addressee_id: remote.id, status: "accepted")
    |> Repo.insert!()
  end

  defp befriend(a, b) do
    {:ok, request} = Social.send_friend_request(a, b.username)
    {:ok, _} = Social.accept_friend_request(b, request.id)
    {:ok, _} = Messaging.put_delivery_policy(b, "contact", a.id, %{"acceptance" => "ask"})
    :ok
  end
end
