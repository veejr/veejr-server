# Invoked in disposable test checkouts by Central's rollback harness.
if Mix.env() != :test or Process.whereis(Veejr.Repo),
  do: raise("Expected mix run --no-start with MIX_ENV=test")

alias Veejr.{Repo, Accounts, Calls, Federation, Social}
[port_string, dir] = System.argv()
port = String.to_integer(port_string)
true = port in [4017, 4018]
true = String.starts_with?(Path.expand(dir), Path.join(System.tmp_dir!(), "am-rehearsal-"))
Application.put_env(:veejr, Repo, database: Path.join(dir, "data.db"), pool_size: 4, log: false)
Application.put_env(:veejr, :blob_dir, Path.join(dir, "blobs"))
Application.put_env(:veejr, :auto_migrate, true)
Application.put_env(:veejr, :answering_machine, true)
Application.put_env(:veejr, :allow_loopback_federation, true)
Application.put_env(:veejr, :federation_req_options, [])
config = Application.fetch_env!(:veejr, VeejrWeb.Endpoint)

Application.put_env(
  :veejr,
  VeejrWeb.Endpoint,
  Keyword.merge(config,
    url: [host: "127.0.0.1", port: port],
    http: [ip: {127, 0, 0, 1}, port: port],
    server: true
  )
)

{:ok, _} = Application.ensure_all_started(:veejr)
Logger.configure(level: :error)
send_result = fn result -> IO.puts("AM " <> Jason.encode!(result)) end
get = &Accounts.get_user_by_username/1

friend = fn a, b ->
  unless Social.friends?(a.id, b.id) do
    Repo.insert!(%Social.Friendship{requester_id: a.id, addressee_id: b.id, status: "accepted"})
  end
end

send_result.(%{ready: true})

for line <- IO.stream(:stdio, :line) do
  p = Jason.decode!(line)
  a = get.("alpha")

  result =
    case p["op"] do
      "seed" ->
        true = is_nil(a)

        for attrs <- p["accounts"] do
          user = Veejr.AccountsFixtures.user_fixture(%{username: attrs["name"]})
          {:ok, {user, _}} = Accounts.update_user_password(user, %{password: attrs["password"]})
          {:ok, _} = Accounts.setup_user_keys(user, attrs["keys"])
        end

        friend.(get.("alpha"), get.("beta"))
        true

      "link" ->
        host = p["host"]
        true = host in ["127.0.0.1:4017", "127.0.0.1:4018", "127.0.0.1:8702"]
        {:ok, b} = Federation.ensure_remote_user("alpha", host)
        friend.(a, b)
        b.id

      "start" ->
        {:ok, c} = Calls.start_call(a, p["peer"])
        %{id: c.public_id, mode: Map.get(c, :ring_mode)}

      "busy" ->
        {:ok, _} = Calls.decline_call(a, p["id"], "busy")
        true

      "state" ->
        {:ok, c} = Calls.get_call(a, p["id"])

        %{
          state: c.state,
          decision: Map.get(c, :decision),
          offer: is_integer(Map.get(c, :offer_until))
        }

      "join" ->
        {:ok, _} = Calls.join_call(a, p["id"])
        true

      "end" ->
        :ok = Calls.end_call(a, p["id"])
        true

      "drained" ->
        %{rows: [[count]]} =
          Repo.query!(
            "SELECT count(*) FROM calls WHERE state IN ('ringing','accepted') OR sync_at IS NOT NULL"
          )

        count == 0
    end

  send_result.(result)
end
