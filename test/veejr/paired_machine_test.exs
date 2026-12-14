defmodule Veejr.PairedMachineTest do
  use Veejr.DataCase, async: false
  alias Veejr.{Accounts, Calls, Federation, Repo}
  alias Veejr.Calls.Machine
  import Veejr.AccountsFixtures

  @central System.get_env("VEEJR_CENTRAL_TEST_ROOT")
  @moduletag skip:
               if(is_nil(@central), do: "requires the Central development checkout", else: false)
  @host "127.0.0.1:8701"
  defp command(port, op, id \\ nil) do
    Port.command(port, Jason.encode!(%{op: op, id: id}) <> "\n")
    assert_receive {^port, {:data, {:eol, line}}}, 30000
    Jason.decode!(line)
  end

  @tag timeout: 120_000
  test "the Central worker and Phoenix exchange signed invites, decisions and status in both directions" do
    assert Veejr.instance_authority() in ["localhost:4000", "127.0.0.1:4000"]

    for {key, value} <- [
          federation_req_options: [],
          allow_loopback_federation: true,
          answering_machine: true
        ] do
      old = Application.fetch_env(:veejr, key)
      Application.put_env(:veejr, key, value)

      on_exit(fn ->
        case old do
          {:ok, v} -> Application.put_env(:veejr, key, v)
          _ -> Application.delete_env(:veejr, key)
        end
      end)
    end

    {:ok, user} =
      Accounts.setup_user_keys(
        user_fixture(%{username: "phoenixuser"}),
        Map.new(
          [{"public_key", 32}, {"enc_secret_key", 48}, {"key_salt", 16}, {"key_nonce", 24}],
          fn {k, n} -> {k, Base.encode64(:crypto.strong_rand_bytes(n))} end
        )
      )

    start_supervised!({Bandit, plug: VeejrWeb.Endpoint, ip: {127, 0, 0, 1}, port: 4000})

    port =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        {:line, 65536},
        args: [
          "--dns-result-order=ipv4first",
          "--experimental-strip-types",
          "--no-warnings",
          Path.join(@central || "", "conformance/answering-machine-peer.mjs"),
          Veejr.instance_authority()
        ]
      ])

    assert_receive {^port, {:data, {:eol, "ready"}}}, 60000
    {:ok, peer} = Federation.ensure_remote_user("centraluser", @host)

    Repo.insert!(%Veejr.Social.Friendship{
      requester_id: user.id,
      addressee_id: peer.id,
      status: "accepted"
    })

    assert {:ok, %{ring_mode: "mirror"} = first} = Calls.start_call(user, peer.id)
    assert %{"ok" => true} = command(port, "busy", first.public_id)

    assert {:ok, %{available: true, reason: "busy"}} =
             Machine.offer(user_scope_fixture(user), first.public_id)

    assert %{"mode" => "mirror", "id" => id} = command(port, "start")
    assert {:ok, _} = Calls.decline_call(user, id, "busy")
    assert %{"available" => true, "reason" => "busy"} = command(port, "offer", id)

    {:ok, live} = Calls.start_call(user, peer.id)
    assert %{"ok" => true} = command(port, "join", live.public_id)
    assert Machine.find(live.public_id).state == "accepted"
    assert Calls.participant(live, peer.id).state == "joined"
    assert :ok = Calls.end_call(user, live.public_id)
    assert %{"state" => "ended"} = command(port, "state", live.public_id)

    assert %{"mode" => "mirror", "id" => cancelled} = command(port, "start")
    assert {:ok, _} = Calls.decline_call(user, cancelled)
    assert %{"available" => false} = command(port, "offer", cancelled)
    {:ok, outgoing} = Calls.start_call(user, peer.id)
    assert {:ok, %{state: "cancelled"}} = Calls.cancel_call(user, outgoing.public_id)
    assert %{"state" => "cancelled"} = command(port, "state", outgoing.public_id)

    # Advance both copies of the deadline without sleeping. Central's alarm
    # resolves its local ring and queries Phoenix when Central is the mirror.
    for direction <- [:outbound, :inbound] do
      call =
        case direction do
          :outbound ->
            {:ok, call} = Calls.start_call(user, peer.id)
            call

          :inbound ->
            %{"mode" => "mirror", "id" => id} = command(port, "start")
            Machine.find(id)
        end

      at = Machine.now() - 1
      call |> Ecto.Changeset.change(ring_deadline: at) |> Repo.update!()
      assert %{"ok" => true} = command(port, "expire", %{call: call.public_id, at: at})
      assert Machine.find(call.public_id).state == "missed"
      assert %{"state" => "missed"} = command(port, "state", call.public_id)

      if direction == :outbound do
        assert {:ok, %{available: true, reason: "timeout"}} =
                 Machine.offer(user_scope_fixture(user), call.public_id)
      else
        assert %{"available" => true, "reason" => "timeout"} =
                 command(port, "offer", call.public_id)
      end
    end

    # A missing invite response must trigger signed status, never a second ring.
    for direction <- [:outbound, :inbound] do
      command(port, "fault", "lose:am_invite")
      id = start_pair(port, user, peer, direction)

      assert %{"am_invite" => 1, "am_status" => 1} =
               requests = command(port, "fault", "block:am_result")

      refute Map.has_key?(requests, "call_invite")
      Calls.subscribe(id)

      if direction == :outbound do
        assert %{"ok" => true} = command(port, "busy", id)
        assert Machine.find(id).state == "ringing"
        command(port, "fault")
        Machine.find(id) |> Ecto.Changeset.change(sync_at: Machine.now()) |> Repo.update!()
        Machine.tick()
        assert_receive {:call_ended, ^id, "busy"}, 5_000
        assert {:ok, %{available: true}} = Machine.offer(user_scope_fixture(user), id)
        command(port, "fault", "block:am_status")
        assert {:error, :unavailable} = Machine.offer(user_scope_fixture(user), id)
      else
        assert {:ok, _} = Calls.decline_call(user, id, "busy")
        assert %{"state" => "ringing"} = command(port, "state", id)
        command(port, "fault")
        assert %{"state" => "declined"} = command(port, "reconcile", id)
        assert %{"available" => true} = command(port, "offer", id)
        command(port, "fault", "block:am_status")
        assert "unavailable" = command(port, "offer", id)
      end

      command(port, "fault")
    end

    # Only the caller -> recipient cancel is lost. A signed answer can
    # still reach the caller before its cancel retry, in either direction.
    for direction <- [:outbound, :inbound] do
      id = start_pair(port, user, peer, direction)
      command(port, "fault", "block:am_cancel")
      Calls.subscribe(id)

      if direction == :outbound do
        assert {:ok, _} = Calls.cancel_call(user, id)
        assert %{"ok" => true} = command(port, "join", id)
        assert %{state: "ringing", cancel_requested: true, sync_at: t} = Machine.find(id)
        assert is_integer(t)
        command(port, "fault")
        Machine.find(id) |> Ecto.Changeset.change(sync_at: Machine.now()) |> Repo.update!()
        Machine.tick()
        assert_receive {:call_ended, ^id, "ended"}, 5_000
        refute_received {:call_peer_joined, ^id, _}
        assert {:ok, %{available: false}} = Machine.offer(user_scope_fixture(user), id)
      else
        assert %{"ok" => true} = command(port, "cancel", id)
        assert {:ok, _} = Calls.join_call(user, id)
        assert %{"state" => "ringing"} = command(port, "state", id)
        command(port, "fault")
        assert %{"state" => "ended"} = command(port, "reconcile", id)
        assert %{"available" => false} = command(port, "offer", id)
      end

      assert %{state: "ended", decision: "accepted"} = Machine.find(id)
      assert %{"state" => "ended"} = command(port, "state", id)
    end

    # Pause each caller after negotiation. Keep resolving the live ring, but
    # never offer a recording on that caller. Both fallback directions use
    # exactly one legacy invitation when either home is disabled.
    for disabled <- [:phoenix, :central] do
      direction = if disabled == :phoenix, do: :outbound, else: :inbound
      id = start_pair(port, user, peer, direction)
      set_feature(port, disabled, false)

      if direction == :outbound do
        assert %{"ok" => true} = command(port, "busy", id)
        assert %{decision: "busy"} = Machine.find(id)
        assert {:ok, %{available: false}} = Machine.offer(user_scope_fixture(user), id)
      else
        assert {:ok, _} = Calls.decline_call(user, id, "busy")
        assert %{"state" => "declined"} = command(port, "state", id)
        assert %{"available" => false} = command(port, "offer", id)
      end

      command(port, "fault")
      assert {:ok, %{ring_mode: nil} = old} = Calls.start_call(user, peer.id)
      assert %{"ok" => true} = command(port, "busy", old.public_id)
      assert %{state: "declined", offer_until: nil} = Machine.find(old.public_id)
      assert %{"mode" => nil, "id" => old_id} = command(port, "start")
      assert {:ok, _} = Calls.decline_call(user, old_id)
      assert %{"state" => "declined"} = command(port, "state", old_id)
      assert %{"call_invite" => 2} = traffic = command(port, "fault")
      refute Map.has_key?(traffic, "am_invite")
      set_feature(port, disabled, true)
    end

    {:ok, %{ring_mode: "mirror"} = restored} = Calls.start_call(user, peer.id)
    assert {:ok, _} = Calls.cancel_call(user, restored.public_id)

    assert [%{"failures" => []}, %{"failures" => []}] = command(port, "public")

    [one, two] =
      accounts =
      for name <- ~w(checkone checktwo) do
        password = Base.url_encode64(:crypto.strong_rand_bytes(20))
        phrase = Base.url_encode64(:crypto.strong_rand_bytes(20))

        {json, 0} =
          System.cmd(
            "node",
            [
              "--experimental-strip-types",
              "--no-warnings",
              Path.join(@central || "", "conformance/reference/make-identity.ts")
            ],
            env: [{"AM_TEST_PASSPHRASE", phrase}]
          )

        {:ok, {local, _}} =
          Accounts.update_user_password(user_fixture(%{username: name}), %{password: password})

        {:ok, _} = Accounts.setup_user_keys(local, Jason.decode!(json))
        %{identifier: name, password: password, passphrase: phrase, user_id: local.id}
      end

    Repo.insert!(%Veejr.Social.Friendship{
      requester_id: one.user_id,
      addressee_id: two.user_id,
      status: "accepted"
    })

    assert [%{"issues" => [], "passed" => n}, %{"issues" => [], "passed" => n}] =
             command(port, "contract", accounts)

    assert n > 11
    Port.close(port)
  end

  defp set_feature(port, :central, on) do
    expected = if on, do: [1, 1], else: [0, 0]
    assert command(port, "switch", on) == expected
  end

  defp set_feature(_port, :phoenix, on) do
    Application.put_env(:veejr, :answering_machine, on)
    assert Machine.enabled?() == on
  end

  defp start_pair(_port, user, peer, :outbound) do
    assert {:ok, %{ring_mode: "mirror"} = call} = Calls.start_call(user, peer.id)
    call.public_id
  end

  defp start_pair(port, _user, _peer, :inbound) do
    assert %{"mode" => "mirror", "id" => id} = command(port, "start")
    id
  end
end
