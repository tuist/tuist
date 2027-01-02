import Config

alias Ecto.Adapters.SQL.Sandbox

# Only in tests, remove the complexity from the password hashing algorithm
config :bcrypt_elixir, :log_rounds, 1

# Prevent ExAws.Config.AuthCache from trying to fetch credentials from AWS instance metadata
config :ex_aws,
  access_key_id: "test",
  secret_access_key: "test",
  region: "us-east-1"

# Print only warnings and errors during test
config :logger, level: :warning

config :open_api_spex, :cache_adapter, TuistTestSupport.OpenApiSpexCache

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Disable Sentry in tests
config :sentry, dsn: nil

# Oban
config :tuist, Oban, testing: :manual

config :tuist, Tuist.ClickHouseRepo,
  hostname: "localhost",
  port: 8123,
  database: "tuist_test#{System.get_env("MIX_TEST_PARTITION")}",
  default_dynamic_repo: Tuist.IngestRepo,
  # Workaround for ClickHouse lazy materialization bug with projections
  # https://github.com/ClickHouse/ClickHouse/issues/80201
  settings: [
    readonly: 1,
    max_threads: 4,
    max_memory_usage: 6 * 1024 * 1024 * 1024,
    query_plan_optimize_lazy_materialization: 0,
    session_timezone: "UTC"
  ]

config :tuist, Tuist.CommandEvents, metadata_queries_bypass_dynamic_repo: true

config :tuist, Tuist.IngestRepo,
  hostname: "localhost",
  port: 8123,
  database: "tuist_test#{System.get_env("MIX_TEST_PARTITION")}",
  flush_interval_ms: 5000,
  max_buffer_size: 100_000,
  pool: Sandbox,
  pool_size: System.schedulers_online() * 2,
  queue_target: 5000,
  queue_interval: 1000,
  # Same headroom as Tuist.Repo: on oversubscribed CI runners ClickHouse can
  # stall a single insert past the 15s default, which drops the connection and
  # its sandbox transaction, so retries cannot recover the test.
  timeout: 60_000,
  sync_writes: true,
  # Workaround for ClickHouse lazy materialization bug with projections
  # https://github.com/ClickHouse/ClickHouse/issues/80201
  # View engines reject transactions at their own boundary, but their source
  # MergeTree reads still use the sandbox transaction (including rollback).
  settings: [
    query_plan_optimize_lazy_materialization: 0,
    session_timezone: "UTC",
    throw_on_unsupported_query_inside_transaction: 0
  ]

# Same for the Kura cache-demand buffer, which is otherwise process-wide and
# would let one async test's demand be flushed inside another's transaction.
config :tuist, Tuist.Kura.Demand, write_through_repo: true

# A run's clock, tightened so a test can spend it with a handful of slow
# checks instead of the seven seconds production allows, but left wide enough
# that the check-count cap is reached long before it on a loaded machine.
config :tuist, Tuist.Kura.Workers.AwaitActivationWorker, check_interval_ms: 0, run_budget_ms: 1_500

# Configures Bamboo API Client
config :tuist, Tuist.Mailer, adapter: Bamboo.TestAdapter

config :tuist, Tuist.OpsClickHouseRepo,
  hostname: "localhost",
  port: 8123,
  database: "tuist_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool_size: 2,
  settings: [
    readonly: 1,
    max_threads: 2,
    max_memory_usage: 1024 * 1024 * 1024,
    query_plan_optimize_lazy_materialization: 0,
    session_timezone: "UTC"
  ]

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :tuist, Tuist.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "tuist_test#{System.get_env("MIX_TEST_PARTITION")}",
  parameters: [timezone: "UTC"],
  pool: Sandbox,
  pool_size: System.schedulers_online() * 2,
  queue_target: 5000,
  queue_interval: 1000,
  # Tolerate transient statement stalls on oversubscribed CI runners where a
  # single round-trip can block on the socket well past the 15s DBConnection
  # default; a genuinely hung query still fails within this bound.
  timeout: 60_000

config :tuist, Tuist.Runners, volume_master_readable_interval_ms: 0
config :tuist, Tuist.Sandboxes, capacity_poll_ms: 10, restore_poll_ms: 10, restore_room_poll_ms: 10
config :tuist, Tuist.Sandboxes.Capacity, grow_wait_ms: 300, admission_grow_wait_ms: 300, resume_deferral_wait_ms: 1_000
config :tuist, Tuist.Sandboxes.Commands, host_poll_ms: 10
config :tuist, Tuist.Sandboxes.Concurrency, busy_wait_ms: 200, limit_poll_ms: 10
config :tuist, Tuist.Sandboxes.Nodes, presence_wait_ms: 0
config :tuist, Tuist.Sandboxes.Query, capacity_wait_ms: 100
config :tuist, Tuist.Sandboxes.Simulators, restore_room_wait_ms: 300, restore_room_poll_ms: 10
config :tuist, Tuist.Tasks, sync: true

# Production splits an array parameter every 100,000 bytes; 2,000 bytes make
# every lookup of paths and blobs bind them as several parameters, as a large
# project's does.
config :tuist, Tuist.TestImpactAnalysis.Storage, param_bytes: 2_000

# Production keeps 50 versions per test and writes 25,000 evidence rows per
# part: a lower cap lets a test reach the prune in a few runs, and a few rows
# per part make every test that records evidence write its run in several
# parts of its suites, as a large run does.
config :tuist, Tuist.TestImpactAnalysis.TestEvidence, versions_per_test: 8, rows_per_part: 20, confirm_interval_ms: 0
config :tuist, Tuist.Tests.Coverage.Deltas, confirm_interval_ms: 0
config :tuist, Tuist.Webhooks.Workers.DeliveryWorker, delivery_deadline_ms: 1_000

# Keep ClickHouse buffer writes in the calling test process so they share the sandboxed transaction.
config :tuist, TuistCommon.Ingestion.Bufferable, write_through_repo: true

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :tuist, TuistWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "pbaHQK0N946e06chs5G1/RUJnkI//2QshGgUvJQkADTV3AiQHV/dXlLdjnaQxtxx",
  server: false

config :tuist, :identity_readers_ready, true

# Production builds keep warm handoffs disabled until the public customer
# endpoint is owned by a stable account-region binding. Tests enable the
# transition machinery so its invariants remain covered while that work lands.
config :tuist, :kura_warm_handoffs_enabled, true

# Mirror production's Secure session and remember-me cookies. Conn tests reach
# the endpoint over :http, as production's origin does behind Cloudflare.
config :tuist, :session_cookie_secure, true

# Exercise the hosted DNS-verification policy unless a test explicitly stubs it.
config :tuist, :sso_require_login_domain_verification, true

config :tuist,
  api_pipeline_producer_module: Broadway.DummyProducer,
  api_pipeline_producer_options: []

config :tuist,
  ecto_repos: [Tuist.Repo, Tuist.IngestRepo],
  generators: [timestamp_type: :utc_datetime],
  api_pipeline_producer_module: OffBroadwayMemory.Producer,
  api_pipeline_producer_options: [buffer: :api_data_pipeline_in_memory_buffer]
