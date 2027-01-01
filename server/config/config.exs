# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

# esbuild
noora_static_path = Path.expand("../../noora/priv/static", __DIR__)
node_modules_path = Path.expand("../node_modules", __DIR__)
build_path = Mix.Project.build_path()

blocked_account_handles = [
  "admin",
  "settings",
  "docs",
  "api",
  "login",
  "logout",
  "signup",
  "register",
  "dashboard",
  "profile",
  "account",
  "billing",
  "payments",
  "subscriptions",
  "help",
  "support",
  "faq",
  "terms",
  "zero-to-bazel",
  "privacy",
  "cookie",
  "legal",
  "about",
  "contact",
  "feedback",
  "status",
  "system",
  "blog",
  "news",
  "newsletter",
  "compare",
  "solutions",
  "build-systems",
  "announcements",
  "features",
  "pricing",
  "plan",
  "plans",
  "upgrade",
  "downgrade",
  "cancel",
  "home",
  "index",
  "search",
  "explore",
  "discover",
  "notifications",
  "messages",
  "inbox",
  "mail",
  "team",
  "organization",
  "groups",
  "projects",
  "tasks",
  "reports",
  "analytics",
  "stats",
  "metrics",
  "integrations",
  "apps",
  "marketplace",
  "store",
  "shop",
  "cart",
  "checkout",
  "orders",
  "invoices",
  "downloads",
  "uploads",
  "files",
  "media",
  "images",
  "videos",
  "users",
  "members",
  "roles",
  "permissions",
  "security",
  "ssl",
  "oauth",
  "auth",
  "2fa",
  "mfa",
  "verification",
  "confirm",
  "reset",
  "recover",
  "backup",
  "restore",
  "import",
  "export",
  "webhooks",
  "developer",
  "console",
  "logs",
  "health",
  "maintenance",
  "changelog",
  "roadmap",
  "wrapped",
  "switch",
  "beta",
  "alpha",
  "test",
  "staging",
  "production",
  "www",
  "app",
  "web",
  "mobile",
  "desktop",
  "sitemap",
  "robots",
  "rss",
  "feed",
  "careers",
  "jobs"
]

config :boruta, Boruta.Oauth,
  repo: Tuist.Repo,
  cache_backend: Tuist.OAuth.AuthoritativeCache,
  max_ttl: [authorization_code: 300],
  # `access_tokens` is deliberately absent: it defaults to
  # `Boruta.Ecto.AccessTokens`. A local copy of that adapter used to be
  # configured here, and copies of it silently rot. Atlas ran the same copy
  # with `resource` missing from the attributes it persisted, and every OAuth
  # refresh failed with `invalid_target` for four months. The copy justified
  # itself by resolving the client through `Tuist.OAuth.Clients`, which the
  # upstream adapter already does through this `clients` context.
  contexts: [
    resource_owners: Tuist.OAuth.ResourceOwners,
    clients: Tuist.OAuth.Clients
  ],
  token_generator: Tuist.OAuth.TokenGenerator

config :ecto_ch,
  default_table_engine: "MergeTree"

