defmodule VeejrWeb.Api.V1.PeopleControllerTest do
  use VeejrWeb.ConnCase

  import Veejr.AccountsFixtures

  setup %{conn: conn} do
    user = user_fixture(%{username: "api_searcher"}) |> set_password()

    tokens =
      conn
      |> post("/api/v1/auth/login", %{
        "email" => user.email,
        "password" => valid_user_password(),
        "device" => %{"name" => "Test Pixel", "platform" => "android", "app_version" => "0.1.0"}
      })
      |> json_response(200)
      |> Map.fetch!("tokens")

    %{user: user, tokens: tokens}
  end

  test "finds people by name without their public key", %{tokens: tokens} do
    found = user_fixture(%{username: "api_found", display_name: "Found Person"})

    response =
      build_conn()
      |> authorize(tokens["access_token"])
      |> get("/api/v1/people?q=person")
      |> json_response(200)

    assert [person] = response["people"]
    assert person["id"] == to_string(found.id)
    assert person["handle"] == "@api_found"
    assert person["relationship"] == "none"
    refute Map.has_key?(person, "public_key")
  end

  test "needs a query and a signed-in caller", %{tokens: tokens} do
    response =
      build_conn()
      |> authorize(tokens["access_token"])
      |> get("/api/v1/people")
      |> json_response(400)

    assert response["error"]["code"] == "invalid_request"

    assert build_conn() |> get("/api/v1/people?q=anyone") |> json_response(401)
  end

  defp authorize(conn, token), do: put_req_header(conn, "authorization", "Bearer #{token}")
end
