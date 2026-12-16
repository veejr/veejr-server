defmodule Veejr.FailingMailer do
  @moduledoc """
  A Swoosh adapter that rejects every email, the way an SMTP relay does when
  its credentials stop working. `use_failing_mailer/0` swaps it in for one
  test; only use it from tests that are not `async`.
  """
  use Swoosh.Adapter

  @impl true
  def deliver(_email, _config),
    do: {:error, {:retries_exceeded, {:network_failure, ~c"relay", {:error, :closed}}}}

  def use_failing_mailer(_context \\ %{}) do
    original = Application.get_env(:veejr, Veejr.Mailer)
    Application.put_env(:veejr, Veejr.Mailer, Keyword.put(original, :adapter, __MODULE__))
    ExUnit.Callbacks.on_exit(fn -> Application.put_env(:veejr, Veejr.Mailer, original) end)
    :ok
  end
end