config :esbuild,
  version: "0.25.2",
  app: [
    args: [
      "app.js",
      "--bundle",
      "--target=es2017",
      "--outfile=../../priv/static/app/assets/bundle.js",
      "--external:/fonts/*",
      "--external:/images/*",
      "--alias:noora=#{noora_static_path}/noora.js",
      "--alias:noora/noora.css=#{noora_static_path}/noora.css"
    ],
    cd: Path.expand("../assets/app", __DIR__),
    env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
  ],
  marketing: [
    args: [
      "bundle=marketing.js",
      "css/routes/home.css",
      "css/routes/compute.css",
      "css/routes/download.css",
      "css/routes/pricing.css",
      "css/routes/tests.css",
      "css/routes/wrapped.css",
      "--bundle",
      "--loader:.svg=dataurl",
      "--loader:.jpg=dataurl",
      "--loader:.png=dataurl",
      "--loader:.webp=dataurl",
      "--loader:.woff=file",
      "--loader:.woff2=file",
      "--loader:.ttf=file",
      # ES modules with code splitting: the script tag is type="module", and
      # dynamic import() (KaTeX, the cytoscape blog lab) lands in its own
      # chunk under chunks/ instead of every page paying for it. Chunk names
      # carry a content hash; the entry keeps its bundle.js / bundle.css
      # names. es2020 is the floor for import() syntax.
      "--target=es2020",
      "--format=esm",
      "--splitting",
      "--outdir=../../priv/static/marketing/assets",
      "--entry-names=[name]",
      "--chunk-names=chunks/[name]-[hash]",
      "--external:/fonts/*",
      "--external:/images/*",
      "--external:/marketing/*",
      "--alias:@=.",
      "--alias:noora/hooks=#{Path.expand("../../noora/js", __DIR__)}",
      "--alias:noora=#{noora_static_path}/noora.js",
      "--alias:noora/noora.css=#{noora_static_path}/noora.css"
    ],
    cd: Path.expand("../assets/marketing", __DIR__),
    env: %{"NODE_PATH" => "#{Path.expand("../deps", __DIR__)}:#{build_path}"}
  ],
  docs: [
    args: [
      "docs.js",
      "--bundle",
      "--loader:.svg=dataurl",
      "--loader:.jpg=dataurl",
      "--loader:.png=dataurl",
      "--loader:.webp=dataurl",
      "--target=es2017",
      "--outfile=../../priv/static/docs/assets/bundle.js",
      "--external:/fonts/*",
      "--external:/images/*",
      "--alias:noora=#{noora_static_path}/noora.js",
      "--alias:noora/noora.css=#{noora_static_path}/noora.css"
    ],
    cd: Path.expand("../assets/docs", __DIR__),
    env: %{"NODE_PATH" => "#{Path.expand("../deps", __DIR__)}:#{node_modules_path}"}
  ],
  apidocs: [
    args: [
      "apidocs.js",
      "--bundle",
      "--target=es2017",
      "--outfile=../../priv/static/apidocs/assets/bundle.js",
      "--external:/fonts/*",
      "--external:/images/*"
    ],
    cd: Path.expand("../assets/apidocs", __DIR__),
    env: %{"NODE_PATH" => "#{Path.expand("../deps", __DIR__)}:#{node_modules_path}"}
  ],
  # MCP Apps views (`Tuist.MCP.Components.Resources`) and the stylesheet of the
  # run report GitHub hosts (`Tuist.VCS.RunReportArtifact.Document`). Hosts
  # render them in a sandbox that blocks outside origins, so fonts, icons and
  # images are inlined and each becomes one HTML document. Output stays out of
  # priv/static: it is not served over HTTP.
  mcp_apps: [
    args: [
      "run_report.css",
      "preview.ts",
      "test_run.ts",
      "test_case.ts",
      "build_analytics.ts",
      "build_timeline.ts",
      "build.ts",
      "bundle.ts",
      "device_screen.ts",
      "flaky_tests.ts",
      "module_cache.ts",
      "selective_testing.ts",
      "--bundle",
      "--format=esm",
      "--target=es2020",
      "--loader:.svg=text",
      "--loader:.woff2=dataurl",
      "--outdir=../../priv/mcp_apps",
      "--alias:noora/icons=#{Path.expand("../../noora/lib/noora/icons", __DIR__)}",
      "--alias:noora/noora.css=#{noora_static_path}/noora.css"
    ],
    cd: Path.expand("../assets/mcp_apps", __DIR__),
    env: %{"NODE_PATH" => node_modules_path}
  ],
  # Zero to Bazel stands apart from the Tuist dashboard and marketing site:
  # only the LiveView client and its own stylesheet, no Noora.
  zero_to_bazel: [
    args:
      ~w(zero_to_bazel.js --bundle --target=es2017 --outdir=../../priv/static/zero-to-bazel/assets --entry-names=bundle),
    cd: Path.expand("../assets/zero_to_bazel", __DIR__),
    env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
  ]

