defmodule Tuist.Sandboxes.SimulatorWarmFloor do
  @moduledoc """
  How many warm Macs the iOS creates of the last days needed at once, which
  sizes the warm pool (`Tuist.Sandboxes.Simulators.refill_warm/0`) as
  `Tuist.Runners.LearnedWarmFloors` does the runner pools.

  Only a create that needs a Mac counts: one that claimed a warm Mac or
  booted a cold one, since an account's next creates go to the Mac it has.
  The floor is the 90th percentile, over those creates of the last 14 days,
  of how many arrived in the 3 minutes up to and including each one. A
  replacement Mac takes about that long to hold its four iPhones: up to a
  minute to the next refill, 30 s for the first and up to two minutes for
  the rest (production, 2026-12-23).

  As for the runner pools, only accounts with such a create in the last 4
  days count, and the floor is 0 without one in the last day. Tuist's probe
  never counts.
  """
  alias Tuist.ClickHouseRepo

  @history_days 14
  @account_active_days 4
  @active_within_hours 24
  @burst_window_seconds 180
  @burst_quantile 0.9

  @doc "The learned floor, or an error when ClickHouse did not answer."
  def ios do
    # A row is written once its create ends, so a cold one arrived
    # `duration_ms` before it.
    query = """
    WITH creates AS (
      SELECT account_id, toUnixTimestamp(subtractMilliseconds(inserted_at, duration_ms)) AS ts
      FROM simulator_creates
      WHERE platform = 'ios'
        AND outcome = 'ready'
        AND boot_source IN ('warm', 'warm_mac', 'cold')
        AND account_id != 0
        AND NOT probe
        AND inserted_at >= now() - toIntervalDay({history_days:UInt32})
    ),
    bursts AS (
      SELECT
        ts,
        count() OVER (ORDER BY ts RANGE BETWEEN {burst_window_seconds:UInt32} PRECEDING AND CURRENT ROW) AS burst
      FROM creates
      WHERE account_id IN (
        SELECT account_id
        FROM creates
        GROUP BY account_id
        HAVING max(ts) >= toUnixTimestamp(now() - toIntervalDay({account_active_days:UInt32}))
      )
    )
    SELECT toInt32(quantileExact({burst_quantile:Float64})(burst))
    FROM bursts
    HAVING max(ts) >= toUnixTimestamp(now() - toIntervalHour({active_within_hours:UInt32}))
    """

    params = %{
      history_days: @history_days,
      account_active_days: @account_active_days,
      active_within_hours: @active_within_hours,
      burst_window_seconds: @burst_window_seconds,
      burst_quantile: @burst_quantile
    }

    case ClickHouseRepo.query(query, params) do
      {:ok, %{rows: [[floor]]}} -> {:ok, floor}
      {:ok, %{rows: []}} -> {:ok, 0}
      {:error, reason} -> {:error, reason}
    end
  end
end
