defmodule Tuist.Runners.ConcurrencySizing do
  @moduledoc """
  Growth-only runner concurrency sizing for enabled Pro and Enterprise accounts.

  Recurring sizing uses the second-highest daily peak in fourteen completed UTC
  days, with 25% or one observed machine of headroom. The queue path asks for
  room for every recent, valid queued job once one of them is blocked by
  current claims. It runs for every account on a cron, and for one account
  shortly after admission refuses its claim (`request/2`). Neither path
  consumes the asynchronous ClickHouse replica or bypasses normal admission.

  Below the platform's fast-growth threshold an account grows straight to its
  demand, up to that threshold, at most once an hour: a jump there is small
  in absolute terms. There the queue path sizes to the larger of what waits
  now and the hour's peak demand, with the same headroom, so a new account's
  growing bursts do not each wait out a cooldown. Above it, an
  account/platform grows at most once per 24h and by at most 50%, up to the
  automatic safety ceiling. Operator edits always hold growth for 24h.
  Existing grants, including contractual minima, are never reduced, even when
  above the automatic safety ceilings.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Billing
  alias Tuist.Environment
  alias Tuist.KeyValueStore
  alias Tuist.Repo
  alias Tuist.Runners.Catalog
  alias Tuist.Runners.Concurrency
  alias Tuist.Runners.ConcurrencyHistory
  alias Tuist.Runners.ConcurrencyLimit
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.WorkflowJob

  require Logger

  # macOS: 48 standard guests, about half the 44-host fleet's slots.
  @ceilings %{linux: %{vcpus: 256, memory_gb: 1024}, macos: %{vcpus: 384, memory_gb: 1152}}
  @quanta %{linux: %{vcpus: 4, memory_gb: 8}, macos: %{vcpus: 8, memory_gb: 24}}
  # Up to these limits growth ignores the 50% step bound and its cooldown is
  # an hour: twelve baseline macOS guests, and half the Linux ceiling.
  @fast_growth %{linux: %{vcpus: 128, memory_gb: 512}, macos: %{vcpus: 96, memory_gb: 288}}
  @hourly_budget 5
  # A queued job counts as blocked once it has waited this long, so a seat
  # freeing within a runner boot does not grow the limit. A refusal
  # schedules its account's sizing this long after it.
  @blocked_after_seconds 15

  @doc """
  Schedules queue sizing for one account/platform after admission refused
  its claim for the limit. Every waiting runner retries its claim, so this
  runs on the claim path many times a second: each node enqueues at most
  once per interval, and Oban keeps one pending job per account/platform.
  """
  def request(account_id, platform) when is_integer(account_id) and platform in [:linux, :macos] do
    KeyValueStore.get_or_update(
      [__MODULE__, :requested, account_id, platform],
      [ttl: to_timeout(second: @blocked_after_seconds)],
      fn ->
        %{"account_id" => account_id, "platform" => Atom.to_string(platform)}
        |> Tuist.Runners.Workers.ConcurrencySizingWorker.new(schedule_in: @blocked_after_seconds)
        |> Oban.insert()
        |> case do
          {:ok, _job} ->
            :ok

          # The cron sweep still sizes the account; never fail the claim path.
          {:error, reason} ->
            Logger.warning("runners: could not schedule concurrency sizing",
              account_id: account_id,
              reason: inspect(reason)
            )

            :error
        end
      end
    )

    :ok
  end

  @doc """
  Evaluates active accounts. A daily sweep and queue sweep share a persisted
  apply budget, so retries and overlapping replicas cannot multiply growth.
  """
  def sweep(mode, now \\ DateTime.utc_now()) when mode in [:daily, :queue] do
    ids = active_account_ids(mode, now)

    Account
    |> where([a], a.id in ^ids)
    |> order_by([a], a.id)
    |> Repo.all()
    |> Enum.each(fn account ->
      if eligible?(account) do
        for platform <- [:linux, :macos] do
          grow(account, platform, mode, now)
        end
      end
    end)

    :ok
  end

  @doc """
  Sizes one account/platform, returning `{:ok, :unchanged | resources}`.
  All eligibility, limits, recent changes and queue pressure are rechecked
  under the same platform lock used by admission and manual writes.
  """
  def grow(%Account{} = account, platform, mode, now \\ DateTime.utc_now())
      when platform in [:linux, :macos] and mode in [:daily, :queue] do
    # The analytical scan happens outside admission's lock. Its result is
    # demand evidence, not an old limit to overwrite a newer grant with.
    demand = if mode == :daily, do: recurring_demand(account.id, platform, now)

    result = Repo.transaction(fn -> grow_locked(account, platform, mode, demand, now) end)

    case result do
      {:ok, %{} = resources} ->
        Tuist.PubSub.broadcast(
          %{account_id: account.id},
          Concurrency.topic(account.id),
          :runner_concurrency_limits_changed
        )

        {:ok, resources}

      other ->
        other
    end
  end

  defp grow_locked(account, platform, mode, demand, now) do
    # Both cron modes and all replicas share this very short apply lock.
    %{rows: [[locked?]]} = Repo.query!("SELECT pg_try_advisory_xact_lock(hashtext('runner_concurrency_growth'))")

    if locked? and eligible?(Repo.get!(Account, account.id)) do
      limit =
        ConcurrencyLimit
        |> where([l], l.account_id == ^account.id and l.platform == ^platform)
        |> lock("FOR UPDATE")
        |> Repo.one!()

      grow_limit(limit, mode, demand, now)
    else
      :unchanged
    end
  end

  defp grow_limit(limit, mode, demand, now) do
    # The sweep's clock predates this lock. Include changes committed
    # since it started, especially a manual edit we just waited behind.
    history = ConcurrencyHistory.between(limit.account_id, DateTime.add(now, -1, :day), DateTime.utc_now())
    platform_history = Enum.filter(history, &(&1.platform == limit.platform))
    target = if mode == :daily, do: demand, else: queued_demand(limit.account_id, limit.platform, limit, now)

    with %{} <- target,
         true <- may_grow?(limit, platform_history, now),
         true <- budget_available?(now),
         resources = bounded_target(limit.platform, limit, target),
         true <- resources.vcpus > limit.vcpus or resources.memory_gb > limit.memory_gb do
      apply_growth(limit, resources, mode, now)
      resources
    else
      _ -> :unchanged
    end
  end

  defp eligible?(account) do
    Billing.effective_plan(account) in [:pro, :enterprise] and
      Environment.runners_available?() and
      Tuist.FeatureFlags.runner_concurrency_growth_enabled?(account)
  end

  defp active_account_ids(:queue, now) do
    WorkflowJob
    |> where([j], j.status == "queued" and j.enqueued_at >= ^DateTime.add(now, -3600, :second))
    |> distinct([j], j.account_id)
    |> select([j], j.account_id)
    |> Repo.all()
  end

  defp active_account_ids(:daily, now) do
    RunnerSession
    |> where([s], s.started_at >= ^DateTime.add(now, -15, :day))
    |> distinct([s], s.account_id)
    |> select([s], s.account_id)
    |> Repo.all()
  end

  defp queued_demand(account_id, platform, limit, now) do
    used = Map.fetch!(Concurrency.usage_by_platform(account_id), platform)
    platform_name = Atom.to_string(platform)

    jobs =
      WorkflowJob
      |> where([j], j.account_id == ^account_id and j.platform == ^platform_name and j.status == "queued")
      |> where(
        [j],
        j.enqueued_at >= ^DateTime.add(now, -3600, :second) and
          j.enqueued_at <= ^DateTime.add(now, -@blocked_after_seconds, :second)
      )
      |> Repo.all()
      |> Enum.map(&%{vcpus: &1.vcpus, memory_gb: &1.memory_gb})
      |> Enum.filter(&Catalog.find_shape(platform, &1.vcpus, &1.memory_gb))

    # Pressure is one job the limit blocks; the target then makes room for
    # every queued job at once, so a burst is not admitted one step at a time.
    # The bounds in `bounded_target/3` still cap how far that goes.
    if Enum.any?(jobs, &(not Concurrency.fits?(used, Concurrency.limit_resources(limit), &1))) do
      waiting = Enum.reduce(jobs, used, &%{vcpus: &2.vcpus + &1.vcpus, memory_gb: &2.memory_gb + &1.memory_gb})

      # A new account's bursts arrive faster than the hourly cooldown: sized
      # to the moment, each step fit that burst and the next, larger one hit
      # the new limit again. Below the fast-growth threshold, size to the
      # hour's peak demand with headroom instead. Its absolute cap is
      # unchanged; above it, growth keeps sizing to what is waiting now.
      if fast_growth?(limit) do
        peak = recent_peak_demand(account_id, platform, now)

        largest =
          Enum.reduce(
            jobs,
            %{vcpus: 0, memory_gb: 0},
            &%{vcpus: max(&2.vcpus, &1.vcpus), memory_gb: max(&2.memory_gb, &1.memory_gb)}
          )

        Map.new([:vcpus, :memory_gb], fn resource ->
          demand = max(Map.fetch!(waiting, resource), Map.fetch!(peak, resource))
          {resource, max(ceil(demand * 1.25), demand + Map.fetch!(largest, resource))}
        end)
      else
        waiting
      end
    end
  end

  # The most the account would have run at once in the last hour had nothing
  # been held: each job from its enqueue for as long as it ran (capped at six
  # hours, like sessions in recurring sizing), and live jobs through now.
  # Jobs that never started, such as skipped or cancelled ones, aren't demand.
  defp recent_peak_demand(account_id, platform, now) do
    since = DateTime.add(now, -3600, :second)
    platform_name = Atom.to_string(platform)

    WorkflowJob
    |> where([j], j.account_id == ^account_id and j.platform == ^platform_name)
    |> where([j], j.enqueued_at >= ^DateTime.add(since, -6, :hour) and j.enqueued_at <= ^now)
    |> where(
      [j],
      j.status in ["queued", "claimed", "running"] or (not is_nil(j.started_at) and j.completed_at > ^since)
    )
    |> select([j], %{
      status: j.status,
      enqueued_at: j.enqueued_at,
      started_at: j.started_at,
      completed_at: j.completed_at,
      vcpus: j.vcpus,
      memory_gb: j.memory_gb
    })
    |> Repo.all()
    |> Enum.filter(&Catalog.find_shape(platform, &1.vcpus, &1.memory_gb))
    |> Enum.flat_map(fn job ->
      starts = DateTime.to_unix(job.enqueued_at)

      ends =
        if job.status in ["queued", "claimed", "running"] do
          DateTime.to_unix(now)
        else
          starts + min(DateTime.diff(job.completed_at, job.started_at), 6 * 3600)
        end

      if ends > DateTime.to_unix(since) do
        [{max(starts, DateTime.to_unix(since)), job.vcpus, job.memory_gb}, {ends, -job.vcpus, -job.memory_gb}]
      else
        []
      end
    end)
    # At the same instant, releases come before arrivals.
    |> Enum.sort_by(fn {at, vcpus, _} -> {at, vcpus > 0} end)
    |> Enum.reduce({%{vcpus: 0, memory_gb: 0}, %{vcpus: 0, memory_gb: 0}}, fn {_, vcpus, memory_gb}, {running, peak} ->
      running = %{vcpus: running.vcpus + vcpus, memory_gb: running.memory_gb + memory_gb}
      {running, %{vcpus: max(peak.vcpus, running.vcpus), memory_gb: max(peak.memory_gb, running.memory_gb)}}
    end)
    |> elem(1)
  end

  defp may_grow?(limit, history, now) do
    # Manual changes always get a full day, so an operator's reduction cannot
    # be immediately undone. The pause flag provides a durable operator hold.
    # Automatic growth below the fast-growth threshold waits an hour instead.
    manual_since = DateTime.add(now, -1, :day)
    automatic_since = if fast_growth?(limit), do: DateTime.add(now, -3600, :second), else: manual_since

    not Enum.any?(history, fn change ->
      (change.source == "manual" and DateTime.after?(change.recorded_at, manual_since)) or
        (change.source == "automatic" and DateTime.after?(change.recorded_at, automatic_since))
    end)
  end

  defp fast_growth?(limit) do
    threshold = Map.fetch!(@fast_growth, limit.platform)
    limit.vcpus < threshold.vcpus or limit.memory_gb < threshold.memory_gb
  end

  defp budget_available?(now) do
    since = DateTime.add(now, -3600, :second)

    ConcurrencyHistory
    |> where([h], h.source == "automatic" and h.recorded_at > ^since)
    |> Repo.aggregate(:count)
    |> Kernel.<(@hourly_budget)
  end

  defp bounded_target(platform, current, target) do
    Map.new([:vcpus, :memory_gb], fn resource ->
      existing = Map.fetch!(current, resource)
      quantum = get_in(@quanta, [platform, resource])

      # Up to the fast-growth threshold, growth goes straight to demand; past
      # it, one step adds at most 50%, so a large limit never doubles in a day.
      ceiling =
        @ceilings
        |> get_in([platform, resource])
        |> min(max(div(existing * 3, 2), get_in(@fast_growth, [platform, resource])))
        |> then(&(div(&1, quantum) * quantum))

      desired = Map.fetch!(target, resource)
      rounded = div(desired + quantum - 1, quantum) * quantum
      {resource, max(existing, min(rounded, ceiling))}
    end)
  end

  defp apply_growth(limit, resources, mode, now) do
    reason = "#{mode}: #{limit.vcpus} vCPU/#{limit.memory_gb} GB -> #{resources.vcpus} vCPU/#{resources.memory_gb} GB"

    Repo.query!(
      "SELECT set_config('tuist.runner_concurrency_source', 'automatic', true), set_config('tuist.runner_concurrency_reason', $1, true)",
      [reason]
    )

    limit |> ConcurrencyLimit.changeset(resources) |> Repo.update!()

    # Scope trigger metadata to this update even if called inside a larger
    # transaction (tests and operator tools can do that).
    Repo.query!(
      "SELECT set_config('tuist.runner_concurrency_source', '', true), set_config('tuist.runner_concurrency_reason', '', true)"
    )

    :telemetry.execute([:tuist, :runners, :concurrency, :grown], %{count: 1}, %{
      account_id: limit.account_id,
      platform: limit.platform,
      mode: mode,
      evaluated_at: now
    })
  end

  # Aggregate at the source: only fourteen daily rows cross the wire. This is
  # an hourly indexed per-account scan, never a dispatch-path query. Like
  # session replication, stop at the earliest recorded release/completion and
  # clamp sessions to six hours. Unlike the display replica, require recorded
  # release/completion evidence; orphaned tails and null shapes aren't demand.
  defp recurring_demand(account_id, platform, now) do
    until = now |> DateTime.to_date() |> DateTime.new!(~T[00:00:00], "Etc/UTC")
    since = DateTime.add(until, -14, :day)

    %{rows: rows} =
      Repo.query!(
        """
        WITH intervals AS (
          SELECT greatest(s.started_at, $2) AS starts,
            least(COALESCE(s.job_ended_at, c.completed_at, s.ended_at), s.ended_at,
              s.started_at + interval '6 hours', $3) AS ends,
            s.vcpus, s.memory_gb
          FROM runner_sessions s
          LEFT JOIN runner_job_completions c
            ON s.job_ended_at IS NULL
              AND c.workflow_job_id = COALESCE(s.executed_workflow_job_id, s.workflow_job_id)
          WHERE s.account_id = $1 AND s.platform = $4
            AND s.started_at >= $2 - interval '6 hours' AND s.started_at < $3
            AND s.vcpus > 0 AND s.memory_gb > 0
            AND COALESCE(s.job_ended_at, c.completed_at, s.ended_at) IS NOT NULL
        ), events AS (
          SELECT starts AS ts, vcpus AS cpu, memory_gb AS mem FROM intervals WHERE ends > starts
          UNION ALL
          SELECT ends, -vcpus, -memory_gb FROM intervals WHERE ends > starts
          UNION ALL
          SELECT day, 0, 0 FROM generate_series($2::timestamptz, $3::timestamptz, interval '1 day') day
        ), totals AS (
          SELECT ts, sum(sum(cpu)) OVER (ORDER BY ts) AS cpu,
            sum(sum(mem)) OVER (ORDER BY ts) AS mem
          FROM events GROUP BY ts
        ), daily AS (
          SELECT date_trunc('day', ts AT TIME ZONE 'UTC') AS day,
            max(cpu) AS cpu, max(mem) AS mem FROM totals WHERE ts < $3 GROUP BY 1
        )
        SELECT cpu::bigint, mem::bigint,
          (SELECT max(vcpus) FROM intervals), (SELECT max(memory_gb) FROM intervals)
        FROM daily
        """,
        [account_id, since, until, Atom.to_string(platform)]
      )

    case rows do
      [[_, _, largest_cpu, largest_mem] | _] when is_integer(largest_cpu) and is_integer(largest_mem) ->
        cpu = rows |> Enum.map(&Enum.at(&1, 0)) |> Enum.sort(:desc) |> Enum.at(1, 0)
        mem = rows |> Enum.map(&Enum.at(&1, 1)) |> Enum.sort(:desc) |> Enum.at(1, 0)

        if cpu > 0 and mem > 0,
          do: %{vcpus: max(ceil(cpu * 1.25), cpu + largest_cpu), memory_gb: max(ceil(mem * 1.25), mem + largest_mem)}

      _ ->
        nil
    end
  end
end
