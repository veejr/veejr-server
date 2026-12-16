defmodule VeejrWeb.SimpleMessagesLiveTest do
  use VeejrWeb.ConnCase

  import Phoenix.LiveViewTest
  import Veejr.AccountsFixtures

  alias Veejr.{Accounts, Messaging, Repo, Social}
  alias Veejr.Messaging.{BlobReference, Envelope}

  setup %{conn: conn} do
    user = user_fixture()
    friend = user_fixture()

    {:ok, user} =
      Accounts.setup_user_keys(user, %{
        "public_key" => Base.encode64(String.pad_trailing("public-key", 32, "x")),
        "enc_secret_key" => Base.encode64(String.pad_trailing("wrapped-key", 48, "x")),
        "key_salt" => Base.encode64(String.pad_trailing("salt", 16, "x")),
        "key_nonce" => Base.encode64(String.pad_trailing("nonce", 24, "x"))
      })

    {:ok, request} = Social.send_friend_request(user, friend.username)
    {:ok, _friendship} = Social.accept_friend_request(friend, request.id)

    %{
      conn: log_in_user(conn, user),
      user: user,
      friend: friend,
      key: Messaging.conversation_key([Social.Address.handle(friend)])
    }
  end

  defp send_to_friend(user, friend) do
    {:ok, _batch_id, _queued} =
      Messaging.send_batch(user, "message", [
        %{"recipient_id" => friend.id, "ciphertext" => "for-friend", "nonce" => "nonce-1"},
        %{"recipient_id" => user.id, "ciphertext" => "my-copy", "nonce" => "nonce-2"}
      ])

    :ok
  end

  test "both conversation layouts give the incoming decrypt hook the reader's preferences", %{
    conn: conn,
    user: user,
    friend: friend,
    key: key
  } do
    scope = Accounts.Scope.for_user(user)
    {:ok, user} = Accounts.set_conversation_languages(scope, "de", ["es", "it"])
    {:ok, user} = Accounts.set_page_layout(user, "full")
    Messaging.touch_conversation(user.id, friend.id)

    {:ok, _, _} =
      Messaging.send_batch(friend, "message", [
        %{"recipient_id" => user.id, "ciphertext" => "incoming", "nonce" => "nonce-1"}
      ])

    envelope = Repo.get_by!(Envelope, recipient_id: user.id, thread_key: key)

    for path <- ["/messages/simple", "/messages"] do
      {:ok, view, _} = live(conn, path <> "?conversation=#{key}")

      assert has_element?(
               view,
               "main[data-translation-target=de][data-conversation-languages='es,it'] " <>
                 "#message-shell-#{envelope.public_id}[data-message-mine=false] #env-#{envelope.public_id}[phx-hook=Decrypt]"
             )
    end
  end

  test "lists a conversation with the face of the person in it", %{
    conn: conn,
    user: user,
    friend: friend,
    key: key
  } do
    :ok = send_to_friend(user, friend)

    {:ok, view, _html} = live(conn, "/messages/simple")

    assert has_element?(
             view,
             "#simple-conversations #simple-conversation-#{key}[href='/messages/simple?conversation=#{key}']"
           )

    assert has_element?(view, "#simple-conversation-#{key}", "@#{friend.username}")

    assert has_element?(
             view,
             "#simple-preview-#{key}[phx-hook='ConversationPreview'][data-ciphertext='my-copy']"
           )

    refute has_element?(view, "#simple-messages-layout")
    refute has_element?(view, "#simple-conversation-avatar-#{key}.avatar-unread")
    refute has_element?(view, "#messages-page-header")
    refute has_element?(view, ".messages-rail")
  end

  test "opens a contact's thread and hands each message to the browser to decrypt", %{
    conn: conn,
    user: user,
    friend: friend,
    key: key
  } do
    :ok = send_to_friend(user, friend)
    envelope = Repo.get_by!(Envelope, recipient_id: user.id, thread_key: key)

    {:ok, view, _html} = live(conn, "/messages/simple?friend=#{friend.id}")

    assert has_element?(view, "#simple-thread-#{key}[phx-hook='ScrollBottom']")
    assert has_element?(view, "#message-shell-#{envelope.public_id}[data-message-mine='true']")

    assert has_element?(
             view,
             "#env-#{envelope.public_id}[phx-hook='Decrypt'][data-ciphertext='my-copy']"
           )

    assert has_element?(view, "#message-shell-#{envelope.public_id}", "You")

    assert has_element?(
             view,
             "#simple-message-composer[phx-hook='Composer'] input[name='friends[]'][value='#{friend.id}']"
           )

    assert has_element?(view, "#simple-back[href='/messages/simple']")
    assert has_element?(view, "#simple-message-composer [data-role='toggle-options']")
    assert has_element?(view, "#simple-message-composer [data-role='toggle-card']")
    assert has_element?(view, "#simple-message-composer [data-role='deliver-at']")
    assert has_element?(view, "#simple-call-now[phx-value-id='#{friend.id}']")
    assert has_element?(view, "#simple-schedule-call[href='/calls?friend_id=#{friend.id}']")
  end

  test "keeps every attachment type behind one closed paper clip", %{
    conn: conn,
    friend: friend
  } do
    {:ok, view, _html} = live(conn, "/messages/simple?friend=#{friend.id}")

    menu = "#simple-message-composer-attachments"
    assert has_element?(view, "details#{menu}:not([open]) > [data-role='attach-menu']")

    for role <- ~w(files audio-toggle video-toggle video-facing-toggle) do
      assert has_element?(view, "#{menu} [data-role='#{role}']")
    end

    # One control in the row, not five: the inline strip stays on the full page.
    refute has_element?(
             view,
             "#simple-message-composer > div > label[data-role='file-toggle']"
           )
  end

  test "links uploaded video blobs to batches sent from the simple composer", %{
    conn: conn,
    user: user,
    friend: friend
  } do
    {:ok, blob} = Messaging.create_blob(user, "encrypted-video")
    client_batch_id = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)

    {:ok, view, _html} = live(conn, "/messages/simple?friend=#{friend.id}")

    render_hook(view, "send_batch", %{
      "kind" => "message",
      "envelopes" => [
        %{"recipient_id" => friend.id, "ciphertext" => "for-friend", "nonce" => "nonce-1"},
        %{"recipient_id" => user.id, "ciphertext" => "my-copy", "nonce" => "nonce-2"}
      ],
      "attachment_ids" => [blob.public_id],
      "client_batch_id" => client_batch_id
    })

    assert Repo.get_by!(BlobReference, blob_id: blob.id, batch_id: client_batch_id)

    blob
    |> Ecto.Changeset.change(inserted_at: DateTime.add(DateTime.utc_now(:second), -25, :hour))
    |> Repo.update!()

    assert %{files: 0, bytes: 0} = Messaging.purge_abandoned_blobs()
    assert Messaging.get_blob(blob.public_id)
  end

  test "opens an empty thread for a contact who has never written", %{
    conn: conn,
    friend: friend,
    key: key
  } do
    {:ok, view, _html} = live(conn, "/messages/simple?friend=#{friend.id}")

    assert has_element?(view, "#simple-thread-#{key}")
    assert has_element?(view, "#simple-thread-empty", "No messages yet")

    assert has_element?(
             view,
             "#simple-message-composer input[name='friends[]'][value='#{friend.id}']"
           )
  end

  test "accepts a waiting message without leaving the page", %{
    conn: conn,
    user: user,
    friend: friend,
    key: key
  } do
    {:ok, _policy} =
      Messaging.put_delivery_policy(user, "contact", friend.id, %{
        "acceptance" => "ask",
        "notification" => "normal"
      })

    {:ok, _batch_id, _queued} =
      Messaging.send_batch(friend, "message", [
        %{"recipient_id" => user.id, "ciphertext" => "from-friend", "nonce" => "nonce-3"}
      ])

    [notification] = Messaging.list_pending_notifications(user)

    {:ok, view, _html} = live(conn, "/messages/simple?friend=#{friend.id}")

    assert has_element?(view, "#simple-pending-#{notification.id}", "@#{friend.username}")
    refute has_element?(view, "#simple-thread-#{key} [phx-hook='Decrypt']")

    view |> element("#simple-accept-#{notification.id}") |> render_click()

    refute has_element?(view, "#simple-pending-#{notification.id}")
    envelope = Repo.get_by!(Envelope, recipient_id: user.id, thread_key: key)

    assert has_element?(
             view,
             "#env-#{envelope.public_id}[phx-hook='Decrypt'][data-ciphertext='from-friend']"
           )

    assert has_element?(view, "#message-shell-#{envelope.public_id}", "@#{friend.username}")
  end

  test "glows when an incoming message arrives while the conversation list is open", %{
    conn: conn,
    user: user,
    friend: friend,
    key: key
  } do
    :ok = send_to_friend(user, friend)
    Messaging.touch_conversation(user.id, friend.id)

    {:ok, view, _html} = live(conn, "/messages/simple")
    selector = "#simple-conversation-avatar-#{key}"
    refute has_element?(view, "#{selector}.avatar-unread")
    refute has_element?(view, "#simple-conversation-#{key}.conversation-unread")

    {:ok, _batch_id, _queued} =
      Messaging.send_batch(friend, "message", [
        %{"recipient_id" => user.id, "ciphertext" => "new-message", "nonce" => "nonce"}
      ])

    assert has_element?(view, "#{selector}.avatar-unread[data-unread='true']")
    assert has_element?(view, "#{selector} .sr-only")

    assert has_element?(
             view,
             "#simple-conversation-#{key}.conversation-unread[data-unread='true']"
           )
  end

  test "marks the open conversation read", %{conn: conn, user: user, friend: friend, key: key} do
    {:ok, _policy} =
      Messaging.put_delivery_policy(user, "contact", friend.id, %{
        "acceptance" => "ask",
        "notification" => "normal"
      })

    {:ok, _batch_id, _queued} =
      Messaging.send_batch(friend, "message", [
        %{"recipient_id" => user.id, "ciphertext" => "from-friend", "nonce" => "nonce-4"}
      ])

    [notification] = Messaging.list_pending_notifications(user)
    {:ok, _notification} = Messaging.accept_notification(user, notification.id)

    {:ok, list, _html} = live(conn, "/messages/simple")

    assert has_element?(
             list,
             "#simple-conversation-avatar-#{key}.avatar-unread[data-unread='true']"
           )

    {:ok, _view, _html} = live(conn, "/messages/simple?conversation=#{key}")

    assert Repo.get_by!(Envelope, recipient_id: user.id, thread_key: key).read_at

    {:ok, read_list, _html} = live(conn, "/messages/simple")
    refute has_element?(read_list, "#simple-conversation-avatar-#{key}.avatar-unread")
    refute has_element?(read_list, "#simple-conversation-#{key}.conversation-unread")
  end

  test "your latest message shows its receipt, and it updates live", %{
    conn: conn,
    user: user,
    friend: friend
  } do
    :ok = send_to_friend(user, friend)
    envelope = Repo.get_by!(Envelope, recipient_id: user.id, sender_id: user.id)

    {:ok, view, _html} = live(conn, "/messages/simple?friend=#{friend.id}")
    receipt = "#receipt-#{envelope.public_id}"
    assert has_element?(view, "#{receipt}[data-receipt-stage='sent']", "Sent")

    # The friend opens veejr: delivered, pushed to the open thread.
    Messaging.mark_all_delivered(friend)
    assert has_element?(view, "#{receipt}[data-receipt-stage='delivered']", "Delivered")

    for notification <- Messaging.list_pending_notifications(friend) do
      {:ok, _} = Messaging.accept_notification(friend, notification.id)
    end

    friend_copy = Repo.get_by!(Envelope, recipient_id: friend.id)
    {:ok, 1} = Messaging.mark_conversations_read(friend, [friend_copy.thread_key])
    assert has_element?(view, "#{receipt}[data-receipt-stage='read']", "Read")
  end

  test "an open app page marks what has arrived as delivered", %{user: user, friend: friend} do
    :ok = send_to_friend(user, friend)

    {:ok, friend} =
      Accounts.setup_user_keys(friend, %{
        "public_key" => Base.encode64(String.pad_trailing("friend-key", 32, "x")),
        "enc_secret_key" => Base.encode64(String.pad_trailing("wrapped", 48, "x")),
        "key_salt" => Base.encode64(String.pad_trailing("salt", 16, "x")),
        "key_nonce" => Base.encode64(String.pad_trailing("nonce", 24, "x"))
      })

    {:ok, _view, _html} = build_conn() |> log_in_user(friend) |> live("/contacts/simple")

    copy = Repo.get_by!(Envelope, recipient_id: friend.id)
    assert copy.delivered_at
  end
end
