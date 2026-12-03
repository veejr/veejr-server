defmodule Veejr.AddOns.Google do
  @moduledoc "Server-side, read-only Google Workspace integration."

  alias Veejr.Accounts.{Scope, User}
  alias Veejr.AddOns.GoogleSession

  @authorization_url "https://accounts.google.com/o/oauth2/v2/auth"
  @token_url "https://oauth2.googleapis.com/token"
  @scopes %{
    gmail: "https://www.googleapis.com/auth/gmail.metadata",
    google_calendar: "https://www.googleapis.com/auth/calendar.events.readonly"
  }
  @page_size 12

  def service("gmail"), do: :gmail
  def service("google-calendar"), do: :google_calendar
  def service(_), do: nil

  def slug(:gmail), do: "gmail"
  def slug(:google_calendar), do: "google-calendar"

  def configured?, do: match?({:ok, _, _}, credentials())

  def authorize(%Scope{user: %User{id: user_id}}, session_id, service, redirect_uri)
      when is_integer(session_id) and is_map_key(@scopes, service) do
    with {:ok, client_id, _} <- credentials() do
      state = slug(service) <> "." <> random_value()
      verifier = random_value()
      challenge = :crypto.hash(:sha256, verifier) |> Base.url_encode64(padding: false)
      :ok = GoogleSession.put({:challenge, user_id, session_id, service}, {state, verifier}, 300)

      query =
        URI.encode_query(
          client_id: client_id,
          redirect_uri: redirect_uri,
          response_type: "code",
          scope: Map.fetch!(@scopes, service),
          access_type: "online",
          prompt: "select_account",
          state: state,
          code_challenge: challenge,
          code_challenge_method: "S256"
        )

      {:ok, @authorization_url <> "?" <> query}
    end
  end

  def authorize(_, _, _, _), do: {:error, :no_session}

  def state_service(state) when is_binary(state) and byte_size(state) < 80 do
    case String.split(state, ".", parts: 2) do
      [slug, <<_::binary-size(43)>>] -> service(slug)
      _ -> nil
    end
  end

  def state_service(_), do: nil

  def finish(%Scope{user: %User{id: user_id}}, session_id, state, code, redirect_uri)
      when is_integer(session_id) and is_binary(code) and byte_size(code) in 1..8192 do
    with service when not is_nil(service) <- state_service(state),
         verifier when is_binary(verifier) <-
           GoogleSession.take_challenge({:challenge, user_id, session_id, service}, state),
         {:ok, client_id, client_secret} <- credentials(),
         {:ok, %{"access_token" => token, "expires_in" => ttl, "scope" => scopes}} <-
           request(:post, @token_url,
             form: [
               client_id: client_id,
               client_secret: client_secret,
               grant_type: "authorization_code",
               code: code,
               redirect_uri: redirect_uri,
               code_verifier: verifier
             ]
           ),
         true <- is_binary(token) and byte_size(token) in 1..8192,
         true <- is_integer(ttl) and ttl > 1,
         true <- is_binary(scopes) and Map.fetch!(@scopes, service) in String.split(scopes) do
      GoogleSession.put({:grant, user_id, session_id, service}, token, min(ttl - 1, 3600))
    else
      _ -> {:error, :authorization_failed}
    end
  end

  def finish(_, _, _, _, _), do: {:error, :authorization_failed}

  def connected?(%Scope{user: %User{id: id}}, session_id, service),
    do: is_binary(GoogleSession.get({:grant, id, session_id, service}))

  def disconnect(%Scope{user: %User{id: id}}, session_id, service) do
    GoogleSession.delete({:challenge, id, session_id, service})
    GoogleSession.delete({:grant, id, session_id, service})
  end

  def list(%Scope{user: %User{id: id}}, session_id, service, page) do
    case GoogleSession.get({:grant, id, session_id, service}) do
      nil -> {:error, :disconnected}
      token -> list_service(service, token, page)
    end
  end

  defp list_service(:gmail, token, page) do
    url = "https://gmail.googleapis.com/gmail/v1/users/me/messages"
    params = [labelIds: "INBOX", maxResults: @page_size, fields: "messages(id),nextPageToken"]

    with {:ok, body} <- api_get(url, token, page_params(params, page)),
         {:ok, rows} <- inbox_rows(url, token, body["messages"] || []) do
      {:ok, rows, body["nextPageToken"]}
    end
  end

  defp list_service(:google_calendar, token, page) do
    url = "https://www.googleapis.com/calendar/v3/calendars/primary/events"
    {page, start_time} = page || {nil, DateTime.utc_now(:second) |> DateTime.to_iso8601()}

    params = [
      timeMin: start_time,
      singleEvents: true,
      orderBy: "startTime",
      maxResults: @page_size,
      fields: "nextPageToken,items(id,summary,start,end,location)"
    ]

    with {:ok, body} <- api_get(url, token, page_params(params, page)) do
      rows =
        for %{"id" => id, "start" => start} = event <- body["items"] || [] do
          %{
            id: id,
            title: event["summary"] || "Untitled event",
            detail: event["location"],
            time: start["dateTime"] || start["date"],
            all_day: is_binary(start["date"])
          }
        end

      cursor = if body["nextPageToken"], do: {body["nextPageToken"], start_time}
      {:ok, rows, cursor}
    end
  end

  defp inbox_rows(url, token, messages) do
    ids = for %{"id" => id} <- Enum.take(messages, @page_size), is_binary(id), do: id

    ids
    |> Task.async_stream(
      fn id -> inbox_row(url, token, id) end,
      max_concurrency: 4,
      timeout: 10_000,
      on_timeout: :kill_task
    )
    |> Enum.reduce_while({:ok, []}, fn
      {:ok, {:ok, row}}, {:ok, rows} -> {:cont, {:ok, [row | rows]}}
      {:ok, {:error, :missing}}, acc -> {:cont, acc}
      {:ok, {:error, reason}}, _ -> {:halt, {:error, reason}}
      {:exit, _}, _ -> {:halt, {:error, :unavailable}}
    end)
    |> case do
      {:ok, rows} -> {:ok, Enum.reverse(rows)}
      error -> error
    end
  end

  defp inbox_row(url, token, id) do
    params = [format: "metadata", fields: "id,internalDate,labelIds,payload(headers)"]
    query = URI.encode_query(params ++ [metadataHeaders: "From", metadataHeaders: "Subject"])

    with {:ok, message} <-
           api_get(
             url <> "/" <> URI.encode(id, &URI.char_unreserved?/1) <> "?" <> query,
             token,
             []
           ) do
      headers =
        for %{"name" => name, "value" => value} <- get_in(message, ["payload", "headers"]) || [],
            into: %{},
            do: {String.downcase(name), value}

      {:ok,
       %{
         id: id,
         title: headers["subject"] || "(No subject)",
         detail: headers["from"],
         time: received_at(message["internalDate"]),
         all_day: false,
         unread: "UNREAD" in (message["labelIds"] || [])
       }}
    end
  end

  defp received_at(value) when is_binary(value) do
    with {ms, ""} <- Integer.parse(value),
         {:ok, time} <- DateTime.from_unix(ms, :millisecond) do
      DateTime.to_iso8601(time)
    else
      _ -> nil
    end
  end

  defp received_at(_), do: nil

  defp api_get(url, token, params),
    do: request(:get, url, params: params, auth: {:bearer, token})

  defp request(method, url, opts) do
    options = [
      method: method,
      url: url,
      redirect: false,
      retry: false,
      receive_timeout: 7_000,
      connect_options: [timeout: 3_000]
    ]

    case Req.request(options ++ opts ++ Application.get_env(:veejr, :google_req_options, [])) do
      {:ok, %{status: 200, body: %{} = body}} -> {:ok, body}
      {:ok, %{status: 401}} -> {:error, :disconnected}
      {:ok, %{status: 403}} -> {:error, :forbidden}
      {:ok, %{status: 404}} -> {:error, :missing}
      {:ok, %{status: 429}} -> {:error, :rate_limited}
      _ -> {:error, :unavailable}
    end
  end

  defp page_params(params, nil), do: params
  defp page_params(params, cursor), do: Keyword.put(params, :pageToken, cursor)

  defp credentials do
    case Application.get_env(:veejr, :google_oauth, []) do
      opts when is_list(opts) ->
        case {opts[:client_id], opts[:client_secret]} do
          {id, secret} when is_binary(id) and id != "" and is_binary(secret) and secret != "" ->
            {:ok, id, secret}

          _ ->
            {:error, :not_configured}
        end
    end
  end

  defp random_value, do: :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
end
