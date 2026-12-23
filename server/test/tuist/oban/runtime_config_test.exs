defmodule Tuist.Oban.RuntimeConfigTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Accounts.Workers.DormantOperatorAccountsWorker
  alias Tuist.Accounts.Workers.UpdateAllAccountsUsageWorker
  alias Tuist.Alerts.Workers.AlertWorker
  alias Tuist.Automations.Workers.AutomationScheduler
  alias Tuist.Billing.Workers.SyncStripeMetersWorker
  alias Tuist.Environment
  alias Tuist.Kura.Reconciler, as: KuraReconciler
  alias Tuist.Kura.Workers.ArchiveInactiveInstancesWorker
  alias Tuist.Kura.Workers.ClaimSizingWorker
  alias Tuist.Marketing.Workers.CacheGlobeRefreshWorker
  alias Tuist.MCP.Events.Workers.PruneExpiredSubscriptionsWorker
  alias Tuist.Oban.RuntimeConfig
  alias Tuist.OpenGraph.Workers.DeleteExpiredImagesWorker
  alias Tuist.Ops.DailySlackReportWorker
  alias Tuist.Ops.HourlySlackReportWorker
  alias Tuist.Pulse.Workers.SyncSymptomsWorker
  alias Tuist.Registry.Swift.SyncWorker
  alias Tuist.Runners.Workers.CacheVolumeCleanupWorker
  alias Tuist.Runners.Workers.ConcurrencySizingWorker
  alias Tuist.Runners.Workers.ExpireInteractiveSessionsWorker
  alias Tuist.Runners.Workers.FlushJobTransitionEventsWorker
  alias Tuist.Runners.Workers.LostQueuedJobsWorker
  alias Tuist.Runners.Workers.PruneArchivedLogsWorker
  alias Tuist.Runners.Workers.StaleQueuedJobsWorker
  alias Tuist.Sandboxes.Workers.PruneEgressChangesWorker
  alias Tuist.Sandboxes.Workers.RetentionWorker
  alias Tuist.Slack.Workers.ReportWorker
  alias Tuist.Storage.Workers.DeleteExpiredCasCacheArtifactsWorker
  alias Tuist.Storage.Workers.DeleteExpiredGitLabCacheArtifactsWorker
  alias Tuist.Storage.Workers.DeleteExpiredGradleCacheArtifactsWorker
  alias Tuist.Storage.Workers.DeleteExpiredLegacyBuildArtifactsWorker
  alias Tuist.Storage.Workers.DeleteExpiredXcodeCacheArtifactsWorker
  alias Tuist.Storage.Workers.DeleteExpiredXcodeModuleCacheArtifactsWorker
  alias Tuist.Storage.Workers.ScheduleExpiredArtifactsWorker
  alias Tuist.Storage.Workers.SweepExpiredRunArtifactsWorker
  alias Tuist.Tests.Coverage.Workers.RetentionWorker, as: CoverageRetentionWorker
  alias Tuist.Tests.Workers.ExpireStaleTestRunsWorker
  alias Tuist.Tests.Workers.SweepPendingTestCaseRunFlakyCorrectionsWorker

  setup :verify_on_exit!

  @cache_retention_workers [
    DeleteExpiredCasCacheArtifactsWorker,
    DeleteExpiredGradleCacheArtifactsWorker,
    DeleteExpiredXcodeCacheArtifactsWorker,
    DeleteExpiredXcodeModuleCacheArtifactsWorker
  ]

  describe "peer_eligible?/1" do
    test ":web is leader-eligible" do
      assert RuntimeConfig.peer_eligible?(:web)
    end

    test "every non-web mode is leader-ineligible" do
      for mode <- Environment.modes(), mode != :web do
        refute RuntimeConfig.peer_eligible?(mode),
               "expected #{inspect(mode)} to be leader-ineligible — " <>
                 "non-web pods run as least-privilege roles that crash Oban.Met.Reporter " <>
                 "and carry empty crontabs, so a non-web leader silently halts every scheduled job"
      end
    end
  end

  describe "met_auto_start?/1" do
    test ":web starts Oban Met" do
      assert RuntimeConfig.met_auto_start?(:web)
    end

    test "every non-web mode skips Oban Met" do
      for mode <- Environment.modes(), mode != :web do
        refute RuntimeConfig.met_auto_start?(mode),
               "expected #{inspect(mode)} to skip Oban Met because non-web pods run with " <>
                 "least-privilege database roles and do not serve Oban Web metrics"
      end
    end
  end

  describe "crontab/4" do
    test "hosted archival sweeps hourly, with a configurable cadence" do
      assert {"@hourly", ArchiveInactiveInstancesWorker} in RuntimeConfig.crontab(:web, :prod, true)

      stub(Environment, :kura_archival_sweep_cron, fn -> "*/30 * * * *" end)

      assert {"*/30 * * * *", ArchiveInactiveInstancesWorker} in RuntimeConfig.crontab(:web, :prod, true)
    end

    test "empty for every non-web mode in every prod-like env, regardless of hosted state" do
      for mode <- Environment.modes(),
          mode != :web,
          env <- [:prod, :stag, :can],
          tuist_hosted? <- [true, false],
          artifact_retention_days <- [%{}, %{cache_artifacts: 30, app_previews: 30}] do
        assert RuntimeConfig.crontab(mode, env, tuist_hosted?, artifact_retention_days: artifact_retention_days) == [],
               "expected empty crontab for mode=#{inspect(mode)} env=#{inspect(env)} hosted=#{inspect(tuist_hosted?)}"
      end
    end

    test "empty for :web in non-prod-like envs, except previews" do
      for env <- [:dev, :test, :preview], tuist_hosted? <- [true, false] do
        if env == :preview do
          assert [{"* * * * *", SyncWorker}] =
                   RuntimeConfig.crontab(:web, env, tuist_hosted?, artifact_retention_days: %{cache_artifacts: 30})
        else
          assert RuntimeConfig.crontab(:web, env, tuist_hosted?, artifact_retention_days: %{cache_artifacts: 30}) == []
        end
      end
    end

    test ":web + preview only runs the Swift registry sync cron" do
      for tuist_hosted? <- [true, false] do
        assert RuntimeConfig.crontab(:web, :preview, tuist_hosted?, artifact_retention_days: %{cache_artifacts: 30}) == [
                 {"* * * * *", SyncWorker}
               ]
      end

      for mode <- Environment.modes(), mode != :web do
        assert RuntimeConfig.crontab(mode, :preview, true, artifact_retention_days: %{cache_artifacts: 30}) == []
      end
    end

    test ":web + non-preview non-prod-like envs stay empty" do
      for env <- [:dev, :test], tuist_hosted? <- [true, false] do
        assert RuntimeConfig.crontab(:web, env, tuist_hosted?, artifact_retention_days: %{cache_artifacts: 30}) == []
      end
    end

    test "volume eviction runs every five minutes independently of daily history pruning" do
      for hosted? <- [true, false] do
        crontab = RuntimeConfig.crontab(:web, :prod, hosted?)
        assert {"*/5 * * * *", CacheVolumeCleanupWorker, args: %{"action" => "evict"}} in crontab
        assert {"@daily", CacheVolumeCleanupWorker} in crontab
      end
    end

    test "automatic runner concurrency sizing only runs on hosted web instances" do
      for env <- [:prod, :stag, :can] do
        hosted = RuntimeConfig.crontab(:web, env, true)
        assert {"*/5 * * * *", ConcurrencySizingWorker} in hosted
        assert {"30 * * * *", ConcurrencySizingWorker, args: %{"mode" => "daily"}} in hosted

        refute Enum.any?(RuntimeConfig.crontab(:web, env, false), &(cron_worker(&1) == ConcurrencySizingWorker))
      end
    end

    test "the Pulse symptom mirror pulls every minute on hosted deployments only" do
      assert {"* * * * *", SyncSymptomsWorker} in RuntimeConfig.crontab(:web, :prod, true)
      refute {"* * * * *", SyncSymptomsWorker} in RuntimeConfig.crontab(:web, :prod, false)
    end

    test "sandbox archiving checks disk pressure every minute" do
      for hosted? <- [true, false] do
        assert {"* * * * *", Tuist.Sandboxes.Workers.ArchiveSandboxesWorker} in RuntimeConfig.crontab(
                 :web,
                 :prod,
                 hosted?
               )
      end
    end

    test ":web + prod-like env, self-hosted without retention configuration: shared crons only" do
      for env <- [:prod, :stag, :can] do
        workers =
          :web
          |> RuntimeConfig.crontab(env, false)
          |> Enum.map(&cron_worker/1)

        assert AutomationScheduler in workers
        assert AlertWorker in workers
        assert ReportWorker in workers
        assert ExpireStaleTestRunsWorker in workers
        assert SweepPendingTestCaseRunFlakyCorrectionsWorker in workers
        assert PruneArchivedLogsWorker in workers
        assert RetentionWorker in workers
        assert PruneEgressChangesWorker in workers
        assert PruneExpiredSubscriptionsWorker in workers
        assert CoverageRetentionWorker in workers

        refute ExpireInteractiveSessionsWorker in workers
        refute DailySlackReportWorker in workers
        refute HourlySlackReportWorker in workers
        refute CacheGlobeRefreshWorker in workers
        refute UpdateAllAccountsUsageWorker in workers
        refute DeleteExpiredImagesWorker in workers
        refute ScheduleExpiredArtifactsWorker in workers
        refute DeleteExpiredCasCacheArtifactsWorker in workers
        refute DeleteExpiredLegacyBuildArtifactsWorker in workers
        refute SweepExpiredRunArtifactsWorker in workers
        refute DeleteExpiredXcodeCacheArtifactsWorker in workers
        refute DeleteExpiredXcodeModuleCacheArtifactsWorker in workers
        refute DeleteExpiredGradleCacheArtifactsWorker in workers
        refute DeleteExpiredGitLabCacheArtifactsWorker in workers
        refute SyncStripeMetersWorker in workers
        refute KuraReconciler in workers
        refute ClaimSizingWorker in workers
        refute StaleQueuedJobsWorker in workers
        refute LostQueuedJobsWorker in workers
        refute FlushJobTransitionEventsWorker in workers
      end
    end

    test ":web + prod-like env, self-hosted: each configured family enables only its retention workers" do
      cases = [
        {%{cache_artifacts: 14},
         [
           DeleteExpiredCasCacheArtifactsWorker,
           DeleteExpiredGradleCacheArtifactsWorker,
           DeleteExpiredXcodeCacheArtifactsWorker,
           DeleteExpiredXcodeModuleCacheArtifactsWorker
         ]},
        {%{app_previews: 30}, [ScheduleExpiredArtifactsWorker]},
        {%{build_archives: 45}, [ScheduleExpiredArtifactsWorker, DeleteExpiredLegacyBuildArtifactsWorker]},
        {%{run_artifacts: 60}, [ScheduleExpiredArtifactsWorker, SweepExpiredRunArtifactsWorker]},
        {%{test_attachments: 75}, [ScheduleExpiredArtifactsWorker]},
        {%{shard_bundles: 90}, [ScheduleExpiredArtifactsWorker]}
      ]

      retention_workers = [
        ScheduleExpiredArtifactsWorker,
        DeleteExpiredCasCacheArtifactsWorker,
        DeleteExpiredGradleCacheArtifactsWorker,
        DeleteExpiredLegacyBuildArtifactsWorker,
        DeleteExpiredXcodeCacheArtifactsWorker,
        DeleteExpiredXcodeModuleCacheArtifactsWorker,
        SweepExpiredRunArtifactsWorker
      ]

      for {artifact_retention_days, expected_workers} <- cases do
        configured_workers =
          :web
          |> RuntimeConfig.crontab(:prod, false, artifact_retention_days: artifact_retention_days)
          |> Enum.map(&cron_worker/1)
          |> Enum.filter(&(&1 in retention_workers))

        assert Enum.sort(configured_workers) == Enum.sort(expected_workers)
      end
    end

    test ":web + prod-like env, self-hosted: database-backed families share one scheduler" do
      artifact_retention_days = %{
        app_previews: 30,
        build_archives: 45,
        run_artifacts: 60,
        test_attachments: 75,
        shard_bundles: 90
      }

      crontab = RuntimeConfig.crontab(:web, :prod, false, artifact_retention_days: artifact_retention_days)

      assert {"30 2 * * *", ScheduleExpiredArtifactsWorker, args: %{"self_hosted" => true}} in crontab

      assert Enum.count(crontab, &(cron_worker(&1) == ScheduleExpiredArtifactsWorker)) == 1

      assert {"0 4 * * *", DeleteExpiredLegacyBuildArtifactsWorker, args: %{"self_hosted" => true}} in crontab

      assert {"30 4 * * *", SweepExpiredRunArtifactsWorker, args: %{"self_hosted" => true}} in crontab
    end

    test ":web + prod-like env, self-hosted: cron args carry no retention window" do
      artifact_retention_days = %{app_previews: 30, build_archives: 45, cache_artifacts: 21}

      for {_schedule, _worker, opts} <-
            RuntimeConfig.crontab(:web, :prod, false, artifact_retention_days: artifact_retention_days) do
        refute Map.has_key?(opts[:args], "retention_days"),
               "self-hosted retention workers read their window from the environment on every " <>
                 "run, so a window in the job args is dead payload that shadows the real source"
      end
    end

    test ":web + prod-like env, self-hosted: cache retention configures all cache workers" do
      crontab = RuntimeConfig.crontab(:web, :prod, false, artifact_retention_days: %{cache_artifacts: 21})

      assert {"0 3 * * *", DeleteExpiredXcodeCacheArtifactsWorker, args: %{"self_hosted" => true}} in crontab
      assert {"15 3 * * *", DeleteExpiredXcodeModuleCacheArtifactsWorker, args: %{"self_hosted" => true}} in crontab
      assert {"30 3 * * *", DeleteExpiredGradleCacheArtifactsWorker, args: %{"self_hosted" => true}} in crontab
      assert {"45 3 * * *", DeleteExpiredCasCacheArtifactsWorker, args: %{"self_hosted" => true}} in crontab

      refute Enum.any?(crontab, &(cron_worker(&1) == ScheduleExpiredArtifactsWorker))
      refute Enum.any?(crontab, &(cron_worker(&1) == DeleteExpiredLegacyBuildArtifactsWorker))
      refute Enum.any?(crontab, &(cron_worker(&1) == SweepExpiredRunArtifactsWorker))
    end

    test ":web + prod-like env, Tuist-hosted and self-hosted share the cache retention schedules" do
      hosted_cache_crons =
        :web
        |> RuntimeConfig.crontab(:prod, true)
        |> Enum.filter(&(cron_worker(&1) in @cache_retention_workers))
        |> Enum.map(fn {schedule, worker} -> {schedule, worker} end)
        |> Enum.sort()

      self_hosted_cache_crons =
        :web
        |> RuntimeConfig.crontab(:prod, false, artifact_retention_days: %{cache_artifacts: 21})
        |> Enum.filter(&(cron_worker(&1) in @cache_retention_workers))
        |> Enum.map(fn {schedule, worker, _opts} -> {schedule, worker} end)
        |> Enum.sort()

      assert hosted_cache_crons == self_hosted_cache_crons
    end

    test "the hosted sign-up report runs every hour, including weekends" do
      assert {"@hourly", HourlySlackReportWorker} in RuntimeConfig.crontab(:web, :prod, true)
    end

    test "the cache globe snapshot refreshes once a minute on hosted web only" do
      assert {"* * * * *", CacheGlobeRefreshWorker} in RuntimeConfig.crontab(:web, :prod, true)
      refute CacheGlobeRefreshWorker in Enum.map(RuntimeConfig.crontab(:web, :prod, false), &cron_worker/1)
    end

    test ":web + prod-like env, Tuist-hosted: hosted-only entries plus shared crons" do
      for env <- [:prod, :stag, :can], artifact_retention_days <- [%{}, %{cache_artifacts: 21}] do
        workers =
          :web
          |> RuntimeConfig.crontab(env, true, artifact_retention_days: artifact_retention_days)
          |> Enum.map(&cron_worker/1)

        assert AutomationScheduler in workers
        assert AlertWorker in workers
        assert ReportWorker in workers
        assert ExpireStaleTestRunsWorker in workers
        assert SweepPendingTestCaseRunFlakyCorrectionsWorker in workers
        assert PruneArchivedLogsWorker in workers
        assert RetentionWorker in workers
        assert CoverageRetentionWorker in workers

        assert ExpireInteractiveSessionsWorker in workers
        assert DailySlackReportWorker in workers
        assert HourlySlackReportWorker in workers
        assert CacheGlobeRefreshWorker in workers
        assert UpdateAllAccountsUsageWorker in workers
        assert DeleteExpiredImagesWorker in workers
        assert ScheduleExpiredArtifactsWorker in workers
        assert DeleteExpiredCasCacheArtifactsWorker in workers
        assert DeleteExpiredLegacyBuildArtifactsWorker in workers
        assert SweepExpiredRunArtifactsWorker in workers
        assert DeleteExpiredXcodeCacheArtifactsWorker in workers
        assert DeleteExpiredXcodeModuleCacheArtifactsWorker in workers
        assert DeleteExpiredGradleCacheArtifactsWorker in workers
        assert DeleteExpiredGitLabCacheArtifactsWorker in workers
        assert SyncStripeMetersWorker in workers
        assert KuraReconciler in workers
        assert ClaimSizingWorker in workers
        assert StaleQueuedJobsWorker in workers
        assert LostQueuedJobsWorker in workers
        assert FlushJobTransitionEventsWorker in workers
      end
    end

    test "GitLab cache retention runs only where runners do" do
      every_family = %{
        cache_artifacts: 14,
        app_previews: 30,
        build_archives: 30,
        run_artifacts: 30,
        test_attachments: 30,
        shard_bundles: 30
      }

      for env <- [:prod, :stag, :can] do
        assert {"15 4 * * *", DeleteExpiredGitLabCacheArtifactsWorker} in RuntimeConfig.crontab(:web, env, true)

        self_hosted = RuntimeConfig.crontab(:web, env, false, artifact_retention_days: every_family)
        refute Enum.any?(self_hosted, &(cron_worker(&1) == DeleteExpiredGitLabCacheArtifactsWorker))
      end
    end

    test "retires dormant operator accounts only on Tuist-hosted deployments" do
      for env <- [:prod, :stag, :can] do
        hosted = :web |> RuntimeConfig.crontab(env, true) |> Enum.map(&cron_worker/1)
        self_hosted = :web |> RuntimeConfig.crontab(env, false) |> Enum.map(&cron_worker/1)

        assert DormantOperatorAccountsWorker in hosted

        # The sweep keys off the operator email domain, which only identifies
        # Tuist's own workforce. On a self-hosted install that domain belongs to
        # someone else, so running it there would disable a customer's staff.
        refute DormantOperatorAccountsWorker in self_hosted
      end
    end

    test "omits registry sync without removing other crons when sync is disabled" do
      for env <- [:prod, :stag, :can] do
        workers =
          :web
          |> RuntimeConfig.crontab(env, true, swift_registry_sync_enabled?: false)
          |> Enum.map(&cron_worker/1)

        refute SyncWorker in workers
        assert AutomationScheduler in workers
        assert UpdateAllAccountsUsageWorker in workers
      end

      assert RuntimeConfig.crontab(:web, :preview, true, swift_registry_sync_enabled?: false) == []
    end
  end

  defp cron_worker({_schedule, worker}), do: worker
  defp cron_worker({_schedule, worker, _opts}), do: worker
end
