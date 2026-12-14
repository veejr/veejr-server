defmodule Veejr.Federation.Client do
  @moduledoc """
  Thin HTTP client for instance-to-instance calls.

  Development loopback peers may use HTTP. Production requests use HTTPS
  and pass through the outbound destination policy.
  """

  alias Veejr.OutboundHTTP

  def base_url(authority) do
    scheme = if OutboundHTTP.loopback_authority?(authority), do: "http", else: "https"
    scheme <> "://" <> authority
  end

  def get_json(authority, path) do
    case Req.get(req(authority), url: path) do
      {:ok, %Req.Response{status: 200, body: body}} ->
        case body do
          :too_large ->
            {:error, :too_large}

          body when is_binary(body) ->
            case Jason.decode(body) do
              {:ok, %{} = json} -> {:ok, json}
              _ -> {:error, :invalid_response}
            end
        end

      {:ok, %Req.Response{status: status}} ->
        {:error, {:http, status}}

      {:error, exception} ->
        {:error, {:unreachable, Exception.message(exception)}}
    end
  end

  def get_avatar(authority, username, version, max_bytes)
      when is_binary(authority) and is_binary(username) and is_integer(version) and
             is_integer(max_bytes) do
    case Req.get(req(authority),
           url: "/avatars/#{URI.encode(username)}",
           params: [v: version],
           # Public avatars live in the browser pipeline on existing peers.
           # Include text/html so Plug.Accepts accepts the request before the
           # controller returns its image/jpeg response.
           headers: [{"accept", "text/html, image/jpeg;q=0.9, */*;q=0.8"}],
           into: OutboundHTTP.bounded_body(max_bytes)
         ) do
      {:ok, %Req.Response{status: 200, body: body}} when is_binary(body) ->
        {:ok, body}

      {:ok, %Req.Response{status: status}} ->
        {:error, {:http, status}}

      {:error, exception} ->
        {:error, {:unreachable, Exception.message(exception)}}
    end
  end

  @doc "Fetches an opaque encrypted attachment with a strict response-size limit."
  def get_blob(authority, public_id, max_bytes)
      when is_binary(authority) and is_binary(public_id) and is_integer(max_bytes) do
    case Req.get(req(authority),
           url: "/api/blobs/#{URI.encode(public_id, &URI.char_unreserved?/1)}",
           into: OutboundHTTP.bounded_body(max_bytes)
         ) do
      {:ok, %Req.Response{status: 200, body: body}} when is_binary(body) ->
        {:ok, body}

      {:ok, %Req.Response{body: :too_large}} ->
        {:error, :too_large}

      {:ok, %Req.Response{status: status}} ->
        {:error, {:http, status}}

      {:error, exception} ->
        {:error, {:unreachable, Exception.message(exception)}}
    end
  end

  @doc """
  Signed federation POST: the JSON body is encoded once, and the signature
  covers the recipient, path, timestamp, and a hash of those exact bytes.
  """
  def post_json(authority, path, payload) do
    body = Jason.encode!(payload)
    timestamp = Integer.to_string(System.system_time(:second))
    signature = Veejr.Federation.Identity.sign_request(authority, path, timestamp, body)

    headers = [
      {"content-type", "application/json"},
      {"x-veejr-authority", Veejr.instance_authority()},
      {"x-veejr-timestamp", timestamp},
      {"x-veejr-signature", signature}
    ]

    limit = if path == "/api/federation/am_greeting", do: 384 * 1024, else: 512 * 1024

    case Req.post(req(authority),
           url: path,
           body: body,
           headers: headers,
           into: OutboundHTTP.bounded_body(limit)
         ) do
      {:ok, %Req.Response{body: :too_large}} ->
        {:error, :too_large}

      {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
        {:ok, if(is_binary(body), do: decode_response(body), else: body)}

      {:ok, %Req.Response{status: status}} ->
        {:error, {:http, status}}

      {:error, exception} ->
        {:error, {:unreachable, Exception.message(exception)}}
    end
  end

  defp decode_response(body) do
    case Jason.decode(body) do
      {:ok, json} -> json
      _ -> body
    end
  end

  defp req(authority) do
    overrides =
      case Application.get_env(:veejr, :federation_req_options, []) do
        fun when is_function(fun, 1) -> fun.(authority)
        opts -> opts
      end

    options =
      [
        base_url: base_url(authority),
        redirect: false,
        decode_body: false,
        into: OutboundHTTP.bounded_body(512 * 1024),
        retry: false,
        receive_timeout: 8_000,
        # Bypass the ngrok/tunnel browser interstitial so instance-to-instance
        # calls always get the JSON API, never the HTML warning page. Harmless
        # for non-tunnel hosts.
        headers: [{"ngrok-skip-browser-warning", "true"}]
      ] ++ overrides

    options |> Req.new() |> OutboundHTTP.protect(:federation)
  end
end
