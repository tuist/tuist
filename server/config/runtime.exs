import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Pod role
#
# The release boots into one of two modes selected by `TUIST_MODE`:
#
#   * unset / `TUIST_MODE=web` — Phoenix endpoint binds, every Oban queue
#     and ingestion buffer runs. Default for `bin/tuist start`.
#   * `TUIST_MODE=processor` — no Phoenix listener; Oban runs only the
#     `:process_build` queue.
#
# See `Tuist.Environment.mode/0` for the full list.
alias Tuist.Oban.RuntimeConfig
alias Tuist.Runners.Catalog

# Initial Pulse enrollment is one stable organization account ID, never a handle
# supplied by the browser. Leave unset outside the Tuist deployment.
config :tuist, :pulse,
  account_id:
    if(System.get_env("TUIST_PULSE_ACCOUNT_ID"), do: String.to_integer(System.fetch_env!("TUIST_PULSE_ACCOUNT_ID"))),
  base_url: System.get_env("TUIST_PULSE_URL"),
  token: System.get_env("TUIST_PULSE_TOKEN"),
  # The Pulse CA while TLS to Pulse is on (TuistCommon.PulseTLS), else nil.
  cacerts: TuistCommon.PulseTLS.cacerts(System.get_env())

# The symptoms evaluator, whose symptom log the server mirrors and which reads
# human state back. Leave unset outside the Tuist deployment.
config :tuist, :symptoms,
  base_url: System.get_env("TUIST_SYMPTOMS_URL"),
  token_path: System.get_env("TUIST_SYMPTOMS_TOKEN_PATH"),
  evaluator_namespace: System.get_env("TUIST_SYMPTOMS_EVALUATOR_NAMESPACE"),
  evaluator_service_account: System.get_env("TUIST_SYMPTOMS_EVALUATOR_SERVICE_ACCOUNT")

# Untrusted guest applications must use a separate registrable domain from
# the Tuist app. The gateway also enforces this against the public suffix list.
config :tuist,
  sandbox_ports_domain: System.get_env("TUIST_SANDBOX_PORTS_DOMAIN"),
  sandbox_ports_service_account_username: System.get_env("TUIST_SANDBOX_PORTS_SERVICE_ACCOUNT_USERNAME"),
  # The `ssh tuist.run` gateway (`infra/sandbox-ssh`); unset refuses it.
  sandbox_ssh_service_account_username: System.get_env("TUIST_SANDBOX_SSH_SERVICE_ACCOUNT_USERNAME"),
  sandbox_ssh_host: System.get_env("TUIST_SANDBOX_SSH_HOST")

# Explicit account-to-issuer trust, separate from account CI workload identities.
if raw = System.get_env("TUIST_ATLAS_ENVIRONMENT_TRUST") do
  trusts = JSON.decode!(raw)

  valid =
    is_map(trusts) and map_size(trusts) <= 20 and
      Enum.all?(trusts, fn
        {account, %{"issuer" => issuer} = trust} when is_binary(account) and is_binary(issuer) ->
          uri = URI.parse(issuer)

          uri.scheme == "https" and is_binary(uri.host) and uri.userinfo == nil and uri.query == nil and
            uri.fragment == nil and uri.path in [nil, ""] and
            Enum.all?(Map.keys(trust), &(&1 in ["issuer", "subjects"])) and
            (not Map.has_key?(trust, "subjects") or
               (is_list(trust["subjects"]) and length(trust["subjects"]) in 1..1000 and
                  Enum.all?(trust["subjects"], &is_binary/1)))

        _ ->
          false
      end)

  if !valid,
    do: raise("TUIST_ATLAS_ENVIRONMENT_TRUST must map account handles to HTTPS issuer origins and optional subjects")

  config :tuist, :atlas_environment_trust, trusts
end

# Runner Profiles shape catalog. Helm injects the same
# `runnersFleetLinux.shapes` list it renders the shape-keyed RunnerPool
# CRs from, so in a managed deploy the server's catalog and the
# cluster's pools share one source of truth and can't drift.
#
# Absent (local dev / tests / CI) → the `config/config.exs` default
# applies. Present but unparseable → raise: the value is Helm-rendered
# via `toJson`, so a malformed one is a chart bug, and silently falling
# back to the default would run a catalog that doesn't match the pools
# that actually exist — reintroducing the drift this injection removes.
# A boot failure here is caught in the canary stage before production.
# Configure OTP before dependencies can create clients. Its macOS keychain
# exporter ignores Apple trust-settings deny records. Filter the PEM at runtime
# so the release also boots on older images, retaining every unrelated anchor.
if System.get_env("TUIST_MODE") == "xcresult_processor" and :os.type() == {:unix, :darwin} do
  config :public_key, cacerts_path: Tuist.Application.CertificateTrust.filtered_bundle!("/etc/ssl/cert.pem")
end

if value = System.get_env("TUIST_SSO_REQUIRE_LOGIN_DOMAIN_VERIFICATION") do
  case Tuist.Accounts.SSOLoginDomainTrust.parse_config(value) do
    {:ok, enabled} -> config :tuist, :sso_require_login_domain_verification, enabled
    {:error, reason} -> raise reason
  end
end

config :tuist, Tuist.Entire.Client,
  slug: System.get_env("TUIST_ENTIRE_PLUGIN_SLUG"),
  private_key: System.get_env("TUIST_ENTIRE_PLUGIN_PRIVATE_KEY"),
  key_id: System.get_env("TUIST_ENTIRE_PLUGIN_KEY_ID"),
  core_url: System.get_env("TUIST_ENTIRE_CORE_URL", "https://eu.auth.entire.io"),
  delivery_jwks_url: System.get_env("TUIST_ENTIRE_DELIVERY_JWKS_URL")

config :tuist, :network_trusted_cache_access, System.get_env("TUIST_NETWORK_TRUSTED_CACHE_ACCESS") == "true"

config :tuist,
       :network_trusted_report_publishing,
       System.get_env("TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS", System.get_env("TUIST_NETWORK_TRUSTED_REPORT_PUBLISHING")) ==
         "true"

for {variable, key} <- [
      {"TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES", :network_trusted_insights_max_body_bytes},
      {"TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER", :network_trusted_insights_limit_multiplier}
    ],
    value = System.get_env(variable),
    value not in [nil, ""] do
  case Integer.parse(value) do
    {integer, ""} when integer > 0 -> config :tuist, key, integer
    _ -> raise "#{variable} must be a positive integer, got: #{inspect(value)}"
  end
end

config :tuist, :runner_linux_cache_volumes, System.get_env("TUIST_RUNNER_LINUX_CACHE_VOLUMES") == "true"
config :tuist, :runner_macos_cache_volumes, System.get_env("TUIST_RUNNER_MACOS_CACHE_VOLUMES") == "true"

