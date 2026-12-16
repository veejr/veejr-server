defmodule VeejrWeb.TranslationModelController do
  use VeejrWeb, :controller

  def show(conn, %{"pair" => pair, "part" => part}) do
    case Veejr.TranslationModels.fetch(conn.assigns.current_scope, pair, part) do
      {:ok, body} ->
        conn
        |> put_resp_content_type("application/octet-stream", nil)
        |> put_resp_header("cache-control", "private, max-age=2592000")
        |> send_resp(200, body)

      {:error, :unknown} ->
        send_resp(conn, 404, "")

      {:error, :unavailable} ->
        send_resp(conn, 503, "")
    end
  end
end
