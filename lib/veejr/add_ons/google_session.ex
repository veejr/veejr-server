defmodule Veejr.AddOns.GoogleSession do
  @moduledoc "Keeps short-lived Google grants and one-use OAuth challenges in memory."

  use GenServer

  def start_link(_), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)

  def put(key, value, ttl), do: GenServer.call(__MODULE__, {:put, key, value, ttl})
  def get(key), do: GenServer.call(__MODULE__, {:get, key})
  def take_challenge(key, challenge), do: GenServer.call(__MODULE__, {:take, key, challenge})
  def delete(key), do: GenServer.call(__MODULE__, {:delete, key})

  @impl true
  def init(state) do
    schedule_cleanup()
    {:ok, state}
  end

  @impl true
  def handle_call({:put, key, value, ttl}, _from, state) do
    {:reply, :ok, Map.put(state, key, {value, now() + ttl})}
  end

  def handle_call({:get, key}, _from, state) do
    case active(state[key]) do
      nil -> {:reply, nil, Map.delete(state, key)}
      value -> {:reply, value, state}
    end
  end

  def handle_call({:take, key, challenge}, _from, state) do
    case active(state[key]) do
      {^challenge, verifier} -> {:reply, verifier, Map.delete(state, key)}
      _ -> {:reply, nil, state}
    end
  end

  def handle_call({:delete, key}, _from, state), do: {:reply, :ok, Map.delete(state, key)}

  @impl true
  def handle_info(:cleanup, state) do
    timestamp = now()
    schedule_cleanup()
    {:noreply, Map.reject(state, fn {_key, {_value, expires}} -> expires <= timestamp end)}
  end

  defp active(nil), do: nil
  defp active({value, expires}), do: if(expires > now(), do: value)
  defp now, do: System.monotonic_time(:second)
  defp schedule_cleanup, do: Process.send_after(self(), :cleanup, :timer.minutes(1))
end