case System.get_env("TUIST_RUNNER_LINUX_SHAPES") do
  nil ->
    :ok

  json ->
    case Catalog.parse_shapes_json(json) do
      :error ->
        raise "TUIST_RUNNER_LINUX_SHAPES is set but is not a valid JSON array of shapes " <>
                "(Helm renders it from runnersFleetLinux.shapes via toJson). Got: #{inspect(json)}"

      shapes ->
        config :tuist, :runner_linux_shapes, shapes
    end
end

case System.get_env("TUIST_RUNNER_LINUX_OS_VERSIONS") do
  nil ->
    :ok

  "" ->
    :ok

  json ->
    case Catalog.parse_os_versions_json(json) do
      :error ->
        raise "TUIST_RUNNER_LINUX_OS_VERSIONS is set but is not a valid JSON array " <>
                "(Helm renders it from runnersFleetLinux.osVersions via toJson). Got: #{inspect(json)}"

      os_versions ->
        config :tuist, :runner_linux_os_versions, os_versions
    end
end

case System.get_env("TUIST_RUNNER_LINUX_POOLS") do
  nil ->
    :ok

  "" ->
    :ok

  json ->
    case Catalog.parse_linux_pools_json(json) do
      :error ->
        raise "TUIST_RUNNER_LINUX_POOLS is set but is not a valid JSON array of pools " <>
                "(Helm renders it from runnersFleetLinux.pools via toJson). Got: #{inspect(json)}"

      pools ->
        config :tuist, :runner_linux_pools, pools
    end
end

for {env_var, key} <- [
      {"TUIST_RUNNER_FREE_MONTHLY_MINUTES", :runner_free_monthly_minutes},
      {"TUIST_RUNNER_LINUX_FREE_MONTHLY_MINUTES", :runner_linux_free_monthly_minutes},
      {"TUIST_RUNNER_AIR_FLEET_SHARE_PERCENT", :runner_air_fleet_share_percent}
    ] do
  case System.get_env(env_var) do
    nil ->
      :ok

    "" ->
      :ok

    raw ->
      case Integer.parse(raw) do
        {minutes, ""} when minutes >= 0 ->
          config :tuist, key, minutes

        _ ->
          raise "#{env_var} must be a non-negative integer. Got: #{inspect(raw)}"
      end
  end
end

# Comma-separated (`linux,macos`); empty turns fast growth off everywhere.
case System.get_env("TUIST_RUNNER_LEARNED_WARM_FLOOR_FAST_GROWTH_PLATFORMS") do
  nil ->
    :ok

  raw ->
    platforms =
      raw
      |> String.split(",", trim: true)
      |> Enum.map(fn
        "linux" ->
          :linux

        "macos" ->
          :macos

        other ->
          raise "TUIST_RUNNER_LEARNED_WARM_FLOOR_FAST_GROWTH_PLATFORMS names an unknown platform: #{inspect(other)}"
      end)

    config :tuist, :runner_learned_warm_floor_fast_growth_platforms, platforms
end

case System.get_env("TUIST_RUNNER_MACOS_SHAPES") do
  nil ->
    :ok

  "" ->
    :ok

  json ->
    case Catalog.parse_shapes_json(json) do
      :error ->
        raise "TUIST_RUNNER_MACOS_SHAPES is set but is not a valid JSON array of shapes " <>
                "(Helm renders it from runnersFleet.shapes via toJson). Got: #{inspect(json)}"

      shapes ->
        config :tuist, :runner_macos_shapes, shapes
    end
end

case System.get_env("TUIST_RUNNER_MACOS_XCODE_VERSIONS") do
  nil ->
    :ok

  "" ->
    :ok

  json ->
    case Catalog.parse_xcode_versions_json(json) do
      :error ->
        raise "TUIST_RUNNER_MACOS_XCODE_VERSIONS is set but is not a valid JSON array " <>
                "(Helm renders it from runnersFleet.xcodeVersions via toJson). Got: #{inspect(json)}"

      xcodes ->
        config :tuist, :runner_macos_xcode_versions, xcodes
    end
end

case System.get_env("TUIST_RUNNER_MACOS_OS_VERSIONS") do
  nil ->
    :ok

  "" ->
    :ok

  json ->
    case Catalog.parse_macos_os_versions_json(json) do
      :error ->
        raise "TUIST_RUNNER_MACOS_OS_VERSIONS is set but is not a valid JSON array " <>
                "(Helm renders it from runnersFleet.macosVersions via toJson). Got: #{inspect(json)}"

      os_versions ->
        config :tuist, :runner_macos_os_versions, os_versions
    end
end

# Outside releases the endpoint binds only under `mix phx.server`.
if config_env() == :prod and Tuist.Environment.web?() do
  config :tuist, TuistWeb.Endpoint, server: true
end

env = Tuist.Environment.env()
secrets = Tuist.Environment.decrypt_secrets()
secret_key_base = Tuist.Environment.secret_key_base(secrets)

if env != :test do
  config :tuist, TuistWeb.Endpoint, secret_key_base: secret_key_base
end

