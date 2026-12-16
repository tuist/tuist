defmodule Atlas.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  alias Atlas.Accounts.HandleRegistry
  alias Atlas.Agents.Sessions.TelemetryHandler
  alias Atlas.Automations.JavaScript
  alias Atlas.Automations.Notifier, as: AutomationNotifier
  alias Atlas.Demo
  alias Atlas.Engineering.Errors.DropAlerter
  alias Atlas.Engineering.Errors.Event.Buffer
  alias Atlas.Engineering.Errors.IssueAccountCoalescer
  alias Atlas.Engineering.Errors.IssueCoalescer
  alias Atlas.Engineering.Errors.KeyTouches
  alias Atlas.Engineering.Errors.SelfMonitor
  alias Atlas.HTTP
  alias Atlas.Integrations.GitHubAppBootstrap
  alias Atlas.Orbit.Checkpoints
  alias Atlas.Orbit.Progress
  alias Atlas.Presence.Notifier
  alias Atlas.Push.Credentials
  alias Guardian.DB.Sweeper

  @impl true
  def start(_type, _args) do
    attach_sentry_logger()
    TelemetryHandler.attach()
    Checkpoints.attach()
    Progress.attach()
    Atlas.Automations.TelemetryHandler.attach()
    HTTP.configure_req_defaults()

    :ok = Application.ensure_started(:logger)

    opts = [strategy: :one_for_one, name: Atlas.Supervisor]
    Supervisor.start_link(children(), opts)
  end

  def children do
    if Demo.enabled?() do
      # Deliberately omit Finch: accidental Req calls must fail closed as well
      # as being blocked by the deployment's egress policy.
      [
        AtlasWeb.Telemetry,
        Atlas.Vault,
        {Atlas.Repo, Demo.repo_options()},
        {Phoenix.PubSub, name: Atlas.PubSub},
        Demo.DatasetCheck,
        AtlasWeb.Endpoint
      ]
    else
      standard_children()
    end
  end

  defp standard_children do
    [
      AtlasWeb.Telemetry,
      Atlas.Vault,
      Atlas.Repo,
      HTTP.finch_child_spec(),
      Credentials,
      {DNSCluster, query: Application.get_env(:atlas, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Atlas.PubSub},
      HandleRegistry,
      GitHubAppBootstrap
    ] ++
      automation_children() ++
      [
        {Oban, Application.fetch_env!(:atlas, Oban)},
        AutomationNotifier,
        Notifier,
        Atlas.Orbit.Notifier,
        {Task.Supervisor, name: Atlas.TaskSupervisor},
        Sweeper
      ] ++
      clickhouse_children() ++
      Atlas.Browser.children() ++
      [
        # Start to serve requests, typically the last entry
        AtlasWeb.Endpoint
      ]
  end

  defp automation_children do
    case JavaScript.child_spec() do
      nil -> []
      spec -> [spec]
    end
  end

  # ClickHouse-backed Engineering.Errors pipeline. Gated on
  # `:clickhouse_enabled` so Atlas boots without ClickHouse in dev/test.
  defp clickhouse_children do
    if Application.get_env(:atlas, :clickhouse_enabled) do
      [
        Atlas.ClickHouseRepo,
        Atlas.IngestRepo,
        Supervisor.child_spec(Buffer,
          id: Buffer
        ),
        DropAlerter,
        IssueCoalescer,
        IssueAccountCoalescer,
        KeyTouches,
        Supervisor.child_spec({Task, &SelfMonitor.install/0}, id: SelfMonitor)
      ]
    else
      []
    end
  end

  # Forwards crashes and error-level log messages to Sentry, so the Pulse
  # copy is not limited to crashes. The rate limit covers both, since an
  # outage can log an error per pool worker. When the sender queue backs up
  # (Pulse down), events are dropped rather than sent synchronously from the
  # logging process, which would block it through Sentry's retries. Bandit
  # and Cowboy are excluded: their logs are scanner noise or plug crashes
  # Sentry.PlugCapture already reports. Only attached when a DSN is
  # configured so dev/test boots stay quiet.
  defp attach_sentry_logger do
    if Application.get_env(:sentry, :dsn) do
      :logger.add_handler(:sentry_handler, Sentry.LoggerHandler, %{
        config: %{
          metadata: [:file, :line],
          capture_log_messages: true,
          level: :error,
          excluded_domains: [:cowboy, :bandit],
          rate_limiting: [max_events: 10, interval: 1_000],
          sync_threshold: nil,
          discard_threshold: 100
        }
      })
    end
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    AtlasWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
