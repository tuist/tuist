defmodule TuistWeb.LargeBodyLimiterLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias TuistWeb.LargeBodyLimiter

  defmodule Request do
    use Lynx.Recorder
    use Lynx.Client

    def init(%{limiter: limiter}, _arg), do: limiter

    def turn(limiter) do
      case GenServer.call(limiter, {:acquire, 2_000_000, nil}, :infinity) do
        {:ok, ref} ->
          choices do
            :release ->
              :ok = GenServer.call(limiter, {:release, ref}, :infinity)
              {:ok, :admitted}

            :crash ->
              {:stop, :crashed, :admitted}
          end

        {:error, :overloaded} ->
          {:ok, :overloaded}
      end
    end
  end

  laws "large body admission" do
    # The limiter enumerates the queue as a list and the active holders as a map.
    cutoff_impls(Enumerable, except: [List, Map])
    cutoff(&Range.size/1)

    def accounted?(state) do
      state.used == map_size(state.holders) * 2_000_000 and state.used <= 3_000_000 and
        state.waiting_bytes == :queue.len(state.waiting) * 2_000_000 and
        state.waiting_bytes <= 3_000_000
    end

    def drained?([%{state: state}], [%{state: first}, %{state: second}]) do
      (first == :admitted or second == :admitted) and state.used == 0 and state.waiting_bytes == 0
    end

    server_law(capacity_recovered,
      # Only compiled Lean computes the iteration order of the holders map.
      trust: :native,
      servers: [limiter: {LargeBodyLimiter, [budget_bytes: 3_000_000]}],
      clients: [requests: {Request, nil}],
      instances: 2,
      turns: 1,
      invariants: [limiter: accounted?(state)],
      ensures: drained?(servers.limiter, clients.requests),
      proof: ~LEAN"""
      first | lynx_check (depth := 16) | lynx_counterexample (depth := 16)
      """
    )
  end
end
