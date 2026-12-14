defmodule VeejrWeb.Api.V1.MachineController do
  use VeejrWeb, :controller
  alias Veejr.Calls.Machine
  alias VeejrWeb.Api.V1.Response
  plug :feature

  defp feature(conn, _) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    if Machine.enabled?(),
      do: conn,
      else: conn |> Response.error(404, "not_found", "Unavailable.") |> halt()
  end

  def show(conn, _), do: json(conn, Machine.settings(conn.assigns.current_scope))

  def update(conn, params) do
    case Machine.update(conn.assigns.current_scope, params) do
      {:ok, settings} -> json(conn, settings)
      {:error, :conflict} -> Response.error(conn, 409, "conflict", "Reload your settings.")
      _ -> Response.error(conn, 422, "validation_failed", "Invalid answering machine settings.")
    end
  end

  def offer(conn, %{"call_id" => id}) do
    case Machine.offer(conn.assigns.current_scope, id) do
      {:ok, offer} ->
        json(conn, offer)

      {:error, :unavailable} ->
        Response.error(conn, 503, "unavailable", "Cannot confirm this call.")

      _ ->
        Response.error(conn, 404, "not_found", "Unknown call.")
    end
  end
end
