defmodule Tuist.Application do
  @moduledoc false

  use Application
  use Boundary, top_level?: true, deps: [Tuist, TuistWeb]

  alias Tuist.Application.CertificateTrust
  alias Tuist.Application.EndpointDrainer
  alias Tuist.Application.FinchPools
  alias Tuist.Application.RuntimeChildren
  alias Tuist.Builds.Build
  alias Tuist.Builds.BuildFile
  alias Tuist.Builds.BuildIssue
  alias Tuist.Builds.BuildMachineMetric
  alias Tuist.Builds.BuildTarget
  alias Tuist.Builds.CacheableTask
  alias Tuist.Builds.CASOutput
  alias Tuist.Cache.CASEvent
  alias Tuist.CommandEvents
  alias Tuist.DBConnection.TelemetryListener
  alias Tuist.Docs.ContentFileWatcher
  alias Tuist.Docs.NimblePublisher.Cache
  alias Tuist.Environment
  alias Tuist.Gradle
  alias Tuist.Gradle.ArtifactTransform
  alias Tuist.Gradle.Build.Buffer
  alias Tuist.Gradle.ConfigurationOperation
  alias Tuist.Kura
  alias Tuist.Marketing.Attribution.AgentRead, as: MarketingAgentRead
  alias Tuist.Marketing.Attribution.Conversion, as: MarketingConversion
  alias Tuist.Marketing.Attribution.Landing, as: MarketingLanding
  alias Tuist.Marketing.Attribution.Pageview, as: MarketingPageview
  alias Tuist.RemoteExecution.Action, as: RemoteExecutionAction
  alias Tuist.RemoteExecution.UsageEvent, as: RemoteExecutionUsageEvent
  alias Tuist.Sandboxes.Commands, as: SandboxCommands
  alias Tuist.Sandboxes.SandboxEgressEvent
  alias Tuist.Sandboxes.SandboxEvent
  alias Tuist.Sandboxes.SimulatorCreate
  alias Tuist.Sandboxes.SimulatorRestore
  alias Tuist.Sandboxes.UsageEvent, as: SandboxUsageEvent
  alias Tuist.Telemetry.QueryErrorContext
  alias Tuist.Tests.CrashReport
  alias Tuist.Tests.Test
  alias Tuist.Tests.TestCase
  alias Tuist.Tests.TestCaseEvent
  alias Tuist.Tests.TestCaseFailure
  alias Tuist.Tests.TestCaseRunArgument
  alias Tuist.Tests.TestCaseRunAttachment
  alias Tuist.Tests.TestCaseRunRepetition
  alias Tuist.Tests.TestModuleRun
  alias Tuist.Tests.TestRunDestination
  alias Tuist.Tests.TestRunError
  alias Tuist.Tests.TestRunStressCandidate
  alias Tuist.Tests.TestSuiteRun
  alias Tuist.Webhooks.DeliveryAttempt
  alias Tuist.Xcode.XcodeGraph
  alias Tuist.Xcode.XcodeProject
  alias Tuist.Xcode.XcodeTarget
  alias TuistCommon.HTTP.TransportLogger

  require Logger

  @impl true
  def start(_type, _args) do
    CertificateTrust.configure!(Environment.mode(), :os.type())
    Logger.info("Starting Tuist version #{Environment.version()}")
    Tuist.RuntimeOverrides.log_active()

    load_secrets_in_application()
    if Environment.web?() and Environment.tuist_hosted?(), do: Tuist.Authentication.SignupDomains.load!()
    start_telemetry()
    start_sentry_logger()
    start_loki_logger()

    application =
      Supervisor.start_link(get_children(), strategy: :one_for_one, name: Tuist.Supervisor)

    Logger.info("Tuist application started")

    Tuist.License.assert_valid!()

    application
  end

  @impl true
  def prep_stop(state) do
    Tuist.Draining.start()
    EndpointDrainer.drain(TuistWeb.Endpoint)
    state
  end

  defp load_secrets_in_application do
    Environment.put_application_secrets(Environment.decrypt_secrets())
  end

  defp start_telemetry do
    Tuist.Observability.attach_oban()
    Oban.Telemetry.attach_default_logger(events: [:notifier, :peer, :plugin, :queue, :stager])
    TuistCommon.ObanLogger.attach()
    TuistCommon.ObanTelemetry.attach()
    TransportLogger.attach(:tuist)
    QueryErrorContext.attach()
    SandboxCommands.attach_query_timing()
    Tuist.Repo.PromExPlugin.attach()
    Tuist.ClickHouseRepo.PromExPlugin.attach()

    if Application.get_env(:opentelemetry, :traces_exporter) != :none do
      OpentelemetryLoggerMetadata.setup()
      OpentelemetryBandit.setup()
      OpentelemetryPhoenix.setup(adapter: :bandit)
      OpentelemetryFinch.setup()
      OpentelemetryBroadway.setup()
      ecto_skip_metrics = [additional_span_attributes: %{:"metrics.skip" => true}]
      OpentelemetryEcto.setup([event_prefix: [:tuist, :repo]] ++ ecto_skip_metrics)
      OpentelemetryEcto.setup([event_prefix: [:tuist, :ingest_repo]] ++ ecto_skip_metrics)
      OpentelemetryEcto.setup([event_prefix: [:tuist, :click_house_repo]] ++ ecto_skip_metrics)
      OpentelemetryEcto.setup([event_prefix: [:tuist, :ops_click_house_repo]] ++ ecto_skip_metrics)

      kick_opentelemetry_exporter_after_boot()
    end
  end

  # opentelemetry_exporter starts as part of :extra_applications at release
  # boot — before the pod's ClusterIP Service DNS is guaranteed to resolve
  # (especially true just after pod start on k8s, where kube-dns can lag).
  # Its very first export attempt hits :no_endpoints and the batch processor
  # never recovers — subsequent spans are silently dropped.
  #
  # Workaround: stop + start the exporter a few seconds later, once DNS is
  # up. The fresh gRPC channel resolves the endpoint correctly and from
  # then on export works normally.
  defp kick_opentelemetry_exporter_after_boot do
    spawn_supervised_task(fn -> do_kick_opentelemetry_exporter() end)
  end

  defp do_kick_opentelemetry_exporter do
    Process.sleep(8_000)

    case Application.stop(:opentelemetry_exporter) do
      :ok ->
        case Application.start(:opentelemetry_exporter) do
          :ok ->
            Logger.info("Restarted :opentelemetry_exporter to clear boot-time :no_endpoints state")

          {:error, reason} ->
            Logger.warning("Failed to restart :opentelemetry_exporter: #{inspect(reason)}")
        end

      {:error, reason} ->
        Logger.warning("Failed to stop :opentelemetry_exporter for restart: #{inspect(reason)}")
    end
  end

  # Start a fire-and-forget task with crash-reporting wrapped around it.
  # `Task.start/1` swallows exceptions silently; wrapping the body in a
  # `try/rescue` guarantees anything that goes wrong reaches Logger (and
  # Sentry via the Sentry logger handler).
  defp spawn_supervised_task(fun) do
    # Runs once at boot, before the supervision tree exists.
    # credo:disable-for-next-line Credo.Checks.DisallowUnsupervisedProcesses
    Task.start(fn ->
      try do
        fun.()
      rescue
        e ->
          Logger.error(
            "Unhandled exception in background task: #{Exception.message(e)}\n" <>
              Exception.format_stacktrace(__STACKTRACE__)
          )
      end
    end)
  end

  defp start_sentry_logger do
    if Environment.error_tracking_enabled?() do
      :logger.add_handler(:sentry_handler, Sentry.LoggerHandler, %{
        config: %{metadata: [:file, :line]}
      })
    end
  end

  defp start_loki_logger do
    loki_url = Environment.loki_url()

    # Setting TUIST_LOKI_URL attaches an in-process log handler that
    # pushes each event to Loki directly. Attach in the background with
    # retry so a slow DNS / CNI startup doesn't fail the first attempt.
    if loki_url do
      spawn_supervised_task(fn -> attach_loki_handler_with_retry(loki_url, 0) end)
    end
  end

  # Mirrors the Kubernetes Deployment names so a Loki stream lines up with
  # the workload an operator is already looking at.
  defp loki_service_name do
    case Environment.mode() do
      :web -> "tuist-server"
      :processor -> "tuist-processor"
      :xcresult_processor -> "tuist-xcresult-processor"
      :swift_registry_sync -> "tuist-swift-registry-sync"
    end
  end

  @loki_attach_max_attempts 10
  @loki_attach_base_backoff_ms 1_000
  @loki_attach_max_backoff_ms 30_000

  defp attach_loki_handler_with_retry(loki_url, attempt) when attempt < @loki_attach_max_attempts do
    # Exponential backoff capped at @loki_attach_max_backoff_ms. Total
    # wait across 10 attempts is ~5 min, which covers the longest DNS /
    # CNI propagation delays we've seen on k8s after a fresh pod schedule.
    backoff =
      @loki_attach_base_backoff_ms
      |> Kernel.*(:math.pow(2, attempt))
      |> round()
      |> min(@loki_attach_max_backoff_ms)

    Process.sleep(backoff)

    # Call :logger.add_handler/3 directly so we can set filters + overload
    # options that LokiLoggerHandler.attach/2 doesn't expose:
    #
    #   - `filters`: drop log events whose module is inside LokiLoggerHandler
    #     itself. Its Sender emits Logger.warning on failed pushes, and those
    #     warnings would otherwise re-enter this handler, get buffered, fail
    #     to push, emit another warning, and so on. The kernel logger kills
    #     overloaded handlers (removed_failing_handler), so this amplification
    #     was disabling the handler within a few seconds of startup.
    #   - `overload_kill_enable: false`: additional guard so transient bursts
    #     (e.g., a retry storm after Alloy restarts) don't permanently kill
    #     the handler.
    handler_config = %{
      loki_url: loki_url,
      storage: :memory,
      # Identify the pod role rather than hardcoding "tuist-server". The
      # same release boots as the web tier, the build processor and the
      # xcresult processor, and filing all three under one service name
      # makes the logs unusable for exactly the pods that need them most:
      # the macOS xcresult processors, whose output is unreachable by every
      # other route (Alloy cannot tail a Tart guest, and `kubectl logs`
      # cannot resolve the Tailscale-only kubelet hostnames).
      labels: %{
        app: {:static, loki_service_name()},
        service_name: {:static, loki_service_name()},
        service_namespace: {:static, "tuist"},
        env: {:static, to_string(Environment.env())},
        level: :level
      },
      structured_metadata: [
        :trace_id,
        :span_id,
        :request_id,
        :request_kind,
        :auth_user_id,
        :auth_project_id,
        :auth_account_id,
        :auth_account_handle,
        :auth_workload_issuer,
        :auth_workload_subject,
        :auth_oidc_trust_policy_id,
        :wag_outcome,
        :wag_issuer,
        :wag_subject,
        :wag_tenant,
        :wag_jti,
        :selected_account_id,
        :selected_account_handle,
        :selected_project_id,
        :selected_project_handle,
        :feature_flags,
        :feature_flag,
        :feature_flag_enabled,
        :feature_flag_actor_type,
        :feature_flag_actor_id,
        :operator_grant_jti,
        :operator_grant_sub,
        :webhook_key_id,
        :atlas_operator_email,
        :atlas_operator_read_account_id,
        :method,
        :route,
        :request_path,
        :status,
        :reason,
        :error,
        :kind,
        :event,
        :duration_ms,
        :remote_address,
        :remote_port,
        :recv_oct,
        :send_oct,
        :req_body_bytes,
        :sandbox_id,
        :project_id,
        :waiting_project_id,
        :template,
        :action_uid,
        :action_digest,
        :invocation_id,
        :request_span_context,
        :connection_span_context
      ]
    }

    logger_config = %{
      config: handler_config,
      filters: [
        loki_self_logs: {&__MODULE__.filter_loki_self_logs/2, []}
      ],
      filter_default: :log,
      overload_kill_enable: false
    }

    case :logger.add_handler(:loki_handler, LokiLoggerHandler.Handler, logger_config) do
      :ok ->
        Logger.info("LokiLoggerHandler attached after #{attempt + 1} attempt(s)")

      {:error, reason} ->
        Logger.warning("LokiLoggerHandler attach attempt #{attempt + 1} failed: #{inspect(reason)} — retrying")

        attach_loki_handler_with_retry(loki_url, attempt + 1)
    end
  end

  defp attach_loki_handler_with_retry(_loki_url, _attempt) do
    Logger.error("LokiLoggerHandler attach gave up after #{@loki_attach_max_attempts} attempts")
  end

  # :logger filter callback. Drops log events that originated inside
  # LokiLoggerHandler itself — prevents a feedback loop where failed-push
  # warnings get buffered and retried, amplifying the queue until the kernel
  # kills the handler. Must be a public function for :logger to resolve it.
  @doc false
  def filter_loki_self_logs(log_event, _extra) do
    case log_event do
      %{meta: %{mfa: {module, _function, _arity}}} ->
        mod_str = Atom.to_string(module)

        if String.starts_with?(mod_str, "Elixir.LokiLoggerHandler") do
          :stop
        else
          :ignore
        end

      _ ->
        :ignore
    end
  end

  defp get_children do
    # Workers need endpoint configuration during startup and shutdown. prep_stop/1
    # drains incoming traffic before Oban stops, without removing that configuration.
    # Last, so it starts once Oban is up and stops first on shutdown.
    children =
      RuntimeChildren.cluster(Application.get_env(:libcluster, :topologies, [])) ++
        [
          {DBConnection.TelemetryListener, name: TelemetryListener},
          {Tuist.Repo, connection_listeners: {[TelemetryListener], :postgres}},
          {Tuist.ClickHouseRepo, connection_listeners: {[TelemetryListener], :clickhouse_read}},
          {Tuist.IngestRepo, connection_listeners: {[TelemetryListener], :clickhouse_write}},
          Supervisor.child_spec(CommandEvents.Event.Buffer, id: CommandEvents.Event.Buffer),
          Supervisor.child_spec(Build.Buffer, id: Build.Buffer),
          Supervisor.child_spec(Tuist.Bazel.Action.Buffer, id: Tuist.Bazel.Action.Buffer),
          Supervisor.child_spec(BuildFile.Buffer, id: BuildFile.Buffer),
          Supervisor.child_spec(BuildIssue.Buffer, id: BuildIssue.Buffer),
          Supervisor.child_spec(BuildMachineMetric.Buffer, id: BuildMachineMetric.Buffer),
          Supervisor.child_spec(BuildTarget.Buffer, id: BuildTarget.Buffer),
          Supervisor.child_spec(CacheableTask.Buffer, id: CacheableTask.Buffer),
          Supervisor.child_spec(Tuist.BuildEntities.Observation.Buffer, id: Tuist.BuildEntities.Observation.Buffer),
          Supervisor.child_spec(CASOutput.Buffer, id: CASOutput.Buffer),
          Supervisor.child_spec(CommandEvents.ModuleCacheOutput.Buffer, id: CommandEvents.ModuleCacheOutput.Buffer),
          Supervisor.child_spec(XcodeGraph.Buffer, id: XcodeGraph.Buffer),
          Supervisor.child_spec(XcodeProject.Buffer, id: XcodeProject.Buffer),
          Supervisor.child_spec(XcodeTarget.Buffer, id: XcodeTarget.Buffer),
          Supervisor.child_spec(Buffer, id: Buffer),
          Supervisor.child_spec(Gradle.Task.Buffer, id: Gradle.Task.Buffer),
          Supervisor.child_spec(Tuist.Cargo.Build.Buffer, id: Tuist.Cargo.Build.Buffer),
          Supervisor.child_spec(Tuist.Cargo.Compilation.Buffer, id: Tuist.Cargo.Compilation.Buffer),
          Supervisor.child_spec(Tuist.Mix.Build.Buffer, id: Tuist.Mix.Build.Buffer),
          Supervisor.child_spec(Tuist.Mix.Diagnostic.Buffer, id: Tuist.Mix.Diagnostic.Buffer),
          Supervisor.child_spec(Tuist.Mix.CompiledFile.Buffer, id: Tuist.Mix.CompiledFile.Buffer),
          Supervisor.child_spec(Tuist.Mix.Step.Buffer, id: Tuist.Mix.Step.Buffer),
          Supervisor.child_spec(Tuist.Mix.CacheEvent.Buffer, id: Tuist.Mix.CacheEvent.Buffer),
          Supervisor.child_spec(ConfigurationOperation.Buffer, id: ConfigurationOperation.Buffer),
          Supervisor.child_spec(ArtifactTransform.Buffer, id: ArtifactTransform.Buffer),
          Supervisor.child_spec(Test.Buffer, id: Test.Buffer),
          Supervisor.child_spec(TestRunDestination.Buffer, id: TestRunDestination.Buffer),
          Supervisor.child_spec(TestRunError.Buffer, id: TestRunError.Buffer),
          Supervisor.child_spec(TestRunStressCandidate.Buffer, id: TestRunStressCandidate.Buffer),
          RuntimeChildren.test_case_run_buffer(Environment.tuist_hosted?()),
          Supervisor.child_spec(TestModuleRun.Buffer, id: TestModuleRun.Buffer),
          Supervisor.child_spec(TestSuiteRun.Buffer, id: TestSuiteRun.Buffer),
          Supervisor.child_spec(TestCase.Buffer, id: TestCase.Buffer),
          Supervisor.child_spec(TestCaseFailure.Buffer, id: TestCaseFailure.Buffer),
          Supervisor.child_spec(TestCaseRunRepetition.Buffer, id: TestCaseRunRepetition.Buffer),
          Supervisor.child_spec(TestCaseRunArgument.Buffer, id: TestCaseRunArgument.Buffer),
          Supervisor.child_spec(TestCaseRunAttachment.Buffer, id: TestCaseRunAttachment.Buffer),
          Supervisor.child_spec(CrashReport.Buffer, id: CrashReport.Buffer),
          Supervisor.child_spec(TestCaseEvent.Buffer, id: TestCaseEvent.Buffer),
          Supervisor.child_spec(CASEvent.Buffer, id: CASEvent.Buffer),
          Supervisor.child_spec(SandboxEvent.Buffer, id: SandboxEvent.Buffer),
          Supervisor.child_spec(SimulatorCreate.Buffer, id: SimulatorCreate.Buffer),
          Supervisor.child_spec(SimulatorRestore.Buffer, id: SimulatorRestore.Buffer),
          Supervisor.child_spec(SandboxEgressEvent.Buffer, id: SandboxEgressEvent.Buffer),
          # Someone may be reading it as it is printed.
          Supervisor.child_spec(
            {Tuist.Checks.LogChunk.Buffer, flush_interval_ms: Tuist.Checks.Logs.flush_interval_ms()},
            id: Tuist.Checks.LogChunk.Buffer
          ),
          Supervisor.child_spec(SandboxUsageEvent.Buffer, id: SandboxUsageEvent.Buffer),
          Supervisor.child_spec(RemoteExecutionUsageEvent.Buffer, id: RemoteExecutionUsageEvent.Buffer),
          Supervisor.child_spec(RemoteExecutionAction.Buffer, id: RemoteExecutionAction.Buffer),
          Supervisor.child_spec(DeliveryAttempt.Buffer, id: DeliveryAttempt.Buffer),
          Supervisor.child_spec(Tuist.MCP.Analytics.Event.Buffer, id: Tuist.MCP.Analytics.Event.Buffer),
          Supervisor.child_spec(MarketingLanding.Buffer, id: MarketingLanding.Buffer),
          Supervisor.child_spec(MarketingPageview.Buffer, id: MarketingPageview.Buffer),
          Supervisor.child_spec(MarketingConversion.Buffer, id: MarketingConversion.Buffer),
          Supervisor.child_spec(MarketingAgentRead.Buffer, id: MarketingAgentRead.Buffer),
          Tuist.Vault,
          {Task.Supervisor, name: Tuist.MCP.Analytics.Supervisor, max_children: 32},
          {Task.Supervisor, name: Tuist.MCP.Events.VerificationSupervisor, max_children: 100},
          {Task.Supervisor, name: Tuist.MCP.Events.DeliverySupervisor, max_children: 20},
          {Finch, name: Tuist.Finch, pools: finch_pools()},
          {Finch, name: Tuist.TransferFinch, pools: transfer_finch_pools()},
          {Cachex, [:tuist, []]},
          Supervisor.child_spec({Cachex, [:license, []]}, id: :license),
          Supervisor.child_spec({Cachex, [:display, []]}, id: :display),
          # JWKS HTTP refreshes must not block the application cache's transaction worker.
          Supervisor.child_spec({Cachex, [:entire_jwks, []]}, id: :entire_jwks),
          Tuist.OIDC.JWKSCache,
          Tuist.Authentication.TokenVerificationCache,
          Tuist.Authentication.SubjectCache,
          Tuist.OpenGraphImages,
          TuistWeb.PublicOverviewCache,
          TuistWeb.DashboardSearchController,
          Tuist.Marketing.BazelShowcase,
          {Tuist.KeyValueStore.LoadLimiter, name: Tuist.Marketing.Newsletter.TurnstileChecks, max_concurrency: 1},
          Cache,
          {Phoenix.PubSub, name: Tuist.PubSub},
          # Subscribe only after PubSub is running, not while dependencies boot.
          FunWithFlags.Supervisor,
          Tuist.Sandboxes.NodePresence,
          # Cloud simulators' helper connections, one per simulator in the
          # cluster, registered with :global.
          {DynamicSupervisor, name: Tuist.Sandboxes.SimulatorHelper.Supervisor, strategy: :one_for_one},
          Tuist.KeyValueStore.Invalidator,
          {Tuist.RateLimit.InMemory, [clean_period: to_timeout(hour: 1)]},
          {Tuist.API.Pipeline, []},
          Tuist.Kura.Demand,
          Tuist.Kura.Origins,
          {Tuist.Kura.Usage, []},
          TuistCommon.GitHub.RateLimit,
          TuistWeb.Telemetry
        ] ++
        ops_clickhouse_children() ++
        open_graph_image_children() ++
        RuntimeChildren.guardian_db_sweeper(Environment.mode()) ++
        dev_content_children() ++
        redis_children() ++
        [
          Tuist.Draining,
          # Names what fills the memory before the kubelet kills the pod for it.
          Tuist.MemoryWatch,
          TuistWeb.TrustedProxies,
          TuistWeb.LargeBodyLimiter,
          TuistWeb.BodyDiskLimiter,
          TuistWeb.Endpoint,
          {Oban, Application.fetch_env!(:tuist, Oban)}
        ] ++
        if(Environment.test?(), do: [], else: RuntimeChildren.oban_met(Environment.mode())) ++
        [
          # After Oban, so they stop before it: their work enqueues jobs.
          # prep_stop/1 has already drained requests, so a rollout still
          # waits for the work those requests left (`Sandboxes.Commands`).
          # Tasks start before the schedulers so they stop after them: a
          # scheduler stopping mid-rollout still starts and awaits its tasks.
          {Task.Supervisor, name: Tuist.Tasks.Supervisor},
          {Task.Supervisor, name: Tuist.RemoteExecution.Tasks},
          {Task.Supervisor, name: Tuist.Sandboxes.Tasks},
          {DynamicSupervisor, name: Tuist.RemoteExecution.Schedulers, strategy: :one_for_one}
        ] ++
        once_events_grpc_children() ++
        RuntimeChildren.readiness_server(Environment.mode()) ++
        if(Environment.test?(),
          do: [],
          else: RuntimeChildren.xcresult_temp_dirs(Environment.mode(), Environment.delegate_process_xcresult?())
        )

    children
    |> Kernel.++(
      if Environment.dev_use_remote_storage?() do
        []
      else
        %{port: minio_port, scheme: minio_scheme} = URI.parse(Environment.s3_endpoint())
        port = minio_port || 9095
        console_port = Environment.minio_console_port()

        {minio_path, 0} = System.cmd("mise", ["which", "minio"])

        minio_path = String.trim(minio_path)

        [
          {MinioServer,
           name: :minio_dev,
           port: port,
           scheme: minio_scheme,
           region: Environment.s3_region(),
           access_key_id: Environment.s3_access_key_id(),
           secret_access_key: Environment.s3_secret_access_key(),
           minio_executable: minio_path,
           console_address: ":#{console_port}"},
          Tuist.MinioBucketCreator
        ]
      end
    )
    |> Kernel.++(kura_children())
    |> Kernel.++(sandboxes_children())
    |> Kernel.++(shard_storage_children())
    # Marketing.Stats polls ClickHouse on init. Skip it in test (tables
    # may not exist) and dev (noisy debug logs every 5 s), and outside web
    # mode — see `RuntimeChildren.marketing_stats/1`.
    |> Kernel.++(
      if Environment.test?() or Environment.dev?(),
        do: [],
        else: RuntimeChildren.marketing_stats(Environment.mode())
    )
  end

  defp redis_children do
    if Environment.redis_url() do
      [
        {Redix, redis_opts()},
        {Tuist.RateLimit.PersistentFixedWindow, redis_opts()},
        {Tuist.RateLimit.PersistentTokenBucket, redis_opts()}
      ]
    else
      []
    end
  end

  defp ops_clickhouse_children do
    config = Application.get_env(:tuist, Tuist.OpsClickHouseRepo, [])

    if Environment.web?() and (config[:url] || config[:hostname]) do
      [
        {Tuist.OpsClickHouseRepo, connection_listeners: {[TelemetryListener], :ops_clickhouse_read}}
      ]
    else
      []
    end
  end

  # Runtime Open Graph image rendering (headless-browser pool + its task
  # supervisor) backs the marketing/docs site, which only the hosted service
  # serves. The pool eagerly warms Chrome instances that each hold a temporary
  # user-data directory, so it is started only when hosted, and only in web
  # mode. See `RuntimeChildren.open_graph_image_renderer/1`. Everywhere else
  # render/2 falls back to libvips.
  #
  # Test is excluded on top of those gates: `mise.toml` exports TUIST_HOSTED=1
  # for the whole repo, so the suite would otherwise start the pool on CI
  # runners that have no Chrome and hit the retry loop documented in
  # `RuntimeChildren.open_graph_image_renderer/1`. The suite never needs it —
  # `Tuist.OpenGraphImageRenderer` is stubbed through Mimic wherever a test
  # exercises Open Graph rendering.
  defp open_graph_image_children do
    if Environment.tuist_hosted?() and not Environment.test?() do
      RuntimeChildren.open_graph_image_renderer(Environment.mode())
    else
      []
    end
  end

  defp dev_content_children do
    if Environment.dev?() do
      docs_dirs = [
        Path.expand("../../priv/docs", __DIR__),
        Path.expand("../../../examples/xcode", __DIR__)
      ]

      marketing_dirs = [
        Path.expand("../../priv/marketing", __DIR__)
      ]

      [
        Supervisor.child_spec(
          {Tuist.ContentFileWatcher, name: ContentFileWatcher, dirs: docs_dirs, extensions: [".md"], cache: Cache},
          id: ContentFileWatcher
        ),
        Tuist.Marketing.NimblePublisher.Cache,
        Supervisor.child_spec(
          {Tuist.ContentFileWatcher,
           name: Tuist.Marketing.ContentFileWatcher,
           dirs: marketing_dirs,
           extensions: [".md", ".yml"],
           cache: Tuist.Marketing.NimblePublisher.Cache},
          id: Tuist.Marketing.ContentFileWatcher
        )
      ]
    else
      []
    end
  end

  # Reconciles Kura deployments stranded in `:running` after a crash or
  # rolling deploy. Mirrors the gate on the `Tuist.Kura.Reconciler` cron
  # in `Tuist.Oban.RuntimeConfig.crontab/3`: web mode, prod-like env,
  # Tuist-hosted. Anywhere else (dev, test, self-hosted, non-web pods)
  # Kura is not provisioned and the reconciler has nothing to do.
  defp kura_children do
    if Environment.web?() and Environment.env() in [:prod, :stag, :can] and Environment.tuist_hosted?() do
      [
        Supervisor.child_spec(
          {Task, &Kura.enqueue_reconcile_orphaned_deployments/0},
          id: Kura.Reconciler
        )
      ]
    else
      []
    end
  end

  # Every web pod runs the manager; the pollers it starts are cluster
  # singletons (`:global`), so the fleet polls each environment once.
  # Tests drive the poller and manager directly.
  defp sandboxes_children do
    if Environment.web?() and not Environment.test?() do
      [Tuist.Sandboxes.Anthropic.Supervisor, Tuist.Sandboxes.Gemini.Supervisor]
    else
      []
    end
  end

  # Probes the shard stores' in-cluster TLS endpoints; see Tuist.Shards.PrivateTLS.
  defp shard_storage_children do
    if Environment.web?() and not Environment.test?() do
      [Tuist.Shards.PrivateTLS]
    else
      []
    end
  end

  defp finch_pools do
    if Environment.test?() do
      %{:default => [size: 10]}
    else
      {object_storage_endpoint, object_storage_pool_opts} =
        TuistCommon.FinchPools.s3_pool(
          endpoint: object_storage_endpoint(),
          size: Environment.s3_pool_size(),
          count: Environment.s3_pool_count(),
          protocols: Environment.s3_protocols(),
          use_ipv6: Environment.use_ipv6?() in ~w(true 1),
          ca_cert_pem: Environment.s3_ca_cert_pem()
        )

      base_pools =
        %{
          # Accounts with custom S3 storage talk to origins without a named
          # pool, so the fallback pool must handle primary-storage-level load.
          :default => [
            size:
              FinchPools.default_pool_size(
                Application.fetch_env!(:tuist, Oban)[:queues],
                Environment.s3_pool_size()
              ),
            count: Environment.s3_pool_count(),
            start_pool_metrics?: true
          ],
          "https://api.github.com" => [
            conn_opts: [
              log: true,
              protocols: [:http2, :http1],
              transport_opts: [
                inet6: Environment.use_ipv6?() in ~w(true 1),
                cacertfile: CAStore.file_path(),
                verify: :verify_peer
              ]
            ],
            size: 10,
            count: 2,
            protocols: [:http2, :http1],
            start_pool_metrics?: true
          ],
          object_storage_endpoint => object_storage_pool_opts,
          # APNs only speaks HTTP/2; both providers multiplex requests on one connection.
          "https://api.push.apple.com" => apns_pool_opts(),
          "https://api.sandbox.push.apple.com" => apns_pool_opts(),
          "https://fcm.googleapis.com" => apns_pool_opts(),
          "https://marketing.tuist.dev" => [
            conn_opts: [
              log: true,
              protocols: [:http2, :http1],
              transport_opts: [
                inet6: Environment.use_ipv6?() in ~w(true 1),
                cacertfile: CAStore.file_path(),
                verify: :verify_peer
              ]
            ],
            size: 10,
            count: 1,
            protocols: [:http2, :http1],
            start_pool_metrics?: true
          ]
        }
        |> Enum.reject(fn {key, _value} -> is_nil(key) end)
        |> Map.new()

      additional_pools =
        Map.new(Environment.additional_finch_pools(), fn {endpoint, config} ->
          {endpoint, build_additional_pool_opts(config)}
        end)

      Map.merge(base_pools, additional_pools)
    end
  end

  # `Tuist.Storage.upload/3` streams objects of up to gigabytes, such as sandbox
  # archives copied to account storage, as parts of up to 32 MiB. A TLS
  # connection's sender process keeps the last parts it encrypted until its
  # next garbage collection, which a sender that goes on sending only small
  # requests, or none, does not reach. Spread over `Tuist.Finch`'s busy
  # pools, one archive copy left up to 64 MiB in each connection it touched,
  # 1.7 to 3 GiB in all, and OOM-killed servers at their 4 GiB limit
  # (production, December 2026). Here parts share no connection with other
  # traffic, and a connection collects them by hibernating once idle for a
  # second.
  defp transfer_finch_pools do
    Map.new(finch_pools(), fn {origin, opts} ->
      conn_opts = Keyword.get(opts, :conn_opts, [])
      transport_opts = Keyword.get(conn_opts, :transport_opts, [])

      {origin,
       Keyword.merge(opts,
         size: 32,
         count: 1,
         conn_opts: Keyword.put(conn_opts, :transport_opts, Keyword.put(transport_opts, :hibernate_after, 1_000))
       )}
    end)
  end

  defp apns_pool_opts do
    [
      conn_opts: [
        log: true,
        transport_opts: [
          inet6: Environment.use_ipv6?() in ~w(true 1),
          cacertfile: CAStore.file_path(),
          verify: :verify_peer
        ]
      ],
      count: 1,
      protocols: [:http2],
      start_pool_metrics?: true
    ]
  end

  defp object_storage_endpoint do
    case Environment.object_storage_provider() do
      :azure_blob -> Environment.azure_blob_endpoint()
      :s3 -> Environment.s3_endpoint()
    end
  end

  defp build_additional_pool_opts(config) when is_map(config) do
    size = Map.get(config, "size", 100)
    count = Map.get(config, "count", System.schedulers_online())

    [
      conn_opts: [
        log: true,
        protocols: [:http1],
        transport_opts: [
          inet6: Environment.use_ipv6?() in ~w(true 1),
          cacertfile: CAStore.file_path(),
          verify: :verify_peer
        ]
      ],
      size: size,
      count: count,
      protocols: [:http1],
      start_pool_metrics?: true
    ]
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    TuistWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  # gRPC listener for `once.events.v1`. Off by default (mode = env), on
  # when `TUIST_ONCE_EVENTS_GRPC=on`. The port defaults to 4001 so it does
  # not collide with the Phoenix endpoint on 4000.
  defp once_events_grpc_children do
    if String.downcase(System.get_env("TUIST_ONCE_EVENTS_GRPC") || "off") == "on" do
      port =
        "TUIST_ONCE_EVENTS_GRPC_PORT"
        |> System.get_env()
        |> case do
          nil -> 4001
          "" -> 4001
          value -> String.to_integer(value)
        end

      [{GRPC.Server.Supervisor, Tuist.OnceEvents.GRPCEndpoint.server_options(port)}]
    else
      []
    end
  end

  def redis_opts do
    %URI{} = parsed_url = URI.parse(Environment.redis_url())

    socket_opts =
      if Environment.use_ipv6?() in ~w(true 1),
        do: [:inet6, {:keepalive, true}],
        else: [{:keepalive, true}]

    # `rediss://` connects over TLS. Redix verifies the peer and its hostname
    # by default; a private CA replaces its CAStore bundle.
    tls? = parsed_url.scheme == "rediss"

    socket_opts =
      case {tls?, Environment.redis_ca_cert_file()} do
        {true, ca_cert_file} when is_binary(ca_cert_file) -> socket_opts ++ [cacertfile: ca_cert_file]
        _ -> socket_opts
      end

    opts = [
      name: Environment.redis_conn_name(),
      host: parsed_url.host,
      port: parsed_url.port,
      sync_connect: false,
      ssl: tls?,
      socket_opts: socket_opts
    ]

    case parsed_url.userinfo do
      nil ->
        opts

      userinfo ->
        auth_opts =
          case String.split(userinfo, ":", parts: 2) do
            [username] -> [username: username]
            [username, password] -> [username: username, password: password]
            _ -> []
          end

        Keyword.merge(opts, auth_opts)
    end
  end
end
