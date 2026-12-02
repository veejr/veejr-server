defmodule VeejrWeb.NativeSocket do
  @moduledoc """
  Realtime socket for native clients (the calls extension of client
  protocol v1).

  Browsers ride the LiveView socket and its session cookie; native apps hold
  revocable device-session bearer tokens instead, so they connect here with
  the same access token they send to `/api/v1`. An expired or revoked token
  is refused at connect time — the client refreshes over HTTP and reconnects.
  """

  use Phoenix.Socket
  defoverridable init: 1, handle_info: 2

  alias Veejr.Accounts

  channel "calls:v1", VeejrWeb.NativeCallChannel

  @impl true
  def connect(%{"access_token" => token}, socket, _connect_info) when is_binary(token) do
    case Accounts.get_user_and_api_session_by_access_token(token) do
      {user, session} ->
        {:ok,
         assign(socket,
           user: user,
           api_device_session_id: session.id,
           access_token_hash: session.access_token_hash,
           access_expires_at: session.access_expires_at
         )}

      nil ->
        :error
    end
  end

  def connect(_params, _socket, _connect_info), do: :error

  @impl Phoenix.Socket.Transport
  def init({_, socket} = state) do
    {:ok, state} = super(state)
    deadline = DateTime.to_unix(socket.assigns.access_expires_at, :millisecond)
    remaining = deadline - System.system_time(:millisecond)

    if remaining > 0 and
         Accounts.current_api_device_token?(
           socket.assigns.api_device_session_id,
           socket.assigns.access_token_hash
         ) do
      Process.send_after(self(), :access_token_expired, remaining)
    else
      send(self(), :access_token_expired)
    end

    {:ok, state}
  end

  @impl Phoenix.Socket.Transport
  def handle_info(:access_token_expired, state), do: {:stop, :normal, state}
  def handle_info(message, state), do: super(message, state)

  # One socket per device session, so a broadcast of "disconnect" to this id
  # can drop exactly that device.
  @impl true
  def id(socket), do: topic(socket.assigns.api_device_session_id)

  def disconnect(id), do: VeejrWeb.Endpoint.broadcast(topic(id), "disconnect", %{})

  defp topic(id), do: "native_device_session:#{id}"
end
