defmodule Veejr.AddOns.Diary do
  @moduledoc "Owner-scoped encrypted entries stored with the user's other portable envelopes."

  import Ecto.Query

  alias Veejr.Accounts.{Scope, User}
  alias Veejr.{Messaging, Repo}
  alias Veejr.Messaging.Envelope

  @kind "self_diary"
  @page_size 20

  def page(%Scope{user: user}, cursor) do
    entries = owned_entries(user)

    with {:ok, page} <- before(entries, cursor) do
      {visible, rest} =
        page
        |> order_by([entry], desc: entry.id)
        |> limit(@page_size + 1)
        |> Repo.all()
        |> Enum.split(@page_size)

      {:ok, Enum.map(visible, &present(&1, user)),
       if(rest != [], do: List.last(visible).public_id)}
    end
  end

  def save(%Scope{user: user}, %{"ciphertext" => ciphertext, "nonce" => nonce} = params)
      when is_binary(ciphertext) and byte_size(ciphertext) in 1..96_000 and is_binary(nonce) and
             byte_size(nonce) == 32 do
    with {:ok, <<_::binary-size(24)>>} <- Base.decode64(nonce),
         {:ok, <<_::binary-size(16), _::binary>>} <- Base.decode64(ciphertext) do
      Repo.transact(
        fn ->
          case Repo.get(User, user.id) do
            %User{public_key: key, suspended_at: nil} = current
            when is_binary(key) and key == user.public_key ->
              save_entry(current, params["id"], ciphertext, nonce)

            _ ->
              {:error, :stale_keys}
          end
        end,
        mode: :immediate
      )
    else
      _ -> {:error, :invalid_entry}
    end
  end

  def save(_, _), do: {:error, :invalid_entry}

  def delete(%Scope{user: user}, id) when is_binary(id) do
    case user |> owned_entries() |> where([entry], entry.public_id == ^id) |> Repo.delete_all() do
      {1, _} -> :ok
      _ -> {:error, :not_found}
    end
  end

  defp save_entry(user, nil, ciphertext, nonce) do
    id = :crypto.strong_rand_bytes(16) |> Base.url_encode64(padding: false)
    thread = ["diary:#{id}"]

    %Envelope{
      kind: @kind,
      sender_id: user.id,
      recipient_id: user.id,
      public_id: id,
      batch_id: id,
      sender_public_key: user.public_key,
      participants: Jason.encode!(thread),
      thread_key: Messaging.conversation_key(thread),
      ciphertext: ciphertext,
      nonce: nonce
    }
    |> Repo.insert()
  end

  defp save_entry(user, id, ciphertext, nonce) when is_binary(id) do
    case Repo.get_by(owned_entries(user), public_id: id) do
      nil ->
        {:error, :not_found}

      entry ->
        entry
        |> Ecto.Changeset.change(
          ciphertext: ciphertext,
          nonce: nonce,
          sender_public_key: user.public_key,
          resealed: false,
          edited_at: DateTime.utc_now(:second)
        )
        |> Repo.update()
    end
  end

  defp save_entry(_, _, _, _), do: {:error, :invalid_entry}

  defp owned_entries(%User{id: id}) do
    from(entry in Envelope,
      where: entry.kind == @kind and entry.sender_id == ^id and entry.recipient_id == ^id
    )
  end

  defp before(query, nil), do: {:ok, query}

  defp before(query, cursor) when is_binary(cursor) do
    case Repo.one(from(entry in query, where: entry.public_id == ^cursor, select: entry.id)) do
      nil -> {:error, :invalid_cursor}
      id -> {:ok, where(query, [entry], entry.id < ^id)}
    end
  end

  defp before(_, _), do: {:error, :invalid_cursor}

  defp present(entry, user) do
    %{
      id: entry.public_id,
      ciphertext: entry.ciphertext,
      nonce: entry.nonce,
      peer_key: Messaging.peer_key(entry, user)
    }
  end
end