if Enum.member?([:prod, :stag, :can, :preview], env) do
  database_url =
    Tuist.Environment.database_url(secrets) ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  database_config = Tuist.Environment.database_config_from_url(database_url)
  database_schema = Tuist.Environment.database_schema()

  # `{:keepalive, true}` enables SO_KEEPALIVE but inherits the OS default
  # `tcp_keepalive_time` (7200s on Linux), so the pool keeps handing out
  # half-dead sockets long after a cloud-egress NAT drops the idle TCP
  # connection — surfaced as `DBConnection.ConnectionError: ssl recv
  # (idle): closed`, fired ~14k times from `Oban.Met.Reporter` once NAT
  # hops sat on the Postgres egress path. Postgres-side
  # `tcp_keepalives_idle: "60"` only helps when those probes actually
  # reach the client across the path; mirror the same 60s/15s/4-probe
  # cadence on the client socket so dead idles get reaped within ~2 min,
  # well under any cloud NAT timeout.
  # Postgrex hands `socket_options` straight to `:gen_tcp` / `:ssl`,
  # so the `{:raw, _, _, _}` 4-tuples work here (unlike Mint, whose
  # `Keyword.merge/2` normalization rejects them — see commit d803ae28cd).
  tcp_keepalive_raw_opts =
    case :os.type() do
      {:unix, :linux} ->
        [
          {:raw, 6, 4, <<60::native-32>>},
          {:raw, 6, 5, <<15::native-32>>},
          {:raw, 6, 6, <<4::native-32>>}
        ]

      _ ->
        []
    end

  socket_opts =
    if Tuist.Environment.use_ipv6?(secrets) in ~w(true 1),
      do: [:inet6, {:keepalive, true}] ++ tcp_keepalive_raw_opts,
      else: [{:keepalive, true}] ++ tcp_keepalive_raw_opts

  # Picks the connection shape based on `TUIST_DATABASE_POOLED` (set by the
  # chart on processor pods, unset on server pods). Direct Postgres keeps
  # `:named` prepares + tcp_keepalives_* startup parameters; transaction-
  # mode poolers (PgBouncer, PgCat, etc.) drop both — they reject
  # non-standard startup parameters with `protocol_violation` and can't
  # reuse named prepares across transactions that land on different
  # backend connections.
  pooled? = Tuist.Environment.database_pooled?()

  postgres_parameters =
    if pooled?,
      do: [],
      else: [
        tcp_keepalives_idle: "60",
        tcp_keepalives_interval: "30",
        tcp_keepalives_count: "3"
      ]

  postgres_parameters =
    if Tuist.Environment.default_database_schema?(database_schema) do
      postgres_parameters
    else
      Keyword.put(
        postgres_parameters,
        :search_path,
        Tuist.Environment.quote_postgres_identifier(database_schema)
      )
    end

  database_options =
    [
      pool_size: Tuist.Environment.database_pool_size(secrets),
      queue_target: Tuist.Environment.database_queue_target(secrets),
      queue_interval: Tuist.Environment.database_queue_interval(secrets),
      socket_options: socket_opts,
      parameters: postgres_parameters,
      prepare: if(pooled?, do: :unnamed, else: :named)
    ] ++ database_config

  # The `search_path` connection parameter above is a startup-packet
  # parameter, which poolers and managed-Postgres proxies routinely drop —
  # leaving the session on the default `public` path. Issue an explicit
  # `SET search_path` on every connection (migrator included) so a custom
  # schema resolves even when the startup parameter doesn't survive.
  database_options =
    if Tuist.Environment.default_database_schema?(database_schema) do
      database_options
    else
      Keyword.put(
        database_options,
        :after_connect,
        {Postgrex, :query!, ["SET search_path TO #{Tuist.Environment.quote_postgres_identifier(database_schema)}", []]}
      )
    end

  database_options =
    if Tuist.Environment.use_ssl_for_database?() do
      Keyword.put(database_options, :ssl, Tuist.Environment.database_ssl_options())
    else
      database_options
    end

  # Cluster formation via headless Service DNS. TUIST_CLUSTER_DNS_SERVICE
  # must point at a headless Service whose endpoints resolve to the pod IPs;
  # TUIST_CLUSTER_APP_NAME is the Erlang long-name prefix used for the node
  # (e.g. "tuist"). Both are set by the Helm chart when
  # `server.cluster.enabled=true`.
  dns_name = System.get_env("TUIST_CLUSTER_DNS_SERVICE")
  app_name = System.get_env("TUIST_CLUSTER_APP_NAME")

  topologies =
    if dns_name not in [nil, ""] and app_name not in [nil, ""] do
      [
        k8s: [
          strategy: Cluster.Strategy.Kubernetes.DNS,
          config: [service: dns_name, application_name: app_name]
        ]
      ]
    else
      []
    end

  clickhouse_connection = Tuist.Environment.clickhouse_connection_options(Tuist.Environment.clickhouse_url(secrets))

  config :libcluster, topologies: topologies

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :tuist, TuistWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://hexdocs.pm/plug/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :tuist, TuistWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
  config :logger, level: Tuist.Environment.log_level()

  config :tuist, Tuist.ClickHouseRepo,
    url: Tuist.Environment.clickhouse_url(secrets),
    scheme: clickhouse_connection[:scheme],
    pool_size: Tuist.Environment.clickhouse_pool_size(secrets),
    queue_target: Tuist.Environment.clickhouse_queue_target(secrets),
    queue_interval: Tuist.Environment.clickhouse_queue_interval(secrets),
    # The client gives up on a query after this long. ClickHouse's own limit
    # below is shorter so a slow read fails with TIMEOUT_EXCEEDED (159), which
    # the server records in query_log and the app can tell from a dropped
    # connection.
    timeout: to_timeout(second: 20),
    settings: [
      readonly: 1,
      max_execution_time: 15,
      max_threads: Tuist.Environment.clickhouse_read_max_threads(secrets),
      # Per-query memory ceiling so one heavy read fails on its own with a
      # `(for query)` error (retryable) rather than driving the process to its
      # `(total)` server ceiling and killing unrelated queries. Read path only:
      # writes go through IngestRepo, which sets its own per-query
      # limits where needed.
      max_memory_usage: Tuist.Environment.clickhouse_max_memory_usage_bytes(secrets),
      # Shared across every query issued by the application user on one
      # ClickHouse replica. Production keeps this below the server ceiling so
      # concurrent application reads and writes cannot consume the headroom
      # needed by background merges and allocator overhead.
      max_memory_usage_for_user: Tuist.Environment.clickhouse_max_memory_usage_for_user_bytes(secrets),
      # Specifies the join algorithms to use in order of preference: direct (fastest for small tables),
      # parallel_hash (good for medium tables), and hash (fallback for large tables)
      join_algorithm: "direct,parallel_hash,hash"
    ],
    transport_opts:
      [
        keepalive: true,
        show_econnreset: true,
        inet6: Tuist.Environment.use_ipv6?(secrets)
      ] ++ clickhouse_connection[:tls_options]

  if ops_clickhouse_url = Tuist.Environment.ops_clickhouse_url(secrets) do
    ops_clickhouse_url =
      Tuist.Environment.validate_ops_clickhouse_url!(
        ops_clickhouse_url,
        Tuist.Environment.clickhouse_url(secrets)
      )

    ops_clickhouse_connection = Tuist.Environment.clickhouse_connection_options(ops_clickhouse_url)

    config :tuist, Tuist.OpsClickHouseRepo,
      url: ops_clickhouse_url,
      scheme: ops_clickhouse_connection[:scheme],
      pool_size: Tuist.Environment.ops_clickhouse_pool_size(secrets),
      queue_target: Tuist.Environment.clickhouse_queue_target(secrets),
      queue_interval: Tuist.Environment.clickhouse_queue_interval(secrets),
      settings: [
        max_threads: 2,
        max_memory_usage: 1024 * 1024 * 1024
      ],
      transport_opts:
        [
          keepalive: true,
          show_econnreset: true,
          inet6: Tuist.Environment.use_ipv6?(secrets)
        ] ++ ops_clickhouse_connection[:tls_options]
  end

  config :tuist, Tuist.IngestRepo,
    url: Tuist.Environment.clickhouse_url(secrets),
    scheme: clickhouse_connection[:scheme],
    pool_size: Tuist.Environment.clickhouse_buffer_pool_size(secrets),
    queue_target: Tuist.Environment.clickhouse_queue_target(secrets),
    queue_interval: Tuist.Environment.clickhouse_queue_interval(secrets),
    flush_interval_ms: Tuist.Environment.clickhouse_flush_interval_ms(secrets),
    max_buffer_size: Tuist.Environment.clickhouse_max_buffer_size(secrets),
    settings: [
      max_threads: Tuist.Environment.clickhouse_write_max_threads(secrets),
      max_memory_usage_for_user: Tuist.Environment.clickhouse_max_memory_usage_for_user_bytes(secrets)
    ],
    transport_opts:
      [
        keepalive: true,
        show_econnreset: true,
        inet6: Tuist.Environment.use_ipv6?(secrets)
      ] ++ clickhouse_connection[:tls_options]

  config :tuist, Tuist.Repo, database_options

  config :tuist,
    ecto_repos: [Tuist.Repo, Tuist.IngestRepo],
    generators: [timestamp_type: :utc_datetime],
    api_pipeline_producer_module: OffBroadwayMemory.Producer,
    api_pipeline_producer_options: [buffer: :api_data_pipeline_in_memory_buffer]