config :excellent_migrations, start_after: "20240926093919"

config :flop, repo: Tuist.Repo

# Flags
config :fun_with_flags, :cache, enabled: true, ttl: 600

config :fun_with_flags, :cache_bust_notifications,
  enabled: true,
  adapter: FunWithFlags.Notifications.PhoenixPubSub,
  client: Tuist.PubSub

config :fun_with_flags, :persistence,
  adapter: FunWithFlags.Store.Persistent.Ecto,
  repo: Tuist.Repo,
  ecto_table_name: "feature_flags",
  ecto_primary_key_type: :binary_id

config :guardian, Guardian.DB,
  adapter: Tuist.GuardianDatabaseAdapter,
  repo: Tuist.Repo,
  schema_name: "guardian_tokens",
  token_types: ["refresh"]

# Configures Elixir's Logger
config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [
    :request_id,
    :request_kind,
    :method,
    :route,
    :request_path,
    :status,
    :cache_outcome,
    :duration_ms,
    :auth_user_id,
    :auth_project_id,
    :auth_account_id,
    :auth_account_handle,
    # The agent and trust policy behind a Workload Authorization Grant token.
    :auth_workload_issuer,
    :auth_workload_subject,
    :auth_oidc_trust_policy_id,
    # Refused or accepted grant exchanges (unverified hints, never the grant).
    :wag_outcome,
    :wag_issuer,
    :wag_subject,
    :wag_tenant,
    :wag_jti,
    # Source of the request. A failed authentication carries no account, so
    # this is the only thing it can be attributed to.
    :client_address,
    # Explicit sign-in outcome. Every outcome redirects, so the response status
    # cannot distinguish a failure from a success.
    :auth_outcome,
    # Keyed pseudonym of the sign-in email: counts distinct usernames tried
    # per client_address without logging addresses (Tuist.ThreatIndicators).
    :auth_principal,
    # Which step after sign-in an attempt was (a second-factor challenge, its
    # skip, or confirming a signed-in session) and the factor presented.
    :auth_step,
    :auth_factor,
    # Attack-tool fingerprint kind and the account/project it was seen on.
    :threat_indicator,
    :threat_subject,
    # Why Stripe refused to score a sign-up (EvaluateSignupWorker).
    :error_code,
    :selected_account_id,
    :selected_account_handle,
    :selected_project_id,
    :selected_project_handle,
    :feature_flags,
    :feature_flag,
    :feature_flag_enabled,
    :feature_flag_actor_type,
    :feature_flag_actor_id,
    # Operator project-access grant (forensic join key for the audit trail)
    :operator_grant_jti,
    :operator_grant_sub,
    # Which key verified a signed Kura analytics webhook
    :webhook_key_id,
    # LiveView an operator opened under a grant (socket navigations have no
    # request line of their own)
    :live_view,
    # Operator reads through Atlas without a grant: who, and which customer
    # account a read used it for.
    :atlas_operator_email,
    :atlas_operator_read_account_id,
    # Dormant operator account sweep — this line is the evidence record for
    # the inactivity control, so the ids have to survive into the log output
    :disabled_user_ids,
    :scrubbed_user_ids,
    :disabled_clock_started_user_ids,
    :unassessable_user_ids,
    :more_pending,
    # Object storage deletions destroy customer data and mostly run from
    # background workers, so these fields are the only attribution they get
    :storage_operation,
    :storage_account,
    :storage_bucket,
    :storage_prefix,
    :storage_object_count,
    :storage_key_prefixes,
    :storage_outcome,
    :session_payload_bytes,
    :warning_threshold_bytes,
    # Tuist.Runners structured fields
    :pod_uid,
    :pod_name,
    :pool,
    :pools,
    :session_id,
    :runner_name,
    :repo,
    :principal_namespace,
    :principal_name,
    :action,
    :labels,
    :installation_id,
    :requested_labels,
    :sender,
    # Tuist.Runners.Buildkite structured fields
    :queue,
    :job_uuid,
    # Tuist.Runners.Bitrise structured fields
    :stack,
    :profile,
    :build_slug,
    :errors,
    :requested,
    :target,
    :observed,
    :gap,
    :image,
    :pod_image,
    :pool_image,
    :fleet,
    :node,
    :state,
    :connection_id,
    :reported_pod,
    :reported_pool,
    # A sandbox node's report about a sandbox placed on another node.
    :assigned_node,
    :reported_state,
    :binding,
    :open_sessions,
    :reason,
    :changeset_errors,
    :account,
    :account_id,
    :sa,
    :runner,
    :pod,
    # A runner's dispatch poll count and its outcome (`Tuist.Runners.dispatch_for_sa/3`).
    :attempt,
    :outcome,
    # The quiet Macs a quiet-host decision leaves a job to (`Tuist.Runners.QuietHosts`).
    :quiet_nodes,
    :claim_id,
    :stopped_pod,
    :current_pod,
    :original_reason,
    :release_error,
    :owner,
    :org,
    :count,
    :stale_after_seconds,
    :aged_out,
    :pod_gone,
    :verify_after_seconds,
    :reap_after_seconds,
    :confirmed_absent_seconds,
    :absent_after_seconds,
    :observed_pods,
    :claims,
    :sessions,
    :dispatched_pods,
    :pods,
    :missing,
    :newly_marked,
    :recovered,
    :released,
    :closed,
    :eligible,
    :cap,
    :workflow_job_ids,
    :enqueued_at,
    :grace_seconds,
    :delivery_id,
    :workflow_job_id,
    # The binding a runner session had when a job's OIDC token named its job
    :recorded_workflow_job_id,
    :repository,
    :conclusion,
    :ours,
    :winner,
    :observed_status,
    :kind,
    :ch_error,
    :stage,
    :client_url,
    :status,
    :body,
    :url,
    :dispatch_label,
    # Tuist.Kura runner-cache reconciler structured fields
    :region,
    :cap,
    :urls,
    :configured,
    :reconciling,
    # Tuist.Sandboxes structured fields
    :sandbox_id,
    # What ties a macOS action to its VM (`Tuist.RemoteExecution.VMs`)
    :action_uid,
    :action_digest,
    :invocation_id,
    :assigned_node,
    :reported_state,
    :agent_environment_id,
    :anthropic_environment_id,
    :environment_id,
    :work_id,
    :template,
    :tag,
    :boot_ms,
    :restore_ms,
    :admit_ms,
    # Where a slow resume admission spent it (`Tuist.Sandboxes.Capacity`)
    :phases_ms,
    :node_call_ms,
    # A slow call to a node and its round trip (`Tuist.Sandboxes.Nodes`)
    :node_op,
    :round_trip_ms,
    :node_ms,
    :placement_ms,
    # Each connected macOS host's warm VM and why it was or was not chosen
    :shape,
    :hosts,
    :spawn_ms,
    :spawn_result,
    :snapshot_ms,
    :mem_bytes,
    :disks_synced,
    # Which check refused a disk snapshot's room on its node
    :ceiling_bytes,
    :fits_budget,
    :fits_filesystem,
    :from_archive,
    :archive_key,
    :archive_bytes,
    :stored_bytes,
    :disk_snapshot_id,
    :disk_snapshot_copy,
    :memory_restored,
    :bytes,
    :preferred_node,
    :cache_offered,
    :cache_offered_volume_id,
    # Why a sandbox offered a cache started without one
    :cache_skipped,
    :cache_attached,
    :cache_volume_id,
    :cache_generation,
    :checkout_nodes,
    :placement_path,
    # Why each node holding a disk snapshot refused a sandbox
    # (`Capacity.refusal_reasons/2`).
    :refusals,
    :amp_snapshot_id,
    :last_used_at,
    :freed_bytes,
    :memory_bytes,
    :paused_at,
    :exit_code,
    :repository_url,
    :ref,
    :stderr,
    :backoff_ms,
    :retry_after,
    :data_type,
    :work_item,
    :node_event,
    :command_id,
    :frame_type,
    :daemon_version,
    :firecracker_version,
    :sandboxes,
    :templates,
    :pending_commands,
    :service_account,
    # macOS remote execution usage, logged until it is priced
    # (Tuist.RemoteExecution.MacosScheduler)
    :project_id,
    :waiting_project_id,
    :lifetime_ms,
    :actions,
    :slot_ms,
    :slots,
    :drained,
    # Turnstile widget-failure signal from the signup LiveViews
    :turnstile_state,
    :turnstile_action
  ]

