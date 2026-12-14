# Disposable counterpart of Central's conformance/answering-machine-worker.mjs.
# Run with MIX_ENV=test mix run --no-start scripts/answering_machine_preview.exs.
if Mix.env() != :test or Process.whereis(Veejr.Repo) do
  raise "Use an isolated MIX_ENV=test checkout with --no-start"
end

alias Veejr.{Accounts, AccountsFixtures, Federation, Repo}

password = System.fetch_env!("AM_TEST_PASSWORD")
phrase = System.fetch_env!("AM_TEST_PASSPHRASE")

if password == phrase or min(byte_size(password), byte_size(phrase)) < 12,
  do: raise("Use distinct test credentials of at least 12 bytes")

root = System.fetch_env!("VEEJR_CENTRAL_TEST_ROOT")
maker = Path.join(root, "conformance/reference/make-identity.ts")
{data, 0} = System.cmd("node", ["--experimental-strip-types", "--no-warnings", maker])

# Never open the configured project's database or blob directory.
dir =
  Path.join(
    System.tmp_dir!(),
    "veejr-am-" <> Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
  )

File.mkdir!(dir)
Application.put_env(:veejr, :blob_dir, Path.join(dir, "blobs"))

Application.put_env(:veejr, Repo,
  database: Path.join(dir, "preview.db"),
  pool_size: 4,
  log: false
)

Application.put_env(:veejr, :auto_migrate, true)
stage = System.get_env("AM_STAGE_HOST")

if stage && !Regex.match?(~r/\Aveejr-am-stage-[a-f0-9]{8}\.[a-z0-9-]+\.workers\.dev\z/, stage),
  do: raise("Expected the disposable staging Worker")

direct = System.get_env("AM_PHOENIX_HOST")

if direct && (!stage || !Regex.match?(~r/\A[a-z0-9-]+\.trycloudflare\.com\z/, direct)),
  do: raise("Expected the temporary HTTPS federation host and private staging Worker")

Application.put_env(:veejr, :federation_req_options, fn
  ^stage when is_binary(stage) -> [headers: [{"x-am-peer", System.fetch_env!("AM_PEER")}]]
  _ -> []
end)

Application.put_env(:veejr, :allow_loopback_federation, is_nil(direct))
Application.put_env(:veejr, :answering_machine, true)
Application.put_env(:veejr, :voicemail_inbox, System.get_env("AM_INBOX") == "1")
Application.put_env(:veejr, :personal_greetings, System.get_env("AM_GREETINGS") == "1")
Application.put_env(:veejr, :outbox_tick_ms, 1000)
Application.put_env(:veejr, :janitor_interval_ms, 60_000)
Application.put_env(:veejr, :call_grace_ms, 25_000)
ip = if System.get_env("AM_TEST_CONTAINER") == "1", do: {0, 0, 0, 0}, else: {127, 0, 0, 1}
config = Application.fetch_env!(:veejr, VeejrWeb.Endpoint)

Application.put_env(
  :veejr,
  VeejrWeb.Endpoint,
  Keyword.merge(config,
    url:
      if(direct,
        do: [scheme: "https", host: direct, port: 443],
        else: [host: "localhost", port: 4074]
      ),
    check_origin: ["http://localhost:4074"],
    secret_key_base: Base.encode64(:crypto.strong_rand_bytes(64)),
    http: [ip: ip, port: 4074],
    server: true
  )
)

{:ok, _} = Application.ensure_all_started(:veejr)

user = AccountsFixtures.user_fixture(%{username: "phoenixuser"})
{:ok, {user, _}} = Accounts.update_user_password(user, %{password: password})
{:ok, user} = Accounts.setup_user_keys(user, Jason.decode!(data))
Repo.update!(Ecto.Changeset.change(user, machine_seconds: 15))
IO.puts("Phoenix preview on localhost:4074. Start the Central preview.")

if stage && !direct, do: Code.require_file("answering_machine_inbox.exs", __DIR__)

peer =
  Enum.reduce_while(1..120, nil, fn _, _ ->
    case Federation.ensure_remote_user("centraluser", stage || "127.0.0.1:8701") do
      {:ok, peer} ->
        {:halt, peer}

      {:error, _} ->
        receive do
        after
          1000 -> {:cont, nil}
        end
    end
  end)

unless peer, do: raise("Central preview did not start")

Repo.insert!(%Veejr.Social.Friendship{
  requester_id: user.id,
  addressee_id: peer.id,
  status: "accepted"
})

IO.puts("Phoenix paired with Central")

receive do
after
  :timer.minutes(if(direct, do: 120, else: if(stage, do: 60, else: 20))) -> :ok
end
