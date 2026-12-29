import Config

alias Atlas.Config.DevInstance
alias Atlas.Demo.Config, as: DemoConfig
alias Atlas.Environments.Tuist
alias Atlas.Guardian.SecretFetcher
alias Atlas.LLMs.ChatGPT
alias Atlas.MCP.Proxy.StripeCallPolicy
alias Atlas.Push.Config
alias AtlasWeb.NativeLinks.Config, as: NativeLinksConfig
alias Swoosh.Adapters.AmazonSES
alias Swoosh.Adapters.Mailgun
alias Ueberauth.Strategy.Google
alias Ueberauth.Strategy.Google.OAuth

# Keep first admission off until all HTTP and background workers support Signals.
# See deploy/AGENTS.md for the compatibility rollout and rollback floor.
signals_enabled =
  case System.get_env("ATLAS_SIGNALS_ENABLED", if(config_env() == :test, do: "true", else: "false")) do
    "true" -> true
    "false" -> false
    _ -> raise ArgumentError, "ATLAS_SIGNALS_ENABLED must be true or false"
  end

config :atlas, :automation_trace_url_template, System.get_env("ATLAS_AUTOMATION_TRACE_URL_TEMPLATE")
config :atlas, :signals_enabled, signals_enabled

# All replicas use the same dedicated signing key. Never reuse OAuth/session keys.
if key = System.get_env("ATLAS_ENVIRONMENT_OIDC_PRIVATE_KEY") do
  config :atlas, :environment_identity, private_key: key
end

if account = System.get_env("ATLAS_TUIST_ENVIRONMENT_ACCOUNT") do
  url = System.get_env("ATLAS_TUIST_ENVIRONMENT_URL", "https://tuist.dev")
  uri = URI.parse(url)

  if !(uri.scheme == "https" and is_binary(uri.host) and uri.userinfo == nil and uri.query == nil and
         uri.fragment == nil and uri.path in [nil, "", "/"]),
     do: raise("ATLAS_TUIST_ENVIRONMENT_URL must be an HTTPS origin")

  if !Regex.match?(~r/^[a-z0-9][a-z0-9-]{0,99}$/, account),
    do: raise("ATLAS_TUIST_ENVIRONMENT_ACCOUNT must be an account handle")

  config :atlas, :environment_providers, %{
    "tuist" => %{module: Tuist, name: "Tuist", url: String.trim_trailing(url, "/"), account_handle: account}
  }
end

# dev_instance.exs is only shipped in non-prod (it isn't copied into the
# release tarball), so guard the require to keep prod boots clean.
if config_env() != :prod do
  Code.require_file("dev_instance.exs", __DIR__)
end

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/atlas start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :atlas, AtlasWeb.Endpoint, server: true
end

default_port =
  case config_env() do
    :dev -> DevInstance.port(3030)
    :test -> DevInstance.port(4002)
    _ -> 4000
  end

port =
  "PORT"
  |> System.get_env(Integer.to_string(default_port))
  |> String.to_integer()

endpoint_config =
  case config_env() do
    :dev ->
      [
        url: [host: "localhost", port: port, scheme: "http"],
        http: [port: port]
      ]

    _ ->
      [http: [port: port]]
  end

positive_integer_env = fn name, default ->
  case System.get_env(name) do
    nil ->
      default

    "" ->
      default

    value ->
      case Integer.parse(value) do
        {parsed, ""} when parsed > 0 -> parsed
        _ -> raise "environment variable #{name} must be a positive integer"
      end
  end
end

optional_positive_integer_env = fn name ->
  case System.get_env(name) do
    nil ->
      nil

    "" ->
      nil

    value ->
      case Integer.parse(value) do
        {parsed, ""} when parsed > 0 -> parsed
        _ -> raise "environment variable #{name} must be a positive integer when set"
      end
  end
end

present_env = fn names ->
  Enum.find_value(names, fn name ->
    case System.get_env(name) do
      value when is_binary(value) and value != "" -> value
      _missing_or_blank -> nil
    end
  end)
end

boolean_env = fn name, default ->
  case System.get_env(name) do
    nil ->
      default

    "" ->
      default

    value when value in ["1", "true", "TRUE", "yes", "YES"] ->
      true

    value when value in ["0", "false", "FALSE", "no", "NO"] ->
      false

    _other ->
      raise "environment variable #{name} must be a boolean value"
  end
end

demo_mode = boolean_env.("ATLAS_DEMO_MODE", false)

if demo_mode do
  DemoConfig.validate!(System.get_env())
  config :atlas, Atlas.Repo, url: System.fetch_env!("DATABASE_URL")
end

support_chat_parent_origins =
  case System.get_env("ATLAS_SUPPORT_CHAT_PARENT_ORIGINS") do
    value when is_binary(value) and value != "" ->
      value
      |> String.split(",", trim: true)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    _ ->
      # In development, allow the local endpoint so the embedded chat's
      # postMessage handshake (resize, close, session) works without configuring origins.
      if config_env() == :dev do
        ["http://localhost:#{port}", "https://tuist.dev"]
      else
        ["https://tuist.dev"]
      end
  end

config :atlas, AtlasWeb.Endpoint, endpoint_config
config :atlas, :demo_mode, demo_mode

if native_themes = System.get_env("ATLAS_NATIVE_THEME_CATALOG") do
  catalog =
    case Jason.decode(native_themes) do
      {:ok, catalog} -> catalog
      {:error, _} -> nil
    end

  config :atlas, :native_theme_catalog, catalog
end

# Server-only push provider credentials. Unset providers make their platform
# unavailable; partial or malformed credentials fail the boot.
config :atlas, Atlas.Push, Config.parse!(System.get_env())

config :atlas, :gtm_email,
  from_name: System.get_env("ATLAS_GTM_EMAIL_FROM_NAME", "Tuist"),
  from_email: System.get_env("ATLAS_GTM_EMAIL_FROM_EMAIL", "contact@tuist.dev"),
  reply_to_email: System.get_env("ATLAS_GTM_EMAIL_REPLY_TO", "contact@tuist.dev"),
  delivery_concurrency: positive_integer_env.("ATLAS_GTM_EMAIL_CONCURRENCY", 5)

# Bank-transfer footer printed at the bottom of every Stripe invoice. Kept
# out of source so real IBAN/BIC/beneficiary details are never checked in.
config :atlas, :invoice_footer, System.get_env("ATLAS_INVOICE_FOOTER", "")

# Verified native app identities for universal and app links. Unset means the
# association files are not served.
config :atlas, :native_links, NativeLinksConfig.parse!(System.get_env())

