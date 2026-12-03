defmodule VeejrWeb.GoogleAddOnController do
  use VeejrWeb, :controller

  alias Veejr.{Accounts, AddOns}
  alias Veejr.AddOns.Google

  plug :private_response

  def connect(conn, %{"service" => slug}) do
    service = Google.service(slug)

    with true <- enabled?(service),
         {:ok, location} <-
           Google.authorize(conn.assigns.current_scope, session_id(conn), service, callback_url()) do
      # Some browsers apply form-action to redirects from an HTML form.
      # Complete the same-origin POST before sending the browser to Google.
      render(conn, :handoff, google_url: location, return_path: AddOns.get(service).path)
    else
      _ -> back(conn, service, :error, "Google connection is unavailable on this instance.")
    end
  end

  def callback(conn, params) do
    service = Google.state_service(params["state"])

    with true <- enabled?(service),
         :ok <-
           Google.finish(
             conn.assigns.current_scope,
             session_id(conn),
             params["state"],
             params["code"],
             callback_url()
           ) do
      back(conn, service, :info, "Google account connected.")
    else
      _ -> back(conn, service, :error, "Google connection was cancelled or expired. Try again.")
    end
  end

  def disconnect(conn, %{"service" => slug}) do
    case Google.service(slug) do
      nil ->
        redirect(conn, to: ~p"/account")

      service ->
        :ok = Google.disconnect(conn.assigns.current_scope, session_id(conn), service)
        back(conn, service, :info, "Google disconnected from this Veejr session.")
    end
  end

  defp enabled?(nil), do: false
  defp enabled?(service), do: AddOns.enabled?(service)

  defp back(conn, service, level, message) do
    path = if service, do: AddOns.get(service).path, else: ~p"/account"
    conn |> put_flash(level, message) |> redirect(to: path)
  end

  defp session_id(conn), do: Accounts.user_session_id(get_session(conn, :user_token))
  defp callback_url, do: url(~p"/add-ons/google/callback")

  defp private_response(conn, _) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
  end
end
