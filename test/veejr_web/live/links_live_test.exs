defmodule VeejrWeb.LinksLiveTest do
  use VeejrWeb.ConnCase

  import Phoenix.LiveViewTest
  import Veejr.AccountsFixtures

  alias Veejr.{Accounts, Admin, Messaging}
  alias Veejr.AddOns.Links

  defp sealed(byte \\ 42) do
    %{
      "ciphertext" => Base.encode64(:binary.copy(<<byte>>, 32)),
      "nonce" => Base.encode64(:binary.copy(<<7>>, 24))
    }
  end

  test "links are key-gated, owner-only, and kept out of messaging", %{conn: conn} do
    admin = user_fixture()
    user = keyed_user()
    other = keyed_user()
    scope = Accounts.Scope.for_user(user)
    other_scope = Accounts.Scope.for_user(other)
    browser = log_in_user(conn, user)

    assert {:error, {:live_redirect, %{to: "/account"}}} = live(browser, "/add-ons/links")
    assert {:ok, _} = Admin.update_instance_settings(admin, %{"links_enabled" => true})
    assert {:ok, view, _} = live(browser, "/add-ons/links")
    assert has_element?(view, "#links[phx-hook=Links]")
    assert has_element?(view, "#links-form")
    assert has_element?(view, "#links-grid")

    render_hook(view, "links_save", sealed())
    render_hook(view, "links_save", sealed(44))
    assert [%{id: id, ciphertext: first}, %{ciphertext: second}] = Links.list(scope)
    assert first == sealed()["ciphertext"]
    assert second == sealed(44)["ciphertext"]

    assert Links.list(other_scope) == []
    assert {:error, :not_found} = Links.delete(other_scope, id)
    assert {:error, :not_found} = Links.save(other_scope, Map.put(sealed(), "id", id))

    assert Messaging.list_conversation_summaries(user) == []
    assert Messaging.list_history(user, exclude_kind: Messaging.Envelope.private_kinds()) == []
    assert {:error, :invalid_kind} = Messaging.send_batch(user, "self_link", [])
    assert Enum.all?(Messaging.list_resealable(user), &(&1.kind == "self_link"))

    edited = sealed(43)["ciphertext"]
    render_hook(view, "links_save", Map.merge(sealed(), %{"id" => id, "ciphertext" => edited}))
    assert [%{id: ^id, ciphertext: ^edited}, _] = Links.list(scope)

    render_hook(view, "links_delete", %{"id" => id})
    assert [_] = Links.list(scope)
  end

  test "rejects malformed entries", %{conn: _conn} do
    scope = Accounts.Scope.for_user(keyed_user())

    assert {:error, :invalid_entry} = Links.save(scope, %{"ciphertext" => "x", "nonce" => "y"})

    assert {:error, :invalid_entry} =
             Links.save(scope, %{sealed() | "ciphertext" => String.duplicate("A", 8_004)})

    assert Links.list(scope) == []
  end

  test "the Google add-on routes are gone", %{conn: conn} do
    browser = log_in_user(conn, keyed_user())

    assert get(browser, "/add-ons/gmail").status == 404
    assert get(build_conn(), "/privacy/gmail").status == 404
    refute Enum.any?(Veejr.AddOns.all(), &(&1.id in [:gmail, :google_calendar]))
  end

  defp keyed_user do
    {:ok, user} =
      Accounts.setup_user_keys(user_fixture(), %{
        public_key: Base.encode64(:crypto.strong_rand_bytes(32)),
        enc_secret_key: Base.encode64(:crypto.strong_rand_bytes(48)),
        key_salt: Base.encode64(:crypto.strong_rand_bytes(16)),
        key_nonce: Base.encode64(:crypto.strong_rand_bytes(24))
      })

    user
  end
end