config :mdex_native, syntax_highlighter: :lumis

config :mime, :types, %{
  "application/linkset+json" => ["linkset"],
  "application/scim+json" => ["scim+json"]
}

# Money
config :money,
  default_currency: :USD

config :peep, :bucket_calculator, Tuist.PromEx.Buckets

config :phoenix, :filter_parameters, [
  "password",
  "secret",
  "token",
  "api_key",
  "credential",
  "mfa_code",
  "installation_receipt",
  "search_query",
  # What a LiveView form submits, which a crash report includes.
  "value",
  "arguments"
]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Using the default ETS storage leads to [lock contention](https://github.com/akoutmos/prom_ex/issues/248#issuecomment-2709045234)
# and causes the CPU clogging with cascading effects (e.g. connections dropping).
# This configures prom_ex to use a different storage using [this](https://github.com/plausible/analytics/pull/5130/)
# as a reference
config :prom_ex, :storage_adapter, Tuist.PromEx.StripedPeep

# Stripity Stripe adds a Connection header, which is forbidden by Hypertext Transfer
# Protocol version 2 and causes Hackney protocol errors after negotiating version 2.
config :stripity_stripe,
  hackney_opts: [protocols: [:http1]],
  http_module: Tuist.Billing.StripeHTTPClient

config :tower, reporters: [TowerOpentelemetry]

# Oban
config :tuist, Oban,
  engine: Tuist.Oban.Engine,
  repo: Tuist.Repo,
  notifier: Oban.Notifiers.PG

# Configures the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :tuist, Tuist.Mailer, adapter: Bamboo.LocalAdapter
config :tuist, Tuist.Vault, keys: {Tuist.Environment, :encryption_keys, []}

config :tuist, TuistWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: TuistWeb.ErrorHTML, json: TuistWeb.ErrorJSON, "scim+json": TuistWeb.SCIM.ErrorJSON],
    layout: false
  ],
  pubsub_server: Tuist.PubSub,
  live_view: [signing_salt: "laTbtzV8"]

