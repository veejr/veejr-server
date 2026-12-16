defmodule VeejrWeb.PageControllerTest do
  use VeejrWeb.ConnCase

  test "the public homepage connects visitors to this instance", %{conn: conn} do
    conn = get(conn, ~p"/")
    html = html_response(conn, 200)
    page = LazyHTML.from_document(html)
    assert LazyHTML.text(LazyHTML.query(page, "#landing-page h1")) =~ ~r/Anybody\s*around\?/
    assert LazyHTML.attribute(LazyHTML.query(page, "header .login"), "href") == ["/users/log-in"]
    assert LazyHTML.attribute(LazyHTML.query(page, "main .cta"), "href") == ["/users/register"]
    assert LazyHTML.attribute(LazyHTML.query(page, "main .try"), "href") == ["/demo/simple"]

    assert LazyHTML.attribute(LazyHTML.query(page, "#postcard-tour video"), "src") == [
             "/videos/veejr-promo.mp4"
           ]

    assert html =~
             ~s(<link id="favicon" rel="icon" type="image/svg+xml" href="/images/favicon-veejr.svg" data-state="default">)
  end

  test "restricted instances offer sign-in and the demo without an open signup", %{conn: conn} do
    for policy <- ["invite_only", "closed"] do
      Veejr.InstanceSettings.get()
      |> Veejr.InstanceSettings.change(%{"registration_policy" => policy})
      |> Veejr.Repo.update!()

      html = conn |> get(~p"/") |> html_response(200)
      refute html =~ "/users/register"
      assert html =~ "/users/log-in"
      assert html =~ "/demo/simple"
    end
  end

  test "signed-in visitors go directly to contacts", %{conn: conn} do
    conn = conn |> log_in_user(Veejr.AccountsFixtures.user_fixture()) |> get(~p"/")
    assert redirected_to(conn) == ~p"/contacts"
  end

  # The endpoint's `only:` lists the undigested `manifest.webmanifest`, so
  # serving the digested `manifest-<hash>.webmanifest` from the root depends
  # entirely on `only_matching: ["manifest-"]`. Plug.Static reads the file off
  # disk, so this writes one of that shape rather than globbing for a real
  # digest: the test job never runs `mix assets.deploy`, so a glob matched only
  # on machines carrying a leftover local build and raised MatchError in CI.
  test "the endpoint serves a root-level digested web manifest", %{conn: conn} do
    name = "manifest-0123456789abcdef0123456789abcdef.webmanifest"
    path = :veejr |> :code.priv_dir() |> Path.join("static") |> Path.join(name)

    File.write!(path, ~s({\n  "name": "veejr"\n}))
    on_exit(fn -> File.rm(path) end)

    conn = get(conn, "/#{name}")

    assert response(conn, 200) =~ ~s("name": "veejr")
  end
end
