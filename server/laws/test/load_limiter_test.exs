defmodule Tuist.KeyValueStore.LoadLimiterLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Tuist.KeyValueStore.LoadLimiter

  defmodule Caller do
    use Lynx.Recorder
    use Lynx.Client

    def init(%{pool: pool}, key), do: {pool, key}

    def turn({pool, key}) do
      job = fn _on_error ->
        if key == :crash, do: exit(:failed), else: {:ok, key}
      end

      case GenServer.call(pool, {:run, key, job}, :infinity) do
        {:ok, ^key} when key != :crash -> {:ok, :loaded}
        {:error, {:exit, :failed}} when key == :crash -> {:ok, :failed}
        {:error, :timeout} -> {:ok, :timeout}
        {:error, :overloaded} -> {:ok, :overloaded}
      end
    end
  end

  # A timeout answers the callers, but only completion ends the shared load.
  defmodule Flight do
    use Lynx.Recorder
    use Lynx.Collector

    def init(_), do: :idle
    def collect({:noreply_call, _, _}, :idle), do: 1
    def collect({:noreply_call, _, _}, 1), do: 2
    def collect({:call, _, {:error, :overloaded}, _}, :timed_out), do: :timed_out
    def collect({:call, _, _, _}, _), do: :unexpected_reply
    def collect({:reply, _, {:error, :timeout}}, _), do: :timed_out
    def collect({:info, {:loaded, _, _, _}, _}, :idle), do: :duplicate_completion
    def collect({:info, {:loaded, _, _, _}, _}, _), do: :idle
    def collect(_, flight), do: flight
  end

  laws "load admission" do
    # Access only reads maps, and enumeration only visits loads and waiter lists.
    cutoff_impls(Enumerable, except: [List, Map])
    cutoff(&RuntimeError.exception/1)
    cutoff(&Exception.normalize/3)
    cutoff(&Kernel.inspect/1)
    cutoff(&ArgumentError.exception/1)

    def shared?(%{running: 0, loads: loads}, :idle), do: loads == %{}

    def shared?(%{running: 1, loads: %{a: load}}, :timed_out),
      do: load.timed_out and load.waiters == []

    def shared?(%{running: 1, loads: %{a: load}}, count),
      do: not load.timed_out and length(load.waiters) == count

    def shared?(_, _), do: false

    def bounded?(state) do
      state.running in [0, 1] and state.running + :queue.len(state.queue) == map_size(state.loads) and
        (state.running == 1 or state.loads == %{})
    end

    def drained?([%{state: state}]) do
      state.running == 0 and state.loads == %{} and :queue.is_empty(state.queue)
    end

    server_law(shared_load,
      servers: [pool: {LoadLimiter, [max_concurrency: 1]}],
      clients: [callers: {Caller, :a}],
      instances: 2,
      turns: 1,
      history: {Flight, nil},
      invariants: [pool: shared?(state, history)],
      ensures: drained?(servers.pool),
      trust: :native,
      proof: ~LEAN"""
      first | lynx_check (depth := 16) | lynx_counterexample (depth := 16)
      """
    )

    server_law(worker_exit_and_queue_expiry,
      servers: [pool: {LoadLimiter, [max_concurrency: 1, max_pending_loads: 2]}],
      clients: [success: {Caller, :a}, failure: {Caller, :crash}],
      instances: 1,
      turns: 1,
      invariants: [pool: bounded?(state)],
      ensures:
        drained?(servers.pool) and
          (hd(clients.success).state != :overloaded or hd(clients.failure).state != :overloaded),
      trust: :native,
      proof: ~LEAN"""
      first | lynx_check (depth := 16) | lynx_counterexample (depth := 16)
      """
    )
  end
end