end

if env == :dev do
  clickhouse_http_port =
    String.to_integer(System.get_env("TUIST_SERVER_CLICKHOUSE_HTTP_PORT") || "8123")

  dev_db_config =
    for {env_var, key} <- [
          {"DATABASE_USERNAME", :username},
          {"DATABASE_PASSWORD", :password},
          {"DATABASE_HOST", :hostname},
          {"TUIST_SERVER_POSTGRES_DB", :database}
        ],
        value = System.get_env(env_var),
        do: {key, value}

  clickhouse_dev_config = [
    hostname: "127.0.0.1",
    port: clickhouse_http_port,
    database: System.get_env("TUIST_SERVER_CLICKHOUSE_DB") || "tuist_development"
  ]

  config :tuist, Tuist.ClickHouseRepo, clickhouse_dev_config
  config :tuist, Tuist.IngestRepo, clickhouse_dev_config
  config :tuist, Tuist.OpsClickHouseRepo, clickhouse_dev_config
  config :tuist, Tuist.Repo, Keyword.put_new(dev_db_config, :database, "tuist_development")
end

if env == :test do
  test_postgres_db =
    System.get_env("TUIST_SERVER_TEST_POSTGRES_DB") ||
      "tuist_test#{System.get_env("MIX_TEST_PARTITION")}"

  test_clickhouse_db =
    System.get_env("TUIST_SERVER_TEST_CLICKHOUSE_DB") ||
      "tuist_test#{System.get_env("MIX_TEST_PARTITION")}"

  test_port = String.to_integer(System.get_env("TUIST_SERVER_TEST_PORT") || "4002")

  clickhouse_http_port =
    String.to_integer(System.get_env("TUIST_SERVER_CLICKHOUSE_HTTP_PORT") || "8123")

  config :tuist, Tuist.ClickHouseRepo,
    hostname: "127.0.0.1",
    port: clickhouse_http_port,
    database: test_clickhouse_db

  config :tuist, Tuist.IngestRepo,
    hostname: "127.0.0.1",
    port: clickhouse_http_port,
    database: test_clickhouse_db

  config :tuist, Tuist.OpsClickHouseRepo,
    hostname: "127.0.0.1",
    port: clickhouse_http_port,
    database: test_clickhouse_db

  config :tuist, Tuist.Repo, database: test_postgres_db
  config :tuist, TuistWeb.Endpoint, http: [ip: {127, 0, 0, 1}, port: test_port]
end

if Enum.member?([:prod, :stag, :can, :preview, :dev], env) do
  port =
    if env == :dev do
      String.to_integer(System.get_env("TUIST_SERVER_PORT") || "8080")
    else
      8080
    end

  app_url = Tuist.Environment.app_url([route_type: :app], secrets)
  %{host: app_url_host, port: app_url_port, scheme: app_url_scheme} = URI.parse(app_url)

  http_ip =
    case {env, app_url_host} do
      {:dev, "localhost"} -> {127, 0, 0, 1}
      {:dev, _host} -> {0, 0, 0, 0}
      # Enable IPv6 and bind on all interfaces.
      {_env, _host} -> {0, 0, 0, 0, 0, 0, 0, 0}
    end

  check_origin = if env == :dev, do: false, else: [app_url]

  listener_options = [
    ip: http_ip,
    http_options: [
      log_protocol_errors: :verbose
    ],
    # Bandit rejects requests with more than 50 headers by default (431).
    # Cloudflare and ingress-nginx add about 26 forwarding headers, and
    # Chromium sends the client hints tuist.dev requests via Accept-CH, so a
    # plain form POST from Chrome went over the limit.
    http_1_options: [
      max_header_count: 60
    ],
    thousand_island_options: [
      read_timeout: to_timeout(second: 15),
      shutdown_timeout: to_timeout(second: 15)
    ]
  ]

  config :tuist, TuistWeb.Endpoint,
    url: [host: app_url_host, port: app_url_port, scheme: app_url_scheme],
    check_origin: check_origin,
    http: [port: port] ++ listener_options

  # The same endpoint over TLS 1.3 on a second port, for the in-cluster callers
  # of the internal API (the Helm chart's server.internalTLS). The plaintext
  # listener stays: the ingress and every other caller still use it.
  # TUIST_INTERNAL_TLS_CAP=off is the operator's runtime revert: it skips the
  # listener at the next restart without a deploy.
  case {System.get_env("TUIST_INTERNAL_TLS_PORT"), System.get_env("TUIST_INTERNAL_TLS_CAP")} do
    {internal_tls_port, cap} when internal_tls_port in [nil, ""] or cap == "off" ->
      :ok

    {internal_tls_port, _cap} ->
      internal_tls_dir = System.get_env("TUIST_INTERNAL_TLS_DIR", "/var/run/secrets/server-internal-tls")

      config :tuist, TuistWeb.Endpoint,
        https:
          [
            port: String.to_integer(internal_tls_port),
            certfile: Path.join(internal_tls_dir, "tls.crt"),
            keyfile: Path.join(internal_tls_dir, "tls.key")
          ] ++
            Keyword.update!(listener_options, :thousand_island_options, fn options ->
              Keyword.put(options, :transport_options, versions: [:"tlsv1.3"])
            end)
  end

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Also, you may need to configure the Swoosh API client of your choice if you
  # are not using SMTP. Here is an example of the configuration:
  #
  #     config :tuist, Tuist.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # For this example you need include a HTTP client required by Swoosh API client.
  # Swoosh supports Hackney and Finch out of the box:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Hackney
  #
  # See https://hexdocs.pm/swoosh/Swoosh.html#module-installation for details.
