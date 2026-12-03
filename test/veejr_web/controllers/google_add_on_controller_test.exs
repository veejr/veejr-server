defmodule VeejrWeb.GoogleAddOnControllerTest do
  use VeejrWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Veejr.AccountsFixtures

  alias Veejr.{Accounts, Admin}
  alias Veejr.AddOns.Google

  setup do
    google_oauth = Application.get_env(:veejr, :google_oauth)
    google_req = Application.get_env(:veejr, :google_req_options)
    Application.put_env(:veejr, :google_oauth, client_id: "client", client_secret: "secret")
    Application.put_env(:veejr, :google_req_options, plug: {Req.Test, __MODULE__})

    on_exit(fn ->
      Application.put_env(:veejr, :google_oauth, google_oauth)
      Application.put_env(:veejr, :google_req_options, google_req || [])
    end)

    admin = user_fixture()

    {:ok, _settings} =
      Admin.update_instance_settings(admin, %{
        "gmail_enabled" => true,
        "google_calendar_enabled" => true
      })

    :ok
  end

  test "Google pages require a Veejr session and show independent connection controls", %{
    conn: conn
  } do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(conn, "/add-ons/gmail")
    user = user_fixture()
    {:ok, gmail, _} = live(log_in_user(conn, user), "/add-ons/gmail")
    {:ok, calendar, _} = live(log_in_user(conn, user), "/add-ons/google-calendar")
    assert has_element?(gmail, "#google-connect-form[action='/add-ons/google/gmail/connect']")
    assert has_element?(gmail, "#google-gmail-privacy[href='/privacy/gmail']")
    refute has_element?(calendar, "#google-gmail-privacy")

    assert has_element?(
             calendar,
             "#google-connect-form[action='/add-ons/google/google-calendar/connect']"
           )
  end

  test "the public homepage links to the Gmail privacy policy", %{conn: conn} do
    home = conn |> get(~p"/") |> html_response(200) |> LazyHTML.from_document()

    assert [_] =
             home
             |> LazyHTML.query("#landing-gmail a[href='/privacy/gmail']")
             |> LazyHTML.to_tree()

    policy = conn |> get(~p"/privacy/gmail") |> html_response(200) |> LazyHTML.from_document()
    assert [_] = policy |> LazyHTML.query("#gmail-privacy-policy") |> LazyHTML.to_tree()
  end

  test "a Gmail grant belongs to the initiating Veejr browser session", %{conn: conn} do
    user = user_fixture()
    scope = Accounts.Scope.for_user(user)
    browser = log_in_user(conn, user)
    second_browser = log_in_user(conn, user)
    session = session_id(browser)
    other_session = session_id(second_browser)

    started = post(browser, "/add-ons/google/gmail/connect")
    assert get_resp_header(started, "location") == []
    assert get_resp_header(started, "cache-control") == ["no-store"]
    assert get_resp_header(started, "referrer-policy") == ["no-referrer"]
    assert [policy] = get_resp_header(started, "content-security-policy")
    assert policy =~ "form-action 'self'"

    url =
      started
      |> html_response(200)
      |> LazyHTML.from_document()
      |> LazyHTML.query("#google-oauth-handoff")
      |> LazyHTML.attribute("href")
      |> List.first()
      |> URI.parse()

    query = URI.decode_query(url.query)
    assert url.host == "accounts.google.com"
    assert query["code_challenge_method"] == "S256"
    assert query["scope"] == "https://www.googleapis.com/auth/gmail.metadata"

    Req.Test.stub(__MODULE__, fn request ->
      assert request.host == "oauth2.googleapis.com"
      assert request.body_params["redirect_uri"] == query["redirect_uri"]
      verifier = request.body_params["code_verifier"]

      assert Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false) ==
               query["code_challenge"]

      Req.Test.json(request, %{
        access_token: "google-access",
        expires_in: 3600,
        scope: query["scope"]
      })
    end)

    callback =
      "/add-ons/google/callback?" <>
        URI.encode_query(state: query["state"], code: "authorization-code")

    _ = get(second_browser, callback)
    refute Google.connected?(scope, other_session, :gmail)
    refute Google.connected?(scope, session, :gmail)

    connected = get(browser, callback)
    assert redirected_to(connected) == "/add-ons/gmail"
    assert get_resp_header(connected, "cache-control") == ["no-store"]
    assert Google.connected?(scope, session, :gmail)
    refute Google.connected?(scope, session, :google_calendar)

    _ = delete(browser, "/add-ons/google/gmail")
    refute Google.connected?(scope, session, :gmail)
    _ = get(browser, callback)
    refute Google.connected?(scope, session, :gmail)
  end

  defp session_id(conn), do: Accounts.user_session_id(get_session(conn, :user_token))
end
