defmodule VeejrWeb.Api.V1.EnvelopeController do
  use VeejrWeb, :controller

  alias Veejr.Messaging
  alias Veejr.Social.Address
  alias VeejrWeb.Api.V1.Response

  @page_size 50

  def index(conn, params) do
    user = conn.assigns.current_scope.user

    with {:ok, kind} <- kind(params["kind"]),
         {:ok, before_id} <- cursor_id(user, params["cursor"]) do
      envelopes =
        Messaging.list_history(user,
          kind: kind,
          before_id: before_id,
          limit: @page_size + 1,
          exclude_kind: "self_diary"
        )

      {page, next_cursor} = page(envelopes)

      # Handing a copy to the recipient's client is what delivery means.
      Messaging.mark_envelopes_delivered(user, Enum.map(page, & &1.id))
      receipts = Messaging.receipts_for_envelopes(user, page)

      conn
      |> put_resp_header("cache-control", "no-store")
      |> json(%{
        envelopes: Enum.map(page, &render_envelope(&1, user, receipts)),
        next_cursor: next_cursor
      })
    else
      {:error, :kind} -> invalid_kind(conn)
      {:error, :cursor} -> invalid_cursor(conn)
    end
  end

  defp kind(nil), do: {:ok, nil}
  defp kind(kind) when kind in ~w(message location note), do: {:ok, kind}
  defp kind(_kind), do: {:error, :kind}

  defp cursor_id(_user, nil), do: {:ok, nil}

  defp cursor_id(user, cursor) when is_binary(cursor) do
    case Messaging.history_cursor_id(user, cursor) do
      nil -> {:error, :cursor}
      id -> {:ok, id}
    end
  end

  defp cursor_id(_user, _cursor), do: {:error, :cursor}

  defp page(envelopes) do
    if length(envelopes) > @page_size do
      page = Enum.take(envelopes, @page_size)
      {page, List.last(page).public_id}
    else
      {envelopes, nil}
    end
  end

  defp render_envelope(envelope, user, receipts) do
    %{
      public_id: envelope.public_id,
      batch_id: envelope.batch_id,
      kind: envelope.kind,
      ciphertext: envelope.ciphertext,
      nonce: envelope.nonce,
      peer_key: Messaging.peer_key(envelope, user),
      sender: %{id: to_string(envelope.sender.id), handle: Address.handle(envelope.sender)},
      sent_by_me: envelope.sender_id == user.id,
      resealed: envelope.resealed,
      created_at: envelope.inserted_at,
      edited_at: envelope.edited_at,
      delivered_at: envelope.delivered_at,
      # Scheduled sends: when this copy is (or was) due, so clients can place
      # it at its delivery time; null for ordinary messages.
      deliver_at: envelope.deliver_at,
      expires_at: envelope.expires_at,
      max_displays: envelope.max_displays,
      display_count: envelope.display_count,
      receipts: render_receipts(receipts[envelope.batch_id], envelope, user)
    }
  end

  # Marks incoming envelopes read, by public id: `{"public_ids": [...]}`.
  # Ids the caller cannot mark are ignored; the response counts those marked.
  def read(conn, %{"public_ids" => public_ids}) when is_list(public_ids) do
    {:ok, count} = Messaging.mark_envelopes_read(conn.assigns.current_scope.user, public_ids)
    json(conn, %{marked: count})
  end

  def read(conn, _params) do
    Response.error(conn, :bad_request, "invalid_request", "public_ids must be a list.")
  end

  # Only your own sent messages carry receipts; null otherwise, and for
  # messages sent before receipts existed.
  defp render_receipts(nil, _envelope, _user), do: nil

  defp render_receipts(receipts, %{sender_id: id}, %{id: id}) do
    Enum.map(receipts, fn receipt ->
      %{
        recipient: %{
          id: to_string(receipt.recipient.id),
          handle: Address.handle(receipt.recipient)
        },
        delivered_at: receipt.delivered_at,
        read_at: receipt.read_at
      }
    end)
  end

  defp render_receipts(_receipts, _envelope, _user), do: nil

  defp invalid_cursor(conn) do
    Response.error(conn, :bad_request, "invalid_cursor", "The history cursor is not valid.")
  end

  defp invalid_kind(conn) do
    Response.error(conn, :bad_request, "invalid_kind", "The envelope kind is not valid.")
  end
end