end

# Identity of the instance this node runs as, when the platform supplies one.
#
# Sentry and Oban both default to the OS hostname. That is unique per Pod on
# the Linux deployments, but every VM booted from the xcresult-processor Tart
# image reports the image's hostname, so on that fleet the default names all
# Pods identically and an event cannot be traced back to the Pod that produced
# it. The chart binds POD_NAME to metadata.name there.
pod_name =
  case System.get_env("POD_NAME") do
    name when is_binary(name) and name != "" -> name
    _ -> nil
  end

if Tuist.Environment.error_tracking_enabled?() do
  config :sentry,
    client: TuistCommon.SentryHTTPClient,
    dsn: Tuist.Environment.sentry_dsn(secrets),
    environment_name: Tuist.Environment.deploy_env_name(),
    release: Tuist.Environment.version(),
    enable_source_code_context: true,
    root_source_code_paths: [File.cwd!()],
    before_send: {Tuist.SentryEventFilter, :before_send}

  if pod_name do
    config :sentry, server_name: pod_name
  end

  if pulse_dsn = Tuist.Environment.sentry_pulse_dsn(secrets) do
    {pulse_dsn, transport_opts} =
      TuistCommon.PulseTLS.endpoint(pulse_dsn, TuistCommon.PulseTLS.cacerts(System.get_env()))

    config :tuist_common, sentry_pulse_dsn: pulse_dsn, sentry_pulse_transport_opts: transport_opts
  end
end

if Tuist.Environment.env() not in [:test] do
  s3_endpoint =
    if Tuist.Environment.swift_registry_sync_mode?() do
      case {System.get_env("S3_ENDPOINT"), System.get_env("S3_HOST")} do
        {endpoint, _host} when endpoint not in [nil, ""] -> endpoint
        {_endpoint, host} when host not in [nil, ""] -> "https://#{host}"
        _ -> nil
      end
    else
      Tuist.Environment.s3_endpoint(secrets)
    end

  s3_runtime_configured? =
    Tuist.Environment.object_storage_provider(secrets) == :s3 or
      (is_binary(s3_endpoint) and s3_endpoint != "") or
      (not is_binary(s3_endpoint) and not is_nil(s3_endpoint))

  if s3_runtime_configured? and s3_endpoint in [nil, ""] do
    raise "S3 endpoint is required; set TUIST_S3_ENDPOINT, S3_ENDPOINT, or S3_HOST"
  end

  config :ex_aws, :req_opts,
    # Note: connect_options cannot be used with Finch
    # Connection timeout is handled at the Finch pool level

    # Maximum time (in ms) that an idle connection can remain in the pool
    # before being closed. Helps prevent stale connections.
    # Set to :infinity to keep connections alive indefinitely
    pool_max_idle_time: Tuist.Environment.s3_pool_max_idle_time(secrets),

    # Maximum time (in ms) to wait for data after the connection is established
    # This timeout resets each time data is received, so large files can still
    # be downloaded as long as data keeps flowing
    receive_timeout: Tuist.Environment.s3_receive_timeout(secrets),

    # Maximum time (in ms) to wait when checking out a connection from the pool
    # If all connections are busy, this is how long it will wait for one to
    # become available before timing out
    pool_timeout: Tuist.Environment.s3_pool_timeout(secrets)

  config :ex_aws,
    http_client: TuistCommon.AWS.Client

  config :tuist_common, finch_name: Tuist.Finch

  if s3_runtime_configured? do
    %{host: s3_endpoint_host, scheme: s3_scheme, port: s3_port} =
      URI.parse(s3_endpoint)

    s3_config =
      then(
        [
          scheme: "#{s3_scheme}://",
          host: s3_endpoint_host,
          region: Tuist.Environment.s3_region(secrets),
          virtual_host: Tuist.Environment.s3_virtual_host(secrets),
          bucket_as_host: Tuist.Environment.s3_bucket_as_host(secrets)
        ],
        &if(is_nil(s3_port), do: &1, else: Keyword.put(&1, :port, s3_port))
      )

    config :ex_aws, :s3, s3_config

    config :ex_aws,
           Tuist.AWS.S3AuthenticationConfig.ex_aws_config(
             Tuist.Environment.s3_authentication_method(secrets),
             secrets
           )
  end
end

# Stripe config
if Tuist.Environment.stripe_configured?(secrets) do
  config :stripity_stripe,
    api_key: Tuist.Environment.stripe_api_key(secrets),
    signing_secret: Tuist.Environment.stripe_endpoint_secret(secrets)
end

config :ueberauth, Ueberauth.Strategy.Apple.OAuth,
  client_id: Tuist.Environment.apple_service_client_id(secrets),
  client_secret: {Tuist.OAuth.Apple, :client_secret}

# Omniauth
config :ueberauth, Ueberauth.Strategy.Github.OAuth,
  client_id: Tuist.Environment.github_app_client_id(secrets),
  client_secret: Tuist.Environment.github_app_client_secret(secrets)

config :ueberauth, Ueberauth.Strategy.Google.OAuth,
  client_id: Tuist.Environment.google_oauth_client_id(secrets),
  client_secret: Tuist.Environment.google_oauth_client_secret(secrets)

if Tuist.Environment.env() in [:prod, :can, :stag] do
  case Tuist.Environment.mailing_provider(secrets) do
    "mailgun" ->
      if Tuist.Environment.mail_configured?(secrets) do
        config :tuist, Tuist.Mailer,
          adapter: Bamboo.MailgunAdapter,
          api_key: Tuist.Environment.mailgun_api_key(secrets),
          domain: Tuist.Environment.mailing_domain(secrets),
          base_uri: "https://api.eu.mailgun.net/v3"
      end

    "ses" ->
      if !Tuist.Environment.mail_configured?(secrets) do
        raise "SES requires TUIST_SES_REGION, TUIST_SES_ACCESS_KEY_ID, TUIST_SES_SECRET_ACCESS_KEY and TUIST_MAILING_FROM_ADDRESS"
      end

      # Storage uses ExAws too. Never inherit its credentials or region.
      config :tuist, Tuist.Mailer,
        adapter: Bamboo.SesAdapter,
        ex_aws: [
          region: Tuist.Environment.get([:ses, :region], secrets),
          access_key_id: Tuist.Environment.get([:ses, :access_key_id], secrets),
          secret_access_key: Tuist.Environment.get([:ses, :secret_access_key], secrets)
        ]

    provider ->
      raise "unsupported mailing provider: #{inspect(provider)}"
  end

  # Tuist.Mailer sends through SES from this instant on, without a restart.
  if ses_starts_at = Tuist.Environment.get([:mailing, :ses_starts_at], secrets) do
    {:ok, ses_starts_at, _offset} = DateTime.from_iso8601(ses_starts_at)

    ex_aws =
      for key <- [:region, :access_key_id, :secret_access_key] do
        case Tuist.Environment.get([:ses, key], secrets) do
          value when value in [nil, ""] ->
            raise "TUIST_MAILING_SES_STARTS_AT requires TUIST_SES_#{String.upcase(to_string(key))}"

          value ->
            {key, value}
        end
      end

    config :tuist, Tuist.Mailer, ses_cutover: {ses_starts_at, %{adapter: Bamboo.SesAdapter, ex_aws: ex_aws}}
  end
