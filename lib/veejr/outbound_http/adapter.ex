defmodule Veejr.OutboundHTTP.Adapter do
  @moduledoc false

  alias Mint.HTTP

  # Connect directly to the vetted address while keeping the original TLS
  # hostname. A short-lived connection avoids per-host Req pools.
  def run(request) do
    address = Req.Request.get_private(request, :veejr_destination)
    url = request.url
    scheme = if url.scheme == "https", do: :https, else: :http
    family = if tuple_size(address) == 8, do: [inet6: true], else: []

    case HTTP.connect(scheme, address, url.port,
           hostname: url.host,
           protocols: [:http1],
           mode: :passive,
           transport_opts: [timeout: 4_000] ++ family
         ) do
      {:ok, connection} ->
        try do
          exchange(connection, request)
        after
          HTTP.close(connection)
        end

      {:error, error} ->
        {request, error}
    end
  end

  defp exchange(connection, request) do
    path = request.url.path || "/"
    path = if request.url.query, do: path <> "?" <> request.url.query, else: path
    method = request.method |> Atom.to_string() |> String.upcase()
    headers = Req.Fields.get_list(request.headers)
    deadline = System.monotonic_time(:millisecond) + request.options[:receive_timeout]

    case HTTP.request(connection, method, path, headers, request.body) do
      {:ok, connection, _ref} ->
        receive_response(connection, request, Req.Response.new(), deadline)

      {:error, _connection, error} ->
        {request, error}
    end
  end

  defp receive_response(connection, request, response, deadline) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining <= 0 do
      {request, %Req.TransportError{reason: :timeout}}
    else
      case HTTP.recv(connection, 0, remaining) do
        {:ok, connection, events} ->
          case Enum.reduce_while(events, {request, response}, &apply_event/2) do
            {:done, result} -> result
            {request, response} -> receive_response(connection, request, response, deadline)
          end

        {:error, _connection, error, _events} ->
          {request, error}
      end
    end
  end

  defp apply_event({:status, _, status}, {request, response}),
    do: {:cont, {request, %{response | status: status}}}

  defp apply_event({:headers, _, headers}, {request, response}),
    do: {:cont, {request, %{response | headers: Req.Fields.new(headers)}}}

  defp apply_event({:data, _, data}, {request, _response} = acc) do
    case request.into.({:data, data}, acc) do
      {:cont, acc} -> {:cont, acc}
      {:halt, acc} -> {:halt, {:done, acc}}
    end
  end

  defp apply_event({:done, _}, acc), do: {:halt, {:done, acc}}
end
