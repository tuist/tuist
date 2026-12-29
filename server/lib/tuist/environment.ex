defmodule Tuist.Environment do
  @moduledoc false

  require Logger

  # Baked at compile time. Production images build with MIX_ENV=prod and
  # then pick a runtime deployment target via TUIST_DEPLOY_ENV (see env/0)
  # so one image can serve canary, staging, or production. Test/dev
  # builds ignore TUIST_DEPLOY_ENV so tests can't accidentally flip into
  # a prod-like mode.
  @compile_env Mix.env()
  @dev_all_locales Application.compile_env(:tuist, :dev_all_locales, false)

  @runtime_envs ~w(prod can stag preview)
  @default_database_schema "public"
  @postgres_identifier_regex ~r/^[a-zA-Z_][a-zA-Z0-9_]*$/
  # Id of the single key every ciphertext was written under before the key
  # ring, so its tag stays `AES.GCM.V1`.
  @legacy_encryption_key_id "V1"
  @encryption_key_id_regex ~r/\A[A-Za-z0-9_.-]{1,32}\z/
  @agent_auth_default_trusted_providers [
    %{
      "issuer" => "https://auth0.openai.com/",
      "jwks_uri" => "https://auth.openai.com/.well-known/jwks.json"
    }
  ]
  @artifact_retention_environment_variables %{
    cache_artifacts: "TUIST_CACHE_ARTIFACT_RETENTION_DAYS",
    app_previews: "TUIST_APP_PREVIEW_RETENTION_DAYS",
    build_archives: "TUIST_BUILD_ARCHIVE_RETENTION_DAYS",
    run_artifacts: "TUIST_RUN_ARTIFACT_RETENTION_DAYS",
    test_attachments: "TUIST_TEST_ATTACHMENT_RETENTION_DAYS",
    shard_bundles: "TUIST_SHARD_BUNDLE_RETENTION_DAYS"
  }

  # Every supported pod role. `mode/0` raises on any other value of
  # TUIST_MODE so a deployment-manifest typo (`processsor`, `ingest`,
  # ...) fails the pod fast at boot rather than landing it in `:web`
  # silently — exactly the failure mode that previously masked the
  # xcresult-processor leader-election bug.
  @modes [:web, :processor, :xcresult_processor, :swift_registry_sync]

  @doc """
  All pod roles `mode/0` may return. Stable list — used by
  `Tuist.Oban.RuntimeConfig` tests to assert that no future role
  accidentally regains leader eligibility or the full crontab.
  """
  def modes, do: @modes

  def env do
    # Gate on the stringified compile env rather than matching the `:prod`
    # atom directly: `@compile_env` is a compile-time literal, so a
    # `:prod <- @compile_env` match trips Elixir's type checker in test/dev
    # builds (and narrowing `env/0` to that literal poisons every caller
    # that compares `env()` against another env atom).
    with "prod" <- Atom.to_string(@compile_env),
         deploy_env when deploy_env in @runtime_envs <- System.get_env("TUIST_DEPLOY_ENV") do
      String.to_existing_atom(deploy_env)
    else
      _ -> @compile_env
    end
  end

  # Long-form name of the current deployment environment, matching what
  # cache/registry/kura already ship and what the Sentry ecosystem
  # expects. Alert rules and dashboards filter on string equality, so
  # every service that reports errors has to agree on the same spelling.
  def deploy_env_name do
    case env() do
      :prod -> "production"
      :can -> "canary"
      :stag -> "staging"
      :preview -> "preview"
      :dev -> "development"
      :test -> "test"
      other -> Atom.to_string(other)
    end
  end

  def server_version_identifier do
    System.get_env("TUIST_SERVER_VERSION_IDENTIFIER") ||
      if dev?() do
        case System.cmd("git", ["rev-parse", "--abbrev-ref", "HEAD"]) do
          {branch, 0} -> String.trim(branch)
          _ -> nil
        end
      end
  end

  @doc ~S"""
  Returns an list with all the supported environments.
  """
  def all_envs, do: [:dev, :test, :preview, :can, :stag, :prod]

  def blocked_account_handles, do: Application.fetch_env!(:tuist, :blocked_account_handles)

  def blocked_project_handles, do: Application.fetch_env!(:tuist, :blocked_project_handles)

  def test? do
    @compile_env == :test
  end

  def dev? do
    @compile_env == :dev
  end

  def stag? do
    env() == :stag
  end

  def can? do
    env() == :can
  end

  def prod? do
    env() == :prod
  end

  @doc """
  Worktree suffix from `TUIST_DEV_INSTANCE`, set by the mise
  `dev_instance_env.sh` hook. Used to scope ports, DB names, kind
  cluster names, and similar per-worktree resources so multiple
  worktrees can run side by side without colliding. Returns 0 when
  unset (CI, ad-hoc scripts) or when the value isn't a valid integer.
  """
  def dev_instance_suffix do
    case System.get_env("TUIST_DEV_INSTANCE") do
      value when is_binary(value) and value != "" ->
        case Integer.parse(value) do
          {n, ""} -> n
          _ -> 0
        end

      _ ->
        0
    end
  end

  def truthy?(value) do
    Enum.member?(["1", "true", "TRUE", "yes", "YES"], value)
  end

  @doc """
  Pod role. Controls which subsystems the BEAM brings up at boot:

    * `:web` (default) — full Phoenix endpoint, every Oban queue, every
      ingestion buffer. What the existing server pods run.
    * `:processor` — no Phoenix listener, narrowed Oban queue set to
      `:process_build` and `:process_bazel_tests`. Booted by
      processor-deployment.yaml.
    * `:xcresult_processor` — no Phoenix listener, Oban queue set
      narrowed to `:process_xcresult`. Runs inside a Tart VM on the
      macOS Mac mini fleet (the only place the macOS-only xcresult worker
      can load). Booted by xcresult-processor-deployment.yaml.
    * `:swift_registry_sync` — no Phoenix listener, Oban queue set
      narrowed to `:swift_registry_sync` + `:swift_registry_release`.
      Consumes jobs enqueued by the `:web` pod's cron, fetches Swift
      packages from GitHub, and writes archives + metadata into the
      registry S3 bucket. The standalone `registry` Phoenix app reads
      back from the same bucket. Booted by
      swift-registry-sync-deployment.yaml. Future ecosystems get
      their own mode (e.g. `:maven_registry_sync`) and Deployment.

  Read once from `TUIST_MODE`. Add new modes here when the supervision tree
  needs another shape (e.g. a future `:scheduler` or `:ingest`).
  """
  def mode, do: mode(System.get_env("TUIST_MODE"))

  @doc """
  Pure variant of `mode/0` that takes the raw `TUIST_MODE` value
  directly. Exposed so callers (tests, future config tooling) can
  exercise the parser without stubbing `System.get_env/1`.
  """
  def mode(nil), do: :web
  def mode(""), do: :web
  def mode("web"), do: :web
  def mode("processor"), do: :processor
  def mode("xcresult_processor"), do: :xcresult_processor
  def mode("swift_registry_sync"), do: :swift_registry_sync

  def mode(other) do
    raise """
    Unknown TUIST_MODE=#{inspect(other)}.
    Expected one of #{inspect(@modes)}, or unset/empty for #{inspect(:web)}.
    """
  end

  def web?, do: mode() == :web

  def processor_mode?, do: mode() == :processor

  def xcresult_processor_mode?, do: mode() == :xcresult_processor

  def swift_registry_sync_mode?, do: mode() == :swift_registry_sync

  def database_url(secrets \\ secrets()) do
    System.get_env("DATABASE_URL") || get([:database_url], secrets)
  end

  def ipv4_database_url(secrets \\ secrets()) do
    System.get_env("TUIST_IPV4_DATABASE_URL") || get([:ipv4_database_url], secrets)
  end

  def database_schema do
    "TUIST_DATABASE_SCHEMA" |> System.get_env() |> database_schema()
  end

  def database_schema(nil), do: @default_database_schema
  def database_schema(""), do: @default_database_schema

  def database_schema(schema) when is_binary(schema) do
    validate_postgres_identifier!(schema, "TUIST_DATABASE_SCHEMA")
  end

  def default_database_schema?(schema \\ database_schema()) do
    schema == @default_database_schema
  end

  def migration_database_url do
    case System.get_env("TUIST_MIGRATION_DATABASE_URL") do
      url when is_binary(url) and url != "" -> url
      _ -> nil
    end
  end

  def database_runtime_role do
    case System.get_env("TUIST_DATABASE_RUNTIME_ROLE") do
      role when is_binary(role) and role != "" -> role
      _ -> nil
    end
  end

  def database_processor_role do
    case System.get_env("TUIST_DATABASE_PROCESSOR_ROLE") do
      role when is_binary(role) and role != "" -> role
      _ -> nil
    end
  end

  def database_swift_registry_sync_role do
    case System.get_env("TUIST_DATABASE_SWIFT_REGISTRY_SYNC_ROLE") do
      role when is_binary(role) and role != "" -> role
      _ -> nil
    end
  end

  @doc """
  Role backing the Grafana Product Usage dashboard. Set only for managed CNPG
  migration Jobs; unset leaves the role's grants untouched.
  """
  def database_grafana_role do
    case System.get_env("TUIST_DATABASE_GRAFANA_ROLE") do
      role when is_binary(role) and role != "" -> role
      _ -> nil
    end
  end

  def database_config_from_url(url) do
    parsed_url = URI.parse(url)

    [username, password] =
      parsed_url.userinfo
      |> String.split(":", parts: 2)
      |> Enum.map(&URI.decode/1)

    [
      database: String.replace_prefix(parsed_url.path, "/", ""),
      username: username,
      password: password,
      hostname: parsed_url.host,
      port: parsed_url.port || 5432
    ]
  end

  def validate_postgres_identifier!(identifier, environment_variable_name) do
    if Regex.match?(@postgres_identifier_regex, identifier) do
      identifier
    else
      raise "#{environment_variable_name} must be a valid unquoted PostgreSQL identifier, " <>
              "got: #{inspect(identifier)}"
    end
  end

  def quote_postgres_identifier(identifier) do
    ~s("#{String.replace(to_string(identifier), "\"", "\"\"")}")
  end

  def network_trusted_report_publishing_enabled?(
        hosted \\ tuist_hosted?(),
        enabled \\ Application.get_env(:tuist, :network_trusted_report_publishing, false)
      ) do
    not hosted and enabled == true
  end

  @doc """
  The largest body, compressed or inflated, a credential-free report may send
  (`TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES`). The endpoint's parser
  limit still applies above it.
  """
  def network_trusted_insights_max_body_bytes do
    Application.get_env(:tuist, :network_trusted_insights_max_body_bytes, 8_000_000)
  end

  @doc """
  How many times the default item and structure limits a credential-free
  report may reach (`TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER`).
  """
  def network_trusted_insights_limit_multiplier do
    Application.get_env(:tuist, :network_trusted_insights_limit_multiplier, 1)
  end

  def network_trusted_cache_access_enabled?(
        hosted \\ tuist_hosted?(),
        enabled \\ Application.get_env(:tuist, :network_trusted_cache_access, false)
      ) do
    not hosted and enabled == true
  end

  def sso_require_login_domain_verification?(
        enabled \\ Application.get_env(:tuist, :sso_require_login_domain_verification, false)
      ) do
    enabled == true
  end

  def tuist_hosted? do
    truthy?(System.get_env("TUIST_CLOUD_HOSTED", "0")) or
      truthy?(System.get_env("TUIST_HOSTED", "0"))
  end

  def organization_context_opt_in? do
    truthy?(System.get_env("TUIST_ORGANIZATION_CONTEXT_ENABLED"))
  end

  @doc """
  Whether this deployment offers Tuist Runners, which every account on it can
  use. Every deployment does except self-hosted installations, which have no
  runner fleet.

  This is also the source of truth for co-located private Kura cache
  infrastructure.
  """
  def runners_available?(env \\ env(), hosted \\ tuist_hosted?()) do
    not self_hosted?(env, hosted)
  end

  # A self-hosted server runs as production (or canary) without `TUIST_HOSTED`,
  # which Tuist's managed deployments set. Development, test, staging and
  # preview never run as production or canary.
  defp self_hosted?(env, hosted), do: env in [:can, :prod] and not hosted

  # Enable only after every web/ingestion and build-processor replica accepts the expanded limit.
  # Before a downgrade, disable and drain in-flight reports before rolling back.
  def expanded_build_metadata_enabled? do
    truthy?(System.get_env("TUIST_EXPANDED_BUILD_METADATA_ENABLED", "0"))
  end

  def kura_capacity_admission_required? do
    tuist_hosted?() and truthy?(System.get_env("TUIST_KURA_CAPACITY_ADMISSION_ENABLED", "0"))
  end

  def turnstile_enabled? do
    truthy?(System.get_env("TUIST_TURNSTILE_ENABLED", "0"))
  end

  def turnstile_required? do
    tuist_hosted?() and turnstile_enabled?()
  end

  @doc """
  The comma-separated account IDs in `TUIST_LEGACY_BITRISE_ACCOUNT_IDS` that
  may still use the retiring Bitrise repository mapping (`Tuist.OIDC`).
  Entries that aren't account IDs are ignored, so a typo grants nobody.
  """
  def legacy_bitrise_account_ids(value \\ System.get_env("TUIST_LEGACY_BITRISE_ACCOUNT_IDS")) do
    for entry <- String.split(value || "", ","),
        {id, ""} <- [Integer.parse(String.trim(entry))],
        id > 0,
        do: id
  end

  def turnstile_site_key(secrets \\ secrets()) do
    System.get_env("TUIST_TURNSTILE_SITE_KEY") || get([:turnstile, :site_key], secrets)
  end

  def turnstile_secret_key(secrets \\ secrets()) do
    System.get_env("TUIST_TURNSTILE_SECRET_KEY") || get([:turnstile, :secret_key], secrets)
  end

  @doc """
  Whether the public-page Turnstile challenge is armed on this
  deployment. Read straight off the env at request time so an ops
  flip via `helm upgrade --set env.TUIST_PUBLIC_PAGE_CHALLENGE_ENABLED`
  is picked up without a full restart on the next pod rotation.
  """
  def public_page_challenge_enabled? do
    truthy?(System.get_env("TUIST_PUBLIC_PAGE_CHALLENGE_ENABLED", "0"))
  end

  @doc """
  True when the public-page challenge should be enforced on this
  deployment. Same shape as `turnstile_required?/0`: only the
  tuist-hosted plane is gated so on-premise installs are not
  interfering with their own dashboards.
  """
  def public_page_challenge_required? do
    tuist_hosted?() and public_page_challenge_enabled?()
  end

  @doc """
  How long a solved Turnstile challenge counts as fresh in the
  session, in seconds. Default is four hours so a legitimate anon
  visitor browsing across multiple public projects during a work
  session only sees the interstitial once, while a stale session
  from a shared device still expires within one workday.
  """
  def public_page_challenge_freshness do
    case System.get_env("TUIST_PUBLIC_PAGE_CHALLENGE_FRESHNESS_SECONDS") do
      value when is_binary(value) and value != "" ->
        case Integer.parse(value) do
          {seconds, _} when seconds > 0 -> seconds
          _ -> 4 * 60 * 60
        end

      _ ->
        4 * 60 * 60
    end
  end

  @coverage_retention_defaults %{files: 31, runs: 365}
  @coverage_retention_environment_variables %{
    files: "TUIST_COVERAGE_FILE_RETENTION_DAYS",
    runs: "TUIST_COVERAGE_RUN_RETENTION_DAYS"
  }

  @doc """
  How long coverage rows are kept, in days: `files` for the per-file detail
  in ClickHouse (`coverage_files`, 31 by default) and `runs` for the run
  totals in the PostgreSQL ledger (`coverage_reports`, 365 by default,
  pruned daily). A commit's totals
  and per-file figures (`coverage_commits`, `coverage_file_deltas`) outlive
  the detail. The tables' time-to-live is set from these when
  they are created, or when `mix tuist.coverage.retention` (in a release,
  `Tuist.Release.apply_coverage_retention/0`) re-applies them.
  """
  def coverage_retention_days(environment \\ System.get_env()) when is_map(environment) do
    Map.new(@coverage_retention_defaults, fn {kind, default} ->
      variable = Map.fetch!(@coverage_retention_environment_variables, kind)
      {kind, parse_artifact_retention_days(Map.get(environment, variable), variable) || default}
    end)
  end

  @doc """
  How long a commit's coverage (`coverage_commits`, in PostgreSQL) is kept,
  in days, by when the commit was made: `commits` for the default branch and
  any branch (`TUIST_COVERAGE_COMMIT_RETENTION_DAYS`, three years by default,
  so a project's trend reaches that far back) and `pull_requests` for the
  commits pull requests added (`TUIST_COVERAGE_PULL_REQUEST_COMMIT_RETENTION_DAYS`,
  90 by default).
  """
  def coverage_commit_retention_days(environment \\ System.get_env()) when is_map(environment) do
    for {kind, variable, default} <- [
          {:commits, "TUIST_COVERAGE_COMMIT_RETENTION_DAYS", 1095},
          {:pull_requests, "TUIST_COVERAGE_PULL_REQUEST_COMMIT_RETENTION_DAYS", 90}
        ],
        into: %{} do
      {kind, parse_artifact_retention_days(Map.get(environment, variable), variable) || default}
    end
  end

  @doc """
  The size, in bytes, of a run's coverage above which a client that processed
  the result bundle itself uploads the coverage to object storage instead of
  sending it inline with the run. Set with
  `TUIST_COVERAGE_INLINE_THRESHOLD_BYTES`; 500 KB by default. The request body
  limit the inline form is held to applies after a compressed body is
  inflated, and coverage compresses tenfold to fiftyfold, so the default stays
  under it however a client measures the coverage: the Xcode CLI compares the
  uncompressed size, while older Xcode CLIs, Mix and Gradle compare the
  compressed size.
  """
  def coverage_inline_threshold_bytes(environment \\ System.get_env()) when is_map(environment) do
    case Map.get(environment, "TUIST_COVERAGE_INLINE_THRESHOLD_BYTES") do
      nil -> 500_000
      value -> parse_artifact_retention_days(value, "TUIST_COVERAGE_INLINE_THRESHOLD_BYTES") || 500_000
    end
  end

  @doc """
  The most bytes an uploaded coverage report may inflate to before its
  publication is cancelled, from `TUIST_COVERAGE_MAX_INFLATED_BYTES`; 2 GB by
  default. DEFLATE expands up to about 1000:1, so without a ceiling a small
  upload could fill the disk it is inflated to. A quarter of it bounds the
  compressed upload, which is refused before it is downloaded
  (`Tuist.Tests.Workers.PublishCoverageWorker.download/4`).
  """
  def coverage_max_inflated_bytes(environment \\ System.get_env()) when is_map(environment) do
    parse_artifact_retention_days(
      Map.get(environment, "TUIST_COVERAGE_MAX_INFLATED_BYTES"),
      "TUIST_COVERAGE_MAX_INFLATED_BYTES"
    ) ||
      2_000_000_000
  end

  @git_history_environment_variables %{
    window_days: "TUIST_GIT_HISTORY_WINDOW_DAYS",
    window_commits: "TUIST_GIT_HISTORY_WINDOW_COMMITS",
    deepen_budget_seconds: "TUIST_GIT_HISTORY_DEEPEN_BUDGET_SECONDS",
    upload_batch_size: "TUIST_GIT_HISTORY_UPLOAD_BATCH_SIZE",
    commit_file_limit: "TUIST_GIT_HISTORY_COMMIT_FILE_LIMIT"
  }

  @doc """
  The server-wide Git history settings set through the environment, as a map
  of the keys `Tuist.GitHistory.settings/1` merges over its defaults. Only the
  variables that are set appear, each a positive integer.
  """
  def git_history_defaults(environment \\ System.get_env()) when is_map(environment) do
    Enum.reduce(@git_history_environment_variables, %{}, fn {key, variable}, acc ->
      case parse_artifact_retention_days(Map.get(environment, variable), variable) do
        nil -> acc
        value -> Map.put(acc, key, value)
      end
    end)
  end

  def artifact_retention_days(environment \\ System.get_env()) when is_map(environment) do
    Enum.reduce(@artifact_retention_environment_variables, %{}, fn {resource_type, environment_variable}, acc ->
      case parse_artifact_retention_days(Map.get(environment, environment_variable), environment_variable) do
        nil -> acc
        days -> Map.put(acc, resource_type, days)
      end
    end)
  end

  defp parse_artifact_retention_days(nil, _environment_variable), do: nil

  defp parse_artifact_retention_days(value, environment_variable) when is_binary(value) do
    value = String.trim(value)

    case Integer.parse(value) do
      _ when value == "" -> nil
      {days, ""} when days > 0 -> days
      _ -> raise_invalid_artifact_retention_days(environment_variable, value)
    end
  end

  defp parse_artifact_retention_days(value, environment_variable) do
    raise_invalid_artifact_retention_days(environment_variable, value)
  end

  defp raise_invalid_artifact_retention_days(environment_variable, value) do
    raise "#{environment_variable} must be a positive integer number of days, got: #{inspect(value)}"
  end

  def test_user_login_enabled? do
    dev?() or truthy?(System.get_env("TUIST_TEST_USER_LOGIN_ENABLED", "0"))
  end

  def dev_all_locales?, do: @dev_all_locales

  # Both :dev and :test compile a single locale ("en") by default so Gettext
  # doesn't generate all locale modules on every cold compile. Tests that
  # genuinely exercise other locales are tagged `:locale` and only run when
  # TUIST_DEV_ALL_LOCALES=1 flips this back to the full set.
  def single_locale?, do: (dev?() or test?()) and not dev_all_locales?()

  def log_level do
    "TUIST_LOG_LEVEL" |> System.get_env("info") |> String.to_atom()
  end

  def use_ssl_for_database? do
    truthy?(System.get_env("TUIST_USE_SSL_FOR_DATABASE", "1"))
  end

  # Verification is opt-in so upgrades keep connecting to databases whose
  # certificates chain to a private CA (RDS, Cloud SQL, self-managed).
  # Postgrex verifies the peer and hostname by default for `true` and keyword
  # lists, and sets SNI from the host of each connection, so neither is pinned
  # here. `true` also defers loading the OS trust store to connect time.
  #
  # TUIST_DATABASE_SSL_SERVER_NAME names the host the certificate must match
  # when it differs from the one dialed: CNPG's PgBouncer pooler presents the
  # cluster's `<cluster>-rw` certificate, which does not list the pooler's
  # Service. It is sent as SNI and checked as the hostname.
  def database_ssl_options do
    ca_cert_file = System.get_env("TUIST_DATABASE_SSL_CA_CERT_FILE")

    server_name =
      case System.get_env("TUIST_DATABASE_SSL_SERVER_NAME") do
        name when name in [nil, ""] -> []
        name -> [server_name_indication: String.to_charlist(name)]
      end

    cond do
      not truthy?(System.get_env("TUIST_DATABASE_SSL_VERIFY", "0")) -> [verify: :verify_none]
      ca_cert_file in [nil, ""] and server_name == [] -> true
      ca_cert_file in [nil, ""] -> [cacerts: :public_key.cacerts_get()] ++ server_name
      true -> [cacertfile: validate_database_ca_cert_file!(ca_cert_file)] ++ server_name
    end
  end

  defp validate_database_ca_cert_file!(path) do
    with {:ok, pem} <- File.read(path),
         true <- Enum.any?(:public_key.pem_decode(pem), &match?({:Certificate, _, _}, &1)) do
      path
    else
      _ ->
        raise "TUIST_DATABASE_SSL_CA_CERT_FILE must point to a readable PEM file with CA certificates, got: #{inspect(path)}"
    end
  end

  def dev_use_remote_storage? do
    not dev?() or truthy?(System.get_env("TUIST_DEV_USE_REMOTE_STORAGE", "0"))
  end

  def kura_lvm_region_ids do
    "TUIST_KURA_LVM_REGIONS"
    |> System.get_env("")
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  def kura_thin_region_ids do
    "TUIST_KURA_THIN_REGIONS"
    |> System.get_env("")
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  def kura_thin_enrolled_region_ids do
    "TUIST_KURA_THIN_ENROLLED_REGIONS"
    |> System.get_env("")
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  def kura_available_region_ids do
    "TUIST_KURA_AVAILABLE_REGIONS"
    |> System.get_env("")
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  def kura_runtime_image_tag(secrets \\ secrets()) do
    System.get_env("TUIST_KURA_RUNTIME_IMAGE_TAG") || get([:kura, :runtime_image_tag], secrets)
  end

  @doc """
  Whether this process is the deployment that owns the Kura control
  plane. Booting in web mode is not proof: an ops eval Job boots the
  application with the server's envFrom secrets but not its manifest env
  list, and its reconcile would read the secrets-blob runtime-tag
  fallback (a stale blob tag superseded a live rollout on staging that
  way). The helm-injected env var is the discriminator that fails safe:
  only the server Deployment's manifest carries it.
  """
  def kura_control_plane? do
    case System.get_env("TUIST_KURA_RUNTIME_IMAGE_TAG") do
      tag when is_binary(tag) and tag != "" -> true
      _ -> false
    end
  end

  @doc """
  Account handles of the Tuist-owned accounts that make up wave 0 (the
  canary) of a progressive Kura runtime rollout. Comma-separated in
  `TUIST_KURA_CANARY_ACCOUNT_HANDLES`; matching is case-insensitive.
  """
  def kura_canary_account_handles do
    "TUIST_KURA_CANARY_ACCOUNT_HANDLES"
    |> System.get_env("")
    |> String.split(",", trim: true)
    |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
    |> Enum.reject(&(&1 == ""))
  end

  @doc """
  Per-environment override of the rollout pacing default ("progressive"
  or "expedited"). Unset, production paces progressively and every other
  environment fans out expedited. Exists for the staging drills that
  exercise progressive mode through real releases before production
  enablement (spec #79 rollout plan).
  """
  def kura_rollout_pacing do
    case System.get_env("TUIST_KURA_ROLLOUT_PACING") do
      value when value in ["progressive", "expedited"] -> value
      _ -> nil
    end
  end

  @doc """
  Image tag the deploy explicitly asked to expedite (the deployment-input
  form of the expedite verb, used for rollbacks to a proven tag). Only a
  rollout created for exactly this tag starts expedited, so the value
  cannot leak onto a later unrelated rollout.
  """
  def kura_rollout_expedite_tag do
    case System.get_env("TUIST_KURA_ROLLOUT_EXPEDITE_TAG") do
      nil -> nil
      value -> with "" <- String.trim(value), do: nil
    end
  end

  @doc """
  Webhook URL for best-effort internal ops notifications (Kura rollout
  lifecycle). Context only — Grafana owns paging — so an unset value
  disables the notifications rather than failing anything.
  """
  def ops_slack_webhook_url(secrets \\ secrets()) do
    System.get_env("TUIST_OPS_SLACK_WEBHOOK_URL") || get([:ops, :slack_webhook_url], secrets)
  end

  @doc """
  The public peer failover IP for a bare-metal region, or `nil` when none is
  configured. Self-hosted nodes resolve a region's `peer.` host to this IP; the
  CAPI provider keeps it routed to a healthy box of the region's pool. Read from
  `TUIST_KURA_PEER_FAILOVER_IPS` as a `region=ip` comma list (e.g.
  `eu-west=1.2.3.4,ca-east=5.6.7.8`).
  """
  def kura_peer_failover_ip(region_id) when is_binary(region_id) do
    "TUIST_KURA_PEER_FAILOVER_IPS"
    |> System.get_env("")
    |> String.split(",", trim: true)
    |> Enum.find_value(fn pair ->
      case pair |> String.split("=", parts: 2) |> Enum.map(&String.trim/1) do
        [key, ip] when key == region_id and ip != "" -> ip
        _ -> nil
      end
    end)
  end

  @doc """
  The server URL managed Kura nodes enroll, authorize and report against.

  `TUIST_KURA_TUIST_TLS_URL` (the internal API over TLS, rendered by the chart
  with `server.internalTLS.kura`) wins unless `TUIST_INTERNAL_TLS_CAP` is set:
  the operator's runtime revert (`mise run k8s:internal-tls-cap`) moves Kura
  back to the plaintext URL with every other internal caller.
  """
  def kura_tuist_base_url do
    kura_tuist_tls_url() || System.get_env("TUIST_KURA_TUIST_BASE_URL")
  end

  @doc "The internal TLS URL Kura nodes use, or nil while they stay on plaintext."
  def kura_tuist_tls_url do
    case {System.get_env("TUIST_KURA_TUIST_TLS_URL", ""), System.get_env("TUIST_INTERNAL_TLS_CAP", "")} do
      {"", _cap} -> nil
      # Only the caps the chart accepts revert Kura; any other value is ignored.
      {_url, cap} when cap in ["off", "serve"] -> nil
      {url, _cap} -> url
    end
  end

  @doc "The public gRPC endpoint of the remote execution gateways, such as `grpcs://execution.tuist.dev`."
  def remote_execution_endpoint do
    System.get_env("TUIST_REMOTE_EXECUTION_ENDPOINT")
  end

  @doc """
  How many actions a macOS execution VM runs at once
  (`TUIST_REMOTE_EXECUTION_MACOS_SLOTS`, 2 to 8: an 8 GB action takes two),
  3 when unset or invalid.
  """
  def remote_execution_macos_slots do
    case Integer.parse(System.get_env("TUIST_REMOTE_EXECUTION_MACOS_SLOTS", "")) do
      {slots, ""} when slots in 2..8 -> slots
      _ -> 3
    end
  end

  @doc """
  How long an idle macOS execution VM stays warm for its project's next
  build (`TUIST_REMOTE_EXECUTION_MACOS_IDLE_SECONDS`, 30 to 3600), ten
  minutes when unset or invalid. It holds its share of the account's limits
  and of a Mac meanwhile, except that it yields to CI within seconds.
  """
  def remote_execution_macos_idle_seconds do
    case Integer.parse(System.get_env("TUIST_REMOTE_EXECUTION_MACOS_IDLE_SECONDS", "")) do
      {seconds, ""} when seconds in 30..3600 -> seconds
      _ -> 600
    end
  end

  @doc """
  The placement apply budgets an operator has written, as counts keyed by the
  name of the proposal kind they were written for.

  Empty unless `TUIST_KURA_PLACEMENT_AUTOMATIC_APPLIES_PER_DAY` names a kind,
  so placement proposes and an operator applies until someone decides
  otherwise. A placement transition costs a region's worth of cache refill,
  which is why this starts stopped where claim sizing does not.

  Per kind because only one kind needs a fleet-wide ceiling at all. Every rung
  already limits how often a single account may move: expansion stops at the
  plan's region count, relocation runs once a quarter, correction fires once in
  an account's life. Those bound the thing worth bounding and they scale with
  the fleet by construction. A count here bounds something different, which is
  how much of the *whole fleet* may move in a day, and the only reason to want
  that is a rung deciding wrongly for everyone at once. Retirement is where
  that matters, because it deletes volumes an hour later with no cancel; the
  others cost a cold cache and re-derive their own decision.

  The format is `kind=count` pairs, such as `expand=all,relocate=all,retire=25`.
  A count of `all` lifts the fleet-wide ceiling on that kind entirely, which is
  the right setting for every kind whose mistake is recoverable: the rungs
  already limit how often any one account may move, and a fleet-wide constant
  in front of a queue that grows with the account count is a ceiling that stops
  tracking the fleet the moment it grows.

  Which names are real kinds is
  `Tuist.Kura.PlacementProposals.automatic_apply_budgets/0`'s to decide. What
  is settled here is only that an unreadable pair is dropped rather than
  failing the boot: a typo in one entry must not be able to take the server
  down, and the direction it fails in is the one that applies nothing.
  """
  def kura_placement_automatic_applies_per_day(environment \\ System.get_env()) when is_map(environment) do
    environment
    |> Map.get("TUIST_KURA_PLACEMENT_AUTOMATIC_APPLIES_PER_DAY")
    |> to_string()
    |> String.split(",", trim: true)
    |> Enum.reduce(%{}, &put_placement_budget/2)
  end

  defp put_placement_budget(pair, budgets) do
    with [name, count] <- String.split(pair, "=", parts: 2),
         {:ok, count} <- parse_placement_budget(String.trim(count)) do
      Map.put(budgets, String.trim(name), count)
    else
      _ -> budgets
    end
  end

  defp parse_placement_budget("all"), do: {:ok, :unlimited}

  defp parse_placement_budget(count) do
    case Integer.parse(count) do
      {count, ""} when count >= 0 -> {:ok, count}
      _ -> :error
    end
  end

  @doc """
  Days without cache demand before a Kura instance is drained and reclaimed,
  and the shortened window Air may use under capacity pressure.

  Defaults are the spec's 90 and 60. They are configurable because otherwise
  the archival half of the lifecycle cannot be exercised in any environment
  without waiting a quarter: its first real run would be in production against
  customer instances. Staging runs short windows so every deploy re-validates
  the whole cycle.

  Read from `TUIST_KURA_INACTIVE_DAYS` and
  `TUIST_KURA_PRESSURE_INACTIVE_DAYS`.
  """
  def kura_inactive_days, do: positive_env_integer("TUIST_KURA_INACTIVE_DAYS", 90)

  def kura_pressure_inactive_days, do: positive_env_integer("TUIST_KURA_PRESSURE_INACTIVE_DAYS", 60)

  @doc """
  Days without cache demand before an Air Kura instance is drained and
  reclaimed. Demand is real cache traffic (activation requests and the usage
  managed nodes report), so an Air account that used its cache for a while and
  stopped gives the room back within a week, and gets it back on its next cache
  request.

  Read from `TUIST_KURA_AIR_INACTIVE_DAYS`.
  """
  def kura_air_inactive_days, do: positive_env_integer("TUIST_KURA_AIR_INACTIVE_DAYS", 7)

  @doc """
  Days a Pro Kura instance may stay in service without storing anything before it
  is drained and reclaimed, measured from when it entered service.

  Read from `TUIST_KURA_UNUSED_DAYS`.
  """
  def kura_unused_days, do: positive_env_integer("TUIST_KURA_UNUSED_DAYS", 7)

  @doc """
  Hours an Air instance may stay in service without storing anything before
  it is reclaimed. Its unused-instance tracking grace is capped at this window;
  sufficient storage telemetry is still required.

  Read from `TUIST_KURA_AIR_UNUSED_HOURS`.
  """
  def kura_air_unused_hours, do: positive_env_integer("TUIST_KURA_AIR_UNUSED_HOURS", 24)

  @doc """
  Days an account-region's demand must have been tracked before inactivity
  archival, however old the recorded demand looks. For never-used Air instances,
  this grace is capped at `kura_air_unused_hours/0`.

  This is what makes enabling archival against freshly backfilled data safe, so
  it defaults to a week. Staging sets it to zero, where the backfill is not the
  concern and waiting a week to exercise archival would defeat the point.

  Read from `TUIST_KURA_DEMAND_TRACKING_GRACE_DAYS`.
  """
  def kura_demand_tracking_grace_days do
    case System.get_env("TUIST_KURA_DEMAND_TRACKING_GRACE_DAYS") do
      nil -> 7
      value -> parse_non_negative_days!("TUIST_KURA_DEMAND_TRACKING_GRACE_DAYS", value)
    end
  end

  defp positive_env_integer(name, default) do
    case System.get_env(name) do
      nil ->
        default

      value ->
        case parse_non_negative_days!(name, value) do
          0 -> raise ArgumentError, "#{name} must be greater than 0"
          days -> days
        end
    end
  end

  # An unreadable window must not silently fall back to the default: a typo
  # would leave an operator believing they had shortened or lengthened it.
  defp parse_non_negative_days!(name, value) do
    case Integer.parse(String.trim(value)) do
      {days, ""} when days >= 0 ->
        days

      _ ->
        raise ArgumentError, "#{name} must be a non-negative integer number of days, got: #{inspect(value)}"
    end
  end

  @doc """
  Cron schedule for the Kura archival sweep, which decides that an instance
  has gone a full inactive window without cache demand.

  Hourly by default so an unused Air instance is considered within an hour of
  its eligibility window, rather than waiting until midnight.
  Deployments can override the cadence to match their lifecycle windows.

  Read from `TUIST_KURA_ARCHIVAL_SWEEP_CRON`.
  """
  def kura_archival_sweep_cron do
    case System.get_env("TUIST_KURA_ARCHIVAL_SWEEP_CRON") do
      nil -> "@hourly"
      "" -> "@hourly"
      schedule -> String.trim(schedule)
    end
  end

  @doc """
  Whether Kura cache-demand records bypass the in-memory buffer and are
  written straight through the caller's repo connection.

  False in every deployed environment: buffering is what keeps the demand hook
  off the database on the cache-endpoint hot path. Tests turn it on so a
  process-wide buffer cannot carry one test's demand into another's
  transaction, the same way `Tuist.Ingestion.Bufferable` does.
  """
  def kura_demand_write_through_repo? do
    :tuist
    |> Application.get_env(Tuist.Kura.Demand, [])
    |> Keyword.get(:write_through_repo, false)
  end

  def prometheus_enabled? do
    prometheus_enabled = System.get_env("TUIST_PROMETHEUS_ENABLED")

    if is_nil(prometheus_enabled) do
      not dev?() and not test?()
    else
      truthy?(prometheus_enabled)
    end
  end

  def license_key(secrets \\ secrets()) do
    System.get_env("TUIST_LICENSE_KEY") || get([:license], secrets) ||
      get([:license, :key], secrets)
  end

  def license_certificate_base64(secrets \\ secrets()) do
    System.get_env("TUIST_LICENSE_CERTIFICATE_BASE64") ||
      get([:license, :certificate, :base64], secrets)
  end

  def license_verify_key(secrets \\ secrets()) do
    System.get_env("TUIST_LICENSE_VERIFY_KEY") || get([:license, :verify_key], secrets)
  end

  def license_algorithms(secrets \\ secrets()) do
    System.get_env("TUIST_LICENSE_ALGORITHMS") || get([:license, :algorithms], secrets)
  end

  def use_ipv6?(secrets \\ secrets()) do
    get([:use_ipv6], secrets)
  end

  def redis_conn_name do
    :redis
  end

  # PEM file with the CA that signs a `rediss://` Valkey's certificate, such as
  # the embedded Valkey's chart-generated CA. Without it Redix verifies against
  # CAStore.
  def redis_ca_cert_file do
    case System.get_env("TUIST_REDIS_CA_CERT_FILE") do
      value when value in [nil, ""] -> nil
      value -> value
    end
  end

  def redis_url(secrets \\ secrets()) do
    get([:redis_url], secrets)
  end

  def agent_auth_default_trusted_providers, do: @agent_auth_default_trusted_providers

  def agent_auth_trusted_providers(secrets \\ secrets()) do
    case System.get_env("TUIST_AGENT_AUTH_TRUSTED_PROVIDERS_JSON") ||
           get([:agent_auth, :trusted_providers], secrets) do
      providers when is_list(providers) ->
        providers

      providers_json when is_binary(providers_json) and providers_json != "" ->
        case JSON.decode(providers_json) do
          {:ok, providers} when is_list(providers) -> providers
          _ -> []
        end

      _ ->
        agent_auth_default_trusted_providers()
    end
  end

  def cache_endpoints(secrets \\ secrets()) do
    case get([:cache, :endpoints], secrets) do
      endpoints when is_binary(endpoints) ->
        split_endpoints(endpoints)

      _ ->
        nil
    end
  end

  def kura_endpoints(secrets \\ secrets(), env_value \\ System.get_env("TUIST_KURA_ENDPOINTS")) do
    case endpoint_env_value(env_value) || get([:kura, :endpoints], secrets) do
      endpoints when is_binary(endpoints) ->
        split_endpoints(endpoints)

      _ ->
        nil
    end
  end

  def database_pool_size(secrets \\ secrets()) do
    case get([:database, :pool_size], secrets) do
      pool_size when is_binary(pool_size) -> String.to_integer(pool_size)
      _ -> 10
    end
  end

  def database_queue_target(secrets \\ secrets()) do
    case get([:database, :queue_target], secrets) do
      queue_target when is_binary(queue_target) -> String.to_integer(queue_target)
      _ -> 200
    end
  end

  def database_queue_interval(secrets \\ secrets()) do
    case get([:database, :queue_interval], secrets) do
      queue_interval when is_binary(queue_interval) -> String.to_integer(queue_interval)
      _ -> 2000
    end
  end

  def analytics_enabled?(secrets \\ secrets()) do
    not is_nil(faro_collector_url(secrets))
  end

  def error_tracking_enabled? do
    truthy?(System.get_env("TUIST_FORCE_ERROR_TRACKING")) ||
      (tuist_hosted?() and Enum.member?([:prod, :stag, :can], env()))
  end

  def version do
    case System.get_env("TUIST_VERSION") do
      nil -> to_string(Application.spec(:tuist)[:vsn])
      "" -> to_string(Application.spec(:tuist)[:vsn])
      version -> version
    end
  end

  @doc """
  Email domain whose confirmed members are Tuist operators. Used only
  as a routing heuristic (redirect a non-member operator to the ops
  reason form vs. 404 a regular customer); the real gates are
  ops.tuist.dev's Pomerium/Google-OIDC and the offline grant
  verification. Defaults to `tuist.dev`.
  """
  def operator_email_domain(secrets \\ secrets()) do
    [:operator_email_domain] |> get(secrets, default_value: "tuist.dev") |> String.trim() |> String.downcase()
  end

  @doc """
  Handles of the organizations Tuist itself owns, such as `tuist`. Their
  members, whatever their email domain, are workforce for the dormant-account
  sweep (`Tuist.Accounts.Dormancy`). Comma-separated in
  `TUIST_INTERNAL_ORGANIZATION_HANDLES`; matched case-insensitively. Empty by
  default, so self-hosted instances, where a `tuist` handle can belong to
  anyone, are not affected.
  """
  def internal_organization_handles(secrets \\ secrets()) do
    case get([:internal_organization_handles], secrets) do
      handles when is_binary(handles) ->
        handles
        |> String.split(",", trim: true)
        |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
        |> Enum.reject(&(&1 == ""))

      _ ->
        []
    end
  end

  @doc "Whether the operator email domain is set explicitly instead of using the `tuist.dev` default."
  def operator_email_domain_configured?(secrets \\ secrets()) do
    case get([:operator_email_domain], secrets) do
      domain when is_binary(domain) -> String.trim(domain) != ""
      _ -> false
    end
  end

  @doc """
  Configured immutable shard target IDs. Each store release publishes its own
  map, so the runner-local and public stores arrive in separate variables. A
  malformed map contributes no targets.
  """
  def shard_storage_targets do
    for name <- ["TUIST_SHARD_STORAGE_TARGETS", "TUIST_PUBLIC_SHARD_STORAGE_TARGETS"],
        {:ok, targets} when is_map(targets) <- [JSON.decode(System.get_env(name) || "{}")],
        reduce: %{} do
      acc -> Map.merge(targets, acc)
    end
  end

  @doc """
  PEM-encoded PUBLIC keys used to verify operator access grant tokens
  minted by ops.tuist.dev: one Ed25519 key, or several PEM blocks one after
  another while a key or algorithm rolls over. nil when unset, in which case
  grant verification fails closed (no operator grants are honoured).
  """
  def operator_grant_public_key(secrets \\ secrets()) do
    get([:operator_grant, :public_key], secrets)
  end

  @doc """
  The `aud` claim required on operator grant tokens. Pinned per
  environment so a token minted for a different env can't be replayed.
  Must match ops.tuist.dev's `OPERATOR_GRANT_AUDIENCE`.
  """
  def operator_grant_audience(secrets \\ secrets()) do
    get([:operator_grant, :audience], secrets, default_value: "tuist-server")
  end

  @doc """
  Extra PEM public keys operator grants may be signed with, beside
  `operator_grant_public_key/1`: a successor key during a rollover. Read from
  `TUIST_OPERATOR_GRANT_ADDITIONAL_PUBLIC_KEYS`, which managed environments
  set in their reviewed chart values beside the pinned key. Never read it from
  an object people edit at runtime: whoever can write it trusts any key.
  """
  def operator_grant_additional_public_keys(secrets \\ secrets()) do
    get([:operator_grant, :additional_public_keys], secrets)
  end

  @doc """
  The JWS algorithms operator grants may use, as the comma-separated
  `TUIST_OPERATOR_GRANT_ALGORITHMS`, or nil when unset, which accepts every
  algorithm this release knows (`TuistWeb.OperatorGrant.accepted_algorithms/0`).
  Names the release doesn't know are dropped there, so a list of only unknown
  names accepts no grant.
  """
  def operator_grant_algorithms(secrets \\ secrets()) do
    case get([:operator_grant, :algorithms], secrets) do
      value when is_binary(value) and value != "" ->
        value |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

      _ ->
        nil
    end
  end

  @doc """
  Maximum allowed lifetime (`exp - iat`, seconds) of an operator grant
  token. A token claiming a longer lifetime is rejected, so a
  compromised signer can't mint a long-lived grant. Defaults to 1h.
  """
  def operator_grant_max_ttl_seconds(secrets \\ secrets()) do
    case get([:operator_grant, :max_ttl_seconds], secrets, default_value: 3600) do
      value when is_integer(value) -> value
      value when is_binary(value) -> String.to_integer(value)
    end
  end

  @doc """
  Base URL of the ops.tuist.dev reason form a non-member operator is
  redirected to before they can access a customer project. nil by
  default: the redirect is opt-in per environment and stays off until
  ops.tuist.dev is Pomerium-fronted and routes `/grants` with a
  matching audience. Offline grant verification does not depend on this.
  """
  def ops_reason_form_url(secrets \\ secrets()) do
    get([:ops, :reason_form_url], secrets, default_value: nil)
  end

  @doc """
  PEM-encoded Ed25519 PRIVATE key the server uses to sign per-account
  cache-signing grants delivered to runner jobs. The runner's
  Tuist EE CLI verifies the grant OFFLINE with the matching public half
  baked into the binary, then scopes cached-artifact signatures to the
  account instead of the machine MAC so a warm cache volume's binaries
  validate as local hits across VMs. nil (default) disables grant minting:
  dispatch omits the grant, the CLI falls back to the MAC default, and the
  manifest/helper cache warmth still applies — the volume just re-pulls its
  binaries, exactly as without the EE change. Provisioned per environment
  from 1Password via ESO; distinct from the artifact-signing key.
  """
  def cache_grant_private_key(secrets \\ secrets()) do
    System.get_env("TUIST_CACHE_GRANT_PRIVATE_KEY") || get([:cache_grant, :private_key], secrets)
  end

  @doc """
  The `aud` claim stamped on cache-signing grants, pinned per environment
  so a grant minted for one env can't be replayed in another. Must match
  the audience the EE CLI enforces.
  """
  def cache_grant_audience(secrets \\ secrets()) do
    get([:cache_grant, :audience], secrets, default_value: "tuist-runner-cache")
  end

  @doc """
  Lifetime (seconds) of a cache-signing grant. Set to the job's maximum
  lifetime plus a small margin: a leaked grant (runner jobs run arbitrary
  user code that can read the environment) expires within the job's TTL,
  so sustaining cross-machine reuse would require continuously harvesting
  fresh grants from one's own live runner jobs — an authorized account
  member who can already download the same artifacts with their account
  token. Defaults to 7h (GitHub Actions' 6h job ceiling + margin).
  """
  def cache_grant_ttl_seconds(secrets \\ secrets()) do
    case get([:cache_grant, :ttl_seconds], secrets, default_value: 25_200) do
      value when is_integer(value) -> value
      value when is_binary(value) -> String.to_integer(value)
    end
  end

  def faro_collector_url(secrets \\ secrets()) do
    System.get_env("TUIST_FARO_COLLECTOR_URL") || get([:faro, :collector_url], secrets)
  end

  def faro_receiver_url do
    System.get_env("TUIST_FARO_RECEIVER_URL")
  end

  def object_storage_provider(secrets \\ secrets()) do
    provider =
      System.get_env("TUIST_OBJECT_STORAGE_PROVIDER") ||
        get([:object_storage, :provider], secrets) ||
        "s3"

    case provider do
      "s3" -> :s3
      :s3 -> :s3
      "azure_blob" -> :azure_blob
      :azure_blob -> :azure_blob
      other -> raise "Unsupported TUIST_OBJECT_STORAGE_PROVIDER=#{inspect(other)}. Expected \"s3\" or \"azure_blob\"."
    end
  end

  def azure_storage_account_name(secrets \\ secrets()) do
    System.get_env("TUIST_AZURE_STORAGE_ACCOUNT_NAME") ||
      get([:azure_blob, :account_name], secrets)
  end

  def azure_storage_account_key(secrets \\ secrets()) do
    System.get_env("TUIST_AZURE_STORAGE_ACCOUNT_KEY") ||
      get([:azure_blob, :account_key], secrets)
  end

  def azure_blob_container_name(secrets \\ secrets()) do
    System.get_env("TUIST_AZURE_BLOB_CONTAINER_NAME") ||
      get([:azure_blob, :container_name], secrets)
  end

  def azure_blob_endpoint(secrets \\ secrets()) do
    System.get_env("TUIST_AZURE_BLOB_ENDPOINT") ||
      get([:azure_blob, :endpoint], secrets) ||
      azure_blob_endpoint_from_account_name(azure_storage_account_name(secrets))
  end

  def azure_blob_service_version(secrets \\ secrets()) do
    System.get_env("TUIST_AZURE_BLOB_SERVICE_VERSION") ||
      get([:azure_blob, :service_version], secrets) ||
      "2020-12-06"
  end

  defp azure_blob_endpoint_from_account_name(nil), do: nil
  defp azure_blob_endpoint_from_account_name(""), do: nil
  defp azure_blob_endpoint_from_account_name(account_name), do: "https://#{account_name}.blob.core.windows.net"

  def s3_authentication_method(secrets \\ secrets()) do
    case get([:s3, :authentication_method], secrets) do
      authentication_method when is_binary(authentication_method) ->
        String.to_atom(authentication_method)

      _ ->
        :env_access_key_id_and_secret_access_key
    end
  end

  def s3_connect_timeout(secrets \\ secrets()) do
    case get([:s3, :connect_timeout], secrets) do
      "infinity" ->
        :infinity

      connect_timeout when is_binary(connect_timeout) ->
        to_timeout(second: String.to_integer(connect_timeout))

      _ ->
        # Standard timeout for establishing connections
        to_timeout(second: 10)
    end
  end

  def s3_receive_timeout(secrets \\ secrets()) do
    case get([:s3, :receive_timeout], secrets) do
      "infinity" ->
        :infinity

      receive_timeout when is_binary(receive_timeout) ->
        to_timeout(second: String.to_integer(receive_timeout))

      _ ->
        # Generous receive timeout for large file downloads
        to_timeout(minute: 1)
    end
  end

  def s3_pool_timeout(secrets \\ secrets()) do
    case get([:s3, :pool_timeout], secrets) do
      "infinity" ->
        :infinity

      pool_timeout when is_binary(pool_timeout) ->
        to_timeout(second: String.to_integer(pool_timeout))

      _ ->
        # Standard pool timeout
        to_timeout(second: 5)
    end
  end

  def s3_pool_max_idle_time(secrets \\ secrets()) do
    case get([:s3, :pool_max_idle_time], secrets) do
      "infinity" ->
        :infinity

      pool_max_idle_time when is_binary(pool_max_idle_time) ->
        to_timeout(second: String.to_integer(pool_max_idle_time))

      _ ->
        # Keep the connections alive for reusability
        :infinity
    end
  end

  def s3_pool_size(secrets \\ secrets()) do
    case get([:s3, :pool_size], secrets) do
      pool_size when is_binary(pool_size) -> String.to_integer(pool_size)
      # Since we use http2, which allows multi-plexing, the size of the pool can be smaller
      _ -> 500
    end
  end

  def s3_pool_count(secrets \\ secrets()) do
    case get([:s3, :pool_count], secrets) do
      pool_count when is_binary(pool_count) -> String.to_integer(pool_count)
      _ -> System.schedulers_online()
    end
  end

  def s3_protocols(secrets \\ secrets()) do
    case get([:s3, :protocol], secrets) do
      protocol when is_binary(protocol) -> [String.to_atom(protocol)]
      _ -> [:http1]
    end
  end

  def s3_access_key_id(secrets \\ secrets()) do
    if dev_use_remote_storage?() do
      System.get_env("TUIST_S3_ACCESS_KEY_ID") ||
        System.get_env("AWS_ACCESS_KEY_ID") ||
        get([:s3, :access_key_id], secrets)
    else
      "minio"
    end
  end

  def s3_secret_access_key(secrets \\ secrets()) do
    if dev_use_remote_storage?() do
      System.get_env("TUIST_S3_SECRET_ACCESS_KEY") ||
        System.get_env("AWS_SECRET_ACCESS_KEY") ||
        get([:s3, :secret_access_key], secrets)
    else
      "minio1234"
    end
  end

  def s3_region(secrets \\ secrets()) do
    System.get_env("TUIST_S3_REGION") ||
      System.get_env("AWS_REGION") ||
      get([:s3, :region], secrets) ||
      "auto"
  end

  def s3_bucket_name(secrets \\ secrets()) do
    if dev_use_remote_storage?() do
      System.get_env("TUIST_S3_BUCKET_NAME") || get([:s3, :bucket_name], secrets)
    else
      "tuist-development"
    end
  end

  def cache_s3_bucket_name(secrets \\ secrets()) do
    System.get_env("TUIST_CACHE_S3_BUCKET_NAME") ||
      System.get_env("S3_BUCKET") ||
      get([:cache, :s3, :bucket], secrets)
  end

  def cache_xcode_s3_bucket_name(secrets \\ secrets()) do
    System.get_env("TUIST_CACHE_XCODE_S3_BUCKET_NAME") ||
      System.get_env("S3_XCODE_CACHE_BUCKET") ||
      get([:cache, :s3, :xcode_cache_bucket], secrets) ||
      cache_s3_bucket_name(secrets)
  end

  def s3_endpoint(secrets \\ secrets()) do
    if dev_use_remote_storage?() do
      System.get_env("TUIST_S3_ENDPOINT") || get([:s3, :endpoint], secrets)
    else
      System.get_env("TUIST_LOCAL_S3_ENDPOINT") ||
        case System.get_env("TUIST_MINIO_API_PORT") do
          port when is_binary(port) -> "http://localhost:#{port}"
          _ -> get([:local_s3_endpoint], secrets) || "http://localhost:9095"
        end
    end
  end

  def s3_virtual_host(secrets \\ secrets()) do
    if dev_use_remote_storage?() do
      case System.get_env("TUIST_S3_VIRTUAL_HOST") do
        nil -> [:s3, :virtual_host] |> get(secrets) |> truthy?()
        value -> truthy?(value)
      end
    else
      false
    end
  end

  def s3_bucket_as_host(secrets \\ secrets()) do
    if dev_use_remote_storage?() do
      case System.get_env("TUIST_S3_BUCKET_AS_HOST") do
        nil -> [:s3, :bucket_as_host] |> get(secrets) |> truthy?()
        value -> truthy?(value)
      end
    else
      false
    end
  end

  def s3_ca_cert_pem(secrets \\ secrets()) do
    System.get_env("TUIST_S3_CA_CERT_PEM") || get([:s3, :ca_cert_pem], secrets)
  end

  def slack_tuist_token(secrets \\ secrets()) do
    get([:slack, :tuist, :token], secrets)
  end

  def slack_client_id(secrets \\ secrets()) do
    get([:slack, :client_id], secrets)
  end

  def slack_client_secret(secrets \\ secrets()) do
    get([:slack, :client_secret], secrets)
  end

  def slack_configured?(secrets \\ secrets()) do
    slack_client_id(secrets) != nil and slack_client_secret(secrets) != nil
  end

  def signup_domain_allowlist(secrets \\ secrets()) do
    [:signup_domain_filter, :allowlist]
    |> get(secrets, default_value: "")
    |> String.downcase()
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
  end

  def castle_publishable_key(secrets \\ secrets()), do: get([:castle, :publishable_key], secrets)
  def castle_api_secret(secrets \\ secrets()), do: get([:castle, :api_secret], secrets)

  def stripe_api_key(secrets \\ secrets()) do
    get([:stripe, :secret_key], secrets)
  end

  def stripe_publishable_key(secrets \\ secrets()) do
    get([:stripe, :publishable_key], secrets)
  end

  def stripe_endpoint_secret(secrets \\ secrets()) do
    get([:stripe, :endpoint_secret], secrets)
  end

  def stripe_configured?(secrets \\ secrets()) do
    stripe_api_key(secrets) != nil and stripe_publishable_key(secrets) != nil and
      stripe_endpoint_secret(secrets) != nil
  end

  @doc """
  Whether this deployment can score sign-ups with Stripe Radar. The
  `:signup_evaluations` flag decides whether it does
  (`Tuist.FeatureFlags.signup_evaluations_enabled?/1`).
  """
  def signup_evaluations_available?, do: tuist_hosted?() and stripe_configured?()

  def stripe_prices(secrets \\ secrets()) do
    case get([:stripe, :prices], secrets) do
      # TUIST_STRIPE_PRICES carries the plan -> category -> [price ids] map and
      # the top-level runner meter event name -> price id map as a JSON string
      # (rendered by the chart / set in mise for dev). A raw map is only seen in
      # tests that stub it directly.
      prices when is_map(prices) -> prices
      prices when is_binary(prices) -> JSON.decode!(prices)
      _ -> nil
    end
  end

  def minio_console_port(secrets \\ secrets()) do
    case System.get_env("TUIST_MINIO_CONSOLE_PORT") do
      port when is_binary(port) -> String.to_integer(port)
      _ -> get([:minio, :console_port], secrets, default_value: 9098)
    end
  end

  def atlas_email_api_key(secrets \\ secrets()) do
    get([:atlas, :email_api_key], secrets)
  end

  @doc """
  The read-only GitHub App whose installation tokens authenticate Tuist's own
  reads of public repositories (`TUIST_GITHUB_PUBLIC_READ_APP_ID`,
  `_INSTALLATION_ID` and `_PRIVATE_KEY`), or `nil` unless all three are set.
  It is separate from the App customers install, so its key reaches no customer
  repository.
  """
  def github_public_read_app(secrets \\ secrets()) do
    with id when is_binary(id) <- blank_to_nil(get([:github, :public_read_app, :id], secrets)),
         installation_id when is_binary(installation_id) <-
           blank_to_nil(get([:github, :public_read_app, :installation_id], secrets)),
         private_key when is_binary(private_key) <-
           blank_to_nil(get([:github, :public_read_app, :private_key], secrets)) do
      %{app_id: id, installation_id: installation_id, private_key: private_key}
    else
      _ -> nil
    end
  end

  def github_app_name(secrets \\ secrets()) do
    System.get_env("TUIST_GITHUB_APP_NAME") || get([:github, :app_name], secrets)
  end

  def github_app_id(secrets \\ secrets()) do
    System.get_env("TUIST_GITHUB_APP_ID") || get([:github, :app_id], secrets)
  end

  def github_app_client_id(secrets \\ secrets()) do
    System.get_env("TUIST_GITHUB_APP_CLIENT_ID") ||
      get([:github, :app_client_id], secrets) || get([:github, :oauth_id], secrets)
  end

  def github_app_client_secret(secrets \\ secrets()) do
    System.get_env("TUIST_GITHUB_APP_CLIENT_SECRET") ||
      get([:github, :app_client_secret], secrets) || get([:github, :oauth_secret], secrets)
  end

  def github_app_private_key(secrets \\ secrets()) do
    base_64_key =
      System.get_env("TUIST_GITHUB_APP_PRIVATE_KEY_BASE64") ||
        get([:github, :app_private_key_base64], secrets)

    cond do
      is_binary(base_64_key) -> Base.decode64!(base_64_key)
      env_key = System.get_env("TUIST_GITHUB_APP_PRIVATE_KEY") -> env_key
      true -> get([:github, :app_private_key], secrets)
    end
  end

  def origin_app_id(secrets \\ secrets()) do
    get([:origin, :app, :id], secrets)
  end

  def origin_app_private_key(secrets \\ secrets()) do
    get([:origin, :app, :private_key], secrets)
  end

  def github_app_webhook_secret(secrets \\ secrets()) do
    System.get_env("TUIST_GITHUB_APP_WEBHOOK_SECRET") ||
      get([:github, :app_webhook_secret], secrets)
  end

  def github_oauth_configured?(secrets \\ secrets()) do
    github_app_client_id(secrets) != nil and github_app_client_secret(secrets) != nil
  end

  def github_app_webhook_rotation do
    {System.get_env("TUIST_GITHUB_APP_WEBHOOK_ADDITIONAL_SECRET"),
     System.get_env("TUIST_GITHUB_APP_WEBHOOK_ADDITIONAL_SECRET_EXPIRES_AT")}
  end

  def github_app_webhook_secrets(now \\ DateTime.utc_now()) do
    additional =
      with {secret, expiry} when is_binary(secret) and is_binary(expiry) <- __MODULE__.github_app_webhook_rotation(),
           {:ok, expires_at, _} <- DateTime.from_iso8601(expiry),
           :gt <- DateTime.compare(expires_at, now) do
        [secret]
      else
        _ -> []
      end

    Enum.filter([__MODULE__.github_app_webhook_secret() | additional], &(is_binary(&1) and &1 != ""))
  end

  # The GitHub App used for VCS integration shares its client id/secret with
  # GitHub sign-in, so configuring VCS otherwise forces GitHub onto the login
  # page. This lever lets a self-hosted operator keep the App while turning the
  # sign-in method off.
  def github_auth_enabled? do
    truthy?(System.get_env("TUIST_GITHUB_AUTH_ENABLED", "1"))
  end

  # Email/password sign-in and self-serve registration are built in and have no
  # "configured?" concept, so this lever lets a self-hosted operator turn them
  # off entirely (for example on an SSO-only instance). It gates the login form,
  # registration, and the password-reset flow, both in the UI and server-side.
  # There is deliberately no lockout guard: disabling this while no OAuth/SSO
  # provider is usable leaves the instance without a login method.
  def email_auth_enabled? do
    truthy?(System.get_env("TUIST_EMAIL_AUTH_ENABLED", "1"))
  end

  # Google, Okta, and Apple sign-in are shown whenever the provider is
  # configured. These levers, mirroring `github_auth_enabled?/0`, let a
  # self-hosted operator keep a provider configured while removing it as a
  # sign-in option (button hidden and, for the Ueberauth providers, the sign-in
  # callback closed).
  def google_auth_enabled? do
    truthy?(System.get_env("TUIST_GOOGLE_AUTH_ENABLED", "1"))
  end

  def okta_auth_enabled? do
    truthy?(System.get_env("TUIST_OKTA_AUTH_ENABLED", "1"))
  end

  def apple_auth_enabled? do
    truthy?(System.get_env("TUIST_APPLE_AUTH_ENABLED", "1"))
  end

  def github_app_configured?(secrets \\ secrets()) do
    github_app_name(secrets) != nil and github_oauth_configured?(secrets) and
      github_app_private_key(secrets) != nil
  end

  def google_oauth_client_id(secrets \\ secrets()) do
    get([:google, :oauth_client_id], secrets)
  end

  def google_oauth_client_secret(secrets \\ secrets()) do
    get([:google, :oauth_client_secret], secrets)
  end

  def google_oauth_configured?(secrets \\ secrets()) do
    google_oauth_client_id(secrets) != nil and google_oauth_client_secret(secrets) != nil
  end

  def okta_site(secrets \\ secrets()) do
    get([:okta, :site], secrets)
  end

  def okta_oauth_configured?(secrets \\ secrets()) do
    get([:okta], secrets) != nil or
      Enum.any?(System.get_env(), fn {key, _value} -> String.starts_with?(key, "TUIST_OKTA_") end)
  end

  def apple_service_client_id(secrets \\ secrets()) do
    get([:apple, :service_client_id], secrets)
  end

  def apple_app_client_id(secrets \\ secrets()) do
    get([:apple, :app_client_id], secrets)
  end

  def apple_team_id(secrets \\ secrets()) do
    get([:apple, :team_id], secrets)
  end

  def apple_private_key_id(secrets \\ secrets()) do
    get([:apple, :private_key_id], secrets)
  end

  def apple_private_key(secrets \\ secrets()) do
    get([:apple, :private_key], secrets)
  end

  def apple_oauth_configured?(secrets \\ secrets()) do
    apple_service_client_id(secrets) != nil and apple_team_id(secrets) != nil and
      apple_private_key_id(secrets) != nil and apple_private_key(secrets) != nil
  end

  def apns_key_id(secrets \\ secrets()) do
    get([:apns, :key_id], secrets)
  end

  def apns_team_id(secrets \\ secrets()) do
    get([:apns, :team_id], secrets)
  end

  def apns_topic(secrets \\ secrets()) do
    get([:apns, :topic], secrets)
  end

  def apns_private_key(secrets \\ secrets()) do
    get([:apns, :private_key], secrets)
  end

  def apns_configured?(secrets \\ secrets()) do
    apns_key_id(secrets) != nil and apns_team_id(secrets) != nil and apns_topic(secrets) != nil and
      apns_private_key(secrets) != nil
  end

  @doc """
  The Firebase service account JSON (as downloaded from Google Cloud) the server
  sends Android notifications with.
  """
  def fcm_service_account(secrets \\ secrets()) do
    get([:fcm, :service_account], secrets)
  end

  def fcm_configured?(secrets \\ secrets()) do
    fcm_service_account(secrets) not in [nil, ""]
  end

  def mailgun_api_key(secrets \\ secrets()) do
    get([:mailgun, :api_key], secrets)
  end

  def mailing_provider(secrets \\ secrets()) do
    get([:mailing, :provider], secrets, default_value: "mailgun")
  end

  def mailing_domain(secrets \\ secrets()) do
    get([:mailing, :domain], secrets) || get([:smtp_settings, :domain], secrets)
  end

  def mailing_from_address(secrets \\ secrets()) do
    get([:mailing, :from_address], secrets) || get([:smtp_settings, :user_name], secrets) ||
      if(dev?(), do: "noreply@tuist.dev")
  end

  def mailing_reply_to_address(secrets \\ secrets()) do
    get([:mailing, :reply_to_address], secrets)
  end

  def smtp_domain(secrets \\ secrets()) do
    get([:smtp_settings, :domain], secrets)
  end

  def smtp_user_name(secrets \\ secrets()) do
    get([:smtp_settings, :user_name], secrets)
  end

  def mail_configured?(secrets \\ secrets()) do
    case mailing_provider(secrets) do
      "mailgun" ->
        mailgun_api_key(secrets) != nil and mailing_domain(secrets) != nil and
          mailing_from_address(secrets) != nil

      "ses" ->
        Enum.all?(
          [
            get([:ses, :region], secrets),
            get([:ses, :access_key_id], secrets),
            get([:ses, :secret_access_key], secrets),
            mailing_from_address(secrets)
          ],
          &(&1 not in [nil, ""])
        )

      provider ->
        raise ArgumentError, "unsupported mailing provider: #{inspect(provider)}"
    end
  end

  def skip_email_confirmation?(secrets \\ secrets()) do
    case get([:skip_email_confirmation], secrets) do
      skip when is_binary(skip) ->
        truthy?(skip)

      _ ->
        # Default to true if email is not configured (e.g., air-gapped environments)
        not mail_configured?(secrets)
    end
  end

  def loki_url(secrets \\ secrets()) do
    get([:loki, :url], secrets)
  end

  def clickhouse_url(secrets \\ secrets()) do
    get([:clickhouse, :url], secrets)
  end

  # Connection options for a ClickHouse repo, from its URL's scheme. Ecto drops
  # the scheme when it parses the URL, so it is passed back explicitly. An
  # `https://` URL verifies the server against TUIST_CLICKHOUSE_CA_CERT_PEM
  # (the managed server's chart-generated CA) or, without it, the OS store.
  # The CA arrives as PEM content rather than a file because the xcresult
  # processors run in Tart VMs that get env but no volumes.
  def clickhouse_connection_options(url) do
    case url && URI.parse(url) do
      %URI{scheme: "https"} ->
        cacerts =
          case System.get_env("TUIST_CLICKHOUSE_CA_CERT_PEM") do
            pem when pem in [nil, ""] -> :public_key.cacerts_get()
            pem -> clickhouse_ca_certs!(pem)
          end

        [scheme: "https", tls_options: [verify: :verify_peer, cacerts: cacerts]]

      _ ->
        [scheme: "http", tls_options: []]
    end
  end

  # tart-kubelet writes a VM's env file with newlines escaped as a literal
  # `\\n` (infra/tart-kubelet escapeEnvValue), so the xcresult processors
  # receive the PEM on one line.
  defp clickhouse_ca_certs!(pem) do
    pem = String.replace(pem, "\\n", "\n")

    case for {:Certificate, der, :not_encrypted} <- :public_key.pem_decode(pem), do: der do
      [] -> raise "TUIST_CLICKHOUSE_CA_CERT_PEM must hold PEM CA certificates"
      ders -> ders
    end
  end

  def ops_clickhouse_url(secrets \\ secrets()) do
    get([:ops, :clickhouse_url], secrets) ||
      build_ops_clickhouse_url(
        clickhouse_url(secrets),
        ops_clickhouse_username(secrets),
        ops_clickhouse_password(secrets)
      )
  end

  def ops_clickhouse_username(secrets \\ secrets()) do
    get([:ops, :clickhouse_username], secrets)
  end

  def ops_clickhouse_password(secrets \\ secrets()) do
    get([:ops, :clickhouse_password], secrets)
  end

  def ops_clickhouse_role(secrets \\ secrets()) do
    get([:ops, :clickhouse_role], secrets)
  end

  def grafana_clickhouse_username(secrets \\ secrets()) do
    get([:grafana, :clickhouse_username], secrets)
  end

  def grafana_clickhouse_password(secrets \\ secrets()) do
    get([:grafana, :clickhouse_password], secrets)
  end

  def grafana_clickhouse_role(secrets \\ secrets()) do
    get([:grafana, :clickhouse_role], secrets)
  end

  def xcresult_clickhouse_username(secrets \\ secrets()) do
    get([:xcresult, :clickhouse_username], secrets)
  end

  def xcresult_clickhouse_password(secrets \\ secrets()) do
    get([:xcresult, :clickhouse_password], secrets)
  end

  def xcresult_clickhouse_role(secrets \\ secrets()) do
    get([:xcresult, :clickhouse_role], secrets)
  end

  def build_ops_clickhouse_url(application_url, username, password)
      when is_binary(application_url) and application_url != "" and is_binary(username) and username != "" and
             is_binary(password) and password != "" do
    uri = URI.parse(application_url)

    if is_binary(uri.host) do
      encoded_username = URI.encode(username, &URI.char_unreserved?/1)
      encoded_password = URI.encode(password, &URI.char_unreserved?/1)

      uri
      |> Map.put(:userinfo, "#{encoded_username}:#{encoded_password}")
      |> URI.to_string()
    else
      raise "TUIST_CLICKHOUSE_URL must be an absolute URL"
    end
  end

  def build_ops_clickhouse_url(_application_url, _username, _password), do: nil

  def validate_ops_clickhouse_url!(ops_url, application_url) do
    ops_username = clickhouse_url_username(ops_url)
    application_username = clickhouse_url_username(application_url) || "default"

    cond do
      ops_username in [nil, ""] ->
        raise "TUIST_OPS_CLICKHOUSE_URL must include a dedicated username"

      ops_username == application_username ->
        raise "TUIST_OPS_CLICKHOUSE_URL must not reuse the application ClickHouse user"

      true ->
        ops_url
    end
  end

  def ops_clickhouse_pool_size(_secrets \\ nil) do
    case System.get_env("TUIST_OPS_CLICKHOUSE_POOL_SIZE") do
      pool_size when is_binary(pool_size) -> String.to_integer(pool_size)
      _ -> 2
    end
  end

  def clickhouse_pool_size(_secrets \\ nil) do
    case System.get_env("TUIST_CLICKHOUSE_POOL_SIZE") || System.get_env("TUIST_DATABASE_POOL_SIZE") do
      pool_size when is_binary(pool_size) -> String.to_integer(pool_size)
      _ -> 10
    end
  end

  def clickhouse_queue_interval(secrets \\ secrets()) do
    case get([:clickhouse, :queue_interval], secrets) do
      queue_interval when is_binary(queue_interval) -> String.to_integer(queue_interval)
      _ -> database_queue_interval(secrets)
    end
  end

  def clickhouse_queue_target(secrets \\ secrets()) do
    case get([:clickhouse, :queue_target], secrets) do
      queue_target when is_binary(queue_target) -> String.to_integer(queue_target)
      _ -> database_queue_target(secrets)
    end
  end

  @doc """
  The retired legacy cache service's key (`CACHE_API_KEY/password`). Copies of
  it outlived the fleet that held it, so no webhook accepts it any more; it is
  read only so `cache_webhook_secrets/1` can refuse a Kura key equal to it.
  """
  def cache_api_key(secrets \\ secrets()) do
    get([:cache_api_key], secrets)
  end

  @doc """
  The keys the cache webhooks accept a signature from: Kura's own keys from
  `TUIST_KURA_ANALYTICS_SIGNING_KEYS` (comma-separated, so a new one is
  accepted before Kura signs with it).

  A key equal to the retired `cache_api_key/1` is refused, compared trimmed:
  Kura signed with that key before it had its own, and the rotation that split
  them started Kura's list with it.
  """
  def cache_webhook_secrets(secrets \\ secrets()) do
    kura_keys =
      case get([:kura_analytics, :signing_keys], secrets) do
        value when is_binary(value) ->
          value |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

        _ ->
          []
      end

    retired =
      case cache_api_key(secrets) do
        key when is_binary(key) -> String.trim(key)
        _ -> nil
      end

    {refused, accepted} = Enum.split_with(kura_keys, &(&1 == retired))

    if refused != [] do
      Logger.error(
        "TUIST_KURA_ANALYTICS_SIGNING_KEYS holds the retired CACHE_API_KEY; cache webhooks refuse it. " <>
          "Drop it from the Kura signing key item once Kura signs with another key."
      )
    end

    accepted
  end

  @doc """
  Whether the Kura analytics webhooks refuse the fleet keys of
  `cache_webhook_secrets/1` and accept only a signature with the tenant key of
  the account a body names (`Tuist.Kura.AnalyticsSigning`).
  """
  def kura_analytics_tenant_keys_only?(secrets \\ secrets()) do
    case get([:kura_analytics, :tenant_keys_only], secrets) do
      value when is_binary(value) -> (value |> String.trim() |> String.downcase()) in ["1", "true", "yes", "on"]
      value -> value == true
    end
  end

  def delegate_process_build? do
    truthy?(System.get_env("TUIST_DELEGATE_PROCESS_BUILD", "0"))
  end

  def delegate_process_bazel_tests? do
    truthy?(System.get_env("TUIST_DELEGATE_PROCESS_BAZEL_TESTS", "0"))
  end

  def delegate_process_snapshots? do
    truthy?(System.get_env("TUIST_DELEGATE_PROCESS_SNAPSHOTS", "0"))
  end

  @doc """
  Whether the configured DATABASE_URL points at a transaction-mode pooler
  (PgBouncer, PgCat, etc.) rather than a direct Postgres endpoint. Toggles
  `prepare: :unnamed` and drops `tcp_keepalives_*` startup parameters in
  `runtime.exs` — both required for transaction-mode poolers to work,
  both unnecessary cost on direct connections.
  """
  def database_pooled? do
    truthy?(System.get_env("TUIST_DATABASE_POOLED", "0"))
  end

  def process_build_queue_concurrency do
    case System.get_env("TUIST_PROCESS_BUILD_QUEUE_CONCURRENCY") do
      value when is_binary(value) and value != "" -> String.to_integer(value)
      _ -> if processor_mode?(), do: 5, else: 2
    end
  end

  def process_snapshots_queue_concurrency do
    case System.get_env("TUIST_PROCESS_SNAPSHOTS_QUEUE_CONCURRENCY") do
      value when is_binary(value) and value != "" -> String.to_integer(value)
      _ -> 2
    end
  end

  def process_bazel_tests_queue_concurrency do
    case System.get_env("TUIST_PROCESS_BAZEL_TESTS_QUEUE_CONCURRENCY") do
      value when is_binary(value) and value != "" -> String.to_integer(value)
      _ -> 1
    end
  end

  @doc """
  Whether the in-cluster Linux server pod should drop `:process_xcresult`
  from its Oban queue list because dedicated macOS xcresult-processor pods
  are running.

  The chart sets this whenever `xcresultProcessor.enabled: true`. Without
  it, the server's local Oban worker would race the dedicated processors
  on SKIP LOCKED — and crash on `xcresulttool` not being available since
  Linux pods don't ship the macOS-only worker.
  """
  def delegate_process_xcresult? do
    truthy?(System.get_env("TUIST_DELEGATE_PROCESS_XCRESULT", "0"))
  end

  def process_xcresult_queue_concurrency do
    case System.get_env("TUIST_PROCESS_XCRESULT_QUEUE_CONCURRENCY") do
      value when is_binary(value) and value != "" -> String.to_integer(value)
      _ -> if xcresult_processor_mode?(), do: 4, else: 2
    end
  end

  def clickhouse_flush_interval_ms(secrets \\ secrets()) do
    case get([:clickhouse, :flush_interval_ms], secrets) do
      flush_interval when is_binary(flush_interval) -> String.to_integer(flush_interval)
      _ -> 5000
    end
  end

  def clickhouse_max_buffer_size(secrets \\ secrets()) do
    case get([:clickhouse, :max_buffer_size], secrets) do
      max_buffer_size when is_binary(max_buffer_size) -> String.to_integer(max_buffer_size)
      _ -> 1_000_000
    end
  end

  def clickhouse_buffer_pool_size(_secrets \\ nil) do
    case System.get_env("TUIST_CLICKHOUSE_BUFFER_POOL_SIZE") do
      buffer_pool_size when is_binary(buffer_pool_size) -> String.to_integer(buffer_pool_size)
      _ -> 5
    end
  end

  def clickhouse_max_threads(secrets \\ secrets()) do
    case get([:clickhouse, :max_threads], secrets) do
      max_threads when is_binary(max_threads) -> String.to_integer(max_threads)
      _ -> 4
    end
  end

  def clickhouse_read_max_threads(secrets \\ secrets()) do
    case get([:clickhouse, :read_max_threads], secrets) do
      max_threads when is_binary(max_threads) -> String.to_integer(max_threads)
      _ -> clickhouse_max_threads(secrets)
    end
  end

  def clickhouse_write_max_threads(secrets \\ secrets()) do
    case get([:clickhouse, :write_max_threads], secrets) do
      max_threads when is_binary(max_threads) -> String.to_integer(max_threads)
      _ -> clickhouse_max_threads(secrets)
    end
  end

  # Per-query memory ceiling (in bytes) for the read path. ClickHouse enforces
  # this per query, so a single pathological aggregation fails on its own with
  # a `(for query)` error the caller can retry, instead of pushing the process
  # to its `(total)` server ceiling and killing whatever unrelated query
  # allocates next. The default stays well under the process limit while
  # leaving ample headroom over normal analytics; override per
  # environment/instance size via the `clickhouse.max_memory_usage_bytes`
  # secret.
  def clickhouse_max_memory_usage_bytes(secrets \\ secrets()) do
    case get([:clickhouse, :max_memory_usage_bytes], secrets) do
      value when is_binary(value) -> String.to_integer(value)
      _ -> 6 * 1024 * 1024 * 1024
    end
  end

  def clickhouse_max_memory_usage_for_user_bytes(secrets \\ secrets(), environment \\ System.get_env()) do
    case Map.get(environment, "TUIST_CLICKHOUSE_MAX_MEMORY_USAGE_FOR_USER_BYTES") ||
           get([:clickhouse, :max_memory_usage_for_user_bytes], secrets) do
      value when is_binary(value) -> String.to_integer(value)
      _ -> 0
    end
  end

  @doc """
  Returns additional Finch pools from the TUIST_ADDITIONAL_FINCH_POOLS environment variable.

  The value should be a base64-encoded JSON object where keys are endpoint URLs
  and values are pool configuration options.

  Example JSON (before base64 encoding):
  {
    "https://s3.us-west-2.amazonaws.com": {"size": 500, "count": 4},
    "https://s3.us-east-1.amazonaws.com": {"size": 500}
  }

  Supported pool options:
  - size: Number of connections per pool (default: 100)
  - count: Number of pools (default: System.schedulers_online())
  """
  def additional_finch_pools(secrets \\ secrets()) do
    case get([:additional_finch_pools], secrets) do
      nil ->
        %{}

      base64_json ->
        case Base.decode64(base64_json) do
          {:ok, json} ->
            case JSON.decode(json) do
              {:ok, pools} when is_map(pools) -> pools
              _ -> %{}
            end

          :error ->
            %{}
        end
    end
  end

  @doc """
  Returns the bucket size for the authentication rate limiter.

  This configures the maximum number of authentication requests allowed
  in the rate limit window. The bucket size determines how many requests
  can be made before rate limiting kicks in.

  The default values are:
  - 100 requests for canary environments (to allow higher throughput testing)
  - 10 requests for other environments (production, staging, dev)

  This can be overridden via:
  - Environment variable: TUIST_AUTH_RATE_LIMIT_BUCKET_SIZE
  - Secrets configuration: auth_rate_limit.bucket_size
  """
  def auth_rate_limit_bucket_size(secrets \\ secrets()) do
    case get([:auth_rate_limit, :bucket_size], secrets) do
      bucket_size when is_binary(bucket_size) -> String.to_integer(bucket_size)
      _ -> if can?(), do: 100, else: 10
    end
  end

  @doc """
  The proxies allowed to report a client's address through forwarding headers
  (`TUIST_TRUSTED_PROXIES`, comma-separated addresses, CIDRs and DNS names), or
  `nil` to trust every private peer. See `TuistWeb.TrustedProxies`.
  """
  def trusted_proxies(secrets \\ secrets()) do
    case get([:trusted_proxies], secrets) do
      value when is_binary(value) ->
        case split_endpoints(value) do
          [] -> nil
          entries -> entries
        end

      _ ->
        nil
    end
  end

  def rate_limit_fallback_replicas do
    Application.get_env(:tuist, :rate_limit_fallback_replicas, 5)
  end

  @doc """
  Returns the bucket size for the dashboard route rate limiter.

  The default values are:
  - 300 requests per route for canary environments
  - 60 requests per route for other environments (production, staging, dev)
  """
  def dashboard_rate_limit_bucket_size(secrets \\ secrets()) do
    case get([:dashboard_rate_limit, :bucket_size], secrets) do
      bucket_size when is_binary(bucket_size) -> String.to_integer(bucket_size)
      _ -> if can?(), do: 300, else: 60
    end
  end

  @doc """
  Returns the bucket size for the anonymous per-scope dashboard rate limiter.

  Applied on top of the per-subject dashboard limit and keyed by
  `(method, account_handle[, project_handle])` for unauthenticated requests,
  so a scraper distributed across many IPs is caught in aggregate.

  The default values are:
  - 600 requests per minute per scope for canary environments
  - 120 requests per minute per scope for other environments
  """
  def public_project_rate_limit_bucket_size(secrets \\ secrets()) do
    case get([:public_project_rate_limit, :bucket_size], secrets) do
      bucket_size when is_binary(bucket_size) -> String.to_integer(bucket_size)
      _ -> if can?(), do: 600, else: 120
    end
  end

  @doc """
  Returns the bucket size for the MCP rate limiter.

  The default values are:
  - 600 requests for canary environments
  - 120 requests for other environments (production, staging, dev)
  """
  def mcp_rate_limit_bucket_size(secrets \\ secrets()) do
    case get([:mcp_rate_limit, :bucket_size], secrets) do
      bucket_size when is_binary(bucket_size) -> String.to_integer(bucket_size)
      _ -> if can?(), do: 600, else: 120
    end
  end

  @doc """
  Returns the bucket size for the API authorization denial rate limiter.

  Only denied requests are counted, so this bounds how many rejections a single
  subject can draw in a minute. In production, ordinary traffic peaks around 20
  denials a minute per subject while an unauthorized cache fan-out runs into the
  thousands.

  This can be overridden via:
  - Environment variable: TUIST_AUTHORIZATION_DENIAL_RATE_LIMIT_BUCKET_SIZE
  - Secrets configuration: authorization_denial_rate_limit.bucket_size
  """
  def authorization_denial_rate_limit_bucket_size(secrets \\ secrets()) do
    case get([:authorization_denial_rate_limit, :bucket_size], secrets, default_value: 300) do
      bucket_size when is_integer(bucket_size) -> bucket_size
      bucket_size when is_binary(bucket_size) -> String.to_integer(bucket_size)
    end
  end

  @doc """
  Returns how many calls one client address may make to the Once events endpoint per minute.

  A run makes a handful of calls (opening the stream, the argv hash key, run
  acknowledgements on reconnect), not one per event, so this is generous for a
  CI fleet behind one address while still bounding what an address can spend on
  credential checks.

  This can be overridden via:
  - Environment variable: TUIST_ONCE_EVENTS_RATE_LIMIT_BUCKET_SIZE
  - Secrets configuration: once_events_rate_limit.bucket_size
  """
  def once_events_rate_limit_bucket_size(secrets \\ secrets()) do
    case get([:once_events_rate_limit, :bucket_size], secrets, default_value: 600) do
      bucket_size when is_integer(bucket_size) -> bucket_size
      bucket_size when is_binary(bucket_size) -> String.to_integer(bucket_size)
    end
  end

  def app_url(opts \\ [], secrets \\ secrets()) do
    path = opts |> Keyword.get(:path, "/") |> String.trim_trailing("/")

    type = Keyword.get_lazy(opts, :route_type, fn -> route_type(path) end)

    if type == :marketing and not Tuist.Environment.tuist_hosted?() do
      # When it's a marketing URL available presented somewhere in an
      # on-premis instance, it should point to the production routes.
      URI.to_string(%{URI.parse(get_url(:production)) | path: path})
    else
      URI.to_string(%{URI.parse(app_base_url(secrets)) | path: path})
    end
  end

  defp app_base_url(secrets) do
    if dev?() do
      System.get_env("TUIST_SERVER_URL") || get([:app, :url], secrets) || "http://localhost:8080"
    else
      get([:app, :url], secrets) || "http://localhost:8080"
    end
  end

  defp route_type(path) do
    case Phoenix.Router.route_info(Tuist.Web.router(), "GET", path, "") do
      :error -> :static_asset
      %{type: :marketing} -> :marketing
      _route_info -> :app
    end
  end

  def get_url(key) do
    :tuist |> Application.fetch_env!(:urls) |> Keyword.fetch!(key)
  end

  def email_icon_url do
    uri = URI.parse(app_url())
    URI.to_string(%{uri | path: "/images/tuist_email.png"})
  end

  def sentry_dsn(secrets \\ secrets()) do
    get([:sentry, :dsn], secrets)
  end

  # A second DSN that receives a copy of every error, for comparing Pulse with
  # the primary backend. See TuistCommon.SentryHTTPClient. In-cluster
  # instances (web, processor and registry sync pods, which Pulse's
  # NetworkPolicy admits) post to Pulse's in-cluster address. The xcresult
  # processors run in Tart VMs outside the cluster network, so they use
  # `pulse_public_dsn` instead: the server's public Sentry endpoint, with an
  # account token as the key.
  def sentry_pulse_dsn(secrets \\ secrets(), mode \\ mode()) do
    key = if mode == :xcresult_processor, do: :pulse_public_dsn, else: :pulse_dsn

    case get([:sentry, key], secrets) do
      dsn when dsn not in [nil, ""] -> dsn
      _ -> nil
    end
  end

  def secret_key_base(secrets \\ secrets()) do
    get([:secret_key, :base], secrets)
  end

  def threat_indicator_rules do
    Application.get_env(:tuist, :threat_indicator_rules, [])
  end

  def secret_key_password(secrets \\ secrets()) do
    get([:secret_key, :password], secrets, default_value: secret_key_base(secrets))
  end

  def secret_key_tokens(secrets \\ secrets()) do
    get([:secret_key, :tokens], secrets, default_value: secret_key_base(secrets))
  end

  def personal_grant_public_key, do: Application.get_env(:tuist, :personal_grant_public_key)

  @doc """
  Refuses to start hosted production and canary unless
  `TUIST_SECRET_KEY_PASSWORD` and `TUIST_SECRET_KEY_TOKENS` are set and differ
  from `TUIST_SECRET_KEY_BASE` and from each other. Each guards something
  different: the base signs sessions, the password key peppers every stored
  password and token hash, and the tokens key signs API credentials. Unset,
  either falls back to the base, and then a leak of any one is a leak of the
  others. Runs from `config/runtime.exs`, so a failing check also fails the
  pre-upgrade migration job and stops the rollout before any pod restarts.
  """
  def validate_secret_keys!(
        secrets \\ secrets(),
        hosted_production? \\ secret_keys_guarded?(tuist_hosted?(), env(), mode())
      )

  def validate_secret_keys!(_secrets, false), do: :ok

  def validate_secret_keys!(secrets, true) do
    keys = [
      {"TUIST_SECRET_KEY_BASE", get([:secret_key, :base], secrets)},
      {"TUIST_SECRET_KEY_PASSWORD", get([:secret_key, :password], secrets)},
      {"TUIST_SECRET_KEY_TOKENS", get([:secret_key, :tokens], secrets)}
    ]

    for {name, value} <- keys, value in [nil, ""] do
      raise "#{name} is not set; hosted production must not fall back to TUIST_SECRET_KEY_BASE"
    end

    for {{name, value}, index} <- Enum.with_index(keys),
        {other, other_value} <- Enum.drop(keys, index + 1),
        value == other_value do
      raise "#{name} and #{other} hold the same value; each must be its own secret"
    end

    :ok
  end

  @doc """
  Whether `validate_secret_keys!/2` applies: hosted production and canary,
  except the processors. They parse customer uploads and neither sign nor
  verify credentials, so they are not given these keys.
  """
  def secret_keys_guarded?(_hosted?, _env, mode) when mode in [:processor, :xcresult_processor], do: false
  def secret_keys_guarded?(hosted?, env, _mode), do: hosted? and env in [:prod, :can]

  @doc """
  The key `Tuist.Guardian` verified tokens with before the current
  `secret_key_tokens/1`, kept while tokens signed with it are still live. See
  `Tuist.Guardian.SecretFetcher`.
  """
  def secret_key_tokens_previous(secrets \\ secrets()) do
    case get([:secret_key, :tokens_previous], secrets) do
      value when is_binary(value) -> if String.trim(value) == "", do: nil, else: value
      _ -> nil
    end
  end

  @doc """
  When `secret_key_tokens_previous/1` stops verifying anything but refresh
  tokens, as an ISO 8601 time with an offset. Without one it verifies every
  token until it is removed. See `Tuist.Guardian.SecretFetcher`.
  """
  def secret_key_tokens_previous_access_until(secrets \\ secrets()) do
    with value when is_binary(value) <- get([:secret_key, :tokens_previous_access_until], secrets),
         value when value != "" <- String.trim(value) do
      # A typo must not leave a leaked key working, so it stops the boot.
      {:ok, until, _offset} = DateTime.from_iso8601(value)
      until
    else
      _ -> nil
    end
  end

  @doc """
  The private half of the keypair cache tokens are signed with, as a PEM.

  Absent unless a deployment has minted one, in which case cache tokens are
  signed with `secret_key_tokens/1` instead and cache nodes cannot read them
  without asking.
  """
  def secret_key_cache_tokens(secrets \\ secrets()) do
    get([:secret_key, :cache_tokens], secrets)
  end

  @doc """
  One or more RSA private keys, concatenated as PEM, that sign the client
  assertions organizations using `private_key_jwt` SSO verify. The first key
  signs; all are published. See `Tuist.OAuth2.SSOClientAssertion`.
  """
  def sso_client_assertion_private_keys(secrets \\ secrets()) do
    get([:sso, :client_assertion_private_keys], secrets)
  end

  @doc """
  Whether cache tokens are signed with `secret_key_cache_tokens/1` yet.

  Deliberately separate from holding the key. Installing the key teaches a
  replica to verify tokens signed with it; this switches on issuing them. Doing
  both at once means that during a rolling deploy a token minted by a replica
  that has the key can be introspected by one that does not, and be reported
  inactive.
  """
  def cache_token_signing_enabled?(secrets \\ secrets()) do
    truthy?(get([:cache_token, :signing_enabled], secrets, default_value: "0"))
  end

  @doc """
  The keys `Tuist.Vault` decrypts stored secrets with, as `{id, 32-byte key}`
  pairs, the one it encrypts with first. The id is part of every ciphertext's
  tag (`AES.GCM.<id>`), so it decides which key a value is decrypted with.

  - `TUIST_SECRET_KEY_ENCRYPTION_KEYS`: comma-separated `id:base64` entries,
    each decoding to exactly 32 bytes.
  - `TUIST_SECRET_KEY_ENCRYPTION`: the original single key, id `V1`. Its raw
    value is cut or zero-padded to 32 bytes, the derivation every value
    written before the key ring used, so it stays readable. Without either
    variable it falls back to `secret_key_base`, except in hosted production
    and when `TUIST_SECRET_KEY_ENCRYPTION_KEY_IDS` leaves `V1` out.
  - `TUIST_SECRET_KEY_ENCRYPTION_CURRENT_KEY`: the id to encrypt with; the
    first ring entry by default, or `V1` without a ring.
  - `TUIST_SECRET_KEY_ENCRYPTION_KEY_IDS`: comma-separated ids the node must
    hold; it refuses to boot when one is missing.

  Hosted production and canary refuse to start unless the current key is
  explicit, a full 32 bytes, and not derived from `secret_key_base`.
  Rotation is in `Tuist.Release.reencrypt_vault/2`.
  """
  def encryption_keys(secrets \\ secrets(), hosted_production? \\ tuist_hosted?() and env() in [:prod, :can]) do
    base = secret_key_base(secrets)
    explicit_legacy = get([:secret_key, :encryption], secrets)
    key_ids = get([:secret_key, :encryption_key_ids], secrets)

    keys =
      encryption_key_ring(secrets) ++
        legacy_encryption_keys(explicit_legacy || base_derived_key(base, key_ids, hosted_production?))

    keys = current_encryption_key_first(keys, get([:secret_key, :encryption_current_key], secrets))
    require_encryption_key_ids!(keys, key_ids)

    case keys do
      _keys when not hosted_production? ->
        keys

      [] ->
        raise "Set TUIST_SECRET_KEY_ENCRYPTION_KEYS: production must not encrypt stored secrets with a key derived from TUIST_SECRET_KEY_BASE"

      [current | _retired] ->
        validate_production_encryption_key!(current, explicit_legacy, base)
        keys
    end
  end

  # Without TUIST_SECRET_KEY_ENCRYPTION, V1 is derived from secret_key_base:
  # values stored before an explicit key was set are under it. A deployment
  # whose required key ids leave V1 out has retired it, so it is not derived.
  defp base_derived_key(_base, _key_ids, true = _hosted_production?), do: nil
  defp base_derived_key(base, key_ids, _hosted_production?) when key_ids in [nil, ""], do: base

  defp base_derived_key(base, key_ids, _hosted_production?) do
    if @legacy_encryption_key_id in encryption_key_ids(key_ids), do: base
  end

  defp encryption_key_ids(ids), do: ids |> String.split(",", trim: true) |> Enum.map(&String.trim/1)

  defp current_encryption_key_first(keys, current_id) when current_id in [nil, ""], do: keys

  defp current_encryption_key_first(keys, current_id) do
    case Enum.split_with(keys, fn {id, _key} -> id == current_id end) do
      {[current], retired} ->
        [current | retired]

      {[], _keys} ->
        raise "TUIST_SECRET_KEY_ENCRYPTION_CURRENT_KEY is #{inspect(current_id)}, which is not a configured encryption key id"
    end
  end

  # The ids the deployment says every node must hold. A node started before
  # the synced Secret has a new key refuses to boot, and picks the key up when
  # it restarts, instead of serving without being able to read what other
  # nodes will write with it.
  defp require_encryption_key_ids!(_keys, ids) when ids in [nil, ""], do: :ok

  defp require_encryption_key_ids!(keys, ids) do
    held = Enum.map(keys, &elem(&1, 0))
    missing = ids |> encryption_key_ids() |> Enum.reject(&(&1 in held))

    if missing != [] do
      raise "TUIST_SECRET_KEY_ENCRYPTION_KEY_IDS lists #{Enum.join(missing, ", ")}, which this node has no key for; " <>
              "wait for the configuration Secret to sync and restart"
    end
  end

  defp encryption_key_ring(secrets) do
    case get([:secret_key, :encryption_keys], secrets) do
      value when value in [nil, ""] -> []
      value -> parse_encryption_keys!(value)
    end
  end

  defp legacy_encryption_keys(nil), do: []
  defp legacy_encryption_keys(raw), do: [{@legacy_encryption_key_id, legacy_encryption_key(raw)}]

  # The single key's original derivation, kept bit for bit so data already
  # stored under it decrypts: a longer value is cut to its first 32 bytes, a
  # shorter one padded with zero bytes. It is not a key decoding, which is why
  # the key ring takes base64 instead.
  defp legacy_encryption_key(raw) when byte_size(raw) >= 32, do: binary_part(raw, 0, 32)
  defp legacy_encryption_key(raw), do: raw <> :binary.copy(<<0>>, 32 - byte_size(raw))

  @doc false
  def parse_encryption_keys!(value) do
    entries =
      value
      |> String.split(",", trim: true)
      |> Enum.with_index(1)
      |> Enum.map(fn {entry, position} ->
        with [id, encoded] <- entry |> String.trim() |> String.split(":", parts: 2),
             true <- Regex.match?(@encryption_key_id_regex, id) and id != @legacy_encryption_key_id,
             {:ok, <<_::binary-size(32)>> = key} <- Base.decode64(String.trim(encoded)) do
          {id, key}
        else
          # Never echo the entry: it holds key material.
          _ ->
            raise "TUIST_SECRET_KEY_ENCRYPTION_KEYS entry #{position} must be `id:base64` with an id of " <>
                    "letters, digits, `_`, `.` or `-` other than #{@legacy_encryption_key_id}, and a key decoding to 32 bytes"
        end
      end)

    ids = Enum.map(entries, &elem(&1, 0))

    if entries == [] or length(Enum.uniq(ids)) != length(ids) do
      raise "TUIST_SECRET_KEY_ENCRYPTION_KEYS must list at least one key and no id twice"
    end

    entries
  end

  defp validate_production_encryption_key!({id, key}, explicit_legacy, base) do
    cond do
      id == @legacy_encryption_key_id and byte_size(explicit_legacy) < 32 ->
        raise "TUIST_SECRET_KEY_ENCRYPTION is shorter than 32 bytes and would be zero-padded; encrypt with a TUIST_SECRET_KEY_ENCRYPTION_KEYS entry instead"

      is_binary(base) and key == legacy_encryption_key(base) ->
        raise "The current encryption key (#{id}) is derived from TUIST_SECRET_KEY_BASE; encrypt with a distinct TUIST_SECRET_KEY_ENCRYPTION_KEYS entry"

      true ->
        :ok
    end
  end

  def oauth_client_id(secrets \\ secrets()) do
    get([:oauth, :client_id], secrets)
  end

  def oauth_client_secret(secrets \\ secrets()) do
    get([:oauth, :client_secret], secrets)
  end

  def oauth_client_name(secrets \\ secrets()) do
    get([:oauth, :client_name], secrets)
  end

  def oauth_jwt_public_key(secrets \\ secrets()) do
    get([:oauth, :jwt_public_key], secrets)
  end

  def oauth_private_key(secrets \\ secrets()) do
    get([:oauth, :private_key], secrets)
  end

  @doc """
  RSA private key (PEM) that signs OpenID Connect ID tokens: the first of
  `oidc_signing_keys/1`. Without it the server is no OpenID Provider:
  discovery answers 404 and no relying party client is registered.
  """
  def oidc_signing_key(secrets \\ secrets()) do
    List.first(oidc_signing_keys(secrets))
  end

  @doc """
  Every RSA private key (PEM) in `TUIST_OIDC_SIGNING_KEY`, which may hold
  several concatenated PEM blocks. The first signs ID tokens; `/oauth2/jwks`
  publishes the public half of all of them, each under the `kid` Boruta puts
  in the tokens it signs. Rotation, so relying parties never meet a `kid`
  they cannot find:

  1. Append the new key after the current one (`cat current.pem new.pem`, no
     blank line or CRLF: Boruta's `kid` is a hash of the exact PEM text, so
     changing the current block's whitespace changes its `kid`) and deploy.
     It is published, not used.
  2. Once relying parties' cached key sets have expired (the JWKS response is
     cacheable for an hour), move it first and deploy. It signs.
  3. Once ID tokens signed with the old key have expired (an hour), remove the
     old key and deploy.
  """
  def oidc_signing_keys(secrets \\ secrets()) do
    case get([:oidc, :signing_key], secrets) do
      value when is_binary(value) ->
        # Boruta's kid is a hash of the exact PEM string, so a single key is
        # returned untouched and each block keeps the whitespace after it:
        # appending a key to the file must not change the kid of the one that
        # is already signing.
        case ~r/-----BEGIN ([A-Z ]+)-----.+?-----END \1-----\s*/s |> Regex.scan(value) |> Enum.map(&hd/1) do
          [_] -> [value]
          blocks -> blocks
        end

      _ ->
        []
    end
  end

  @doc """
  The Luft server (`luft.work`), a confidential OpenID Connect relying
  party. Configured on the deployment that Luft signs people in to. The ID
  must be a UUID: Boruta stores client IDs as `binary_id`.
  """
  def luft_server_oauth_client_id(secrets \\ secrets()) do
    get([:luft_server, :oauth_client_id], secrets)
  end

  def luft_server_oauth_client_secret(secrets \\ secrets()) do
    get([:luft_server, :oauth_client_secret], secrets)
  end

  @doc "Comma-separated exact redirect URIs of the Luft server."
  def luft_server_oauth_redirect_uris(secrets \\ secrets()) do
    case get([:luft_server, :oauth_redirect_uris], secrets) do
      value when is_binary(value) -> value |> String.split(",", trim: true) |> Enum.map(&String.trim/1)
      _ -> []
    end
  end

  def oauth_configured?(secrets \\ secrets()) do
    oauth_client_id(secrets) != nil and
      oauth_client_secret(secrets) != nil and
      oauth_client_name(secrets) != nil and
      oauth_jwt_public_key(secrets) != nil and
      oauth_private_key(secrets) != nil
  end

  # Kura-side env vars stay unprefixed so the implementation in Kura
  # remains Tuist-agnostic. The encrypted `kura.*` secrets stay as a
  # compatibility fallback for existing deployments and dev secrets.
  def kura_control_plane_client_id(secrets \\ secrets()) do
    System.get_env("KURA_CONTROL_PLANE_CLIENT_ID") ||
      get([:kura, :control_plane_client_id], secrets) ||
      get([:kura, :introspection_client_id], secrets)
  end

  def kura_control_plane_client_secret(secrets \\ secrets()) do
    System.get_env("KURA_CONTROL_PLANE_CLIENT_SECRET") ||
      get([:kura, :control_plane_client_secret], secrets) ||
      get([:kura, :introspection_client_secret], secrets)
  end

  def kura_control_plane_configured?(secrets \\ secrets()) do
    kura_control_plane_client_id(secrets) != nil and
      kura_control_plane_client_secret(secrets) != nil
  end

  @doc """
  Whether the Kura endpoints still accept the deployment-wide control-plane
  credential from a caller. Every managed pod held it, and it speaks for every
  account, so it is turned off (`TUIST_KURA_FLEET_CREDENTIAL_ACCEPTED=false`)
  once the kura-controller hands each pod its tenant-bound credential
  (`Tuist.Kura.ManagedCredentials`). On until then, so pods still on the
  deployment credential keep working.
  """
  def kura_fleet_credential_accepted? do
    case System.get_env("TUIST_KURA_FLEET_CREDENTIAL_ACCEPTED") do
      value when value in [nil, ""] -> true
      value -> truthy?(value)
    end
  end

  def kura_introspection_client_id(secrets \\ secrets()), do: kura_control_plane_client_id(secrets)

  def kura_introspection_client_secret(secrets \\ secrets()), do: kura_control_plane_client_secret(secrets)

  def kura_introspection_configured?(secrets \\ secrets()), do: kura_control_plane_configured?(secrets)

  def atlas_url(secrets \\ secrets()) do
    get([:atlas, :url], secrets, default_value: "https://atlas.tuist.dev")
  end

  def pulse_config, do: Application.get_env(:tuist, :pulse, [])

  @doc """
  The symptoms evaluator (`symptoms/` at the repository root): `base_url` and
  `token_path` for pulling its symptom log with a rotating projected token
  (audience `tuist-symptoms-api`), and the `evaluator_namespace` and
  `evaluator_service_account` whose projected token (audience
  `tuist-symptoms-state`) may read the human state back. Unset outside the
  Tuist deployment.
  """
  def symptoms_config, do: Application.get_env(:tuist, :symptoms, [])

  @doc """
  Path of the projected ServiceAccount token (audience `atlas-support-ingest`)
  the server presents to Atlas' support ingest, where agent feedback reported
  through the MCP server is published. Atlas verifies it against this cluster's
  pinned JWKS, so there is no shared secret. The kubelet rotates the file in
  place, and the `report_feedback` tool is only offered while it exists.
  """
  def atlas_support_ingest_token_path do
    System.get_env("TUIST_ATLAS_SUPPORT_INGEST_TOKEN_PATH")
  end

  def typesense_host do
    get([:typesense, :host], secrets(), default_value: "https://search.tuist.dev")
  end

  def codebase_search_url(environment \\ System.get_env()) when is_map(environment) do
    case Map.get(environment, "TUIST_CODEBASE_SEARCH_URL") do
      value when is_binary(value) ->
        case value |> String.trim() |> String.trim_trailing("/") do
          "" -> nil
          url -> url
        end

      _ ->
        nil
    end
  end

  def codebase_search_enabled?(environment \\ System.get_env()) when is_map(environment) do
    codebase_search_url(environment) != nil
  end

  def runner_cache_volumes_enabled?(:linux), do: Application.get_env(:tuist, :runner_linux_cache_volumes, false)
  def runner_cache_volumes_enabled?(:macos), do: Application.get_env(:tuist, :runner_macos_cache_volumes, false)

  @doc """
  Kubernetes namespace customer runner Pods live in. The
  webhook handler writes RunnerAssignment CRs into this
  namespace; the runners-controller reconciles them into Pods.
  Defaults to `tuist-runners` (matches the chart's
  `runnersFleet.namespace`).
  """
  def runners_namespace do
    System.get_env("TUIST_RUNNERS_NAMESPACE", "tuist-runners")
  end

  # Unset until the isolated builder and its namespace policies are deployed.
  def account_image_builder, do: System.get_env("TUIST_ACCOUNT_IMAGE_BUILDER")

  # The Linux runner fleet (its node.cluster.x-k8s.io/pool) account image
  # builders run on. The runners-controller frees an idle runner there for a
  # builder that is waiting for a seat.
  def account_image_builder_fleet, do: System.get_env("TUIST_ACCOUNT_IMAGE_BUILDER_FLEET", "runners-linux")

  # The digest-pinned BuildKit image that builds customer Dockerfiles into the
  # private registry. Unset until the registry is deployed.
  def account_image_source_builder, do: System.get_env("TUIST_ACCOUNT_IMAGE_SOURCE_BUILDER")

  # The runner fleet's cache agent and the host directory it keeps volumes in,
  # where Dockerfile builds keep their account's BuildKit state. Unset where
  # the fleet has no cache volumes: builds then start empty.
  def account_image_build_cache_url, do: System.get_env("TUIST_ACCOUNT_IMAGE_BUILD_CACHE_URL")
  def account_image_build_cache_root, do: System.get_env("TUIST_ACCOUNT_IMAGE_BUILD_CACHE_ROOT")

  # The private registry for images Tuist builds (Tuist.Images.Registry).
  def account_image_registry_host, do: System.get_env("TUIST_ACCOUNT_IMAGE_REGISTRY_HOST")
  def account_image_registry_signing_key, do: System.get_env("TUIST_ACCOUNT_IMAGE_REGISTRY_SIGNING_KEY")
  def account_image_registry_signing_cert, do: System.get_env("TUIST_ACCOUNT_IMAGE_REGISTRY_SIGNING_CERT")
  def account_image_registry_pull_password, do: System.get_env("TUIST_ACCOUNT_IMAGE_REGISTRY_PULL_PASSWORD")

  # Where that registry keeps its layers and the image that collects them
  # (Tuist.Images.RegistryCleanupWorker). Unset when it has a store of its own,
  # which the server's credentials cannot reach.
  def account_image_registry_storage do
    case System.get_env("TUIST_ACCOUNT_IMAGE_REGISTRY_STORAGE") do
      value when value in [nil, ""] -> nil
      value -> JSON.decode!(value)
    end
  end

  # Set by the chart when it renders each Linux shape's shared `-images`
  # RunnerPool, so profiles can select account images only where a pool runs them.
  def runner_linux_image_pools?, do: System.get_env("TUIST_RUNNER_LINUX_IMAGE_POOLS") == "1"

  # Set by the chart when the shapes' warm runners carry the agent bundle and
  # can switch to a job's account image (`Tuist.Runners.Catalog.switch_image_pool/1`).
  def runner_linux_image_switch?, do: System.get_env("TUIST_RUNNER_LINUX_IMAGE_SWITCH") == "1"

  @doc """
  Kubernetes namespace the sandboxd DaemonSet runs in. The node
  WebSocket endpoint only accepts ServiceAccount tokens reviewed
  into this namespace. Defaults to `tuist-sandboxes` (matches the
  chart's `sandboxes.namespace`).
  """
  def sandboxes_namespace do
    System.get_env("TUIST_SANDBOXES_NAMESPACE", "tuist-sandboxes")
  end

  @doc """
  The most the server raises a Linux sandbox daemon's CPU request to, in
  millicores (chart `sandboxes.maxCpu`). It wins over the ceiling the daemon
  reports, so raising it needs no daemon restart. Unset falls back to the
  daemon's.
  """
  def sandbox_cpu_ceiling_milli do
    case Integer.parse(System.get_env("TUIST_SANDBOX_CPU_CEILING_MILLI", "")) do
      {milli, ""} when milli > 0 -> milli
      _ -> nil
    end
  end

  @doc """
  The instant sandbox usage starts being billed (`Tuist.Sandboxes.Pricing`),
  from `TUIST_SANDBOXES_BILLING_STARTS_AT` (ISO 8601, such as
  `2026-12-07T00:00:00Z`). Usage before it, and all usage while it is
  unset, is covered as early access: it is not reported to Stripe and does
  not spend the free runner minutes.
  """
  def sandboxes_billing_starts_at, do: datetime_env("TUIST_SANDBOXES_BILLING_STARTS_AT")

  @doc """
  When the hosts of cloud simulators and emulators
  (`Tuist.Sandboxes.Simulators`) start being billed, as an ISO 8601
  datetime: set it when they are generally available. Until then, and while
  it is unset, their usage is early access, as all sandbox usage is before
  `sandboxes_billing_starts_at/0`.
  """
  def simulators_billing_starts_at, do: datetime_env("TUIST_SIMULATORS_BILLING_STARTS_AT")

  @doc """
  The fewest Android emulators the warm pool keeps booted for creates to
  claim (`Tuist.Sandboxes.Simulators.refill_warm/0`); recent demand raises
  it (`Tuist.Sandboxes.SimulatorWarmFloor`). The default, 0, keeps none.
  """
  def simulators_android_warm, do: positive_integer_env("TUIST_SIMULATORS_ANDROID_WARM") || 0

  @doc """
  The fewest Macs the warm pool keeps booted, each with iPhones, for iOS
  creates to claim (`Tuist.Sandboxes.Simulators.refill_warm/0`); recent
  demand raises it (`Tuist.Sandboxes.SimulatorWarmFloor`). The default, 0,
  keeps none.
  """
  def simulators_ios_warm, do: positive_integer_env("TUIST_SIMULATORS_IOS_WARM") || 0

  @doc """
  How many Macs cloud iOS simulators may hold at once, warm ones included,
  so they never take more of the rack's macOS slots from CI; a create past
  it answers `fleet_busy`. Nil, the default, sets no cap.
  """
  def simulators_mac_cap, do: positive_integer_env("TUIST_SIMULATORS_MAC_CAP")

  defp positive_integer_env(name) do
    case Integer.parse(System.get_env(name, "")) do
      {value, ""} when value > 0 -> value
      _ -> nil
    end
  end

  defp datetime_env(name) do
    case DateTime.from_iso8601(System.get_env(name, "")) do
      {:ok, starts_at, _offset} -> starts_at
      _ -> nil
    end
  end

  @doc """
  Hours an Amp Orb stays paused on its node before its disks are archived
  to object storage and the node copy is deleted
  (`Tuist.Sandboxes.Archives`). Unset or `0` keeps paused Orbs on their
  nodes.
  """
  def sandbox_archive_after_hours do
    case Integer.parse(System.get_env("TUIST_SANDBOX_ARCHIVE_AFTER_HOURS", "")) do
      {hours, ""} when hours > 0 -> hours
      _ -> nil
    end
  end

  @doc """
  Minutes a Linux Amp Orb stays paused before its archive is uploaded in the
  background while its jail stays on its node as a cache
  (`Tuist.Sandboxes.Archives`), or nil when unset or zero, which keeps every
  paused Orb's jail owning its disk until it is archived. Requires the
  archive tier (`sandbox_archive_after_hours/0`).
  """
  def sandbox_archive_cache_after_minutes do
    case Integer.parse(System.get_env("TUIST_SANDBOX_ARCHIVE_CACHE_AFTER_MINUTES", "")) do
      {minutes, ""} when minutes > 0 -> minutes
      _ -> nil
    end
  end

  @doc """
  Percentage of a node's reserved sandbox disk budget above which the
  archive sweep also archives recently paused Orbs. Defaults to 85; `0`
  disables this trigger, not the one on the host's /data free space
  (`Tuist.Sandboxes.Archives`). Requires the archive tier to be enabled.
  """
  def sandbox_archive_disk_high_water_percent do
    case Integer.parse(System.get_env("TUIST_SANDBOX_ARCHIVE_DISK_HIGH_WATER_PERCENT", "85")) do
      {percent, ""} when percent in 1..100 -> percent
      _ -> nil
    end
  end

  def amp_provider_config do
    %{
      image: System.get_env("TUIST_AMP_PROVIDER_IMAGE"),
      namespace: System.get_env("TUIST_AMP_PROVIDER_NAMESPACE", "tuist-amp-orbs"),
      url: System.get_env("TUIST_AMP_PROVIDER_URL"),
      node_selector: "TUIST_AMP_PROVIDER_NODE_SELECTOR" |> System.get_env("{}") |> JSON.decode!()
    }
  end

  @doc """
  Where Claude Code orchestrator workloads run: the Amp provider namespace,
  URL and node selector, with their own image.
  """
  def claude_code_provider_config do
    Map.put(amp_provider_config(), :image, System.get_env("TUIST_CLAUDE_CODE_PROVIDER_IMAGE"))
  end

  @doc """
  Override for the Anthropic API base URL used by the sandbox work
  poller, or `nil` to use the public API. Set `TUIST_ANTHROPIC_API_URL`
  to point the poller and the in-guest worker at a stub.
  """
  def anthropic_api_url_override do
    case System.get_env("TUIST_ANTHROPIC_API_URL") do
      value when is_binary(value) ->
        case value |> String.trim() |> String.trim_trailing("/") do
          "" -> nil
          url -> url
        end

      _ ->
        nil
    end
  end

  @doc """
  Tuist's Sign in with ChatGPT client (`TUIST_CHATGPT_CLIENT_ID`, and
  `TUIST_CHATGPT_CLIENT_SECRET` for a confidential client). Zero to Bazel
  offers ChatGPT only while a client ID is set; OpenAI issues it after
  reviewing our application, so it is unset until then.
  """
  def chatgpt_client_id(secrets \\ secrets()), do: blank_to_nil(get([:chatgpt, :client_id], secrets))
  def chatgpt_client_secret(secrets \\ secrets()), do: blank_to_nil(get([:chatgpt, :client_secret], secrets))

  @doc "Scopes requested from OpenAI; ChatGPT plan usage needs its own scope beside the identity ones."
  def chatgpt_scope(secrets \\ secrets()) do
    get([:chatgpt, :scope], secrets,
      default_value: "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    )
  end

  @doc """
  Zero to Bazel's own GitHub App (`TUIST_ZERO_TO_BAZEL_GITHUB_APP_ID`,
  `_SLUG` and `_PRIVATE_KEY`), which users install on the one repository
  they migrate. It holds the code access the main Tuist app doesn't have:
  contents, pull requests and workflows.
  """
  def zero_to_bazel_github_app_id(secrets \\ secrets()),
    do: blank_to_nil(get([:zero_to_bazel, :github_app, :id], secrets))

  def zero_to_bazel_github_app_slug(secrets \\ secrets()),
    do: blank_to_nil(get([:zero_to_bazel, :github_app, :slug], secrets))

  def zero_to_bazel_github_app_private_key(secrets \\ secrets()),
    do: blank_to_nil(get([:zero_to_bazel, :github_app, :private_key], secrets))

  defp blank_to_nil(value) when is_binary(value), do: if(String.trim(value) == "", do: nil, else: value)
  defp blank_to_nil(value), do: value

  def anthropic_api_url do
    anthropic_api_url_override() || "https://api.anthropic.com"
  end

  @doc "Devin's API (`TUIST_DEVIN_API_URL` points the Devin integration at a stub)."
  def devin_api_url do
    case System.get_env("TUIST_DEVIN_API_URL") do
      value when is_binary(value) and value != "" -> String.trim_trailing(value, "/")
      _ -> "https://api.devin.ai"
    end
  end

  @doc """
  Base URL override for the Gemini Managed Agents self-hosted environment
  poller and in-guest worker, or `nil` to use the public Gemini API. Set
  `TUIST_GEMINI_API_URL` to point both at a stub.
  """
  def gemini_api_url_override do
    case System.get_env("TUIST_GEMINI_API_URL") do
      value when is_binary(value) ->
        case value |> String.trim() |> String.trim_trailing("/") do
          "" -> nil
          url -> url
        end

      _ ->
        nil
    end
  end

  def gemini_api_url do
    gemini_api_url_override() || "https://generativelanguage.googleapis.com"
  end

  @doc """
  Tuist's Claude Platform OAuth app for linked billing
  (`Tuist.Accounts.ClaudeLinkedBilling`): its client ID, the client
  assertion audience its Client authentication tab shows, and the
  Workload Identity Federation ids of its operator service account.
  Linked billing stays unavailable until every value is set.
  """
  def anthropic_linked_billing_config(secrets \\ secrets()) do
    Map.new(
      [
        :client_id,
        :client_assertion_audience,
        :organization_id,
        :workspace_id,
        :service_account_id,
        :federation_rule_id
      ],
      &{&1, get([:anthropic, :linked_billing, &1], secrets)}
    )
  end

  def anthropic_auth_url do
    get([:anthropic, :auth_url], secrets(), default_value: "https://auth.claude.com")
  end

  @doc """
  Prefix the dispatch path prepends to a shape key when addressing a
  Linux shape pool's `RunnerPool` CR (`<prefix>-<vcpus>vcpu-<gb>gb`).

  Helm injects this from the same `tuist.componentName` helper that
  names the CRs (`runner-pool.yaml`), so the server always resolves to
  a pool a Pod actually polls regardless of the release name. The
  default matches a chart whose fullname collapses to `tuist`; local
  dev and tests (no real cluster) don't dispatch against it.
  """
  def runners_linux_pool_name_prefix do
    System.get_env("TUIST_RUNNERS_LINUX_POOL_NAME_PREFIX", "tuist-runner-pool-linux")
  end

  @doc """
  Same role as `runners_linux_pool_name_prefix/0`, for the macOS fleet.
  Helm renders the prefix into the `RunnerPool` CR names and injects it
  here so the server's enqueue target stays identical to the rendered CR
  name regardless of helm release. Default mirrors the Linux side, with
  `-macos` substituted for `-linux`.
  """
  def runners_macos_pool_name_prefix do
    System.get_env("TUIST_RUNNERS_MACOS_POOL_NAME_PREFIX", "tuist-runner-pool-macos")
  end

  @doc """
  Runner pools racked at a site, keyed by RunnerPool name, from
  `TUIST_RUNNERS_SITE_POOLS` (`<pool>=<site>:<platform>`, comma separated).
  Entries that don't parse, or name an unknown platform, are left out.
  """
  def runners_site_pools do
    "TUIST_RUNNERS_SITE_POOLS"
    |> System.get_env("")
    |> parse_runners_site_pools()
  end

  @doc """
  Wrapping roots (`TUIST_KURA_VOLUME_ROOT_KEYS`), as `[{id, key}]`.
  The first wraps new shares; all entries decrypt.
  Prepending a replacement does not rewrap existing shares. Use
  `Tuist.AccountKeys.Rotation` before retiring a root, including backups.

  Outside canary/production an unset value derives a development root from
  secret_key_base. Canary/production require explicit roots.
  """
  def kura_volume_root_keys(secrets \\ secrets()) do
    case get([:kura, :volume_root_keys], secrets) do
      value when is_binary(value) and value != "" -> parse_kura_volume_root_keys(value)
      _ -> fallback_kura_volume_root_keys(secrets)
    end
  end

  @doc false
  def parse_kura_volume_root_keys(value) do
    entries = value |> String.split(",", trim: true) |> Enum.map(&parse_kura_volume_root_key/1)
    ids = for {:ok, {id, _key}} <- entries, do: id

    if entries != [] and Enum.all?(entries, &match?({:ok, _}, &1)) and length(Enum.uniq(ids)) == length(ids) do
      Enum.map(entries, fn {:ok, entry} -> entry end)
    else
      []
    end
  end

  defp parse_kura_volume_root_key(entry) do
    with [id, encoded] when id != "" <- entry |> String.trim() |> String.split(":", parts: 2),
         {:ok, <<_::binary-size(32)>> = key} <- Base.decode64(String.trim(encoded)) do
      {:ok, {id, key}}
    else
      _ -> :error
    end
  end

  defp fallback_kura_volume_root_keys(secrets) do
    case {env(), secret_key_base(secrets)} do
      {env, _} when env in [:can, :prod] ->
        []

      {_env, base} when is_binary(base) and base != "" ->
        [{"dev", :crypto.hash(:sha256, "kura-volume-root-key/dev|" <> base)}]

      _ ->
        []
    end
  end

  @doc """
  Static X25519 keys that authenticate sealed Kura volume-key responses
  (`TUIST_KURA_VOLUME_TRANSPORT_KEYS`), as `[{public_key, private_key}]`. The
  value is comma-separated base64 32-byte private keys. The CSI node plugin pins
  one public key; keep the previous key listed until every plugin pins its
  replacement.

  Development and test derive a key from secret_key_base when unset; hosted
  environments require explicit keys.
  """
  def kura_volume_transport_keys(secrets \\ secrets()) do
    case get([:kura, :volume_transport_keys], secrets) do
      value when is_binary(value) and value != "" -> parse_kura_volume_transport_keys(value)
      _ -> fallback_kura_volume_transport_keys(secrets)
    end
  end

  @doc false
  def parse_kura_volume_transport_keys(value) do
    entries = value |> String.split(",", trim: true) |> Enum.map(&(&1 |> String.trim() |> Base.decode64()))

    if entries != [] and Enum.all?(entries, &match?({:ok, <<_::binary-size(32)>>}, &1)) do
      Enum.map(entries, fn {:ok, private_key} -> :crypto.generate_key(:ecdh, :x25519, private_key) end)
    else
      []
    end
  end

  defp fallback_kura_volume_transport_keys(secrets) do
    case {env(), secret_key_base(secrets)} do
      {env, base} when env in [:dev, :test] and is_binary(base) and base != "" ->
        [:crypto.generate_key(:ecdh, :x25519, :crypto.hash(:sha256, "kura-volume-transport-key/dev|" <> base))]

      _ ->
        []
    end
  end

  @doc """
  The TokenReview username of the Linux sandbox daemon's ServiceAccount, the
  only identity `Tuist.Sandboxes.NodeKeys` releases node keys to. Unset
  refuses every request.
  """
  def sandboxd_service_account_username do
    case System.get_env("TUIST_SANDBOXD_SERVICE_ACCOUNT_USERNAME") do
      username when is_binary(username) and username != "" -> username
      _ -> nil
    end
  end

  @doc """
  The ServiceAccounts in the sandboxes namespace that may connect as a Linux
  sandbox node (`TUIST_LINUX_SANDBOX_NODE_SERVICE_ACCOUNTS`, comma-separated):
  sandboxd and the remote execution workers. Unset accepts none.
  """
  def linux_sandbox_node_service_accounts do
    "TUIST_LINUX_SANDBOX_NODE_SERVICE_ACCOUNTS"
    |> System.get_env("")
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  def sandbox_ports_domain, do: Application.get_env(:tuist, :sandbox_ports_domain)

  def sandbox_ports_service_account_username, do: Application.get_env(:tuist, :sandbox_ports_service_account_username)

  @doc """
  Username of the ServiceAccount the `ssh tuist.run` gateway presents to
  `POST /_internal/sandboxes/ssh` (`TUIST_SANDBOX_SSH_SERVICE_ACCOUNT_USERNAME`).
  """
  def sandbox_ssh_service_account_username, do: Application.get_env(:tuist, :sandbox_ssh_service_account_username)

  @doc """
  The host members `ssh` to (`TUIST_SANDBOX_SSH_HOST`, such as `tuist.run`),
  set where the gateway runs. Without it the settings page hides SSH keys.
  """
  def sandbox_ssh_host, do: Application.get_env(:tuist, :sandbox_ssh_host)

  @doc """
  Username of the ServiceAccount the Kura volumes CSI node plugin presents to
  `POST /_internal/kura/volume-keys` (`TUIST_KURA_VOLUMES_CSI_NODE_USERNAME`).
  """
  def kura_volumes_csi_node_username do
    case System.get_env("TUIST_KURA_VOLUMES_CSI_NODE_USERNAME") do
      username when is_binary(username) and username != "" -> username
      _ -> "system:serviceaccount:kura-volumes:kura-volumes-csi-node"
    end
  end

  @doc false
  def parse_runners_site_pools(value) do
    value
    |> String.split(",", trim: true)
    |> Enum.flat_map(fn entry ->
      with [pool, location] <- String.split(String.trim(entry), "=", parts: 2),
           [site, platform] <- String.split(location, ":", parts: 2),
           true <- pool != "" and site != "",
           platform when not is_nil(platform) <- runner_platform(platform) do
        [{pool, %{site: site, platform: platform}}]
      else
        _ -> []
      end
    end)
    |> Map.new()
  end

  defp runner_platform("linux"), do: :linux
  defp runner_platform("macos"), do: :macos
  defp runner_platform(_), do: nil

  @doc """
  Raw Xcode version entries for the macOS fleet, as `config/runtime.exs`
  parses them from `TUIST_RUNNER_MACOS_XCODE_VERSIONS` (defaults in
  `config/config.exs`). `Tuist.Runners.Catalog.xcode_versions/0`
  normalizes and orders them.
  """
  def runner_macos_xcode_versions do
    Application.get_env(:tuist, :runner_macos_xcode_versions, [])
  end

  @doc """
  The macOS Xcode bundles whose rack pools render, as `[%{name:, os_version:, xcode_versions:, flagged:}]`,
  from `TUIST_RUNNER_MACOS_BUNDLES` (JSON, `tuist.macosBundles` in the chart).
  A `flagged` bundle is in rollout: only accounts on
  `runner_xcode_bundle_rollout` route to it. Empty when unset or unparseable.
  """
  def runner_macos_bundles, do: macos_bundles_env("TUIST_RUNNER_MACOS_BUNDLES")

  @doc """
  The Xcode bundles macOS sandboxes serve, as `[%{name:, os_version:, xcode_versions:}]`,
  from `TUIST_MACOS_SANDBOX_BUNDLES` (JSON, `tuist.macosSandboxBundles` in the
  chart: every runner bundle but a flagged one). Each of a bundle's Xcodes is a rack template
  (`Tuist.Sandboxes.Xcode.bundle_template/2`). Empty when unset or unparseable.
  """
  def macos_sandbox_bundles, do: macos_bundles_env("TUIST_MACOS_SANDBOX_BUNDLES")

  @doc """
  The in-cluster address of a Mac node's relays: its per-Mac Tailscale egress
  Service, `<node>.<TUIST_MACOS_EGRESS_NAMESPACE>.svc.cluster.local`, which
  the CAPI operator names after the machine, as it names the Node
  (`egressServiceHost` in `infra/cluster-api-provider-tuist`). The server
  derives it rather than dialing the address a host reports, which a
  compromised host could point at anything the server pod reaches. `nil`
  without a namespace or for a name that is not one DNS label.
  """
  def macos_relay_host(node_name) when is_binary(node_name) do
    namespace = System.get_env("TUIST_MACOS_EGRESS_NAMESPACE", "")

    if namespace != "" and node_name =~ ~r/\A[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?\z/ do
      "#{node_name}.#{namespace}.svc.cluster.local"
    end
  end

  def macos_relay_host(_node_name), do: nil

  @doc """
  The simulators each macOS runner profile's image ships pre-booted, as
  `%{profile => [%{runtime:, name:}]}` keyed like `profiles.json` (`bundle-27`,
  `bundle-27-macos-27`), from `TUIST_RUNNER_MACOS_PREBOOTED_SIMULATORS` (JSON,
  `runnersFleet.prebootedSimulators` in the chart, which the deploy sets from
  the runner image release). A device also carries `xcodes:` when only those
  Xcodes' jobs see it: bundle-26's claims unregister the runtimes the job's
  Xcode did not install. Empty when unset or unparseable.
  """
  def runner_macos_prebooted_simulators do
    with json when json != "" <- System.get_env("TUIST_RUNNER_MACOS_PREBOOTED_SIMULATORS", ""),
         {:ok, map} when is_map(map) <- JSON.decode(json) do
      for {profile, devices} <- map, is_list(devices), into: %{} do
        {profile,
         for(
           %{"runtime" => runtime, "name" => name} = device <- devices,
           is_binary(runtime) and is_binary(name),
           do: prebooted_simulator(runtime, name, device["xcodes"])
         )}
      end
    else
      _ -> %{}
    end
  end

  defp prebooted_simulator(runtime, name, [_ | _] = xcodes) do
    if Enum.all?(xcodes, &is_binary/1),
      do: %{runtime: runtime, name: name, xcodes: xcodes},
      else: %{runtime: runtime, name: name}
  end

  defp prebooted_simulator(runtime, name, _xcodes), do: %{runtime: runtime, name: name}

  defp macos_bundles_env(name) do
    with json when json != "" <- System.get_env(name, ""),
         {:ok, list} when is_list(list) <- JSON.decode(json) do
      for %{"name" => name, "xcodeVersions" => xcodes} = bundle <- list, is_binary(name), is_list(xcodes) do
        %{
          name: name,
          os_version: Map.get(bundle, "osVersion", "macos-26"),
          xcode_versions: xcodes,
          flagged: bundle["flagged"] == true
        }
      end
    else
      _ -> []
    end
  end

  @doc """
  The Xcodes macOS sandboxes serve, the default first, from
  `TUIST_MACOS_SANDBOX_XCODE_VERSIONS` (comma-separated), which the chart
  renders from the runner catalog: its default Xcode, then its Tahoe images. Empty
  when unset: sandboxes then boot only the `macos` template's Xcode.
  `Tuist.Sandboxes.Xcode` validates `xcode_version` against it.
  """
  def macos_sandbox_xcode_versions do
    "TUIST_MACOS_SANDBOX_XCODE_VERSIONS"
    |> System.get_env("")
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  @doc """
  Runner platforms whose fleets can resolve and reach the cluster's
  internal Service network (`*.svc.cluster.local`) — the per-environment
  input behind `Tuist.Runners.Catalog.fleet_on_cluster_network?/1`.

  Comma-separated platform names in
  `TUIST_RUNNERS_CLUSTER_NETWORK_PLATFORMS`. The default is `linux`
  (kata Pods always ride the CNI). An environment adds `macos` only once
  its Mac mini fleet has the tailnet route into the cluster
  (subnet-router Connector advertising the Service CIDR, host
  `--accept-routes`, and the VM egress firewall carve-out — see
  `infra/helm/tailscale-operator` and `infra/macos-host-bootstrap`).
  Unknown tokens are ignored so a typo degrades to "no cache routing for
  that platform" rather than crashing dispatch.
  """
  def runners_cluster_network_platforms do
    "TUIST_RUNNERS_CLUSTER_NETWORK_PLATFORMS"
    |> System.get_env("linux")
    |> String.split(",")
    |> Enum.flat_map(fn token ->
      case String.trim(token) do
        "linux" -> [:linux]
        "macos" -> [:macos]
        _ -> []
      end
    end)
  end

  @doc """
  Namespace where the CNPG `Cluster` and its `Backup` / `ScheduledBackup`
  CRs live — the chart sets it to the release namespace when CNPG is
  enabled. `nil` when unset (dev, or CNPG not provisioned), which makes
  the `/ops/db` Backups tab skip the Kubernetes API lookup.
  """
  def cnpg_namespace do
    System.get_env("TUIST_CNPG_NAMESPACE")
  end

  @doc """
  Namespace where the runners-controller's ServiceAccount lives —
  used to gate `POST /api/internal/runners/pods/stopped` so only
  the controller can close billing sessions. Defaults to `tuist`
  (the typical chart release namespace); helm sets it explicitly
  to `.Release.Namespace`.
  """
  def runners_controller_namespace do
    System.get_env("TUIST_RUNNERS_CONTROLLER_NAMESPACE", "tuist")
  end

  @doc """
  Name of the runners-controller's ServiceAccount. Pairs with
  `runners_controller_namespace/0` to identify the only principal
  authorised to call the pod-lifecycle endpoints. Defaults to
  `tuist-runners-controller` (chart-rendered name); helm overrides
  via env when the release name differs.
  """
  def runners_controller_sa_name do
    System.get_env("TUIST_RUNNERS_CONTROLLER_SA_NAME", "tuist-runners-controller")
  end

  @doc """
  Namespace holding the per-machine `tart-kubelet-<machine>` ServiceAccounts
  the macOS host operator creates. A host authenticates as its own to list the
  cache masters it should prefetch. Helm sets it to `.Release.Namespace`.
  """
  def runner_host_identity_namespace do
    System.get_env("TUIST_RUNNER_HOST_IDENTITY_NAMESPACE", "tuist")
  end

  @doc """
  Database role the internal Atlas query runner logs in as, with
  `atlas_db_readonly_password/0`, to run operator-supplied SQL. `Tuist.Release`
  grants it SELECT on every column except credentials. Set to `tuist_ops_ro` by
  the chart in managed CNPG environments. Unset in dev/test, where queries run
  on the application pool.
  """
  def atlas_db_readonly_role do
    case System.get_env("TUIST_ATLAS_DB_READONLY_ROLE") do
      role when role in [nil, ""] -> nil
      role -> role
    end
  end

  def atlas_db_readonly_password do
    case System.get_env("TUIST_ATLAS_DB_READONLY_PASSWORD") do
      password when password in [nil, ""] -> nil
      password -> password
    end
  end

  @doc """
  Cross-cluster trust policy for Atlas workload tokens.
  """
  def atlas_workload_identity_policy do
    %{
      audience: atlas_token_audience(),
      issuer: atlas_token_issuer(),
      jwks: atlas_token_jwks(),
      max_token_ttl_seconds: atlas_token_max_ttl_seconds(),
      namespace: atlas_namespace(),
      service_account_name: atlas_service_account_name()
    }
  end

  @doc """
  Namespace where Atlas' ServiceAccount lives. Atlas calls internal Tuist
  endpoints with a projected ServiceAccount token, so the server verifies both
  the token subject and this expected principal.
  """
  def atlas_namespace do
    System.get_env("TUIST_ATLAS_NAMESPACE", "atlas-production")
  end

  @doc """
  Name of the Atlas ServiceAccount allowed to call Atlas internal read models.
  """
  def atlas_service_account_name do
    System.get_env("TUIST_ATLAS_SERVICE_ACCOUNT_NAME", "atlas")
  end

  @doc """
  Issuer expected in Atlas' projected ServiceAccount tokens. No default: like
  the pinned JWKS, it has to be configured for Atlas tokens to verify at all.
  """
  def atlas_token_issuer(secrets \\ secrets()) do
    System.get_env("TUIST_ATLAS_TOKEN_ISSUER") || get([:atlas, :token_issuer], secrets)
  end

  @doc """
  Audience Atlas must request on its projected ServiceAccount token.
  """
  def atlas_token_audience do
    System.get_env("TUIST_ATLAS_TOKEN_AUDIENCE") ||
      get([:atlas, :token_audience], secrets(), default_value: "tuist-server")
  end

  @doc """
  Pinned Atlas Kubernetes JWKS used to verify projected ServiceAccount tokens.
  """
  def atlas_token_jwks do
    System.get_env("TUIST_ATLAS_TOKEN_JWKS") || get([:atlas, :token_jwks], secrets())
  end

  @doc """
  Maximum accepted lifetime for Atlas projected ServiceAccount tokens.
  """
  def atlas_token_max_ttl_seconds do
    case get([:atlas, :token_max_ttl_seconds], secrets(), default_value: "3600") do
      value when is_integer(value) -> value
      value when is_binary(value) -> String.to_integer(value)
    end
  end

  @doc """
  Returns the bucket size for Atlas internal API rate limiting.
  """
  def atlas_rate_limit_bucket_size(secrets \\ secrets()) do
    case get([:atlas, :rate_limit_bucket_size], secrets, default_value: "600") do
      bucket_size when is_integer(bucket_size) -> bucket_size
      bucket_size when is_binary(bucket_size) -> String.to_integer(bucket_size)
    end
  end

  def typesense_search_api_key do
    get([:typesense, :search_api_key], secrets(), default_value: "RgIpKytJBtSQf9CoYKxIfVxh8ma5kzs6")
  end

  def get(keys, secrets \\ secrets(), opts \\ []) do
    env_variable =
      "TUIST_#{keys |> Enum.map(&to_string/1) |> Enum.map_join("_", &String.upcase/1)}"

    default_value = Keyword.get(opts, :default_value)

    # Convert atom keys to string keys for secrets lookup
    string_keys = Enum.map(keys, &to_string/1)

    value =
      if System.get_env(env_variable) do
        System.get_env(env_variable)
      else
        safe_get_in(secrets, string_keys)
      end

    if is_nil(value) do
      default_value
    else
      value
    end
  end

  defp safe_get_in(data, []), do: data

  defp safe_get_in(data, [key | rest]) when is_map(data) do
    case Map.get(data, key) do
      nil -> nil
      value -> safe_get_in(value, rest)
    end
  end

  defp safe_get_in(_data, _keys), do: nil

  defp clickhouse_url_username(url) do
    case URI.parse(url) do
      %URI{userinfo: userinfo} when is_binary(userinfo) ->
        userinfo |> String.split(":", parts: 2) |> List.first() |> URI.decode()

      _ ->
        nil
    end
  end

  defp split_endpoints(endpoints) do
    endpoints
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp endpoint_env_value(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      value -> value
    end
  end

  defp endpoint_env_value(_), do: nil

  def secrets do
    Application.get_env(:tuist, :secrets) || %{}
  end

  def put_application_secrets(secrets) do
    Application.put_env(:tuist, :secrets, secrets)
    :ok
  end

  @doc ~s"""
  Returns the secrets map the accessors fall back to.

  Outside the test environment this is always empty: runtime secrets are read
  straight from the environment (1Password via ESO in the managed envs, fnox in
  local dev), so `get/3` resolves them from `TUIST_*` env vars. The encrypted
  `priv/secrets/<env>.yml.enc` blob it used to decrypt has been removed. Tests
  still load their fixture values from the plain `priv/secrets/test.yml`.
  """
  def decrypt_secrets do
    if @compile_env == :test do
      {:ok, secrets_map} =
        "priv/secrets/test.yml"
        |> File.read!()
        |> YamlElixir.read_from_string()

      to_string_map(secrets_map)
    else
      %{}
    end
  end

  defp to_string_map(map) when is_map(map) do
    Map.new(map, fn {k, v} -> {to_string(k), to_string_map(v)} end)
  end

  defp to_string_map(value) do
    value
  end
end
