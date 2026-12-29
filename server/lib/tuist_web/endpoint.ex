defmodule TuistWeb.Endpoint do
  use Sentry.PlugCapture
  use Phoenix.Endpoint, otp_app: :tuist

  # The session will be stored in the cookie and signed,
  # this means its contents can be read but not tampered with.
  # Set :encryption_salt if you would also like to encrypt it.
  alias Tuist.Kura.AnalyticsSigning
  alias TuistWeb.CodeReloader
  alias TuistWeb.Plugs.GitHubWebhookLoggingPlug
  alias TuistWeb.Plugs.MarketingStaticAssetObservabilityPlug
  alias TuistWeb.Plugs.WebhookPlug
  alias TuistWeb.Webhooks.BazelActionsController
  alias TuistWeb.Webhooks.BillingController
  alias TuistWeb.Webhooks.GitHubController

  # Browser cookies are scoped to host and ignore the port, so every dev
  # server on localhost otherwise shares one session cookie: loading a
  # page on one port rewrites the session another port's form embedded
  # its CSRF token into, and the next form post there fails as an
  # invalid CSRF token. Dev derives the name from the port to give each
  # server its own cookie; every other environment keeps `_tuist_key`.
  @session_options [
    store: TuistWeb.BrowserSession,
    key: Application.compile_env(:tuist, :session_cookie_key, "_tuist_key"),
    signing_salt: "tmgjS63H",
    same_site: "Lax",
    secure: Application.compile_env(:tuist, :session_cookie_secure, false)
  ]

  socket "/live", Phoenix.LiveView.Socket,
    # Join replies carry a view's whole rendered page (hundreds of KB). Unlike
    # HTTP responses, websocket frames are not compressed unless the socket
    # negotiates permessage-deflate, and on long round trips the uncompressed
    # reply costs several extra round trips per navigation.
    websocket: [compress: true, connect_info: [:user_agent, session: @session_options]],
    longpoll: [connect_info: [:user_agent, session: @session_options]]

  socket "/socket", TuistWeb.Socket,
    websocket: true,
    longpoll: false

  plug TuistWeb.Plugs.DrainingPlug

  # Static responses halt the pipeline too, so detect before serving assets.
  plug Plug.RequestId
  plug TuistWeb.Plugs.ThreatIndicatorPlug

  # Serve at "/" the static files from "priv/static" directory.
  #
  # You should set gzip to true if you are running phx.digest
  # when deploying your static files in production.
  plug MarketingStaticAssetObservabilityPlug

  plug Plug.Static,
    at: "/docs/images",
    from: {:tuist, "priv/docs/images"},
    gzip: false

  plug Plug.Static,
    at: "/",
    from: :tuist,
    gzip: true,
    cache_control_for_etags: "public, max-age=0, must-revalidate",
    only: TuistWeb.static_paths(),
    only_matching: TuistWeb.static_path_prefixes()

  # Code reloading can be explicitly enabled under the
  # :code_reloader configuration of your endpoint.
  if code_reloading? do
    socket "/phoenix/live_reload/socket", Phoenix.LiveReloader.Socket
    plug Phoenix.LiveReloader
    plug Phoenix.CodeReloader, reloader: &CodeReloader.reload/2
    plug Phoenix.Ecto.CheckRepoStatus, otp_app: :tuist
  end

  plug Phoenix.LiveDashboard.RequestLogger,
    param_key: "request_logger",
    cookie_key: "request_logger"

  plug TuistCommon.OtelRequestIdPlug
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint], log: false
  plug TuistCommon.RequestLoggerPlug
  plug TuistWeb.Plugs.RequestKindPlug
  plug TuistWeb.Plugs.SCIMErrorFormatPlug

  plug Sentry.PlugContext,
    header_scrubber: {__MODULE__, :scrub_sentry_headers},
    body_scrubber: {__MODULE__, :scrub_sentry_body}

  plug TuistWeb.Plugs.CloseConnectionOnErrorPlug

  plug TuistWeb.Plugs.EntireWebhookPlug

  plug Stripe.WebhookPlug,
    at: "/webhooks/stripe",
    handler: BillingController,
    secret: {Tuist.Environment, :stripe_endpoint_secret, []}

  plug GitHubWebhookLoggingPlug

  plug WebhookPlug,
    at: "/webhooks/github",
    handler: GitHubController,
    secret: &GitHubController.resolve_webhook_secret/1,
    signature_header: "x-hub-signature-256",
    signature_prefix: "sha256=",
    # The GitHub webhook events we handle are small, so fail fast on slow bodies.
    read_timeout: 5_000,
    body_length: 262_144

  plug WebhookPlug,
    at: "/webhooks/cache",
    handler: TuistWeb.Webhooks.CacheController,
    secret: &AnalyticsSigning.webhook_secrets/1,
    signature_header: "x-cache-signature"

  plug WebhookPlug,
    at: "/webhooks/gradle-cache",
    handler: TuistWeb.Webhooks.GradleCacheController,
    secret: &AnalyticsSigning.webhook_secrets/1,
    signature_header: "x-cache-signature"

  plug WebhookPlug,
    at: "/webhooks/reapi-cache",
    handler: TuistWeb.Webhooks.ReapiCacheController,
    secret: &AnalyticsSigning.webhook_secrets/1,
    signature_header: "x-cache-signature"

  plug WebhookPlug,
    at: "/webhooks/bazel-invocations",
    handler: TuistWeb.Webhooks.BazelInvocationsController,
    secret: &AnalyticsSigning.webhook_secrets/1,
    signature_header: "x-cache-signature"

  plug WebhookPlug,
    at: "/webhooks/bazel-actions/batch",
    handler: BazelActionsController,
    secret: &AnalyticsSigning.webhook_secrets/1,
    signature_header: "x-cache-signature",
    body_length: 12_000_000

  plug WebhookPlug,
    at: "/webhooks/bazel-actions",
    handler: BazelActionsController,
    secret: &AnalyticsSigning.webhook_secrets/1,
    signature_header: "x-cache-signature",
    body_length: 512_000

  plug WebhookPlug,
    at: "/webhooks/bazel-profiles",
    handler: TuistWeb.Webhooks.BazelProfilesController,
    secret: &AnalyticsSigning.webhook_secrets/1,
    signature_header: "x-cache-signature",
    body_length: 45_000_000

  plug WebhookPlug,
    at: "/webhooks/bazel-test-artifacts",
    handler: TuistWeb.Webhooks.BazelTestArtifactsController,
    secret: &AnalyticsSigning.webhook_secrets/1,
    signature_header: "x-cache-signature",
    body_length: 512_000

  plug TuistWeb.Plugs.OriginWebhookPlug

  plug TuistWeb.Plugs.BrowserTelemetryPlug, session_options: @session_options

  # The /api/runs endpoint can receive large payloads (files, cacheable_tasks, cas_outputs)
  # for projects with thousands of files. 50MB should accommodate most projects.
  # TODO: Consider streaming large arrays instead of loading everything into memory.
  # Decoding dense JSON takes about 2.5M heap words per MB, so the heap limit
  # admits a 50MB body; the default (4M words) would refuse bodies above 2MB.
  # A compressed body inflates past 1MB only for an authenticated request
  # (see `TuistWeb.Plugs.DeflateBodyReader`), and bodies past 1MB wait on
  # disk for a share of a per-node budget before they are loaded and parsed (see
  # `TuistWeb.LargeBodyLimiter`), under a cap on what a node keeps there (see
  # `TuistWeb.BodyDiskLimiter`). The multipart parser does not use the body
  # reader, so its `:length` keeps the text fields it holds in memory below the
  # size that budget starts at. It would write files to disk outside that cap
  # and keep them until the connection closes. No route takes one, so a file
  # with any content is refused.
  plug TuistWeb.Plugs.BoundedParsersPlug,
    parsers: [
      :urlencoded,
      {:multipart, length: 1_000_000, file_length: 0},
      {:json, max_parse_heap_size: 128_000_000}
    ],
    pass: ["*/*"],
    json_decoder: Phoenix.json_library(),
    body_reader:
      {TuistWeb.Plugs.DeflateBodyReader, :read_body,
       [
         [
           anonymous_inflated_length: 1_000_000,
           large_body_limiter: TuistWeb.LargeBodyLimiter,
           body_disk_limiter: TuistWeb.BodyDiskLimiter
         ]
       ]},
    length: 50_000_000

  plug Plug.MethodOverride
  plug Plug.Head
  plug Plug.Session, @session_options
  plug TuistWeb.Router

  # Sentry only scrubs password, passwd and secret parameters by default.
  # Authenticator and single-use recovery codes are second-factor credentials,
  # `token` and `api_key` carry subscription and organization credentials, and
  # MCP tool `arguments` can carry them at any depth of a JSON-RPC body.
  @sentry_scrubbed_body_keys ["mfa_code", "token", "api_key", "arguments"]

  def scrub_sentry_body(conn) do
    conn
    |> Sentry.PlugContext.default_body_scrubber()
    |> drop_sentry_body_keys()
  end

  defp drop_sentry_body_keys(%{} = map) when not is_struct(map),
    do: map |> Map.drop(@sentry_scrubbed_body_keys) |> Map.new(fn {key, value} -> {key, drop_sentry_body_keys(value)} end)

  defp drop_sentry_body_keys(list) when is_list(list), do: Enum.map(list, &drop_sentry_body_keys/1)
  defp drop_sentry_body_keys(value), do: value

  # Sentry only scrubs authorization, authentication and cookie by default.
  def scrub_sentry_headers(conn) do
    conn
    |> Sentry.PlugContext.default_header_scrubber()
    |> Map.drop([
      "sec-websocket-protocol",
      "x-csrf-token",
      "x-tuist-actor-id",
      "x-tuist-mcp-thread",
      "x-tuist-runner-grant" | TuistWeb.OperatorGrant.credential_headers()
    ])
  end
end