config :tuist, :blocked_account_handles, blocked_account_handles

# Retained for migrations that read the original account reservation list.
config :tuist, :blocked_handles, blocked_account_handles
# Account pages that share the `/:account/:segment` namespace with projects.
config :tuist, :blocked_project_handles, (blocked_account_handles -- ["app"]) ++ ["pulse", "workflows"]
config :tuist, :dev_all_locales, System.get_env("TUIST_DEV_ALL_LOCALES") in ~w(1 true TRUE yes YES)
# Share of each platform's runner fleet Air accounts may hold together (Tuist.Runners.AirShare).
config :tuist, :runner_air_fleet_share_percent, 15

# Baseline machine-minutes of each platform every account gets free per
# billing period. Each must match the first tier of the environment's runner
# Stripe Price for that platform; see `Tuist.Runners.Allowance`.
config :tuist, :runner_free_monthly_minutes, 100
# Platforms whose pools' learned warm floors grow within hours of a new burst pattern (Tuist.Runners.LearnedWarmFloors).
config :tuist, :runner_learned_warm_floor_fast_growth_platforms, [:linux]
config :tuist, :runner_linux_free_monthly_minutes, 2_500

# Linux OS catalog: the Ubuntu releases a Linux profile can run on. Same
# role as `:runner_macos_xcode_versions`. Managed deploys override it at
# boot from `TUIST_RUNNER_LINUX_OS_VERSIONS`, which Helm injects from the
# `runnersFleetLinux.osVersions` entries it renders pools for. Exactly one
# entry should carry `default: true`; its pools keep the shape-only names.
config :tuist, :runner_linux_os_versions, [
  %{os_version: "ubuntu-24.04", default: true},
  %{os_version: "ubuntu-22.04"}
]

