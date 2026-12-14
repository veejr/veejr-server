defmodule VeejrWeb.Api.V1.GreetingController do
  use VeejrWeb, :controller
  alias Veejr.Calls.{Greetings, Machine}
  alias VeejrWeb.Api.V1.Response

  plug(:feature)

  defp feature(conn, _) do
    conn = put_resp_header(conn, "cache-control", "private, no-store")
    if Greetings.enabled?(), do: conn, else: conn |> unavailable() |> halt()
  end

  def current(conn, _), do: render_packet(conn, Greetings.current(conn.assigns.current_scope))

  def fetch(conn, %{"call_id" => id}),
    do: render_packet(conn, Machine.greeting(conn.assigns.current_scope, id))

  for action <- [:stage, :grants, :activate, :reset] do
    def unquote(action)(conn, p) do
      case Greetings.save(conn.assigns.current_scope, unquote(action), p) do
        {:ok, :ok} -> json(conn, %{ok: true})
        {:error, :conflict} -> Response.error(conn, 409, "conflict", "Reload your greeting.")
        _ -> Response.error(conn, 422, "validation_failed", "Invalid greeting.")
      end
    end
  end

  defp render_packet(conn, nil), do: unavailable(conn)
  defp render_packet(conn, p), do: json(conn, p)
  defp unavailable(conn), do: Response.error(conn, 404, "not_found", "Greeting unavailable.")
end
