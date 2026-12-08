defmodule VeejrWeb.Api.V1.PeopleController do
  @moduledoc """
  People search on this instance, for finding someone to add as a friend.
  See `Veejr.Social.search_people/2` for what is searchable and its limits.
  """
  use VeejrWeb, :controller

  alias Veejr.Social
  alias Veejr.Social.Address
  alias VeejrWeb.Api.V1.Response

  def index(conn, %{"q" => query}) when is_binary(query) do
    case Social.search_people(conn.assigns.current_scope.user, query) do
      {:ok, results} ->
        conn
        |> put_resp_header("cache-control", "no-store")
        |> json(%{people: Enum.map(results, &render_person/1)})

      {:error, {:rate_limited, retry_after}} ->
        conn
        |> put_resp_header("retry-after", Integer.to_string(retry_after))
        |> Response.error(
          :too_many_requests,
          "rate_limited",
          "Too many requests. Try again in #{retry_after} seconds."
        )
    end
  end

  def index(conn, _params) do
    Response.error(conn, :bad_request, "invalid_request", "A q parameter is required.")
  end

  # The user summary of section 9.1 without a public key: finding someone is
  # not being authorized to encrypt to them.
  defp render_person(%{user: user, relationship: relationship}) do
    %{
      id: to_string(user.id),
      username: user.username,
      display_name: user.display_name,
      avatar_url: Veejr.Accounts.avatar_url(user),
      host: nil,
      handle: Address.handle(user),
      relationship: to_string(relationship)
    }
  end
end
