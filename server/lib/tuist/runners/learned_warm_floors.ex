defmodule Tuist.Runners.LearnedWarmFloors do
  @moduledoc """
  Warm floors learned from each pool's own jobs, for the runners-controller's
  autoscaler (`learned_warm_floor` in `Tuist.Runners.scaling_signals_for_fleet/1`).

  A pool's jobs arrive in bursts: a workflow run fans out into several jobs
  enqueued within seconds of each other. Only a runner that is already warm
  claims a job in under 10 s, so the floor is the burst size: the 90th
  percentile, over the pool's jobs of the last 14 days, of how many of the
  pool's jobs were enqueued in the 30 seconds up to and including each one.
  With that many runners idle, 90% of jobs find a warm runner when they
  arrive.

  Skipped jobs are left out: GitHub records them with the run's other jobs
  but never asks for a runner, so counting them sized a fan-out with
  conditional jobs to twice the runners it used (a customer's 30-job
  bursts on 2026-11-13 ran 15).

  The floor applies only while the pool has had a job in the last 24 hours,
  so a pool nobody uses holds nothing, and a pool used every working day
  stays warm through its quiet hours.

  Only accounts with a job on the pool in the last 4 days count, in every
  figure below. An account that stopped otherwise held its bursts in the
  floor for two weeks: one account's 5-job fan-outs on the Linux 16 vCPU
  64 GB pool kept its floor at 5 for two weeks after its last job on
  2026-12-07, while the only account left sent one job at a time and the 5
  warm runners, each needing a whole host, sat unschedulable and timed out
  about 200 times a day. Four days keeps an account that runs on Friday and
  again on Monday.

  Pools on a platform with fast growth (`fast_growth_platforms/0`) measure
  each job by the size of its whole burst instead (jobs less than 30 s apart
  in a chain), which is what a warm floor has to cover: counting only the
  jobs before each one gives a 10-job fan-out's jobs 1 to 10, and its 90th
  percentile stays low. They also take the larger of that 14-day value and
  the same percentile over the last 6 hours, once the pool's bursts of more
  than one job repeated at least three times in those hours, so one fan-out
  cannot raise it. On 2026-12-15 one account's new 5-10 job fan-outs on the
  bundle-26 pool left the floor at 5 for the rest of the day; this reads 10
  within about 30 minutes. It is off on macOS by default: admission sizing
  (`ConcurrencySizing`) admits limit-held bursts 15 s after a refusal, and
  those queued jobs compete with larger warm floors for the same rack seats.

  The controller caps it per pool (`maxLearnedWarmPoolFloor`), which is what
  bounds the cost of a pool whose bursts are larger than a floor should hold.
  `Tuist.Runners.scaling_signals_for_fleet/1` also caps it at the jobs the
  accounts that count can still claim
  (`account_ids/1`): a warm runner no account can claim only holds a seat
  another pool's burst needs.

  The same query counts the pool's jobs of those 14 days that arrived with
  another of its jobs in the 30 seconds before them (`cold_jobs/1`): the jobs
  one warm runner does not cover, which boot cold unless the floor above it
  is funded. When the floors sum past a full rack's seats, the controller
  funds the pools with the most of them first, so the seats go where they
  save the most cold boots. It also counts the hours of those 14 days in
  which the pool had a job (`hours_with_jobs/1`), which breaks ties.

  A line's candidate pool (`<pool>-candidate`) learns nothing: its jobs
  count toward the line's own pool, which also claims them
  (`Catalog.claimable_fleet_names/1`). Warm runners for the accounts trying a
  release then sit on the image every account of the line can use, instead
  of holding seats only those accounts' jobs reach (on 2026-12-05 the
  Golden Gate candidate held 7 idle runners for one account's 54 jobs).

  One query computes every pool. Each replica caches the result for ten
  minutes, so the autoscaler's polls never reach ClickHouse.
  """

  alias Tuist.ClickHouseRepo
  alias Tuist.Environment
  alias Tuist.KeyValueStore
  alias Tuist.Runners.Catalog

  require Logger

  @history_days 14
  @account_active_days 4
  @burst_window_seconds 30
  @burst_quantile 0.9
  @active_within_hours 24
  @recent_hours 6
  @recent_min_bursts 3
  @cache_ttl to_timeout(minute: 10)

  @doc """
  The platforms whose pools learn with fast growth (`:runner_learned_warm_floor_fast_growth_platforms`,
  `TUIST_RUNNER_LEARNED_WARM_FLOOR_FAST_GROWTH_PLATFORMS`). Linux by default.
  """
  def fast_growth_platforms, do: Application.get_env(:tuist, :runner_learned_warm_floor_fast_growth_platforms, [:linux])

  @doc """
  The learned warm floor for `fleet_name`, or 0 for a pool with no job in
  the last day.
  """
  def for_fleet(fleet_name) when is_binary(fleet_name) do
    all() |> Map.get(fleet_name, %{floor: 0}) |> Map.fetch!(:floor)
  end

  @doc """
  How many hours of the last 14 days had at least one of `fleet_name`'s
  jobs, or 0 for a pool with no job in the last day.
  """
  def hours_with_jobs(fleet_name) when is_binary(fleet_name) do
    all() |> Map.get(fleet_name, %{hours_with_jobs: 0}) |> Map.fetch!(:hours_with_jobs)
  end

  @doc """
  How many of `fleet_name`'s jobs of the last 14 days arrived with another of
  its jobs in the 30 seconds before them, or 0 for a pool with no job in the
  last day.
  """
  def cold_jobs(fleet_name) when is_binary(fleet_name) do
    all() |> Map.get(fleet_name, %{cold_jobs: 0}) |> Map.fetch!(:cold_jobs)
  end

  @doc """
  The accounts with a job on `fleet_name` in the last 4 days, or none for a
  pool with no job in the last day.
  """
  def account_ids(fleet_name) when is_binary(fleet_name) do
    all() |> Map.get(fleet_name, %{account_ids: []}) |> Map.fetch!(:account_ids)
  end

  @doc """
  The learned warm floor, hours with jobs, cold jobs and accounts of every pool with a job in
  the last day, keyed by fleet name.
  """
  def all do
    if Environment.test?() do
      compute()
    else
      # The key names the value's shape: replicas of the previous release
      # share the store during a rollout and cache bare floors.
      KeyValueStore.get_or_update([:runners, :learned_warm_floors, :v4], [ttl: @cache_ttl], &compute/0)
    end
  end

  defp compute do
    # `rolling` is how many of the pool's jobs arrived in the 30 s up to each
    # one; `burst_size` is the size of the whole burst it belongs to, a chain
    # of jobs at most 30 s apart. Both count only accounts with a job on the
    # pool in the last 4 days.
    #
    # ClickHouse 25.7, the oldest supported release, binds no query parameters
    # inside a window frame, so the frame's window is written into the query.
    query = """
    WITH jobs AS (
      SELECT
        replaceRegexpOne(argMax(fleet_name, updated_at), '-candidate$', '') AS fleet,
        argMax(account_id, updated_at) AS account,
        argMax(enqueued_at, updated_at) AS enqueued,
        argMax(conclusion, updated_at) AS final_conclusion
      FROM runner_jobs
      WHERE enqueued_at >= now() - toIntervalDay({history_days:UInt32})
      GROUP BY workflow_job_id
      HAVING final_conclusion != 'skipped'
    ),
    counted AS (
      SELECT fleet, account, toUnixTimestamp(enqueued) AS ts
      FROM jobs
      WHERE (fleet, account) IN (
        SELECT fleet, account
        FROM jobs
        GROUP BY fleet, account
        HAVING max(enqueued) >= now() - toIntervalDay({account_active_days:UInt32})
      )
    ),
    gaps AS (
      SELECT
        fleet,
        account,
        ts,
        count() OVER (
          PARTITION BY fleet
          ORDER BY ts
          RANGE BETWEEN #{@burst_window_seconds} PRECEDING AND CURRENT ROW
        ) AS rolling,
        ts - lagInFrame(ts, 1, toUInt32(0)) OVER (
          PARTITION BY fleet
          ORDER BY ts
          ROWS BETWEEN 1 PRECEDING AND CURRENT ROW
        ) AS gap
      FROM counted
    ),
    chained AS (
      SELECT
        *,
        -- RANGE so jobs enqueued in the same second share a burst whichever
        -- of them the frame orders first.
        sum(gap > {burst_window_seconds:UInt32}) OVER (
          PARTITION BY fleet
          ORDER BY ts
          RANGE BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS burst_id
      FROM gaps
    ),
    sized AS (
      SELECT *, count() OVER (PARTITION BY fleet, burst_id) AS burst_size
      FROM chained
    )
    SELECT
      fleet,
      toInt32(quantileExact({burst_quantile:Float64})(rolling)),
      toInt32(quantileExact({burst_quantile:Float64})(burst_size)),
      toInt32(quantileExactIf({burst_quantile:Float64})(burst_size, ts >= toUnixTimestamp(now() - toIntervalHour({recent_hours:UInt32})))),
      toInt32(uniqExactIf(burst_id, burst_size > 1 AND ts >= toUnixTimestamp(now() - toIntervalHour({recent_hours:UInt32})))),
      toInt32(uniqExact(toStartOfHour(toDateTime(ts)))),
      groupUniqArray(account),
      toInt32(countIf(rolling > 1))
    FROM sized
    GROUP BY fleet
    HAVING max(ts) >= toUnixTimestamp(now() - toIntervalHour({active_within_hours:UInt32}))
    """

    params = %{
      history_days: @history_days,
      account_active_days: @account_active_days,
      burst_window_seconds: @burst_window_seconds,
      burst_quantile: @burst_quantile,
      recent_hours: @recent_hours,
      active_within_hours: @active_within_hours
    }

    fast_growth_platforms = fast_growth_platforms()

    case ClickHouseRepo.query(query, params) do
      {:ok, %{rows: rows}} ->
        Map.new(rows, fn [fleet, rolling, burst, recent_burst, recent_bursts, hours, account_ids, cold_jobs] ->
          floor =
            cond do
              Catalog.fleet_platform(fleet) not in fast_growth_platforms -> rolling
              recent_bursts >= @recent_min_bursts -> max(burst, recent_burst)
              true -> burst
            end

          {fleet, %{floor: floor, hours_with_jobs: hours, account_ids: account_ids, cold_jobs: cold_jobs}}
        end)

      {:error, reason} ->
        Logger.warning("runners: failed to compute learned warm floors", reason: inspect(reason))
        %{}
    end
  end
end
