defmodule Tuist.Oban.RuntimeConfig do
  @moduledoc """
  Pure functions deriving Oban runtime config from pod role, deploy env,
  the `tuist_hosted?` flag, registry sync ownership, and self-hosted
  artifact-retention settings.

  Lifted out of `config/runtime.exs` so they can be unit-tested against
  every value of `Tuist.Environment.modes/0`. Without this, a future
  denylist regression — like the one where the `:xcresult_processor` role
  shipped leader-eligible with an empty crontab and silently halted every
  cron job — would only surface when the next non-web role rolled out and
  an incident reproduced. The accompanying test asserts every non-web
  mode returned by `Tuist.Environment.modes/0` is leader-ineligible and
  has an empty crontab, so the gate stays an allowlist by construction.
  """

  alias Tuist.Bazel.Workers.DeleteExpiredTestIngestionRecordsWorker
  alias Tuist.MCP.Events.Workers.PruneExpiredSubscriptionsWorker
  alias Tuist.MCP.Events.Workers.PruneJobKeysWorker
  alias Tuist.OpenGraph.Workers.DeleteExpiredImagesWorker
  alias Tuist.Registry.Swift.SyncWorker
  alias Tuist.Runners.Workers.CacheVolumeCleanupWorker
  alias Tuist.Runners.Workers.ConcurrencySizingWorker
  alias Tuist.Storage.Workers.DeleteExpiredCasCacheArtifactsWorker
  alias Tuist.Storage.Workers.DeleteExpiredGitLabCacheArtifactsWorker
  alias Tuist.Storage.Workers.DeleteExpiredGradleCacheArtifactsWorker
  alias Tuist.Storage.Workers.DeleteExpiredLegacyBuildArtifactsWorker
  alias Tuist.Storage.Workers.DeleteExpiredXcodeCacheArtifactsWorker
  alias Tuist.Storage.Workers.DeleteExpiredXcodeModuleCacheArtifactsWorker
  alias Tuist.Storage.Workers.ScheduleExpiredArtifactsWorker
  alias Tuist.Storage.Workers.SweepExpiredRunArtifactsWorker

  @shared_crons [
    {"* * * * *", Tuist.RemoteExecution.MaintenanceWorker},
    {"@hourly", Tuist.Slack.Workers.ReportWorker},
    {"15 * * * *", Tuist.Slack.Workers.TokenRotationWorker},
    {"*/10 * * * *", Tuist.Alerts.Workers.AlertWorker},
    {"@hourly", Tuist.Tests.Workers.ExpireStaleTestRunsWorker},
    {"17 4 * * *", Tuist.OrganizationContext.Workers.RefreshSignalsWorker},
    {"@hourly", Tuist.OnceEvents.Workers.ExpireStaleRunsWorker},
    {"*/5 * * * *", Tuist.Checks.Workers.SettleRunsWorker},
    {"* * * * *", Tuist.OnceEvents.Workers.ScanDependenciesWorker},
    {"* * * * *", Tuist.OnceEvents.Workers.DependencyFreshnessWorker},
    {"*/15 * * * *", Tuist.ReleaseIndex.SyncWorker, args: %{provider: "hex"}},
    {"*/30 * * * *", Tuist.ReleaseIndex.SyncWorker, args: %{provider: "bazel"}},
    {"*/5 * * * *", Tuist.Tests.Workers.SweepPendingTestCaseRunFlakyCorrectionsWorker},
    {"@daily", DeleteExpiredTestIngestionRecordsWorker},
    {"* * * * *", Tuist.Automations.Workers.AutomationScheduler},
    {"@hourly", Tuist.Automations.Workers.SpendWorker},
    {"@daily", Tuist.Runners.Workers.PruneArchivedLogsWorker},
    {"* * * * *", Tuist.Sandboxes.AmpReconciler},
    {"* * * * *", Tuist.Sandboxes.ClaudeCodeReconciler},
    {"* * * * *", Tuist.Sandboxes.Workers.DevinPollWorker},
    {"0 5 * * *", Tuist.Sandboxes.Workers.RetentionWorker},
    {"@hourly", Tuist.Sandboxes.Workers.DiskSnapshotRetentionWorker},
    {"20 5 * * *", Tuist.Sandboxes.Workers.PruneEgressChangesWorker},
    {"*/10 * * * *", Tuist.Sandboxes.Workers.RefreshMacSnapshotsWorker},
    {"*/10 * * * *", Tuist.Sandboxes.Workers.KeepRestoreImagesWorker},
    {"* * * * *", Tuist.Sandboxes.Workers.ArchiveSandboxesWorker},
    {"* * * * *", Tuist.Sandboxes.Workers.ExpireSandboxesWorker},
    {"* * * * *", Tuist.Sandboxes.Workers.PauseSpentSandboxesWorker},
    {"*/15 * * * *", Tuist.Sandboxes.Workers.MeterStorageWorker},
    {"* * * * *", Tuist.Sandboxes.Workers.ReapSimulatorsWorker},
    {"15 5 * * *", Tuist.Sandboxes.Workers.SimulatorArtifactsRetentionWorker},
    {"*/5 * * * *", Tuist.Sandboxes.Workers.PauseLongRunningSandboxesWorker},
    {"* * * * *", Tuist.Sandboxes.Workers.ShrinkCarveOutsWorker},
    {"* * * * *", Tuist.Sandboxes.Workers.ReleaseRemovedNodesWorker},
    {"* * * * *", Tuist.Sandboxes.Workers.RecoverStalledSnapshotBuildsWorker},
    {"10 5 * * *", Tuist.Tests.Coverage.Workers.RetentionWorker},
    {"*/10 * * * *", Tuist.Tests.Coverage.Workers.CompleteQuietCommitsWorker},
    {"*/5 * * * *", CacheVolumeCleanupWorker, args: %{"action" => "evict"}},
    {"@daily", CacheVolumeCleanupWorker},
    {"@hourly", Tuist.Runners.Workers.ActionsCacheSweepWorker},
    {"@hourly", Tuist.Runners.Workers.WorkflowRunSweepWorker},
    {"@daily", Tuist.Accounts.Workers.SSOLoginDomainRecheckWorker},
    {"@daily", PruneExpiredSubscriptionsWorker},
    {"@hourly", PruneJobKeysWorker},
    {"@hourly", Tuist.Shards.Workers.PruneRecentShardPlansWorker},
    {"*/5 * * * *", Tuist.IdempotentRequests.Workers.PruneWorker},
    {"* * * * *", Tuist.Snapshots.Workers.RecoverStalledBuildsWorker},
    {"50 3 * * *", Tuist.Snapshots.Workers.EvictRackWorker},
    {"30 4 * * *", Tuist.Push.Workers.PruneWorker}
  ]

  @swift_registry_sync_cron {"*/10 * * * *", SyncWorker}
  @preview_crons [
    {"* * * * *", SyncWorker}
  ]

  @hosted_only_crons [
    {"* * * * *", Tuist.Marketing.Workers.CacheGlobeRefreshWorker},
    {"0 10 * * 1-5", Tuist.Ops.DailySlackReportWorker},
    {"@hourly", Tuist.Ops.HourlySlackReportWorker},
    {"@daily", Tuist.Accounts.Workers.UpdateAllAccountsUsageWorker},
    {"20 4 * * *", Tuist.Accounts.Workers.DormantOperatorAccountsWorker},
    {"@daily", Tuist.Billing.Workers.SyncStripeMetersWorker},
    {"*/15 * * * *", Tuist.Runners.Workers.PrepaidUsageWorker},
    {"10 4 * * *", DeleteExpiredImagesWorker},
    {"* * * * *", Tuist.Kura.Reconciler},
    {"*/5 * * * *", Tuist.Kura.Workers.ExpiredRegistrationsWorker},
    {"*/5 * * * *", Tuist.Kura.Workers.StaleSelfHostedPeersWorker},
    {"*/10 * * * *", Tuist.Kura.Workers.ClaimSizingWorker},
    {"* * * * *", Tuist.Pulse.Workers.SyncSymptomsWorker},
    {"40 * * * *", Tuist.Kura.Workers.PlacementWorker},
    {"* * * * *", Tuist.Runners.Workers.BuildkitePollWorker},
    {"* * * * *", Tuist.Runners.Workers.BitrisePollWorker},
    {"* * * * *", Tuist.Runners.Workers.GitLabPollWorker},
    {"@hourly", Tuist.Runners.Workers.ExpireAPIJobWorker},
    {"5 * * * *", Tuist.Runners.Workers.EndDueRunnerTrialsWorker},
    {"* * * * *", Tuist.Runners.Workers.StaleClaimsWorker},
    {"* * * * *", Tuist.Runners.Workers.ImageRolloutsWorker},
    {"15 3 * * *", Tuist.Runners.Workers.WarmSimulatorsWorker},
    {"* * * * *", Tuist.Runners.Workers.MacosSandboxWarmPoolsWorker},
    {"* * * * *", Tuist.Runners.Workers.OrphanedRunnersWorker},
    {"* * * * *", Tuist.Runners.Workers.PodReconciliationWorker},
    {"* * * * *", Tuist.Runners.Workers.OrphanedStampedPodsWorker},
    {"* * * * *", Tuist.Runners.Workers.UnstartedExecutionsWorker},
    {"*/5 * * * *", ConcurrencySizingWorker},
    {"30 * * * *", ConcurrencySizingWorker, args: %{"mode" => "daily"}},
    {"*/5 * * * *", Tuist.Sandboxes.Workers.ConcurrencySizingWorker},
    {"50 * * * *", Tuist.Sandboxes.Workers.ConcurrencySizingWorker, args: %{"mode" => "daily"}},
    {"* * * * *", Tuist.Runners.Workers.ExpireInteractiveSessionsWorker},
    {"*/5 * * * *", Tuist.Runners.Workers.WebhookRedeliveryWorker},
    {"*/5 * * * *", Tuist.Runners.Workers.StaleQueuedJobsWorker},
    {"*/5 * * * *", Tuist.Runners.Workers.LostQueuedJobsWorker},
    {"* * * * *", Tuist.Runners.Workers.FlushJobTransitionEventsWorker},
    {"* * * * *", Tuist.Runners.Workers.ReplicateRunnerSessionsWorker}
  ]

  @database_artifact_retention_resource_types [
    :app_previews,
    :build_archives,
    :run_artifacts,
    :test_attachments,
    :shard_bundles
  ]

  @schedule_expired_artifacts_cron {"30 2 * * *", ScheduleExpiredArtifactsWorker}
  @legacy_build_artifact_retention_cron {"0 4 * * *", DeleteExpiredLegacyBuildArtifactsWorker}
  @run_artifact_retention_cron {"30 4 * * *", SweepExpiredRunArtifactsWorker}

  @cache_artifact_retention_crons [
    {"0 3 * * *", DeleteExpiredXcodeCacheArtifactsWorker},
    {"15 3 * * *", DeleteExpiredXcodeModuleCacheArtifactsWorker},
    {"30 3 * * *", DeleteExpiredGradleCacheArtifactsWorker},
    {"45 3 * * *", DeleteExpiredCasCacheArtifactsWorker}
  ]

  # Runners are hosted-only, so their GitLab cache archives never exist on a
  # self-hosted deployment.
  @gitlab_cache_artifact_retention_cron {"15 4 * * *", DeleteExpiredGitLabCacheArtifactsWorker}

  @hosted_artifact_retention_crons [
                                     @schedule_expired_artifacts_cron,
                                     @legacy_build_artifact_retention_cron,
                                     @run_artifact_retention_cron,
                                     @gitlab_cache_artifact_retention_cron
                                   ] ++ @cache_artifact_retention_crons

  # Self-hosted retention workers read their window from the environment on every run.
  # The environment is what decides *whether* a cron is installed at boot; the days
  # themselves are never carried in the job args.
  @self_hosted_args %{"self_hosted" => true}

  @prod_like_envs [:prod, :stag, :can]

  @doc """
  Crontab for the given pod mode, deploy env, and hosted state.

  Options:

    * `:swift_registry_sync_enabled?` (default `true`) — whether this
      deployment owns the Swift registry mirror sync.
    * `:artifact_retention_days` (default `%{}`) — self-hosted retention
      windows, keyed by resource type.

  Empty for any non-`:web` pod. On `:web` + prod-like env, returns
  project-level crons (alerts, automations, per-project Slack reports,
  sharded-test cleanup) — Tuist-hosted deployments additionally get the
  internal Slack ops reports, account-usage rollup, Stripe metered-billing
  reconciliation, dormant operator account retirement, and plan-based
  artifact retention. Self-hosted deployments
  add only the artifact-retention jobs explicitly configured by resource type.
  Preview gets only the Swift registry sync cron when registry sync is
  enabled, regardless of hosted flag, so registry previews can exercise the
  same queue path without running production housekeeping.
  """
  def crontab(mode, env, tuist_hosted?, opts \\ []) do
    swift_registry_sync_enabled? = Keyword.get(opts, :swift_registry_sync_enabled?, true)
    artifact_retention_days = Keyword.get(opts, :artifact_retention_days, %{})

    cond do
      mode == :web and env == :preview ->
        if swift_registry_sync_enabled?, do: @preview_crons, else: []

      mode == :web and env in @prod_like_envs ->
        if tuist_hosted? do
          hosted_crons =
            if swift_registry_sync_enabled? do
              @hosted_only_crons ++ [@swift_registry_sync_cron]
            else
              @hosted_only_crons
            end

          hosted_crons ++ [kura_archival_sweep_cron()] ++ @hosted_artifact_retention_crons ++ @shared_crons
        else
          self_hosted_artifact_retention_crons(artifact_retention_days) ++ @shared_crons
        end

      true ->
        []
    end
  end

  @doc """
  Whether a pod with the given mode may win the Oban peer election.

  Only `:web` may. Every other mode runs as the least-privilege
  `tuist_processor` Postgres role, which can't satisfy
  leader-only plugins. Non-`:web` pods also carry an empty crontab, so
  a non-web leader silently halts every scheduled job.
  """
  def peer_eligible?(:web), do: true
  def peer_eligible?(_), do: false

  @doc """
  Whether a pod mode runs Oban Met.

  Met is useful on the web tier for Oban Web metrics, but processor-style
  pods do not need it and run with least-privilege database roles.
  """
  def met_enabled?(mode), do: peer_eligible?(mode)

  # The archival sweep's cadence tracks the inactive window rather than being
  # fixed: a daily sweep against a one-day window would leave an instance
  # eligible for up to another day before anything looked at it. See
  # `Tuist.Environment.kura_archival_sweep_cron/0`.
  defp kura_archival_sweep_cron do
    {Tuist.Environment.kura_archival_sweep_cron(), Tuist.Kura.Workers.ArchiveInactiveInstancesWorker}
  end

  defp self_hosted_artifact_retention_crons(artifact_retention_days) do
    database_crons =
      if Enum.any?(@database_artifact_retention_resource_types, &Map.has_key?(artifact_retention_days, &1)) do
        [self_hosted_cron(@schedule_expired_artifacts_cron)]
      else
        []
      end

    legacy_build_crons =
      if Map.has_key?(artifact_retention_days, :build_archives) do
        [self_hosted_cron(@legacy_build_artifact_retention_cron)]
      else
        []
      end

    run_artifact_crons =
      if Map.has_key?(artifact_retention_days, :run_artifacts) do
        [self_hosted_cron(@run_artifact_retention_cron)]
      else
        []
      end

    cache_crons =
      if Map.has_key?(artifact_retention_days, :cache_artifacts) do
        Enum.map(@cache_artifact_retention_crons, &self_hosted_cron/1)
      else
        []
      end

    database_crons ++ legacy_build_crons ++ run_artifact_crons ++ cache_crons
  end

  defp self_hosted_cron({schedule, worker}), do: {schedule, worker, args: @self_hosted_args}
end
