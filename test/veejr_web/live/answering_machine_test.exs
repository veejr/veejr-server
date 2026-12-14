defmodule VeejrWeb.AnsweringMachineTest do
  use VeejrWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Veejr.AccountsFixtures
  alias Veejr.{Accounts, Calls, Social, Repo}
  alias Veejr.Calls.Machine

  defp keyed do
    {:ok, user} =
      Accounts.setup_user_keys(
        user_fixture(),
        Map.new(
          [{"public_key", 32}, {"enc_secret_key", 48}, {"key_salt", 16}, {"key_nonce", 24}],
          fn {k, n} -> {k, Base.encode64(:crypto.strong_rand_bytes(n))} end
        )
      )

    user
  end

  setup %{conn: conn} do
    prior = Application.get_env(:veejr, :answering_machine)
    Application.put_env(:veejr, :answering_machine, true)

    on_exit(fn ->
      if is_nil(prior),
        do: Application.delete_env(:veejr, :answering_machine),
        else: Application.put_env(:veejr, :answering_machine, prior)
    end)

    a = keyed()
    b = keyed()
    {:ok, r} = Social.send_friend_request(a, b.username)
    {:ok, _} = Social.accept_friend_request(b, r.id)
    %{a: a, b: b, conn: log_in_user(conn, a)}
  end

  describe "inbox callback" do
    setup do
      previous = Application.get_env(:veejr, :voicemail_inbox)
      Application.put_env(:veejr, :voicemail_inbox, true)

      on_exit(fn ->
        if is_nil(previous),
          do: Application.delete_env(:veejr, :voicemail_inbox),
          else: Application.put_env(:veejr, :voicemail_inbox, previous)
      end)
    end

    test "the client inbox switch is independent of signed federation", %{conn: conn} do
      path = "/api/v1/capabilities"

      assert get(conn, path) |> json_response(200) |> get_in(["extensions", "voicemail_inbox"]) ==
               1

      refute Map.has_key?(Machine.extensions(), :voicemail_inbox)
      Application.put_env(:veejr, :voicemail_inbox, false)
      refute get(conn, path) |> json_response(200) |> get_in(["extensions", "voicemail_inbox"])
    end

    test "rings the selected friend once and returns to Calls", %{conn: conn, a: a, b: b} do
      {:ok, view, _} = live(conn, "/calls")
      assert has_element?(view, "#voicemail-inbox")
      render_hook(view, "voice_call", %{id: to_string(b.id)})
      call = Calls.pending_ring(b)
      assert call.caller_id == a.id
      assert_redirect(view, "/call/#{call.public_id}?return_to=%2Fcalls")
      assert {:ok, again} = Calls.start_call(a, b.id)
      assert again.id == call.id
    end

    test "an open inbox cannot ring a removed friend", %{conn: conn, a: a, b: b} do
      {:ok, view, _} = live(conn, "/calls")
      assert has_element?(view, "#voicemail-inbox")
      assert {:ok, _} = Social.remove_friend(a, b.id)
      render_hook(view, "voice_call", %{id: to_string(b.id)})
      refute Calls.pending_ring(b)
    end
  end

  test "a late answer settles once, removes the ring and opens only the caller's recording stage",
       %{a: a, b: b, conn: conn} do
    {:ok, c} = Calls.start_call(a, b.id)
    id = c.public_id
    {:ok, v, _} = live(conn, "/call/#{id}")
    Calls.subscribe(c)
    c |> Ecto.Changeset.change(ring_deadline: Machine.now()) |> Repo.update!()
    assert {:error, _} = Calls.join_call(b, id)
    assert_receive {:call_ended, ^id, "missed"}
    assert has_element?(v, "#voicemail-recorder")
    refute has_element?(v, "#call-session")
    assert Calls.participant(c, b.id).state == "missed"
    refute Calls.pending_ring(b)
    assert {:ok, %{available: true}} = Machine.offer(user_scope_fixture(a), id)
    assert {:error, :not_found} = Machine.offer(user_scope_fixture(b), id)
    Machine.tick()
    refute_receive {:call_ended, ^id, _}
    {:ok, next} = Calls.start_call(a, b.id)
    refute next.public_id == id
  end

  test "busy is optional and policy is checked again on open", %{a: a, b: b} do
    {:ok, c} = Calls.start_call(a, b.id)
    {:ok, _} = Calls.decline_call(b, c.public_id, "busy")
    assert {:ok, %{reason: "busy"}} = Machine.offer(user_scope_fixture(a), c.public_id)

    attrs = %{
      "enabled" => true,
      "offer_on_busy" => false,
      "ring_seconds" => 15,
      "greeting" => "standard",
      "revision" => 0
    }

    assert {:ok, _} = Machine.update(user_scope_fixture(b), attrs)
    assert {:error, :conflict} = Machine.update(user_scope_fixture(b), attrs)
    assert {:ok, %{available: false}} = Machine.offer(user_scope_fixture(a), c.public_id)
    {:ok, second} = Calls.start_call(a, b.id)
    assert (second.ring_deadline - DateTime.to_unix(second.inserted_at)) in 14..16
    {:ok, _} = Calls.decline_call(b, second.public_id)
    assert {:ok, %{available: false}} = Machine.offer(user_scope_fixture(a), second.public_id)
  end

  test "a joined or cancelled call cannot turn into voicemail", %{a: a, b: b} do
    {:ok, c} = Calls.start_call(a, b.id)
    {:ok, _} = Calls.cancel_call(a, c.public_id)
    assert {:ok, %{available: false}} = Machine.offer(user_scope_fixture(a), c.public_id)
    {:ok, c} = Calls.start_call(a, b.id)
    assert {:ok, _} = Calls.join_call(b, c.public_id)
    assert {:ok, %{state: "accepted", offer_until: nil}} = Machine.resolve(c, "timeout")
  end

  test "early cancellation prevents a delayed signed invitation only from the same home" do
    id = String.duplicate("x", 22)

    for _ <- 1..2 do
      assert {:error, :unknown_recipient} =
               Machine.handle("cancel", %{"v" => 1, "call_id" => id}, "caller.example")
    end

    assert Machine.cancelled_before_invite?("caller.example", id)
    refute Machine.cancelled_before_invite?("different.example", id)
    refute Machine.find(id)
  end

  test "rollback drains expired calls without offering, then permits a fresh rollout", %{
    a: a,
    b: b
  } do
    {:ok, first} = Calls.start_call(a, b.id)
    first |> Ecto.Changeset.change(ring_deadline: Machine.now() - 1) |> Repo.update!()
    Application.put_env(:veejr, :answering_machine, false)
    assert Machine.extensions() == %{}
    refute Calls.pending_ring(b)
    Machine.tick()
    Machine.tick()
    assert %{decision: "timeout", offer_until: nil} = Machine.find(first.public_id)
    assert {:ok, %{ring_mode: nil} = legacy} = Calls.start_call(a, b.id)
    assert {:ok, _} = Calls.decline_call(b, legacy.public_id, "busy")
    Application.put_env(:veejr, :answering_machine, true)

    for id <- [first.public_id, legacy.public_id] do
      assert {:ok, %{available: false}} = Machine.offer(user_scope_fixture(a), id)
    end

    assert {:ok, %{ring_mode: "local"} = fresh} = Calls.start_call(a, b.id)
    assert fresh.public_id not in [legacy.public_id, first.public_id]
  end

  test "settings and access changes revoke an existing Busy offer", %{a: a, b: b} do
    {:ok, call} = Calls.start_call(a, b.id)
    {:ok, _} = Calls.decline_call(b, call.public_id, "busy")
    scope = user_scope_fixture(a)
    assert {:error, :not_found} = Machine.offer(user_scope_fixture(keyed()), call.public_id)
    assert {:ok, %{available: true}} = Machine.offer(scope, call.public_id)

    b
    |> Ecto.Changeset.change(pending_public_key: Base.encode64(:crypto.strong_rand_bytes(32)))
    |> Repo.update!()

    assert {:ok, %{available: false}} = Machine.offer(scope, call.public_id)

    Repo.get!(Accounts.User, b.id)
    |> Ecto.Changeset.change(pending_public_key: nil)
    |> Repo.update!()

    assert {:ok, %{available: true}} = Machine.offer(scope, call.public_id)
    Repo.delete_all(Social.Friendship)
    assert {:ok, %{available: false}} = Machine.offer(scope, call.public_id)
  end

  test "private greetings require complete grants, a live offer and the current friendship", %{
    a: a,
    b: b,
    conn: conn
  } do
    alias Veejr.Calls.Greetings
    Application.put_env(:veejr, :personal_greetings, true)
    on_exit(fn -> Application.delete_env(:veejr, :personal_greetings) end)
    scope = user_scope_fixture(a)
    path = "/voice/me/answering-machine/greetings"

    assert %{"revision" => 0, "current" => nil, "friends" => [friend]} =
             json_response(get(conn, path <> "/current"), 200)

    v = Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)

    grant = %{
      "ciphertext" => Base.encode64(:crypto.strong_rand_bytes(80)),
      "nonce" => Base.encode64(:crypto.strong_rand_bytes(24))
    }

    stage = %{
      "owner_key" => a.public_key,
      "version" => v,
      "revision" => 0,
      "audio_b64" => Base.encode64(:crypto.strong_rand_bytes(80)),
      "grant" => grant
    }

    assert {:ok, :ok} = Greetings.save(scope, :stage, stage)
    assert {:error, :conflict} = Greetings.save(scope, :activate, stage)
    grants = %{"version" => v, "grants" => [Map.merge(grant, friend)]}
    assert {:ok, :ok} = Greetings.save(scope, :grants, grants)
    assert {:ok, :ok} = Greetings.save(scope, :grants, grants)
    assert {:ok, :ok} = Greetings.save(scope, :activate, stage)
    assert %{current: %{version: ^v}, refresh: false} = Greetings.current(scope)
    assert %{version: ^v, grant: %{ciphertext: ciphertext}} = Greetings.export_copy(scope)
    assert ciphertext == stage["grant"]["ciphertext"]
    assert is_nil(Greetings.export_copy(user_scope_fixture(b)))
    assert {:ok, call} = Calls.start_call(b, a.id)
    refute Machine.greeting(user_scope_fixture(b), call.public_id)
    assert {:ok, _} = Calls.decline_call(a, call.public_id, "busy")
    assert %{grant: ^grant} = Machine.greeting(user_scope_fixture(b), call.public_id)
    refute Machine.greeting(scope, call.public_id)
    assert {:error, :conflict} = Greetings.save(scope, :reset, %{"revision" => 0})
    Repo.delete_all(Social.Friendship)
    assert %{refresh: true} = Greetings.current(scope)
    refute Machine.greeting(user_scope_fixture(b), call.public_id)
    assert {:ok, :ok} = Greetings.save(scope, :reset, %{"revision" => 1})
    assert %{current: nil, revision: 2} = Greetings.current(scope)
    assert [[0]] = Repo.query!("SELECT count(*) FROM greeting_versions").rows
  end

  test "owner settings are editable on Calls", %{conn: conn, a: a} do
    {:ok, v, _} = live(conn, "/calls")
    v |> form("#answering-machine-settings", machine: %{ring_seconds: "45"}) |> render_submit()
    assert Machine.settings(user_scope_fixture(a)).ring_seconds == 45
  end
end
