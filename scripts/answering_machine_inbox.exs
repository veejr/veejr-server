# Test-only inbound messages. No public socket, URL forwarding or browser session.
# Dispatch a narrow list of operations directly through the normal Plug pipeline.
defmodule AnsweringMachineInbox do
  import Plug.Conn

  @signed ~r{\A/api/federation/(?:am_invite|am_result|am_cancel|am_status|am_greeting|presence|notify|read_receipt|call_update|call_signal)\z}
  @reads ~r"\A/api/(?:instance|directory/phoenixuser|(?:envelopes|blobs)/[A-Za-z0-9_-]{16,100})\z"

  def run(host, runner) do
    req =
      Req.new(
        base_url: "https://" <> host,
        headers: [{"x-test-runner", runner}],
        redirect: false,
        retry: false,
        receive_timeout: 12_000
      )

    loop(req, host)
  end

  defp loop(req, host) do
    case Req.post(req, url: "/_test/take", json: %{}) do
      {:ok, %{status: 200, body: %{"id" => id} = event}} ->
        Task.start(fn ->
          result = dispatch(event, host)
          Req.post(req, url: "/_test/done", json: Map.put(result, :id, id))
        end)

      {:ok, %{status: 204}} ->
        :ok

      _ ->
        IO.puts("Staging inbox unavailable")

        receive do
        after
          2000 -> :ok
        end
    end

    loop(req, host)
  end

  defp dispatch(event, host) do
    conn = build(event, host)
    conn = VeejrWeb.Endpoint.call(conn, VeejrWeb.Endpoint.init([]))
    data = IO.iodata_to_binary(conn.resp_body || "")
    true = byte_size(data) <= 6_000_000
    IO.puts("Staging operation #{List.last(conn.path_info |> Enum.take(2))} HTTP #{conn.status}")

    %{
      status: conn.status,
      body: Base.encode64(data),
      type: List.first(get_resp_header(conn, "content-type")) || "application/octet-stream"
    }
  rescue
    _ -> %{status: 400, body: "", type: "application/json"}
  end

  defp build(%{"method" => "GET", "path" => path}, _) do
    true = Regex.match?(@reads, path)
    Plug.Test.conn(:get, path)
  end

  defp build(
         %{
           "method" => "POST",
           "path" => path,
           "authority" => host,
           "body" => body,
           "timestamp" => time,
           "signature" => sig
         },
         host
       )
       when byte_size(body) <= 524_288 do
    true = Regex.match?(@signed, path)

    Plug.Test.conn(:post, path, body)
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-veejr-authority", host)
    |> put_req_header("x-veejr-timestamp", time)
    |> put_req_header("x-veejr-signature", sig)
  end
end

if Mix.env() != :test, do: raise("Only for the synthetic test preview")
host = System.fetch_env!("AM_STAGE_HOST")
runner = System.fetch_env!("AM_RUNNER")
Task.start_link(fn -> AnsweringMachineInbox.run(host, runner) end)