end

otel_endpoint = Tuist.Environment.get([:otel, :exporter, :otlp, :endpoint])

# Oban.
#
# Four queue-list shapes derived from the same base. Pod role is set
# via TUIST_MODE; delegate flags let the web tier hand off specific
# queues to dedicated fleets without changing pod role.
#
#   * Web/server (default): every queue. Self-hosted installs without
#     dedicated processors stay on this shape.
#   * Build processor (TUIST_MODE=processor): :process_build for CPU-heavy
#     xcactivitylog parsing and :process_bazel_tests for memory- and
#     input/output-bound JUnit report processing. Both run in-cluster on Linux
#     with independent concurrency limits.
#   * Xcresult processor (TUIST_MODE=xcresult_processor): only
#     :process_xcresult. Runs on macOS (Scaleway Mac mini) inside a
#     Tart VM because xcresulttool is Xcode-only.
#   * Server pods with TUIST_DELEGATE_PROCESS_BUILD=1 /
#     TUIST_DELEGATE_PROCESS_BAZEL_TESTS=1 /
#     TUIST_DELEGATE_PROCESS_XCRESULT=1 skip the matching queue so
#     jobs land exclusively on the dedicated fleet — without those
#     flags the server would race the processors on SKIP LOCKED, and
#     on Linux the xcresult parse would crash because the macOS-only
#     NIF isn't loaded.
# Webhook deliveries get their own queue so a slow or down upstream
# can't starve unrelated work — each job can block for up to 10s and
# retries six times, and a single `test_case.created` event fans out
# to one job per subscribed endpoint.
# Push notifications get their own queue for the same reason: a new preview
# fans out to one APNs request per device of every member who wants it.
# Alert evaluations are isolated at one worker per server Pod because their
# rolling ClickHouse aggregates are memory-heavy even after query-level limits.
# GitLab coordinator requests may long-poll; isolate them from general background work.
# Kura instances coming up for a client that asked for its cache: bringing one
# up and polling its endpoint twice a second, kept off :default so a busy queue
# cannot delay either.
# Coverage file deltas: a project's writes take turns on an advisory lock, so a
# burst for one project would otherwise hold :default's slots while it waits.
# Disk snapshot archive uploads each hold a slot for up to half an hour, so
# they take turns on their own queue instead of filling :default.
# Devin session starts wait for a machine and boot it, so a burst of them
# stays off :default.
base_queues = [
  remote_execution_maintenance: 1,
  runner_gitlab: 10,
  devin: 10,
  default: 10,
  dependency_scans: 1,
  release_index: 3,
  alert_evaluations: 1,
  alert_evaluation_batches: 1,
  automation_notifications: 5,
  vcs_comments: 20,
  webhooks: 20,
  push: 10,
  mcp_events: 5,
  # Pulls the symptoms evaluator's log; one at a time per node, and the
  # mirror's cursor lock serializes them across nodes.
  pulse_symptoms: 1,
  storage_retention: 1,
  # Run artifacts of deleted accounts. New queue, so servers still on the
  # release before it never claim a job they have no worker for.
  account_run_artifacts: 1,
  kura_provisioning: 10,
  coverage_deltas: 2,
  # Copies coverage rows into a new layout once per release that changes it.
  coverage_backfills: 1,
  # Coverage totals waiting for every ClickHouse replica, and the copy of the
  # totals published before the `coverage_reports` ledger. New queues, so
  # servers still on the release before them never claim a job they have no
  # worker for.
  coverage_totals: 10,
  coverage_reports_backfill: 1,
  # Fills the ledger's run fields and retires ClickHouse's `coverage_runs`
  # once its totals are all in the ledger. New queue, as above.
  coverage_ledger_runs: 1,
  # Copies where each commit's coverage deltas were written from ClickHouse
  # into `coverage_commits`, once. New queue, as above.
  coverage_delta_markers: 1,
  # Completes commits whose pipeline never signalled. New queue, as above.
  coverage_completions: 1,
  # Copies impact runs and diffs a server upgraded straight past their move
  # to PostgreSQL still holds only in ClickHouse. New queue, as above.
  test_impact_copies: 1,
  # Writes the test runs whose reports were answered before being written
  # (`Tuist.Tests.Workers.IngestTestReportWorker`). Its own queue, so a burst
  # of large runs doesn't hold `default`'s slots, and servers still on the
  # release before it never claim a job they have no worker for.
  test_reports: 5,
  sandbox_archives: 2,
  sandbox_snapshot_copies: 1,
  # Starts and advances check runs and reports them to GitHub, apart from the
  # webhooks that dispatch runner jobs. New queue, as above.
  checks: 5
]

process_build_queue = {:process_build, Tuist.Environment.process_build_queue_concurrency()}
process_bazel_tests_queue = {:process_bazel_tests, Tuist.Environment.process_bazel_tests_queue_concurrency()}
# Snapshot comparisons decode and diff full-resolution images, a few hundred
# megabytes per job: they run on the processor pods with the other heavy
# parsing, or on web pods with a bounded concurrency when there are none.
process_snapshots_queue = {:process_snapshots, Tuist.Environment.process_snapshots_queue_concurrency()}
process_xcresult_queue = {:process_xcresult, Tuist.Environment.process_xcresult_queue_concurrency()}
# Swift registry sync queues. Consumed only by
# `TUIST_MODE=swift_registry_sync` pods so the web tier doesn't
# accidentally pull catalog-sync work and starve request-path workers;
# the web tier still ENQUEUES via the leader-only cron entry registered
# in `Tuist.Oban.RuntimeConfig.@hosted_only_crons`. Future ecosystems
# get their own mode + queues (e.g. `:maven_registry_sync`).
swift_registry_sync_queues = [swift_registry_sync: 1, swift_registry_release: 5]

