defmodule VeejrWeb.DiaryLiveTest do
  use VeejrWeb.ConnCase

  import Phoenix.LiveViewTest
  import Veejr.AccountsFixtures

  alias Veejr.{Accounts, Admin, Messaging}
  alias Veejr.AddOns.Diary

  test "the enabled diary is key-gated and exposes only its author's encrypted entries", %{
    conn: conn
  } do
    admin = user_fixture()
    user = keyed_user()
    other = keyed_user()
    scope = Accounts.Scope.for_user(user)
    other_scope = Accounts.Scope.for_user(other)
    browser = log_in_user(conn, user)

    assert {:error, {:live_redirect, %{to: "/account"}}} = live(browser, "/add-ons/diary")
    assert {:ok, _} = Admin.update_instance_settings(admin, %{"diary_enabled" => true})
    assert {:ok, view, _} = live(browser, "/add-ons/diary")
    assert has_element?(view, "#diary[phx-hook=Diary]")

    sealed = %{
      "ciphertext" => Base.encode64(:binary.copy(<<42>>, 32)),
      "nonce" => Base.encode64(:binary.copy(<<7>>, 24))
    }

    render_hook(view, "diary_save", sealed)
    assert {:ok, [%{id: id, ciphertext: ciphertext}], nil} = Diary.page(scope, nil)
    assert ciphertext == sealed["ciphertext"]
    assert {:ok, [], nil} = Diary.page(other_scope, nil)
    assert {:error, :not_found} = Diary.delete(other_scope, id)
    assert {:error, :not_found} = Diary.save(other_scope, Map.put(sealed, "id", id))
    assert Messaging.list_conversation_summaries(user) == []
    assert [%{kind: "self_diary"}] = Messaging.list_resealable(user)

    edited = Base.encode64(:binary.copy(<<43>>, 32))
    render_hook(view, "diary_save", Map.merge(sealed, %{"id" => id, "ciphertext" => edited}))
    assert {:ok, [%{id: ^id, ciphertext: ^edited}], nil} = Diary.page(scope, nil)

    render_hook(view, "diary_delete", %{"id" => id})
    assert {:ok, [], nil} = Diary.page(scope, nil)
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
