defmodule Veejr.Federation.Outbox do
  @moduledoc """
  Delivery queue for federation operations.

  Deliveries are enqueued first — `enqueue/3` only inserts a row, so it is
  safe inside a database transaction and never blocks the caller on network
  I/O — and performed by this process in the background. Callers `kick/0`
  after their transaction commits so the first attempt happens immediately;
  failures are retried with exponential backoff (30s doubling up to a 6-hour
  cap) for up to a week, then dropped. The envelope itself is never at risk —
  it lives on this instance regardless; only the content-free notification is
  being retried.

  A single GenServer ticks every 30 seconds as a fallback for missed kicks.
  `process_due/0` is a plain function so tests can drive it synchronously
  (ticking and kicks are disabled in the test env via `:outbox_tick_ms`).
  """

  use GenServer

  import Ecto.Query, warn: false

  require Logger

  alias Veejr.Federation.{Client, Peers}
  alias Veejr.Repo

  @max_attempts 25
  @base_backoff_seconds 30
  @max_backoff_seconds 6 * 60 * 60
  @batch_size 25

  defmodule Delivery do
    use Ecto.Schema

    schema "outbound_deliveries" do
      field :authority, :string
      field :path, :string
      field :payload, :string
      field :attempts, :integer, default: 0
      field :next_attempt_at, :utc_datetime
      field :last_error, :string

      timestamps(type: :utc_datetime)
    end
  end

  ## API

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Parks a delivery, due immediately. No network I/O happens here, so this is
  safe inside a database transaction — the row commits or rolls back with the
  caller's other writes. Call `kick/0` after commit for prompt delivery.

  Returns `:ok`, or `{:error, :peer_blocked}` without enqueuing.
  """
  def enqueue(authority, path, payload) do
    with :ok <- Peers.allow(authority) do
      Repo.insert!(%Delivery{
        authority: authority,
        path: path,
        payload: Jason.encode!(payload),
        attempts: 0,
        next_attempt_at: DateTime.utc_now(:second)
      })

      :ok
    end
  end

  @doc """
  Nudges the background process to run a delivery pass now instead of waiting
  for the next tick. Must be called outside any transaction that enqueued the
  work — the delivery process cannot see uncommitted rows. No-op when ticking
  is disabled (tests drive `process_due/0` synchronously instead).
  """
  def kick do
    with ms when is_integer(ms) and ms > 0 <-
           Application.get_env(:veejr, :outbox_tick_ms, 30_000),
         pid when is_pid(pid) <- Process.whereis(__MODULE__) do
      send(pid, :kick)
    end

    :ok
  end

  @doc "Processes all due deliveries once. Returns `{succeeded, failed}` counts."
  def process_due do
    now = DateTime.utc_now(:second)

    deliveries =
      from(d in Delivery,
        where: d.next_attempt_at <= ^now,
        order_by: [asc: d.next_attempt_at],
        limit: @batch_size
      )
      |> Repo.all()

    results = Enum.map(deliveries, &attempt/1)
    {Enum.count(results, &(&1 == :ok)), Enum.count(results, &(&1 != :ok))}
  end

  def pending_count, do: Repo.aggregate(Delivery, :count)

  @doc "Drops queued deliveries to a blocked authority and returns the count."
  def drop_for_authority(authority) do
    {count, _} = Repo.delete_all(from(d in Delivery, where: d.authority == ^authority))
    count
  end

  @doc "Makes queued deliveries due now and processes one bounded batch."
  def retry_all do
    now = DateTime.utc_now(:second)
    {scheduled, _} = Repo.update_all(Delivery, set: [next_attempt_at: now, updated_at: now])
    {succeeded, failed} = process_due()
    %{scheduled: scheduled, succeeded: succeeded, failed: failed, remaining: pending_count()}
  end

  ## GenServer

  @impl true
  def init(_opts) do
    schedule_tick()
    {:ok, %{}}
  end

  @impl true
  def handle_info(:tick, state) do
    process_due()
    schedule_tick()
    {:noreply, state}
  end

  # A kick runs one pass without scheduling another tick (the regular tick
  # chain keeps itself alive independently).
  def handle_info(:kick, state) do
    process_due()
    {:noreply, state}
  end

  defp schedule_tick do
    case Application.get_env(:veejr, :outbox_tick_ms, 30_000) do
      ms when is_integer(ms) and ms > 0 -> Process.send_after(self(), :tick, ms)
      _ -> :ok
    end
  end

  ## Internals

  defp attempt(%Delivery{} = delivery) do
    case Peers.allow(delivery.authority) do
      {:error, :peer_blocked} ->
        Repo.delete(delivery)
        :blocked

      :ok ->
        attempt_allowed(delivery)
    end
  end

  defp attempt_allowed(%Delivery{} = delivery) do
    case Client.post_json(delivery.authority, delivery.path, Jason.decode!(delivery.payload)) do
      {:ok, _} ->
        Repo.delete(delivery)
        after_delivered(delivery)
        :ok

      {:error, {:http, status}} when status in [400, 403, 404, 409, 422] ->
        # The peer answered and said no — retrying identical bytes won't help.
        Logger.warning(
          "outbox: dropping delivery to #{delivery.authority}#{delivery.path}: peer rejected with #{status}"
        )

        Repo.delete(delivery)
        :rejected

      {:error, reason} ->
        attempts = delivery.attempts + 1

        if attempts >= @max_attempts do
          Logger.warning(
            "outbox: giving up on delivery to #{delivery.authority}#{delivery.path} after #{attempts} attempts"
          )

          Repo.delete(delivery)
          :gave_up
        else
          delivery
          |> Ecto.Changeset.change(
            attempts: attempts,
            next_attempt_at: next_attempt(attempts),
            last_error: inspect(reason)
          )
          |> Repo.update()

          :retry_later
        end
    end
  end

  # A peer accepting a message announcement is as far as this instance can
  # see delivery to another instance; record it for the sender's receipt.
  defp after_delivered(%Delivery{path: "/api/federation/notify", payload: payload}) do
    case Jason.decode(payload) do
      {:ok, %{"public_id" => public_id}} when is_binary(public_id) ->
        Veejr.Messaging.mark_remote_notified(public_id)

      _ ->
        :ok
    end

    :ok
  end

  defp after_delivered(_delivery), do: :ok

  defp next_attempt(attempts) do
    backoff = min(@base_backoff_seconds * Integer.pow(2, attempts - 1), @max_backoff_seconds)
    DateTime.add(DateTime.utc_now(:second), backoff, :second)
  end
end