oban_queues =
  cond do
    Tuist.Environment.processor_mode?() ->
      [process_build_queue, process_bazel_tests_queue, process_snapshots_queue]

    Tuist.Environment.xcresult_processor_mode?() ->
      # Every queue start, including an Oban-only supervisor restart, is
      # paused until the local drain monitor confirms no termination request.
      [
        {:process_xcresult, limit: Tuist.Environment.process_xcresult_queue_concurrency(), paused: true}
      ]

    Tuist.Environment.swift_registry_sync_mode?() ->
      swift_registry_sync_queues

    true ->
      base = base_queues
      base = if Tuist.Environment.delegate_process_build?(), do: base, else: base ++ [process_build_queue]

      base =
        if Tuist.Environment.delegate_process_bazel_tests?(),
          do: base,
          else: base ++ [process_bazel_tests_queue]

      base =
        if Tuist.Environment.delegate_process_snapshots?(),
          do: base,
          else: base ++ [process_snapshots_queue]

      if Tuist.Environment.delegate_process_xcresult?(), do: base, else: base ++ [process_xcresult_queue]
  end

# Leader-only Oban work (Cron, Pruner, Lifeline) runs on whichever node wins
# the peer election. Web pods are the only leader-eligible nodes; every other
# role gets `peer: false`. Oban Met is also limited to the web tier, and its
# estimate function is installed by a regular migration rather than created at
# runtime by least-privilege app roles. The crontab, peer rule, and Met gate are
# derived by `Tuist.Oban.RuntimeConfig`, which is unit-tested against every
# value of `Tuist.Environment.modes/0` so a future denylist regression — like
# the one where `:xcresult_processor` shipped leader-eligible with an empty
# crontab and silently halted every cron job — fails CI before it lands in prod.
mode = Tuist.Environment.mode()

swift_registry_sync_enabled =
  "SWIFT_REGISTRY_SYNC_ENABLED"
  |> System.get_env("true")
  |> String.downcase()
  |> Kernel.in(["1", "true"])

crontab =
  RuntimeConfig.crontab(
    mode,
    env,
    Tuist.Environment.tuist_hosted?(),
    swift_registry_sync_enabled?: swift_registry_sync_enabled,
    artifact_retention_days: Tuist.Environment.artifact_retention_days()
  )

# Tuist.Application starts Met after Oban (`RuntimeChildren.oban_met/1`).
config :oban_met,
  auto_start: false,
  reporter: [auto_migrate: false]

config :tuist, Oban,
  queues: oban_queues,
  plugins: [
    # Retain completed jobs just long enough to outlive the
    # AutomationScheduler per-alert dedup window: it skips re-enqueuing an
    # evaluation that ran within the alert's `cadence`, which is validated
    # to <= 1h (Tuist.Automations.Alerts.Alert). 2h keeps a 2x margin over
    # that cap while holding oban_jobs at tens of thousands of rows. `limit`
    # lets one pass clear the steady churn (the :default queue alone
    # produces millions/week).
    {Oban.Pruner, max_age: 60 * 60 * 2, limit: 50_000},
    {Oban.Lifeline, rescue_after: to_timeout(minute: 30)},
    # No Oban.Reindexer: on PostgreSQL 16 only the table owner may REINDEX,
    # and managed deployments run as a role that doesn't own oban_jobs. The
    # oban-jobs-args-index-large alert in infra/helm/k8s-monitoring/alerts.md
    # says when to rebuild by hand.
    {Oban.Cron, crontab: crontab}
  ]

if !RuntimeConfig.peer_eligible?(mode) do
  config :tuist, Oban, peer: false
end

# Oban stamps this onto `oban_jobs.attempted_by`, which is what makes per-Pod
# throughput answerable: given the Pod a failure came from, the jobs it
# completed over the same window say whether it was wedged or working.
if pod_name do
  config :tuist, Oban, node: pod_name
end

# Registry config.
#
# The bucket name is shared across ecosystems (one Tigris bucket). The web
# runtime receives a dedicated registry object-storage configuration so its
# operations pages do not reuse the account-artifact credentials.
# `swift_*` keys are scoped to the Swift Package Registry sync workers.
# `Tuist.Registry.Swift.SyncWorker` is cron-fired by the :web leader
# and inserts jobs into the `:swift_registry_sync` queue. The
# swift-registry-sync pod (`TUIST_MODE=swift_registry_sync`) consumes
# them plus the `:swift_registry_release` jobs each SyncWorker enqueues
# per missing tag.
swift_registry_sync_allowlist =
  case System.get_env("SWIFT_REGISTRY_SYNC_ALLOWLIST") do
    nil -> nil
    "" -> nil
    value -> value |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
  end

# The batch size has to stay under the GitHub request budget a single pass can
# spend: each package costs at least one tag-listing request, plus one per extra
# page. A limit above the budget exhausts the quota mid-pass, which is what the
# July 2026 registry incident hit while the pod still reported healthy. An
# explicitly configured limit that cannot be honoured is rejected rather than
# clamped, so a typo surfaces at boot instead of silently halving coverage.
swift_registry_sync_limit =
  case System.get_env("SWIFT_REGISTRY_SYNC_LIMIT") do
    nil ->
      600

    value ->
      case Integer.parse(value) do
        {limit, ""} when limit > 0 ->
          limit

        _ ->
          raise "SWIFT_REGISTRY_SYNC_LIMIT must be a positive integer, got: #{inspect(value)}"
      end
  end

first_registry_env = fn names ->
  Enum.find_value(names, fn name ->
    case System.get_env(name) do
      value when value not in [nil, ""] -> value
      _ -> nil
    end
  end)
end

legacy_registry_s3_names =
  if Tuist.Environment.swift_registry_sync_mode?() do
    %{
      endpoint: ["S3_ENDPOINT"],
      host: ["S3_HOST"],
      region: ["S3_REGION"],
      access_key_id: ["S3_ACCESS_KEY_ID"],
      secret_access_key: ["S3_SECRET_ACCESS_KEY"]
    }
  else
    %{endpoint: [], host: [], region: [], access_key_id: [], secret_access_key: []}
  end

registry_bucket = first_registry_env.(["TUIST_REGISTRY_S3_BUCKET", "S3_REGISTRY_BUCKET"])

registry_s3_endpoint =
  first_registry_env.(["TUIST_REGISTRY_S3_ENDPOINT"] ++ legacy_registry_s3_names.endpoint)

registry_s3_host =
  first_registry_env.(["TUIST_REGISTRY_S3_HOST"] ++ legacy_registry_s3_names.host)

registry_s3_region =
  first_registry_env.(["TUIST_REGISTRY_S3_REGION"] ++ legacy_registry_s3_names.region) || "auto"

registry_s3_access_key_id =
  first_registry_env.(["TUIST_REGISTRY_S3_ACCESS_KEY_ID"] ++ legacy_registry_s3_names.access_key_id)

