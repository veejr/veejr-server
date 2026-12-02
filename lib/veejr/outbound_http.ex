defmodule Veejr.OutboundHTTP do
  @moduledoc false

  import Bitwise

  def protect(request, purpose) do
    Req.Request.append_request_steps(request,
      validate_destination: &validate_destination(&1, purpose)
    )
  end

  def valid_https_url?(%URI{
        scheme: "https",
        host: host,
        port: port,
        userinfo: nil,
        fragment: nil
      })
      when is_binary(host) and host != "" and port in 1..65535,
      do: true

  def valid_https_url?(_uri), do: false

  def loopback_authority?(authority) do
    Application.get_env(:veejr, :allow_loopback_federation, false) and
      URI.parse("http://" <> authority).host in ["localhost", "127.0.0.1"]
  end

  def bounded_body(max_bytes) do
    fn {:data, data}, {request, response} ->
      old = if is_binary(response.body), do: response.body, else: ""

      if byte_size(old) + byte_size(data) <= max_bytes do
        {:cont, {request, %{response | body: old <> data}}}
      else
        {:halt, {request, %{response | body: :too_large}}}
      end
    end
  end

  defp validate_destination(%{url: url} = request, purpose) do
    local_dev? =
      purpose == :federation and url.scheme == "http" and
        url.host in ["localhost", "127.0.0.1"] and
        Application.get_env(:veejr, :allow_loopback_federation, false)

    cond do
      not (valid_https_url?(url) or local_dev?) ->
        {request, %Req.TransportError{reason: :invalid_destination}}

      Req.Request.get_option(request, :plug) ->
        request

      true ->
        pin_destination(request, private_allowed?(url, purpose) or local_dev?)
    end
  end

  defp private_allowed?(url, :federation) do
    authorities = Application.get_env(:veejr, :private_federation_authorities, [])
    host_header(url) in authorities
  end

  defp private_allowed?(_url, _purpose), do: false

  defp pin_destination(%{url: url} = request, allow_private?) do
    case resolve(url.host) do
      [] ->
        {request, %Req.TransportError{reason: :nxdomain}}

      [address | _] = addresses ->
        if allow_private? or Enum.all?(addresses, &public_address?/1) do
          request
          |> Map.put(:adapter, Veejr.OutboundHTTP.Adapter)
          |> Req.Request.put_private(:veejr_destination, address)
          |> Req.Request.put_header("host", host_header(url))
        else
          {request, %Req.TransportError{reason: :invalid_destination}}
        end
    end
  end

  defp host_header(%URI{host: host, scheme: scheme, port: port}) do
    host = if String.contains?(host, ":"), do: "[#{host}]", else: host
    if port == URI.default_port(scheme), do: host, else: "#{host}:#{port}"
  end

  defp resolve(host) do
    name = String.to_charlist(host)

    case :inet.parse_address(name) do
      {:ok, address} ->
        [address]

      _ ->
        for family <- [:inet, :inet6],
            {:ok, addresses} <- [:inet.getaddrs(name, family)],
            address <- addresses,
            do: address
    end
  end

  defp public_address?({a, b, c, _}) do
    a in 1..223 and a not in [10, 127] and
      not (a == 100 and b in 64..127) and
      not (a == 169 and b == 254) and
      not (a == 172 and b in 16..31) and
      not (a == 192 and (b in [0, 168] or (b == 88 and c == 99))) and
      not (a == 198 and (b in [18, 19] or (b == 51 and c == 100))) and
      not (a == 203 and b == 0 and c == 113)
  end

  defp public_address?({a, b, _, _, _, _, _, _}) do
    (a &&& 0xE000) == 0x2000 and a not in [0x2002, 0x3FFF] and
      not (a == 0x2001 and (b < 0x0200 or b == 0x0DB8))
  end
end
