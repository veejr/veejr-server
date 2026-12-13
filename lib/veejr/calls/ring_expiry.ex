defmodule Veejr.Calls.RingExpiry do
  use GenServer
  def start_link(_), do: GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  @impl true
  def init(:ok) do
    if Application.get_env(:veejr, :janitor_interval_ms) != :never, do: send(self(), :tick)
    {:ok, nil}
  end

  @impl true
  def handle_info(:tick, _) do
    Veejr.Calls.Machine.tick()
    Process.send_after(self(), :tick, 1000)
    {:noreply, nil}
  end
end
