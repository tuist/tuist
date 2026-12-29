defmodule Atlas.Engineering.Errors.FlushTimer do
  @moduledoc false

  def start(interval), do: :erlang.start_timer(interval, self(), :tick)

  def tick({:timeout, ref, :tick}, %{timer: ref} = state, drain) do
    {:noreply, rearm(state, drain)}
  end

  # Cancellation cannot retract a timeout already delivered to the mailbox.
  def tick({:timeout, _, :tick}, state, _drain), do: {:noreply, state}

  def flush(state, drain) do
    Process.cancel_timer(state.timer, info: false)
    {:reply, :ok, rearm(state, drain)}
  end

  defp rearm(state, drain) do
    cleared = drain.(state)
    %{cleared | timer: start(state.interval)}
  end
end