config :atlas, :support,
  from_name: System.get_env("ATLAS_SUPPORT_FROM_NAME", "Tuist Support"),
  from_email: System.get_env("ATLAS_SUPPORT_FROM_EMAIL", "contact@tuist.dev"),
  slack_channel_id: System.get_env("ATLAS_SUPPORT_SLACK_CHANNEL_ID")

config :atlas, :support_chat, parent_origins: support_chat_parent_origins

if gtm_ingest_token = System.get_env("ATLAS_GTM_INGEST_TOKEN") do
  config :atlas, :gtm_ingest, token: gtm_ingest_token
end

# Products report agent feedback with a projected Kubernetes ServiceAccount
# token (audience `atlas-support-ingest`) from their own cluster, verified
# offline against that cluster's pinned public JWKS (Atlas.WorkloadIdentity).
# The subject is the one `namespace:service-account` allowed to report.
if support_ingest_jwks = System.get_env("ATLAS_SUPPORT_INGEST_TOKEN_JWKS") do
  config :atlas, :support_ingest,
    issuer: System.get_env("ATLAS_SUPPORT_INGEST_TOKEN_ISSUER"),
    audience: "atlas-support-ingest",
    jwks: support_ingest_jwks,
    subject: System.get_env("ATLAS_SUPPORT_INGEST_TOKEN_SUBJECT")
end

case System.get_env("ATLAS_MAILER_PROVIDER", "mailgun") do
  "mailgun" ->
    if mailgun_api_key = System.get_env("MAILGUN_API_KEY") do
      config :atlas, Atlas.Mailer,
        adapter: Mailgun,
        api_key: mailgun_api_key,
        domain: System.get_env("ATLAS_MAILGUN_DOMAIN", "mail.tuist.dev"),
        base_url: System.get_env("ATLAS_MAILGUN_BASE_URL", "https://api.eu.mailgun.net/v3")
    end

  "ses" ->
    config :atlas, Atlas.Mailer,
      adapter: AmazonSES,
      region: System.fetch_env!("ATLAS_SES_REGION"),
      access_key: System.fetch_env!("ATLAS_SES_ACCESS_KEY_ID"),
      secret: System.fetch_env!("ATLAS_SES_SECRET_ACCESS_KEY")

  provider ->
    raise "unsupported mailing provider: #{inspect(provider)}"
end

# Atlas.Mailer sends through SES from this instant on, without a restart.
if ses_starts_at = System.get_env("ATLAS_SES_STARTS_AT") do
  {:ok, ses_starts_at, _offset} = DateTime.from_iso8601(ses_starts_at)

  config :atlas, Atlas.Mailer,
    ses_cutover:
      {ses_starts_at,
       [
         adapter: AmazonSES,
         region: System.fetch_env!("ATLAS_SES_REGION"),
         access_key: System.fetch_env!("ATLAS_SES_ACCESS_KEY_ID"),
         secret: System.fetch_env!("ATLAS_SES_SECRET_ACCESS_KEY")
       ]}
end

