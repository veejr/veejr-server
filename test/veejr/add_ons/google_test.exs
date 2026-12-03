defmodule Veejr.AddOns.GoogleTest do
  use Veejr.DataCase, async: false

  import Veejr.AccountsFixtures

  alias Veejr.Accounts.Scope
  alias Veejr.AddOns.{Google, GoogleSession}

  setup do
    original = Application.get_env(:veejr, :google_req_options, [])
    Application.put_env(:veejr, :google_req_options, plug: {Req.Test, __MODULE__})
    on_exit(fn -> Application.put_env(:veejr, :google_req_options, original) end)

    user = user_fixture()
    session = System.unique_integer([:positive])
    :ok = GoogleSession.put({:grant, user.id, session, :gmail}, "gmail-token", 60)
    :ok = GoogleSession.put({:grant, user.id, session, :google_calendar}, "calendar-token", 60)
    %{scope: Scope.for_user(user), session: session}
  end

  test "Gmail reads inbox headers using the metadata format", %{scope: scope, session: session} do
    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.host == "gmail.googleapis.com"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer gmail-token"]

      case conn.request_path do
        "/gmail/v1/users/me/messages" ->
          assert conn.query_params["labelIds"] == "INBOX"
          Req.Test.json(conn, %{messages: [%{id: "abc"}], nextPageToken: "next"})

        "/gmail/v1/users/me/messages/abc" ->
          assert conn.query_params["format"] == "metadata"

          Req.Test.json(conn, %{
            internalDate: "1760000000000",
            labelIds: ["UNREAD"],
            payload: %{
              headers: [%{name: "Subject", value: "Hello"}, %{name: "From", value: "Sam"}]
            }
          })
      end
    end)

    assert {:ok, [%{title: "Hello", detail: "Sam", unread: true}], "next"} =
             Google.list(scope, session, :gmail, nil)
  end

  test "Calendar keeps the same time range when paging and shows all-day dates", %{
    scope: scope,
    session: session
  } do
    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.request_path == "/calendar/v3/calendars/primary/events"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer calendar-token"]
      assert conn.query_params["orderBy"] == "startTime"

      if conn.query_params["pageToken"] do
        assert conn.query_params["timeMin"] == "2026-12-03T08:00:00Z"
        Req.Test.json(conn, %{items: []})
      else
        Req.Test.json(conn, %{
          items: [%{id: "event", summary: "Holiday", start: %{date: "2026-12-25"}}],
          nextPageToken: "next"
        })
      end
    end)

    assert {:ok, [%{title: "Holiday", time: "2026-12-25", all_day: true}], {"next", _}} =
             Google.list(scope, session, :google_calendar, nil)

    assert {:ok, [], nil} =
             Google.list(scope, session, :google_calendar, {"next", "2026-12-03T08:00:00Z"})
  end
end
