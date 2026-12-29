defmodule Atlas.Engineering.ErrorsLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Atlas.Engineering.Errors.DropBuckets
  alias Atlas.Engineering.Errors.FlushTimer

  laws "Atlas error windows" do
    cutoff(&:erlang.start_timer/3)

    def stale_tick do
      state = %{timer: make_ref(), interval: 5_000, pending: [:error]}
      message = {:timeout, make_ref(), :tick}
      FlushTimer.tick(message, state, fn _ -> exit(:unexpected_flush) end) == {:noreply, state}
    end

    law(stale_tick_preserves_window,
      ensures: stale_tick(),
      proof: ~LEAN"""
      lynx_check (depth := 4)
      """
    )

    def collect(buckets, time) do
      receive do
        count -> DropBuckets.add(buckets, :issue_failure, %{count: count}, time)
      end
    end

    def concurrent_drops do
      parent = self()
      spawn(fn -> send(parent, 2) end)
      spawn(fn -> send(parent, 5) end)

      buckets =
        %{}
        |> collect(1)
        |> DropBuckets.add(:ingest_failure, %{sample: :first}, 2)
        |> collect(3)

      buckets.issue_failure.count == 7 and buckets.issue_failure.first_at == 1 and
        buckets.issue_failure.last_at == 3 and buckets.ingest_failure.count == 1
    end

    law(batch_counts_are_additive,
      ensures: concurrent_drops(),
      proof: ~LEAN"""
      lynx_check (depth := 8)
      """
    )
  end
end
