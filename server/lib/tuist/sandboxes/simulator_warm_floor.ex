defmodule Tuist.Sandboxes.SimulatorWarmFloor do
  @moduledoc """
  How many warm hosts a platform's creates of the last days needed at once,
  which sizes its warm pool (`Tuist.Sandboxes.Simulators.refill_warm/0`) as
  `Tuist.Runners.LearnedWarmFloors` does the runner pools.

  Only a create that needs a host counts: one that claimed a warm one or
  booted a cold one. That is every Android create, since each emulator has a
  host of its own, but not an account's next iPhones, which go to the Mac it
  has. The floor is the 90th percentile, over those creates of the last 14
  days, of how many arrived within the time a replacement takes, up to and
  including each one. That is up to a minute to the next refill, then 30 to
  40 s for an emulator, and for a Mac 30 s for its first iPhone and up to two
  minutes for the other three (production, 2026-12-23).

  The floor stops at 8, as the macOS sandbox warm pools' does
  (`maxLearnedWarmPoolFloor`): emulator hosts have no cap of their own, unlike
  simulator Macs.

  As for the runner pools, only accounts with such a create in the last 4
  days count, and the floor is 0 without one in the last day. Tuist's probe
  never counts.
  """
  alias Tuist.ClickHouseRepo

  @history_days 14
  @account_active_days 4
  @active_within_hours 24
  @burst_window_seconds %{android: 120, ios: 180}
  @max_floor 8
  @burst_quantile 0.9

  @doc "The learned floor, or an error when ClickHouse did not answer."
  def for_platform(platform) when platform in [:android, :ios] do
    # A row is written once its create ends, so a cold one arrived
    # `duration_ms` before it.
    #
    # ClickHouse 25.7, the oldest supported release, binds no query parameters
    # inside a window frame, so the frame's window is written into the query.
    query = """
    WITH creates AS (
      SELECT account_id, toUnixTimestamp(subtractMilliseconds(inserted_at, duration_ms)) AS ts
      FROM simulator_creates
      WHERE platform = {platform:String}
        AND outcome = 'ready'
        AND boot_source IN ('warm', 'warm_mac', 'cold')
        AND account_id != 0
        AND NOT probe
        AND inserted_at >= now() - toIntervalDay({history_days:UInt32})
    ),
    bursts AS (
      SELECT
        ts,
        count() OVER (ORDER BY ts RANGE BETWEEN #{Map.fetch!(@burst_window_seconds, platform)} PRECEDING AND CURRENT ROW) AS burst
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
      platform: to_string(platform),
      history_days: @history_days,
      account_active_days: @account_active_days,
      active_within_hours: @active_within_hours,
      burst_quantile: @burst_quantile
    }

    case ClickHouseRepo.query(query, params) do
      {:ok, %{rows: [[floor]]}} -> {:ok, min(floor, @max_floor)}
      {:ok, %{rows: []}} -> {:ok, 0}
      {:error, reason} -> {:error, reason}
    end
  end
end
