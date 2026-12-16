defmodule Veejr.TranslationModels do
  @moduledoc """
  Fixed Firefox Translations model files for the browser's Bergamot worker.
  Only model identifiers cross the network. The browser does all inference.
  """

  @external_resource Path.expand("../../priv/translation_models.json", __DIR__)
  @models @external_resource |> File.read!() |> Jason.decode!()

  @languages [
    {"Bengali", "bn"},
    {"Bulgarian", "bg"},
    {"Czech", "cs"},
    {"Danish", "da"},
    {"Dutch", "nl"},
    {"English", "en"},
    {"Estonian", "et"},
    {"Finnish", "fi"},
    {"French", "fr"},
    {"German", "de"},
    {"Greek", "el"},
    {"Gujarati", "gu"},
    {"Hebrew", "he"},
    {"Hindi", "hi"},
    {"Indonesian", "id"},
    {"Italian", "it"},
    {"Kannada", "kn"},
    {"Persian", "fa"},
    {"Polish", "pl"},
    {"Portuguese", "pt"},
    {"Romanian", "ro"},
    {"Russian", "ru"},
    {"Spanish", "es"},
    {"Swedish", "sv"},
    {"Telugu", "te"},
    {"Turkish", "tr"},
    {"Ukrainian", "uk"}
  ]

  def languages, do: @languages
  def codes, do: Enum.map(@languages, &elem(&1, 1))

  def fetch(%Veejr.Accounts.Scope{user: %Veejr.Accounts.User{}}, pair, part) do
    case get_in(@models, [pair, part]) do
      nil -> {:error, :unknown}
      file -> cached_file(file)
    end
  end

  defp cached_file(%{"sha256" => hash, "size" => size} = file) do
    dir =
      Application.get_env(
        :veejr,
        :translation_model_dir,
        Path.join(System.tmp_dir!(), "veejr-models")
      )

    path = Path.join(dir, hash)

    # Coalesce simultaneous first reads. Keep incomplete downloads out of
    # the cache and never use request parameters as paths or upstream URLs.
    :global.trans(
      {{__MODULE__, hash}, self()},
      fn ->
        with {:ok, %{size: ^size, type: :regular}} <- File.lstat(path),
             {:ok, body} <- File.read(path),
             ^hash <- sha256(body) do
          {:ok, body}
        else
          _ -> download(file, path)
        end
      end,
      [node()]
    )
  end

  defp download(%{"file" => name, "sha256" => hash, "size" => size}, path) do
    url =
      "https://firefox-settings-attachments.cdn.mozilla.net/main-workspace/translations-models/" <>
        name

    opts =
      [redirect: false, retry: false, receive_timeout: 60_000] ++
        Application.get_env(:veejr, :translation_req_options, [])

    temp = path <> "." <> Base.url_encode64(:crypto.strong_rand_bytes(12))

    try do
      with {:ok, %{status: 200, body: body}} when is_binary(body) and byte_size(body) == size <-
             Req.get(url, opts),
           ^hash <- sha256(body),
           :ok <- File.mkdir_p(Path.dirname(path)),
           :ok <- File.write(temp, body, [:exclusive]),
           :ok <- File.rename(temp, path) do
        {:ok, body}
      else
        _ -> {:error, :unavailable}
      end
    after
      File.rm(temp)
    end
  end

  defp sha256(body), do: Base.encode16(:crypto.hash(:sha256, body), case: :lower)
end
