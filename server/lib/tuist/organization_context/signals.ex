defmodule Tuist.OrganizationContext.Signals do
  @moduledoc """
  Daily seven-day observations for organization projects with test or Xcode activity.
  Test counts cover completed CI runs. Build counts cover completed local and CI builds.
  `uncached` counts clean Xcode 26+ builds lasting at least two minutes that reported
  zero cacheable tasks. This does not establish that a cache was disabled or missed.
  `cached` counts builds with at least one local or remote cache hit.
  """
  alias Tuist.ClickHouseRepo
  alias Tuist.Leases
  alias Tuist.OrganizationContext
  alias Tuist.Repo

  @lease "organization-context-signals"

  def refresh do
    if OrganizationContext.enabled?() do
      case Leases.with_lease(@lease, &refresh/1) do
        :busy -> :ok
        {:ok, _} -> :ok
        {:error, _} = error -> error
      end
    else
      :ok
    end
  end

  defp refresh(holder) do
    signals = recent_signals()

    # Lock the lease row through publication so a stale holder cannot replace a newer snapshot.
    Repo.transaction(fn ->
      if Leases.renew(@lease, holder, 15_000) == :lost, do: Repo.rollback(:lease_lost)
      Repo.delete_all("organization_context_signals")

      Repo.query!(
        """
        INSERT INTO organization_context_signals
          (project_id, account_id, ci_runs, flaky, slow, sharded, clean_builds, uncached, cached, refreshed_at)
        SELECT s.project_id, p.account_id, s.ci_runs, s.flaky, s.slow, s.sharded, s.clean_builds, s.uncached, s.cached, now()
        FROM jsonb_to_recordset($1::jsonb) AS s(project_id bigint, ci_runs bigint, flaky bigint, slow bigint,
                                             sharded bigint, clean_builds bigint, uncached bigint, cached bigint)
        JOIN projects p ON p.id = s.project_id
        JOIN accounts a ON a.id = p.account_id AND a.organization_id IS NOT NULL
        """,
        [signals]
      )
    end)
  end

  # Bound both partitions behind test_run_summaries (legacy insertion and shard run time).
  # Build insertion time is stable across versions, so prune it before FINAL selects by updated_at.
  defp recent_signals do
    %{rows: rows, columns: columns} =
      ClickHouseRepo.query!(
        """
        WITH now64(6) AS cutoff, cutoff - INTERVAL 7 DAY AS window_start
        SELECT project_id, sum(ci_runs) AS ci_runs, sum(flaky) AS flaky, sum(slow) AS slow, sum(sharded) AS sharded,
               sum(clean_builds) AS clean_builds, sum(uncached) AS uncached, sum(cached) AS cached
        FROM (
          SELECT project_id, count() AS ci_runs, countIf(run.1) AS flaky, countIf(run.2) AS slow,
                 countIf(run.3) AS sharded, 0 AS clean_builds, 0 AS uncached, 0 AS cached
          FROM (
            SELECT project_id, id,
                   argMax(tuple(is_flaky, status = 'success' AND isNull(shard_plan_id) AND duration >= 600000,
                                isNotNull(shard_plan_id), is_ci, status, submission_auth, ran_at),
                          tuple(inserted_at, is_flaky)) AS run
            FROM test_run_summaries
            WHERE inserted_at >= window_start - INTERVAL 1 DAY AND inserted_at < cutoff
              AND ran_at >= window_start - INTERVAL 1 DAY
            GROUP BY project_id, id
          )
          WHERE run.4 AND run.5 IN ('success', 'failure') AND run.6 IN ('', 'token')
            AND run.7 >= window_start AND run.7 < cutoff
          GROUP BY project_id
          UNION ALL
          SELECT project_id, 0, 0, 0, 0, countIf(category = 'clean'),
                 countIf(category = 'clean' AND duration >= 120000 AND cacheable_tasks_count = 0
                         AND toUInt32OrZero(extract(xcode_version, '^[0-9]+')) >= 26),
                 countIf(cacheable_task_local_hits_count > 0 OR cacheable_task_remote_hits_count > 0)
          FROM build_runs FINAL
          PREWHERE inserted_at >= window_start AND inserted_at < cutoff
          WHERE status IN ('success', 'failure') AND submission_auth IN ('', 'token')
            AND (isNull(started_at) OR (started_at >= window_start AND started_at < cutoff))
          GROUP BY project_id
        )
        GROUP BY project_id
        """,
        %{},
        timeout: 65_000,
        settings: [max_threads: 4, max_execution_time: 60, max_memory_usage: 1_000_000_000]
      )

    Enum.map(rows, &Map.new(Enum.zip(columns, &1)))
  end
end