# Runner Profiles shape catalog — the (vCPU, RAM) pairs customers can
# pick when creating a profile. This is the **dev/test/CI default**;
# managed deploys override it at boot from `TUIST_RUNNER_LINUX_SHAPES`,
# which Helm injects from the same `runnersFleetLinux.shapes` list it
# renders the RunnerPool CRs from (see config/runtime.exs). So the
# cluster's pools and the server's catalog share one source of truth in
# prod and can't drift. Exactly one entry should carry `default: true`
# (preselected in the "new profile" form).
#
# A Linux shape is only runnable where a bare-metal host can seat it,
# so like the macOS catalog below this list is per-environment on the
# Helm side: the 64 GB shape needs an AX162-R and is not offered in
# environments whose Linux fleet is 64 GB AX42-U only.
config :tuist, :runner_linux_shapes, [
  %{vcpus: 1, memory_gb: 2},
  %{vcpus: 2, memory_gb: 4},
  %{vcpus: 2, memory_gb: 8, default: true},
  %{vcpus: 4, memory_gb: 8},
  %{vcpus: 4, memory_gb: 16},
  %{vcpus: 8, memory_gb: 16},
  %{vcpus: 8, memory_gb: 32},
  %{vcpus: 16, memory_gb: 32},
  %{vcpus: 16, memory_gb: 64}
]

# macOS OS catalog: the macOS releases a macOS profile can run on, each
# with every Xcode above built for it unless `xcode_versions` lists the
# ones that are. Managed deploys override it at boot from
# `TUIST_RUNNER_MACOS_OS_VERSIONS`, which Helm renders from
# `runnersFleet.macosVersions`. `default: true` is the release new
# profiles get; `product_version` is the point release the images run,
# shown under the release's name. `macos-26` profiles, and macOS rows without an OS, keep
# the pools without an OS suffix (`Tuist.Runners.Catalog.macos_os_versions/0`).
config :tuist, :runner_macos_os_versions, [
  %{os_version: "macos-27", product_version: "27.2"},
  %{os_version: "macos-26", product_version: "26.6.2", default: true}
]

# macOS shape catalog. Same role as `:runner_linux_shapes`. Managed
# deploys override at boot from `TUIST_RUNNER_MACOS_SHAPES` (Helm
# injects from `runnersFleet.shapes`).
#
# A macOS shape is only runnable on a host SKU whose advertised
# `hostCPU`/`hostMemoryMB` fit it, so the catalog is per-environment on
# the Helm side: the 16 vCPU shape needs a whole alder rack host and is not offered in
# environments whose fleet cannot seat it.
config :tuist, :runner_macos_shapes, [
  %{vcpus: 8, memory_gb: 24, default: true},
  %{vcpus: 16, memory_gb: 48}
]

# macOS Xcode catalog. Each entry is a runnable Xcode version on the
# macOS fleet; the profile's `xcode_version` field validates against
# this list. Managed deploys override it at boot from
# `TUIST_RUNNER_MACOS_XCODE_VERSIONS`, which Helm renders from
# `runnersFleet.xcodeVersions` in
# `infra/helm/tuist/values-managed-common.yaml`; this config is the
# dev/test/CI fallback and the list the docs render locally, so keep it
# in step with that catalog. Exactly one entry should carry
# `default: true`.
config :tuist, :runner_macos_xcode_versions, [
  %{xcode_version: "27.3", default: true},
  %{xcode_version: "27.3-rc"},
  %{xcode_version: "27.2"},
  %{xcode_version: "27.1"},
  %{xcode_version: "27.0"},
  %{xcode_version: "26.6"},
  %{xcode_version: "26.5"},
  %{xcode_version: "26.4.1"},
  %{xcode_version: "26.3"},
  %{xcode_version: "26.1.1"},
  %{xcode_version: "26.0.1"}
]

