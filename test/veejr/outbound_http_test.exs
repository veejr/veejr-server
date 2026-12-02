defmodule Veejr.OutboundHTTPTest do
  use ExUnit.Case, async: true

  alias Veejr.OutboundHTTP

  test "public-only deliveries reject private destinations before connecting" do
    request =
      Req.new(url: "https://127.0.0.1/", retry: false)
      |> OutboundHTTP.protect(:push)

    assert {:error, %Req.TransportError{reason: :invalid_destination}} = Req.get(request)
  end

  test "configured development federation can read a bounded response" do
    plug = fn conn, _opts ->
      Plug.Conn.send_resp(conn, 200, "ok")
    end

    server = start_supervised!({Bandit, plug: plug, ip: {127, 0, 0, 1}, port: 0})
    {:ok, {_, port}} = ThousandIsland.listener_info(server)

    request =
      Req.new(
        url: "http://127.0.0.1:#{port}/",
        retry: false,
        receive_timeout: 2_000,
        into: OutboundHTTP.bounded_body(2)
      )
      |> OutboundHTTP.protect(:federation)

    assert {:ok, %{status: 200, body: "ok"}} = Req.get(request)
  end
end
