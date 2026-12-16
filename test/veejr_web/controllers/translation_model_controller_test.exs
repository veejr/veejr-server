defmodule VeejrWeb.TranslationModelControllerTest do
  use VeejrWeb.ConnCase

  import Veejr.AccountsFixtures

  @models File.read!("priv/translation_models.json") |> Jason.decode!()

  test "each language has a complete path to and from English" do
    for code <- Veejr.TranslationModels.codes(),
        code != "en",
        pair <- [code <> "en", "en" <> code],
        part <- ~w(model lex vocab) do
      assert %{"file" => file, "size" => size, "sha256" => hash} = @models[pair][part]
      assert file =~ ~r/^[a-z0-9-]+\.(bin|spm)$/
      assert hash =~ ~r/^[0-9a-f]{64}$/
      assert size in 1..27_000_000
    end
  end

  test "requires a signed-in user and only accepts listed files", %{conn: conn} do
    assert redirected_to(get(conn, ~p"/translation-models/deen/model")) == ~p"/users/log-in"
    conn = log_in_user(conn, user_fixture())
    assert response(get(conn, ~p"/translation-models/xxxx/model"), 404) == ""
    assert response(get(conn, ~p"/translation-models/deen/other"), 404) == ""
  end

  @tag :tmp_dir
  test "only fetches pinned files and never serves or caches a checksum mismatch", %{
    conn: conn,
    tmp_dir: dir
  } do
    Application.put_env(:veejr, :translation_model_dir, dir)
    on_exit(fn -> Application.delete_env(:veejr, :translation_model_dir) end)
    file = @models["deen"]["vocab"]
    wrong = :binary.copy(<<0>>, file["size"])

    Req.Test.stub(Veejr.TranslationStub, fn req ->
      assert req.host == "firefox-settings-attachments.cdn.mozilla.net"
      assert req.request_path == "/main-workspace/translations-models/" <> file["file"]
      assert req.query_string == ""
      assert get_req_header(req, "cookie") == []
      send_resp(req, 200, wrong)
    end)

    conn = log_in_user(conn, user_fixture())
    assert response(get(conn, ~p"/translation-models/deen/vocab?v=1"), 503) == ""
    assert File.ls!(dir) == []
    File.write!(Path.join(dir, file["sha256"]), wrong)
    assert response(get(conn, ~p"/translation-models/deen/vocab"), 503) == ""
  end
end