allowed_email_domain =
  case System.get_env("ATLAS_ALLOWED_EMAIL_DOMAIN") do
    nil ->
      if config_env() == :prod and System.get_env("GOOGLE_CLIENT_ID") do
        IO.puts(
          :stderr,
          "ATLAS_ALLOWED_EMAIL_DOMAIN is unset; sign-in retains the configured Tuist domain. Set it explicitly for your organization."
        )
      end

      Application.fetch_env!(:atlas, :allowed_email_domain)

    value ->
      domain = value |> String.trim() |> String.downcase()

      if Regex.match?(~r/\A[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+\z/, domain) do
        domain
      else
        raise "ATLAS_ALLOWED_EMAIL_DOMAIN must be a non-empty email domain"
      end
  end

config :atlas, :allowed_email_domain, allowed_email_domain

# Atlas uses a dedicated Finch pool for all Req traffic so production can tune
# connection checkout behaviour independently of Req's shared defaults.
config :atlas, :http,
  pool_timeout: positive_integer_env.("ATLAS_HTTP_POOL_TIMEOUT", 10_000),
  finch_pools: %{
    default: [
      protocols: [:http1],
      size: positive_integer_env.("ATLAS_HTTP_POOL_SIZE", 100),
      count: positive_integer_env.("ATLAS_HTTP_POOL_COUNT", 1),
      pool_max_idle_time: positive_integer_env.("ATLAS_HTTP_POOL_MAX_IDLE_TIME", :timer.minutes(5)),
      start_pool_metrics?: true
    ]
  }

config :ueberauth, Ueberauth, providers: [google: {Google, [default_scope: "email profile", hd: allowed_email_domain]}]

# Configure Google OAuth if env vars are set
if google_client_id = System.get_env("GOOGLE_CLIENT_ID") do
  config :ueberauth, OAuth,
    client_id: google_client_id,
    client_secret: System.get_env("GOOGLE_CLIENT_SECRET")
end

# Personal grants have separate callbacks from Google sign-in and the Slack bot
# install. Register /connections/:provider/callback on each existing OAuth app.
config :atlas, :account_connections, %{
  "github" => %{
    client_id: System.get_env("ATLAS_GITHUB_APP_CLIENT_ID"),
    client_secret: System.get_env("ATLAS_GITHUB_APP_CLIENT_SECRET")
  },
  "slack" => %{
    client_id: System.get_env("ATLAS_SLACK_CLIENT_ID"),
    client_secret: System.get_env("ATLAS_SLACK_CLIENT_SECRET")
  },
  "google" => %{
    client_id: System.get_env("GOOGLE_CLIENT_ID"),
    client_secret: System.get_env("GOOGLE_CLIENT_SECRET")
  },
  "qonto" => %{
    client_id: System.get_env("ATLAS_QONTO_OAUTH_CLIENT_ID"),
    client_secret: System.get_env("ATLAS_QONTO_OAUTH_CLIENT_SECRET")
  },
  "x" => %{
    client_id: System.get_env("ATLAS_X_CLIENT_ID"),
    client_secret: System.get_env("ATLAS_X_CLIENT_SECRET")
  },
  "linkedin" => %{
    client_id: System.get_env("ATLAS_LINKEDIN_CLIENT_ID"),
    client_secret: System.get_env("ATLAS_LINKEDIN_CLIENT_SECRET")
  }
}

# ## Admin Dashboard
#
# Set SUPER_ADMIN_PASSWORD to enable the admin dashboards (Oban, LiveDashboard)
# at /admin/oban and /admin/dashboard. Uses HTTP Basic Auth with username "admin".
if admin_password = System.get_env("SUPER_ADMIN_PASSWORD") do
  config :atlas, admin_password: admin_password
end

# Stripe API key drives the background invoice reconciliation job.
# Optional in dev/test; the job is disabled when unset.
if stripe_api_key = System.get_env("STRIPE_API_KEY") do
  config :atlas, :stripe, api_key: stripe_api_key
end

# OpenAI Advertiser API key (account-scoped) for the daily ChatGPT ads spend
# sync. Optional; the sync is a no-op when unset.
if openai_ads_api_key = System.get_env("OPENAI_ADS_API_KEY") do
  config :atlas, :openai_ads, api_key: openai_ads_api_key
end

qonto_source =
  cond do
    access_token = System.get_env("QONTO_ACCESS_TOKEN") ->
      %{
        atlas_account_key: System.get_env("QONTO_ATLAS_ACCOUNT_KEY"),
        atlas_account_name: System.get_env("QONTO_ATLAS_ACCOUNT_NAME"),
        provider: :qonto,
        key: System.get_env("QONTO_SOURCE_KEY") || "qonto",
        name: System.get_env("QONTO_SOURCE_NAME") || "Qonto",
        access_token: access_token,
        base_url: System.get_env("QONTO_API_BASE_URL"),
        staging_token: System.get_env("QONTO_STAGING_TOKEN"),
        include_external_accounts: boolean_env.("QONTO_INCLUDE_EXTERNAL_ACCOUNTS", false)
      }

    sign_in = System.get_env("QONTO_SIGN_IN") ->
      %{
        atlas_account_key: System.get_env("QONTO_ATLAS_ACCOUNT_KEY"),
        atlas_account_name: System.get_env("QONTO_ATLAS_ACCOUNT_NAME"),
        provider: :qonto,
        key: System.get_env("QONTO_SOURCE_KEY") || "qonto",
        name: System.get_env("QONTO_SOURCE_NAME") || "Qonto",
        sign_in: sign_in,
        secret_key:
          System.get_env("QONTO_SECRET_KEY") ||
            raise("environment variable QONTO_SECRET_KEY is required when QONTO_SIGN_IN is set"),
        base_url: System.get_env("QONTO_API_BASE_URL"),
        staging_token: System.get_env("QONTO_STAGING_TOKEN"),
        include_external_accounts: boolean_env.("QONTO_INCLUDE_EXTERNAL_ACCOUNTS", false)
      }

    true ->
      nil
  end

mercury_source =
  case System.get_env("MERCURY_API_TOKEN") do
    nil ->
      nil

    "" ->
      nil

    api_token ->
      %{
        atlas_account_key: System.get_env("MERCURY_ATLAS_ACCOUNT_KEY"),
        atlas_account_name: System.get_env("MERCURY_ATLAS_ACCOUNT_NAME"),
        provider: :mercury,
        key: System.get_env("MERCURY_SOURCE_KEY") || "mercury",
        name: System.get_env("MERCURY_SOURCE_NAME") || "Mercury",
        api_token: api_token,
        # A Custom token with the Send Money with Approval and Update Transactions
        # scopes. The sync keeps using the read-only MERCURY_API_TOKEN.
        write_api_token: System.get_env("MERCURY_WRITE_API_TOKEN"),
        base_url: System.get_env("MERCURY_API_BASE_URL")
      }
  end

# A Wise personal API token reads the business profile's balances and activity
# and drafts transfers that a person pays in Wise. WISE_PROFILE_ID is the
# business profile's ID, since one token sees all of its owner's profiles.
wise_source =
  case System.get_env("WISE_API_TOKEN") do
    value when value in [nil, ""] ->
      nil

    api_token ->
      %{
        atlas_account_key: System.get_env("WISE_ATLAS_ACCOUNT_KEY"),
        atlas_account_name: System.get_env("WISE_ATLAS_ACCOUNT_NAME"),
        provider: :wise,
        key: System.get_env("WISE_SOURCE_KEY") || "wise",
        name: System.get_env("WISE_SOURCE_NAME") || "Wise",
        api_token: api_token,
        profile_id:
          System.get_env("WISE_PROFILE_ID") ||
            raise("environment variable WISE_PROFILE_ID is required when WISE_API_TOKEN is set"),
        base_url: System.get_env("WISE_API_BASE_URL")
      }
  end

# Cloudflare Email Worker webhook secret. The Worker signs raw RFC822 email
# payloads sent to /api/inbox/emails with this shared secret.
inbox_allowed_sender_domains =
  System.get_env("ATLAS_INBOX_ALLOWED_SENDER_DOMAINS", "tuist.dev")
  |> String.split(",", trim: true)
  |> Enum.map(&String.trim/1)

# Our own legal entities. Transfers between them (which providers don't always
# tag as transfers) must be excluded from runway/burn so they don't read as
# operating revenue/expense.
finance_internal_entity_names =
  System.get_env("ATLAS_FINANCE_INTERNAL_ENTITY_NAMES", "Tuist GmbH,Tuist Inc.")
  |> String.split(",", trim: true)
  |> Enum.map(&String.trim/1)
  |> Enum.reject(&(&1 == ""))

object_storage_bucket = System.get_env("ATLAS_OBJECT_STORAGE_BUCKET")

gtm_outreach_slack_channel_id =
  case System.get_env("GTM_OUTREACH_SLACK_CHANNEL_ID") do
    value when value in [nil, ""] -> "C0AGV3YU8ET"
    value -> value
  end

leadership_slack_channel_id =
  present_env.([
    "ATLAS_BRIEFS_LEADERSHIP_SLACK_CHANNEL_ID",
    "ATLAS_FINANCE_WEEKLY_SUMMARY_SLACK_CHANNEL_ID",
    "ATLAS_FINANCE_COST_DIGEST_SLACK_CHANNEL_ID"
  ])

language_model_api_key = present_env.(["LLM_API_KEY"])

# Documents reuse the shared Hetzner object storage (`:object_storage`, below)
# via Atlas.ObjectStorage, so they need no dedicated bucket credentials. Only
# the embedding provider is configured here.
config :atlas, :brave_search, api_key: System.get_env("BRAVE_SEARCH_API_KEY")

if license_signing_private_key = System.get_env("ATLAS_LICENSE_SIGNING_PRIVATE_KEY") do
  config :atlas, :licenses, signing_private_key: license_signing_private_key
end

# Setting the seed turns on hybrid ed25519+mldsa65 license files, for the
# license and account IDs in the scope or, without one, every license. See
# server/docs/license-signatures.md before changing either.
config :atlas, :licenses,
  mldsa65_signing_seed: System.get_env("ATLAS_LICENSE_MLDSA65_SIGNING_SEED"),
  mldsa65_scope: System.get_env("ATLAS_LICENSE_MLDSA65_SCOPE")

# Headless-browser pool for the `browse_url` MCP tool. Off by default; set
# CHROME_PATH (typically baked into the Docker image) to enable. Atlas.Browser
# starts it behind its egress proxy, so do not configure :browse_chrome pools.
if chrome_path = System.get_env("CHROME_PATH") do
  config :atlas, Atlas.Browser,
    chrome_path: chrome_path,
    pool_size: positive_integer_env.("ATLAS_BROWSER_POOL_SIZE", 2)
end

tax_certificate_profile = Application.get_env(:atlas, :tax_certificate_profile, [])

tax_certificate_profile_value = fn environment_variable, field ->
  System.get_env(environment_variable) || Keyword.get(tax_certificate_profile, field)
end

config :atlas, :briefs, leadership_slack_channel_id: leadership_slack_channel_id

config :atlas, :documents,
  embedding_api_key: present_env.(["ATLAS_DOCUMENT_EMBEDDING_API_KEY"]) || language_model_api_key,
  embedding_base_url:
    present_env.(["ATLAS_DOCUMENT_EMBEDDING_BASE_URL", "LLM_BASE_URL"]) || "https://api.openai.com/v1",
  embedding_model: System.get_env("ATLAS_DOCUMENT_EMBEDDING_MODEL") || "text-embedding-3-small",
  embedding_receive_timeout: positive_integer_env.("ATLAS_DOCUMENT_EMBEDDING_RECEIVE_TIMEOUT", :timer.seconds(60))

config :atlas, :finance,
  report_currency: System.get_env("ATLAS_FINANCE_REPORT_CURRENCY", "EUR"),
  runway_window_days: positive_integer_env.("ATLAS_FINANCE_RUNWAY_WINDOW_DAYS", 180),
  initial_lookback_days: positive_integer_env.("ATLAS_FINANCE_INITIAL_LOOKBACK_DAYS", 365),
  sync_overlap_minutes: positive_integer_env.("ATLAS_FINANCE_SYNC_OVERLAP_MINUTES", 5),
  sales_slack_channel_id: System.get_env("ATLAS_FINANCE_SALES_SLACK_CHANNEL_ID", "C072A0Z53B7"),
  internal_entity_names: finance_internal_entity_names,
  # Only these people may draft Wise transfers or request Mercury payments,
  # which act with shared bank tokens rather than the caller's own login.
  payment_initiator_emails: ["marek@tuist.dev", "pedro@tuist.dev"],
  sources: Enum.reject([qonto_source, mercury_source, wise_source], &is_nil/1)

config :atlas, :granola,
  api_key: System.get_env("GRANOLA_API_KEY"),
  base_url: System.get_env("GRANOLA_API_BASE_URL")

config :atlas, :gtm_outreach,
  apollo_api_key: System.get_env("APOLLO_API_KEY"),
  candidate_slack_channel_id: System.get_env("GTM_OUTREACH_CANDIDATE_SLACK_CHANNEL_ID", "C072A0Z53B7"),
  slack_channel_id: gtm_outreach_slack_channel_id,
  high_score_threshold: positive_integer_env.("GTM_OUTREACH_HIGH_SCORE_THRESHOLD", 70),
  query_cooldown_seconds: positive_integer_env.("GTM_OUTREACH_QUERY_COOLDOWN_SECONDS", 86_400)

config :atlas, :inbox,
  webhook_secret: System.get_env("ATLAS_INBOX_WEBHOOK_SECRET"),
  allowed_sender_domains: inbox_allowed_sender_domains

# Paperless-ngx import source. Used by Atlas.Documents.Paperless (run via
# `bin/atlas eval 'Atlas.Documents.Paperless.import(limit: 1)'`).
config :atlas, :paperless,
  base_url: System.get_env("PAPERLESS_URL"),
  token: System.get_env("PAPERLESS_TOKEN")

config :atlas, :pingen,
  client_id: System.get_env("ATLAS_PINGEN_CLIENT_ID"),
  client_secret: System.get_env("ATLAS_PINGEN_CLIENT_SECRET"),
  organisation_id: System.get_env("ATLAS_PINGEN_ORGANISATION_ID"),
  webhook_signing_key: System.get_env("ATLAS_PINGEN_WEBHOOK_SIGNING_KEY"),
  staging: System.get_env("ATLAS_PINGEN_STAGING") == "true",
  api_base_url: System.get_env("ATLAS_PINGEN_API_BASE_URL"),
  identity_base_url: System.get_env("ATLAS_PINGEN_IDENTITY_BASE_URL"),
  delivery_product: System.get_env("ATLAS_PINGEN_DELIVERY_PRODUCT", "fast"),
  print_mode: System.get_env("ATLAS_PINGEN_PRINT_MODE", "simplex"),
  print_spectrum: System.get_env("ATLAS_PINGEN_PRINT_SPECTRUM", "color")

config :atlas, :tax_certificate_profile,
  sender_name: tax_certificate_profile_value.("ATLAS_TAX_CERTIFICATE_SENDER_NAME", :sender_name),
  sender_street: tax_certificate_profile_value.("ATLAS_TAX_CERTIFICATE_SENDER_STREET", :sender_street),
  sender_postal_code: tax_certificate_profile_value.("ATLAS_TAX_CERTIFICATE_SENDER_POSTAL_CODE", :sender_postal_code),
  sender_city: tax_certificate_profile_value.("ATLAS_TAX_CERTIFICATE_SENDER_CITY", :sender_city),
  sender_country: tax_certificate_profile_value.("ATLAS_TAX_CERTIFICATE_SENDER_COUNTRY", :sender_country),
  tax_id: tax_certificate_profile_value.("ATLAS_TAX_CERTIFICATE_TAX_ID", :tax_id),
  vat_id: tax_certificate_profile_value.("ATLAS_TAX_CERTIFICATE_VAT_ID", :vat_id),
  signatory_title: tax_certificate_profile_value.("ATLAS_TAX_CERTIFICATE_SIGNATORY_TITLE", :signatory_title),
  foundation_date: tax_certificate_profile_value.("ATLAS_TAX_CERTIFICATE_FOUNDATION_DATE", :foundation_date),
  legal_form: tax_certificate_profile_value.("ATLAS_TAX_CERTIFICATE_LEGAL_FORM", :legal_form),
  signing_location: tax_certificate_profile_value.("ATLAS_TAX_CERTIFICATE_SIGNING_LOCATION", :signing_location),
  tax_office_name: tax_certificate_profile_value.("ATLAS_TAX_CERTIFICATE_TAX_OFFICE_NAME", :tax_office_name),
  tax_office_street: tax_certificate_profile_value.("ATLAS_TAX_CERTIFICATE_TAX_OFFICE_STREET", :tax_office_street),
  tax_office_postal_code:
    tax_certificate_profile_value.(
      "ATLAS_TAX_CERTIFICATE_TAX_OFFICE_POSTAL_CODE",
      :tax_office_postal_code
    ),
  tax_office_city: tax_certificate_profile_value.("ATLAS_TAX_CERTIFICATE_TAX_OFFICE_CITY", :tax_office_city),
  signature_jpeg_base64:
    tax_certificate_profile_value.(
      "ATLAS_TAX_CERTIFICATE_SIGNATURE_JPEG_BASE64",
      :signature_jpeg_base64
    )

if vector_url = System.get_env("ATLAS_VECTOR_URL") do
  config :atlas, :vector, base_url: vector_url
end

if object_storage_bucket not in [nil, ""] do
  object_storage_access_key_id =
    System.get_env("ATLAS_OBJECT_STORAGE_ACCESS_KEY_ID") ||
      raise "environment variable ATLAS_OBJECT_STORAGE_ACCESS_KEY_ID is required when ATLAS_OBJECT_STORAGE_BUCKET is set"

  object_storage_secret_access_key =
    System.get_env("ATLAS_OBJECT_STORAGE_SECRET_ACCESS_KEY") ||
      raise "environment variable ATLAS_OBJECT_STORAGE_SECRET_ACCESS_KEY is required when ATLAS_OBJECT_STORAGE_BUCKET is set"

  # Real contract templates live in the private `contracts/templates/` prefix of
  # the same bucket; only the placeholder stubs are checked into the repo. Once
  # the bucket is configured, the download controller and the MCP tool serve the
  # real bytes from S3.
  config :atlas, Atlas.Contracts, source: :s3

  config :atlas, :object_storage,
    endpoint_url: System.get_env("ATLAS_OBJECT_STORAGE_ENDPOINT_URL", "https://fsn1.your-objectstorage.com"),
    region: System.get_env("ATLAS_OBJECT_STORAGE_REGION", "fsn1"),
    bucket: object_storage_bucket,
    access_key_id: object_storage_access_key_id,
    secret_access_key: object_storage_secret_access_key,
    public_base_url: System.get_env("ATLAS_OBJECT_STORAGE_PUBLIC_BASE_URL")
end

if github_app_id = System.get_env("ATLAS_GITHUB_APP_ID") do
  config :atlas, :github_app,
    name: System.get_env("ATLAS_GITHUB_APP_NAME") || "tuist-atlas",
    app_id: github_app_id,
    client_id: System.get_env("ATLAS_GITHUB_APP_CLIENT_ID"),
    private_key: System.get_env("ATLAS_GITHUB_APP_PRIVATE_KEY"),
    webhook_secret: System.get_env("ATLAS_GITHUB_APP_WEBHOOK_SECRET"),
    installation_id: System.get_env("ATLAS_GITHUB_APP_INSTALLATION_ID"),
    owner: System.get_env("ATLAS_GITHUB_APP_OWNER") || "tuist",
    repo: System.get_env("ATLAS_GITHUB_APP_REPO") || "tuist"
end

# Optional upstream MCP servers that Atlas hoists through its own authenticated
# MCP endpoint. The JSON value is a list of server objects with name, url,
# optional headers, bearer_token or OAuth fields, and receive_timeout.
case System.get_env("MCP_PROXY_SERVERS") do
  value when value in [nil, ""] ->
    config :atlas, :mcp_proxy, servers: []

  "tuist-managed" ->
    if config_env() in [:dev, :prod] do
      grafana_headers =
        case System.get_env("GRAFANA_MCP_STACK_URL") do
          value when value in [nil, ""] -> []
          stack_url -> %{"X-Grafana-URL" => stack_url}
        end

      # The Tuist server is itself an MCP server, and it is the only place the
      # customer artifacts behind a support escalation can be reached: the
      # `.xcresult` bundle of a failed test run, an `.ips` crash report, the
      # archive holding a build's `.xcactivitylog`. Proxying it per user rather
      # than holding a service credential means each person sees exactly what
      # their own Tuist account can read, and the operator-grant flow still
      # governs anything beyond their memberships.
      tuist_mcp_base_url = System.get_env("TUIST_MCP_BASE_URL") || "https://tuist.dev"

      # Identity, account discovery and refresh (required by the server), plus
      # zone, analytics (GraphQL, Security Events) and WAF/ruleset reads.
      cloudflare_read_scopes = [
        "user:read",
        "account:read",
        "offline_access",
        "zone.read",
        "analytics.read",
        "zone-waf.read",
        "account-rulesets.read"
      ]

      # Identity and refresh, zone lookup by name, and account API token
      # management (Cloudflare's OAuth catalogue has no user-token scope).
      cloudflare_token_scopes = [
        "user:read",
        "account:read",
        "offline_access",
        "zone.read",
        "account-api-tokens.write"
      ]

      config :atlas, :mcp_proxy,
        servers: [
          %{
            name: "tuist",
            url: "#{tuist_mcp_base_url}/mcp",
            auth_type: "oauth2",
            authorization_url: "#{tuist_mcp_base_url}/oauth2/authorize",
            token_url: "#{tuist_mcp_base_url}/oauth2/token",
            registration_url: "#{tuist_mcp_base_url}/oauth2/register",
            scopes: ["mcp"],
            # The Tuist tool registry includes project and organization
            # creation, membership changes and test-case updates. Atlas proxies
            # this upstream to investigate production, so it takes only the
            # tools that declare themselves read-only. That declaration is
            # required of every Tuist tool at compile time, so a write tool
            # cannot reach here by saying nothing — which is what lets this
            # stand on its own without also enumerating the tools by name.
            read_only: true,
            # Atlas' ServiceAccount token, so the Tuist server knows the call
            # came through Atlas' audit log and lets operators read any
            # account without a grant.
            atlas_identity_header: "x-tuist-atlas-identity"
          },
          %{
            name: "grafana",
            url: "https://mcp.grafana.com/mcp",
            auth_type: "oauth2",
            authorization_url: "https://mcp.grafana.com/mcp/oauth/authorize",
            token_url: "https://mcp.grafana.com/mcp/oauth/token",
            registration_url: "https://mcp.grafana.com/mcp/oauth/register",
            scopes: ["grafana:read", "grafana:write"],
            headers: grafana_headers,
            # Pulse log scans through Grafana's SQL data sources often take
            # 15 to 30 seconds (about 1.5 s per hour of logs), and at the
            # default 15 s Atlas cut them off as an unreachable upstream. 45 s
            # outlasts Grafana's own 30 s data source timeout, so a slower
            # query ends with Grafana's error instead.
            receive_timeout: 45_000
          },
          # OVHcloud's MCP server serves one API section per URL, and every
          # fleet is on the OVHcloud US account. Each person connects their own
          # OVH login, which can reinstall, reboot and terminate servers, so
          # only the named reads are proxied. OVH's tools carry no readOnlyHint,
          # which is why this enumerates them rather than using read_only.
          #
          # The reinstall half of baremetal:prep-ovh is the one write, and each
          # call waits for that person to approve its exact arguments in Atlas
          # (/admin/mcps). OVH's MCP has no displayName write, so the rename
          # that hands a prepped box to its fleet stays a human step.
          %{
            name: "ovh-servers",
            url: "https://mcp.us.ovhcloud.com/mcp/v1_dedicated_server",
            auth_type: "oauth2",
            authorization_url: "https://mcp.us.ovhcloud.com/oauth-proxy/authorization",
            token_url: "https://mcp.us.ovhcloud.com/oauth-proxy/token",
            registration_url: "https://mcp.us.ovhcloud.com/oauth-proxy/register",
            scopes: ["all"],
            tool_allowlist: [
              "get-dedicated-server-list",
              "get-dedicated-server-details",
              "get-dedicated-server-service-infos",
              "get-dedicated-server-install-status",
              "get-dedicated-server-hardware-specs",
              "get-dedicated-server-network-specs",
              "list-dedicated-server-tasks",
              "get-dedicated-server-task-details",
              "list-dedicated-server-vracks",
              "list-dedicated-server-planned-interventions",
              "list-dedicated-server-datacenter-availabilities",
              "list-dedicated-server-compatible-templates"
            ],
            approval_required_tools: ["reinstall-dedicated-server"]
          },
          # A server's displayName (the fleet adoption prefix) lives on its
          # service, not under /dedicated/server.
          %{
            name: "ovh-services",
            url: "https://mcp.us.ovhcloud.com/mcp/v1_services",
            auth_type: "oauth2",
            authorization_url: "https://mcp.us.ovhcloud.com/oauth-proxy/authorization",
            token_url: "https://mcp.us.ovhcloud.com/oauth-proxy/token",
            registration_url: "https://mcp.us.ovhcloud.com/oauth-proxy/register",
            scopes: ["all"],
            tool_allowlist: ["get-service-list", "get-service-details"]
          },
          # Orders live under /me, a section that also manages the account's
          # users, API credentials and payment methods, so only the order
          # reads pass. OVH's MCP has no cart or checkout tools: placing an
          # order stays in the OVH console. Atlas's ovh_*_support_ticket tools
          # call OVH's /support/tickets API with this session (the `all` scope
          # covers it) rather than proxying OVH's v1_support section, which
          # would need a fourth OVH connection per person.
          %{
            name: "ovh-orders",
            url: "https://mcp.us.ovhcloud.com/mcp/v1_me",
            auth_type: "oauth2",
            authorization_url: "https://mcp.us.ovhcloud.com/oauth-proxy/authorization",
            token_url: "https://mcp.us.ovhcloud.com/oauth-proxy/token",
            registration_url: "https://mcp.us.ovhcloud.com/oauth-proxy/register",
            scopes: ["all"],
            tool_allowlist: ["get-order-list", "get-order-infos", "get-order-status", "get-order-details-list"]
          },
          # Vultr's hosted MCP server, compute area only: Cloud Compute and
          # Bare Metal, where the Kura hosts in ord and scl live. Each person
          # connects their own Vultr login, one organization per sign-in,
          # after an org admin enables MCP and attaches the "Use MCP" policy.
          # The server has no write tools at all and marks every tool with
          # readOnlyHint, so read_only is enough on its own; it also withholds
          # VNC URLs, userdata and startup-script bodies.
          #
          # There is no write here. Tagging a box `tuist-kura-vultr-production`
          # makes the fleet adopt it and convert its disks, but the token this
          # session holds is the MCP server's own JWT, which it swaps for the
          # real Vultr token server-side, so it cannot call api.vultr.com.
          # Tagging and ordering stay in the Vultr console.
          %{
            name: "vultr-compute",
            url: "https://mcp.vultr.com/mcp/compute",
            auth_type: "oauth2",
            authorization_url: "https://mcp.vultr.com/authorize",
            token_url: "https://mcp.vultr.com/token",
            registration_url: "https://mcp.vultr.com/register",
            read_only: true
          },
          # Cloudflare's API MCP server (search/execute over the whole Cloudflare
          # API), with each person's own Cloudflare login, for Security Events
          # (GraphQL `firewallEventsAdaptive`: which rule acted on a Ray ID),
          # traffic analytics and reading WAF rulesets on tuist.dev.
          #
          # `execute` runs code that may call any endpoint, so read-only rests on
          # the token: Cloudflare enforces the OAuth scopes on every API call.
          # Its consent page lets the person tick more scopes than Atlas asks
          # for, so `max_scopes` refuses (at sign-in and on every refresh) a
          # grant holding anything outside these reads. Zone configuration stays
          # in git (infra/flux/cloudflare-config); never widen this to writes.
          %{
            name: "cloudflare",
            url: "https://mcp.cloudflare.com/mcp",
            auth_type: "oauth2",
            authorization_url: "https://mcp.cloudflare.com/authorize",
            token_url: "https://mcp.cloudflare.com/token",
            registration_url: "https://mcp.cloudflare.com/register",
            scopes: cloudflare_read_scopes,
            max_scopes: cloudflare_read_scopes,
            tool_allowlist: ["search", "execute", "docs", "whoami"]
          },
          # A second Cloudflare connection whose grant may change account API
          # token policies, kept apart so the general one above stays
          # read-only. Agents see only `whoami` here; the token tools
          # (Atlas.Integrations.CloudflareTokens) send fixed requests through
          # its `execute`, and every policy change waits for the caller's
          # approval of the exact before/after policy. User-owned tokens have
          # no OAuth scope and stay a dashboard edit by their owner.
          %{
            name: "cloudflare-tokens",
            url: "https://mcp.cloudflare.com/mcp",
            auth_type: "oauth2",
            authorization_url: "https://mcp.cloudflare.com/authorize",
            token_url: "https://mcp.cloudflare.com/token",
            registration_url: "https://mcp.cloudflare.com/register",
            # Cloudflare's metadata names the token endpoint for RFC 7009
            # revocation; each grant revokes and deletes the session it used.
            revocation_url: "https://mcp.cloudflare.com/token",
            scopes: cloudflare_token_scopes,
            max_scopes: cloudflare_token_scopes,
            # account-api-tokens.write can update, roll or delete every account
            # token, and Cloudflare's server always adds offline_access. Atlas
            # keeps no refresh token, and a grant ends the session it used, so a
            # connection lasts at most its access token's hour and the person
            # connects again for each grant.
            discard_refresh_token: true,
            allowed_user_emails: ["marek@tuist.dev", "pedro@tuist.dev"],
            tool_allowlist: ["whoami"]
          },
          # Stripe's hosted MCP server, reached with each person's own Stripe
          # login: Stripe's consent screen picks the accounts and sandboxes
          # the session covers, so Atlas holds no Stripe key. Reserved for the
          # people who run billing. Reads pass; `stripe_api_write` takes any
          # write operation, so StripeCallPolicy judges each call: live-mode
          # writes wait for the caller's approval of that exact call at
          # /admin/mcps, test-mode writes run, and meter events are refused.
          %{
            name: "stripe",
            url: "https://mcp.stripe.com",
            auth_type: "oauth2",
            authorization_url: "https://access.stripe.com/mcp/oauth2/authorize",
            token_url: "https://access.stripe.com/mcp/oauth2/token",
            registration_url: "https://access.stripe.com/mcp/oauth2/register",
            scopes: ["mcp"],
            authorization_params: %{"resource" => "https://mcp.stripe.com"},
            allowed_user_emails: ["marek@tuist.dev", "pedro@tuist.dev"],
            tool_allowlist: [
              "list_available_accounts_or_orgs",
              "get_stripe_account_info",
              "stripe_api_search",
              "stripe_api_details",
              "stripe_api_read",
              "search_stripe_documentation",
              "stripe_api_write"
            ],
            call_policy: StripeCallPolicy
          }
        ]
    end

  value ->
    case JSON.decode(value) do
      {:ok, servers} when is_list(servers) ->
        config :atlas, :mcp_proxy, servers: servers

      _ ->
        raise "environment variable MCP_PROXY_SERVERS must be a JSON array"
    end
end

# Fallback Slack channel for engineering-errors alerts posted by
# `Atlas.Engineering.Errors.IssueCoalescer` and `Atlas.Engineering.Errors.DropAlerter`.
# Used when a project has no explicit `slack_alert_channel` set. Defaults to
# `#errors` in the Tuist company workspace.
default_alert_slack_channel = System.get_env("ATLAS_DEFAULT_ALERT_SLACK_CHANNEL", "C061VCZC2V8")

# Display name of the thread assistant served to clients. Generic by
# Slack app credentials. Atlas keeps one company Slack app. The signing
# default so self-hosted deployments carry no organization-specific naming.
# secret is app-wide; the bot token can be captured through the install
# flow and persisted in `slack_installations`.
config :atlas, :default_alert_slack_channel, default_alert_slack_channel

config :atlas, :slack,
  client_id: System.get_env("ATLAS_SLACK_CLIENT_ID"),
  client_secret: System.get_env("ATLAS_SLACK_CLIENT_SECRET"),
  signing_secret: System.get_env("ATLAS_SLACK_SIGNING_SECRET") || System.get_env("SLACK_COMPANY_SIGNING_SECRET"),
  scopes: System.get_env("ATLAS_SLACK_BOT_SCOPES"),
  allowed_team_ids: System.get_env("ATLAS_SLACK_ALLOWED_TEAM_IDS"),
  bot_token: System.get_env("SLACK_COMPANY_BOT_TOKEN"),
  bot_name: System.get_env("ATLAS_SLACK_BOT_NAME") || System.get_env("SLACK_COMPANY_BOT_NAME")

config :atlas, :slack_agent, mcp_user_email: System.get_env("ATLAS_SLACK_AGENT_MCP_USER_EMAIL") || "pedro@tuist.dev"

# Sentry error reporting. Only configured when SENTRY_DSN is set so dev
# and self-hosted boots don't try to ship events. SENTRY_RELEASE is
# populated by rel/env.sh.eex from the deploy SHA; falls back to the
# compiled app version for local boots.
#
# Without SENTRY_DSN, ATLAS_PULSE_SENTRY_URL (a DSN without its key, such as
# https://tuist.dev/api/accounts/tuist/pulse/sentry/atlas/1) and
# ATLAS_PULSE_SENTRY_TOKEN (a Tuist account token with account:pulse:write,
# used as the DSN key) send Atlas' own errors to Tuist's Pulse. That DSN is a
# copy, not a primary: SelfMonitor keeps recording Atlas' crashes in its
# "Atlas" project.
if sentry_dsn =
     (case {System.get_env("SENTRY_DSN", ""), System.get_env("ATLAS_PULSE_SENTRY_URL", ""),
            System.get_env("ATLAS_PULSE_SENTRY_TOKEN", "")} do
        {"", url, token} when url != "" and token != "" ->
          config :atlas, :sentry_dsn_is_pulse, true

          # The token's base64 `/`, `+` and `=` are not valid in userinfo.
          URI.to_string(%{URI.parse(url) | userinfo: URI.encode(token, &URI.char_unreserved?/1)})

        {"", _url, _token} ->
          nil

        {dsn, _url, _token} ->
          dsn
      end) do
  config :sentry,
    dsn: sentry_dsn,
    environment_name: System.get_env("SENTRY_ENVIRONMENT", to_string(config_env())),
    release: System.get_env("SENTRY_RELEASE") || to_string(Application.spec(:atlas, :vsn)),
    enable_source_code_context: true,
    root_source_code_paths: [File.cwd!()],
    before_send: {Atlas.SentryEventFilter, :before_send}
end

# Single language model provider used by all AI features. LLM_MODEL takes a
# ReqLLM "provider:model_id" string. Two modes are supported:
#
#   Remote — an OpenAI-compatible upstream is called over HTTPS:
#     LLM_API_KEY=<bearer token>
#     LLM_MODEL=openai:gpt-4o-mini
#     LLM_BASE_URL=https://api.openai.com/v1     # optional for OpenAI itself
#
#   Local — atlas hosts the inference relay itself. ReqLLM's HTTP calls
#   are routed in-process through Atlas.LLMs.LocalTransport, which
#   dispatches to Atlas.Inference.relay_request/3. No API key and no
#   model string in env: the profile marked atlas_inference: true in
#   the `inference_model_bindings` table is the default for chat, and
#   atlas_embedding: true is the default for embeddings.
#     LLM_MODE=local
llm_mode = present_env.(["LLM_MODE"])
llm_config = Application.get_env(:atlas, :llm, [])

# Personal ChatGPT connections use an explicitly configured device OAuth client.
# Client provisioning and temporary managed overrides belong to deployment configuration.
config :atlas, ChatGPT, client_id: present_env.(["ATLAS_CHATGPT_CLIENT_ID"])

# Relay aliases have no catalog metadata. Override their conservative 128k
# compaction budget when the operator knows the effective provider window.
config :atlas, :orbit_context_window, optional_positive_integer_env.("ATLAS_ORBIT_CONTEXT_WINDOW")

cond do
  llm_mode == "local" ->
    config :atlas, :llm,
      mode: :local,
      receive_timeout: Keyword.get(llm_config, :receive_timeout)

  language_model_api_key != nil ->
    model =
      present_env.(["LLM_MODEL"]) ||
        raise "environment variable LLM_MODEL is required when LLM_API_KEY is set"

    config :atlas, :llm,
      mode: :remote,
      api_key: language_model_api_key,
      model: model,
      base_url: present_env.(["LLM_BASE_URL"]),
      receive_timeout: Keyword.get(llm_config, :receive_timeout)

  true ->
    :ok
end

if config_env() == :prod do
  # ENCRYPTION_KEYS can replace ENCRYPTION_KEY once a rotation retires it;
  # Atlas.Vault validates both when it starts.
  System.get_env("ENCRYPTION_KEY") || System.get_env("ENCRYPTION_KEYS") ||
    raise """
    environment variable ENCRYPTION_KEY is missing.
    Generate one with: elixir -e "IO.puts(Base.encode64(:crypto.strong_rand_bytes(32)))"
    """

  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  # With DATABASE_SSL_CA_CERT_FILE, TLS is on and the server's certificate must
  # chain to that CA and name the host in DATABASE_URL (Postgrex's defaults).
  # DATABASE_SSL alone encrypts without authenticating the server, so anyone on
  # the path can complete the handshake and read the password.
  database_ca_cert_file = System.get_env("DATABASE_SSL_CA_CERT_FILE", "")

  database_ssl_opts =
    cond do
      database_ca_cert_file != "" ->
        File.regular?(database_ca_cert_file) ||
          raise "DATABASE_SSL_CA_CERT_FILE must point to an existing PEM file with CA certificates, got: #{inspect(database_ca_cert_file)}"

        [ssl: [cacertfile: database_ca_cert_file]]

      System.get_env("DATABASE_SSL") in ~w(true 1) ->
        [ssl: [verify: :verify_none]]

      true ->
        []
    end

  config :atlas, Atlas.Guardian,
    issuer: "atlas",
    secret_key:
      System.get_env("GUARDIAN_SECRET_KEY") ||
        raise("environment variable GUARDIAN_SECRET_KEY is missing"),
    # Verify-only, while tokens signed before a rotation are live.
    previous_secret_key: System.get_env("GUARDIAN_SECRET_KEY_PREVIOUS"),
    secret_fetcher: SecretFetcher

  config :atlas,
         Atlas.Repo,
         [
           url: database_url,
           pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
           socket_options: maybe_ipv6
         ] ++ database_ssl_opts

  # Parsed and checked by Atlas.Vault.keys!/1; its moduledoc has the rotation steps.
  config :atlas, Atlas.Vault,
    key: System.get_env("ENCRYPTION_KEY"),
    keys: System.get_env("ENCRYPTION_KEYS"),
    current_key: System.get_env("ENCRYPTION_CURRENT_KEY"),
    key_ids: System.get_env("ENCRYPTION_KEY_IDS")

  config :atlas, AtlasWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  config :atlas, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")
end

if config_env() in [:dev, :test] do
  config :atlas, Atlas.Guardian,
    issuer: "atlas",
    secret_key: "dev-only-guardian-secret-do-not-use-in-prod-aaaaaaaaaaaaaaaa",
    secret_fetcher: SecretFetcher
end

# ClickHouse (Engineering.Errors) - separate instance from Tuist server's analytics DB.
# Feature-gated so Atlas can boot without ClickHouse in dev/test.
parse_boolean = fn
  nil -> false
  "" -> false
  "true" -> true
  "1" -> true
  _ -> false
end

clickhouse_enabled? =
  parse_boolean.(System.get_env("ATLAS_CLICKHOUSE_ENABLED", if(config_env() == :dev, do: "false", else: "false")))

# tuist-ops, which grants orb thread cluster elevations a person approved in
# Atlas (`request_cluster_elevation`). Atlas authenticates with a projected
# ServiceAccount token (audience `ops.tuist.dev`); without the token file the
# tool reports elevations as unavailable.
config :atlas, :tuist_ops,
  base_url: System.get_env("TUIST_OPS_URL") || "https://ops.tuist.dev",
  token_path: System.get_env("TUIST_OPS_TOKEN_PATH") || "/var/run/secrets/tuist-ops/token"

# Internal Tuist server API, used by the `*_tuist_postgres*` MCP tools for
# read-only database access. Atlas authenticates with a projected ServiceAccount
# token (audience `tuist-server`) read from `token_path`; the file is absent in
# dev/test, so the tools report the database as unreachable there.
config :atlas, :tuist_server,
  base_url: System.get_env("TUIST_SERVER_INTERNAL_URL") || "https://tuist.dev",
  token_path: System.get_env("TUIST_SERVER_TOKEN_PATH") || "/var/run/secrets/tuist/token"

if clickhouse_enabled? do
  clickhouse_database =
    System.get_env("ATLAS_CLICKHOUSE_DATABASE") ||
      case config_env() do
        :dev ->
          DevInstance.database_name("atlas_dev")

        :test ->
          DevInstance.database_name("atlas_test", partition: System.get_env("MIX_TEST_PARTITION"))

        _env ->
          "atlas"
      end

  clickhouse_config = [
    hostname: System.get_env("ATLAS_CLICKHOUSE_HOST", "127.0.0.1"),
    port: System.get_env("ATLAS_CLICKHOUSE_PORT", "8123") |> String.to_integer(),
    database: clickhouse_database,
    username: System.get_env("ATLAS_CLICKHOUSE_USERNAME", "default"),
    password: System.get_env("ATLAS_CLICKHOUSE_PASSWORD") || System.get_env("SECRET_KEY_BASE"),
    pool_size: System.get_env("ATLAS_CLICKHOUSE_POOL_SIZE", "5") |> String.to_integer(),
    settings: [session_timezone: "UTC"]
  ]

  ingest_repo_config =
    clickhouse_config
    |> Keyword.put(
      :flush_interval_ms,
      System.get_env("ATLAS_INGEST_FLUSH_INTERVAL_MS", "2000") |> String.to_integer()
    )
    |> Keyword.put(
      :max_buffer_size,
      System.get_env("ATLAS_INGEST_MAX_BUFFER_SIZE", "1048576") |> String.to_integer()
    )
    |> Keyword.put(
      :max_retained_buffer_size,
      System.get_env("ATLAS_INGEST_MAX_RETAINED_BUFFER_SIZE", "67108864") |> String.to_integer()
    )

  config :atlas, Atlas.ClickHouseRepo, Keyword.put(clickhouse_config, :read_only, true)
  config :atlas, Atlas.IngestRepo, ingest_repo_config
  config :atlas, :clickhouse_enabled, true
  config :atlas, :ecto_repos, [Atlas.Repo, Atlas.IngestRepo]
end
