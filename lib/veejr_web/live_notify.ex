defmodule VeejrWeb.LiveNotify do
  @moduledoc """
  Shared live-notification plumbing for app views.

  Subscribes the LiveView to the user's PubSub topic, keeps the
  `@pending_count` badge current, and pushes a `veejr:notify` event to the
  browser (which surfaces it via the Notification API) whenever an encrypted
  item arrives. Views that define their own `handle_info/2` still receive the
  message afterwards so they can refresh their lists.
  """

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView

  alias Veejr.{Calls, Messaging, WatchParties}

  def on_mount(:default, params, _session, socket) do
    user = socket.assigns.current_scope.user

    if connected?(socket) do
      Messaging.subscribe(user)
      WatchParties.subscribe()
      # A connected app page is one of the user's clients: whatever reached
      # their account so far has now reached them.
      Messaging.mark_all_delivered(user)
    end

    socket =
      socket
      |> assign(:pending_count, Messaging.count_pending_notifications(user))
      |> attach_hook(:veejr_notify, :handle_info, &handle_info/2)

    socket =
      if connected?(socket) do
        socket
        |> maybe_push_watch_invite()
        |> maybe_push_call_ring(user, params)
      else
        socket
      end

    {:cont, socket}
  end

  defp handle_info({:veejr_call_ring, call}, socket) do
    {:halt, push_call_ring(socket, call)}
  end

  defp handle_info({:veejr_call_cancelled, public_id}, socket) do
    {:halt, push_event(socket, "veejr:ring_cancelled", %{call_id: public_id})}
  end

  defp handle_info({:veejr_call_schedule, :updated, _schedule, _peer}, socket) do
    if function_exported?(socket.view, :handle_info, 2) do
      {:cont, socket}
    else
      {:halt, socket}
    end
  end

  defp handle_info({:veejr_call_schedule, event, schedule, peer}, socket) do
    socket =
      push_event(socket, "veejr:call_schedule", %{
        event: event,
        schedule_id: schedule.public_id,
        from: Veejr.Social.Address.handle(peer),
        scheduled_for: DateTime.to_iso8601(schedule.scheduled_for)
      })

    if function_exported?(socket.view, :handle_info, 2) do
      {:cont, socket}
    else
      {:halt, socket}
    end
  end

  defp handle_info({:craps_invite, host}, socket) do
    if socket.view == VeejrWeb.CrapsLive do
      {:halt, socket}
    else
      {:halt, push_event(socket, "craps:invite", %{host: host})}
    end
  end

  defp handle_info({:watch_party_started, party}, socket) do
    {:halt, push_watch_invite(socket, party)}
  end

  defp handle_info({:watch_party_ended, public_id}, socket) do
    socket = push_event(socket, "watch:ended", %{public_id: public_id})

    if socket.view == VeejrWeb.WatchLive do
      {:cont, socket}
    else
      {:halt, socket}
    end
  end

  defp handle_info({:veejr_notification, notification}, socket) do
    Messaging.mark_envelopes_delivered(socket.assigns.current_scope.user, [
      notification.envelope_id
    ])

    socket =
      socket
      |> assign(
        :pending_count,
        Messaging.count_pending_notifications(socket.assigns.current_scope.user)
      )
      |> push_event("veejr:notify", %{
        from: notification.envelope.sender.username,
        kind: notification.envelope.kind
      })

    # Views with their own handle_info get the message too; others stop here.
    if function_exported?(socket.view, :handle_info, 2) do
      {:cont, socket}
    else
      {:halt, socket}
    end
  end

  # Receipts concern only the conversation views; stop them here so views
  # without a catch-all `handle_info/2` never see them.
  defp handle_info({:veejr_receipts, _batch_ids}, socket) do
    if socket.view in [VeejrWeb.MessagesLive, VeejrWeb.SimpleMessagesLive],
      do: {:cont, socket},
      else: {:halt, socket}
  end

  defp handle_info(_message, socket), do: {:cont, socket}

  defp push_watch_invite(socket, party) do
    push_event(socket, "watch:invite", %{public_id: party.public_id, host: party.host})
  end

  defp maybe_push_watch_invite(socket) do
    case WatchParties.active_party() do
      nil -> socket
      party -> push_watch_invite(socket, party)
    end
  end

  defp maybe_push_call_ring(socket, user, params) do
    case Calls.pending_ring(user) do
      nil ->
        socket

      call ->
        if socket.view == VeejrWeb.CallLive and params["public_id"] == call.public_id,
          do: socket,
          else: push_call_ring(socket, call)
    end
  end

  defp push_call_ring(socket, call) do
    push_event(socket, "veejr:ring", %{
      call_id: call.public_id,
      expires_at: call.ring_deadline || System.system_time(:second) + 60,
      from: Veejr.Social.Address.handle(call.caller)
    })
  end
end