registry_s3_secret_access_key =
  first_registry_env.(["TUIST_REGISTRY_S3_SECRET_ACCESS_KEY"] ++ legacy_registry_s3_names.secret_access_key)

{registry_s3_scheme, registry_s3_host, registry_s3_port} =
  case registry_s3_endpoint do
    nil ->
      {"https://", registry_s3_host, nil}

    endpoint ->
      uri = URI.parse(endpoint)
      {"#{uri.scheme || "https"}://", uri.host || registry_s3_host, uri.port}
  end

registry_s3_values = [
  {"registry bucket", registry_bucket},
  {"registry object-storage endpoint or host", registry_s3_host},
  {"registry object-storage access key", registry_s3_access_key_id},
  {"registry object-storage secret key", registry_s3_secret_access_key}
]

missing_registry_s3_values =
  Enum.filter(registry_s3_values, fn {_name, value} -> value in [nil, ""] end)

if registry_bucket not in [nil, ""] and missing_registry_s3_values != [] do
  names = Enum.map_join(missing_registry_s3_values, ", ", fn {name, _value} -> name end)
  raise "Registry object storage requires #{names} to be set; refusing to boot"
end

registry_s3_config =
  if missing_registry_s3_values == [] do
    then(
      [
        scheme: registry_s3_scheme,
        host: registry_s3_host,
        region: registry_s3_region,
        virtual_host: false,
        access_key_id: registry_s3_access_key_id,
        secret_access_key: registry_s3_secret_access_key
      ],
      fn config ->
        if is_nil(registry_s3_port), do: config, else: Keyword.put(config, :port, registry_s3_port)
      end
    )
  else
    []
  end

config :tuist, :registry,
  bucket: registry_bucket,
  s3_config: registry_s3_config,
  url: System.get_env("TUIST_REGISTRY_URL"),
  swift_github_token: System.get_env("SWIFT_REGISTRY_GITHUB_TOKEN"),
  # When set, the mirror authenticates as this GitHub App installation and the
  # personal access token above is only the fallback. Accepts the organization
  # the App is installed on (resolved and cached at runtime) or a numeric
  # installation id. See `Tuist.Registry.swift_registry_github_token/0`.
  swift_github_app_installation: System.get_env("SWIFT_REGISTRY_GITHUB_APP_INSTALLATION"),
  swift_sync_enabled: swift_registry_sync_enabled,
  swift_sync_allowlist: swift_registry_sync_allowlist,
  swift_sync_limit: swift_registry_sync_limit

# In swift-registry-sync mode the BEAM only talks to the registry object-storage
# bucket, so the dedicated configuration can also be the global ExAws
# configuration. No other queue runs in this pod, so the override never reaches
# an account-artifact Storage call.
if Tuist.Environment.swift_registry_sync_mode?() do
  if missing_registry_s3_values != [] do
    names = Enum.map_join(missing_registry_s3_values, ", ", fn {name, _value} -> name end)
    raise "TUIST_MODE=swift_registry_sync requires #{names} to be set; refusing to boot"
  end

  config :ex_aws, :s3, Keyword.drop(registry_s3_config, [:access_key_id, :secret_access_key])

  config :ex_aws,
    access_key_id: registry_s3_access_key_id,
    secret_access_key: registry_s3_secret_access_key,
    region: registry_s3_region
end

# Cache tokens are signed with their own keypair where one is configured, so a
# cache node can be handed a half that reads them and cannot mint them. Parsed
# and proven here rather than per token: a key that cannot sign would otherwise
# boot cleanly and fail the token exchange on the first request.
cache_token_signing_jwk =
  case Tuist.Environment.secret_key_cache_tokens(secrets) do
    nil -> nil
    pem -> Tuist.CacheGuardian.signing_jwk!(pem)
  end

# ID tokens carry Boruta's issuer as `iss`, which must equal the `issuer` the
# OpenID Provider metadata advertises (OpenID Connect Discovery 1.0, section 3).
config :boruta, Boruta.Oauth, issuer: Tuist.Environment.app_url([route_type: :app], secrets)

config :tuist, Tuist.CacheGuardian,
  issuer: "tuist",
  allowed_algos: ["ES256"],
  secret_key: cache_token_signing_jwk

Tuist.Environment.validate_secret_keys!(secrets)

# Guardian
config :tuist, Tuist.Guardian,
  issuer: "tuist",
  secret_key: Tuist.Environment.secret_key_tokens(secrets),
  previous_secret_key: Tuist.Environment.secret_key_tokens_previous(secrets),
  previous_secret_key_access_until: Tuist.Environment.secret_key_tokens_previous_access_until(secrets),
  secret_fetcher: Tuist.Guardian.SecretFetcher

if version = Tuist.Environment.get([:personal_grant, :cli_update_version], secrets) do
  config :tuist, :cli_update_version, Version.parse!(version)
end

# This release only verifies personal grants. Migration settings must have no effect.
if public_key = Tuist.Environment.get([:personal_grant, :public_key], secrets) do
  <<key::binary-size(32)>> = Base.url_decode64!(public_key, padding: false)
  config :tuist, :personal_grant_public_key, JOSE.JWK.from_okp({:Ed25519, key})
end

# Prometheus
config :tuist, Tuist.PromEx,
  disabled: not Tuist.Environment.prometheus_enabled?(),
  manual_metrics_start_delay: :no_delay,
  drop_metrics_groups: [],
  grafana: :disabled,
  # `PromEx.ETSCronFlusher` renders the whole metric set and discards it on
  # this interval. `Tuist.PromEx.StripedPeep` frees nothing on read, so the
  # only thing a short interval buys is CPU spent on exports nobody reads.
  ets_flush_interval: to_timeout(minute: 30),
  metrics_server: [
    port: 9091,
    auth_strategy: :none
  ]

if otel_endpoint do
  config :opentelemetry,
    span_processor: :batch,
    resource: [
      service: [
        name: "tuist-server",
        namespace: "tuist",
        version: to_string(Tuist.Environment.version())
      ],
      deployment: [environment: to_string(env)]
    ]

  config :opentelemetry_exporter,
    otlp_protocol: :grpc,
    otlp_endpoint: otel_endpoint
else
  config :opentelemetry,
    traces_exporter: :none
end

config :tuist,
       :runner_cache_volumes_namespace,
       System.get_env("TUIST_RUNNER_CACHE_VOLUMES_NAMESPACE", System.get_env("TUIST_RUNNERS_NAMESPACE", "tuist-runners"))

config :tuist,
       :runner_cache_volumes_sa_name,
       System.get_env("TUIST_RUNNER_CACHE_VOLUMES_SA_NAME", "tuist-runner-cache-volumes")
