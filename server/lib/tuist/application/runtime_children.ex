defmodule Tuist.Application.RuntimeChildren do
  @moduledoc """
  Pure functions deriving supervision-tree children from pod role.

  Lifted out of `Tuist.Application` so they can be unit-tested against
  every value of `Tuist.Environment.modes/0`. Mirrors the rationale in
  `Tuist.Oban.RuntimeConfig`: keep mode-specific gates expressed as
  allowlists (`mode == :web`) rather than denylists of known non-web
  modes, so a future role (`:scheduler`, `:ingest`, ...) is excluded by
  default and has to opt in.
  """

  alias Tuist.Oban.RuntimeConfig
  alias Tuist.Processor.XCResultTempDirs
  alias Tuist.Tests.TestCaseRun

  # Each test report flush fans out to many materialized views. Coalesce
  # concurrent pods' writes before they fill the fetch pool that Struo's
  # quorum inserts need. Attachment authorization still waits for the flush.
  def test_case_run_buffer(hosted?) do
    opts =
      if hosted? do
        [
          settings: [
            async_insert: 1,
            wait_for_async_insert: 1,
            async_insert_use_adaptive_busy_timeout: 0,
            async_insert_busy_timeout_ms: 750,
            async_insert_deduplicate: 1,
            deduplicate_blocks_in_dependent_materialized_views: 1
          ]
        ]
      else
        []
      end

    Supervisor.child_spec({TestCaseRun.Buffer, opts}, id: TestCaseRun.Buffer)
  end

  def cluster([]), do: []

  def cluster(topologies) do
    topologies =
      Enum.map(topologies, fn {name, options} ->
        if options[:strategy] == Cluster.Strategy.Kubernetes.DNS do
          {name, Keyword.put(options, :disconnect, {__MODULE__, :retain_cluster_node, []})}
        else
          {name, options}
        end
      end)

    [{Cluster.Supervisor, [topologies, [name: Tuist.ClusterSupervisor]]}]
  end

  @doc """
  Keeps an established connection when DNS discovery omits a peer.

  libcluster also treats a failed DNS lookup as an empty answer. Explicitly
  disconnecting those peers can trigger OTP global partition prevention on
  otherwise healthy nodes. DNS discovers connections; node shutdown and the
  BEAM failure detector remove them. This does not disable partition prevention
  or claim that a real network partition cannot disconnect other nodes.
  """
  def retain_cluster_node(_node), do: true

  @sweeper_interval_ms 60 * 60 * 1000

  @doc """
  Child spec list for `Guardian.DB.Sweeper`, gated on pod mode.

  Returns the sweeper for `:web`; empty for every other mode. Refresh
  tokens are only issued and verified by the Phoenix endpoint, and
  non-web pods connect with a DB role that lacks privileges on
  `guardian_tokens` — running the sweeper there fails every interval
  with `permission denied`.
  """
  def guardian_db_sweeper(:web), do: [{Guardian.DB.Sweeper, [interval: @sweeper_interval_ms]}]
  def guardian_db_sweeper(_), do: []

  @doc """
  Child specs for the Open Graph image renderer, gated on pod mode.

  Returns the headless-browser pool and its task supervisor for `:web`;
  empty for every other mode. The renderer is reached only through the
  `TuistWeb` Open Graph endpoints, and the non-web images run on VMs
  without Chrome installed — `Browse.Pool.init_worker/1` raises
  `:chrome_not_found` there. NimblePool catches that raise, drops the
  worker and re-sends itself `:init_worker` with no backoff, so the pool
  stays up and retries forever (measured at ~120 failures per second on
  both xcresult-processor replicas), burning CPU on hosts whose only job
  is CPU-bound xcresult parsing and flooding Sentry. In `:web` mode,
  `Tuist.OpenGraphImageRenderer.start_pool/1` checks for Chrome before
  starting the pool and returns `:ignore` when there is none.
  """
  def open_graph_image_renderer(:web) do
    [
      {Task.Supervisor, name: Tuist.OpenGraphImageRenderer.TaskSupervisor},
      Tuist.OpenGraphImageRenderer
    ]
  end

  def open_graph_image_renderer(_), do: []

  @doc """
  Child spec for the marketing stats poller, gated on pod mode.

  Returns the poller for `:web`; empty for every other mode. It polls
  ClickHouse every 5 seconds for the lightweight marketing counters and
  reads the shared cache-globe snapshot (written by a single Oban worker)
  to feed marketing LiveViews, which only the Phoenix endpoint serves.
  """
  def marketing_stats(:web), do: [Tuist.Marketing.Stats]
  def marketing_stats(_), do: []

  @doc """
  Child spec for the readiness listener, gated on pod mode.

  Returns a listener serving `Tuist.Readiness.Plug` on
  `Tuist.Readiness.port/0` for `:xcresult_processor`, whose Pod is probed by
  tart-kubelet; empty for every other mode. Cowboy rather than Bandit so the
  probe does not emit a trace span every period.
  """
  def readiness_server(:xcresult_processor) do
    [
      {Tuist.XcresultDrain, []},
      {Plug.Cowboy, scheme: :http, plug: Tuist.Readiness.Plug, options: [port: Tuist.Readiness.port(), ip: {0, 0, 0, 0}]}
    ]
  end

  def readiness_server(_), do: []

  @doc """
  Oban Met, which feeds Oban Web, on the pod modes that run it.

  Started in `Tuist.Supervisor` right after Oban instead of by oban_met's
  auto-start, so it stops before Oban. Auto-started, it outlived Oban for a
  moment on every shutdown, and a reporter check in that gap raised "No Oban
  instance named `Oban` is running".
  """
  def oban_met(mode) do
    if RuntimeConfig.met_enabled?(mode),
      do: [%{id: Oban.Met, type: :supervisor, start: {__MODULE__, :start_oban_met, []}}],
      else: []
  end

  # Reads the config once Oban is up; it doesn't exist when children are built.
  def start_oban_met, do: Oban.Met.start_link(conf: Oban.config())

  @doc """
  Child spec for the sweeper of stale xcresult extraction directories.

  Returns `Tuist.Processor.XCResultTempDirs` wherever the `process_xcresult`
  queue runs: the xcresult processor, and the web tier when it does not
  delegate that queue. Empty for every other mode.
  """
  def xcresult_temp_dirs(:xcresult_processor, _delegated?), do: [XCResultTempDirs]
  def xcresult_temp_dirs(:web, false), do: [XCResultTempDirs]
  def xcresult_temp_dirs(_mode, _delegated?), do: []
end