# Log-only detection rules. Add {label, regex_or_lowercase_exact_values} to
# any field without changing the detector or generic Pulse alert. Labels must
# use lowercase letters/underscores. Regexes use E so release configuration can
# serialize them. Runtime overrides must be applied consistently to all replicas.
# Initial indicators: https://bitrise.io/artex-incident-report (Nov 19, 2026).
config :tuist, :threat_indicator_rules,
  user_agent: [
    {"pentest_label",
     ~r/pentest-probe|authorized-pentest|authorized-security-research|research-readonly|research; read-only; pentest|\(authorized read-only/iE},
    # Other agents use the same SDK, so this is a weaker, separate signal.
    {"norma", ~r{\bnorma/0\.4\b}iE}
  ],
  path: [{"canary", ~r"/_i\d{3,5}_probe_[a-z_]+|/nope-\d{3,5}(?:/|$)"E}],
  address: [{"actor", ["74.211.97.67", "118.100.234.120", "95.40.73.129"]}],
  name: [
    {"actor", ["auwiqns"]},
    # Require a suffix letter, retain numbered suffixes (i1170den2), and
    # exclude bare i7000/email-derived i123 and x86 names like i686-linux.
    {"intent_id", ~r/^(?!i[3-6]86(?:-|$))i\d{3,5}-?[a-z][a-z0-9-]{0,11}$/iE},
    {"probe", ~r/^(pentest-?prob|idor-probe)|^(pqprobe|pqp|probe)\d{6,10}$/iE}
  ],
  email: [
    {"actor", ["wanyyj999@gmail.com"]},
    {"probe", ~r/^pentest-?prob[a-z0-9-]*@/iE}
  ]

config :tuist, :urls,
  production: "https://tuist.dev",
  contact: "mailto:contact@tuist.dev",
  slack: "https://slack.tuist.dev",
  bluesky: "https://bsky.app/profile/tuist.dev",
  github: "https://github.com/tuist",
  github_issues: "https://github.com/tuist/tuist/issues",
  mastodon: "https://fosstodon.org/@tuist",
  linkedin: "https://www.linkedin.com/company/tuistio",
  newsletter: "https://lists.tuist.dev/subscription/form",
  podcast: "https://podcast.tuist.dev",
  status: "https://status.tuist.dev",
  get_started: "https://tuist.dev/en/docs",
  forum: "https://community.tuist.dev",
  documentation: "https://tuist.dev/en/docs",
  # Import environment specific config. This must remain at the bottom
  # of this file so it overrides the configuration defined above.
  feature_generated_projects: "https://tuist.dev/en/docs/guides/features/projects",
  feature_cache: "https://tuist.dev/en/docs/guides/features/cache",
  feature_previews: "https://tuist.dev/en/docs/guides/features/previews",
  feature_insights: "https://tuist.dev/en/docs/guides/features/build-insights"

config :tuist, web_endpoint: TuistWeb.Endpoint, web_router: TuistWeb.Router

config :tuist_common, finch_name: Tuist.Finch

config :tzdata, :http_client, Tuist.Tzdata.HTTPClient

config :ueberauth, Ueberauth,
  base_path: "/users/auth",
  providers: [
    github: {Ueberauth.Strategy.Github, []},
    google: {Ueberauth.Strategy.Google, []},
    apple: {Ueberauth.Strategy.Apple, [callback_methods: ["POST"], default_scope: "email"]}
  ]

import_config "#{config_env()}.exs"
