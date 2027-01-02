defmodule AtlasWeb.Router do
  use AtlasWeb, :router

  import Oban.Web.Router
  import Phoenix.LiveDashboard.Router

  alias Atlas.Automations.Interfaces
  alias Atlas.MCP.Server
  alias Atlas.MCP.Transport.StreamableHTTP
  alias AtlasWeb.Plugs.AdminAuth
  alias AtlasWeb.Plugs.AllowSupportChatEmbedding
  alias AtlasWeb.Plugs.DocsMarkdownNegotiation
  alias AtlasWeb.Plugs.FetchCurrentUser
  alias AtlasWeb.Plugs.InferenceAuthentication
  alias AtlasWeb.Plugs.MCPAuth
  alias AtlasWeb.Plugs.RequireAuth
  alias Plug.Swoosh.MailboxPreview

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {AtlasWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :label_security_headers
    plug FetchCurrentUser
  end

  defp label_security_headers(conn, _opts) do
    if String.starts_with?(conn.request_path, "/operations/labels") do
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("referrer-policy", "no-referrer")
      |> put_resp_header("permissions-policy", "bluetooth=(self)")
    else
      conn
    end
  end

  # The search palette's requests: the browser session and its forgery protection,
  # answering with JSON.
  pipeline :dashboard_search do
    plug :accepts, ["json"]
    plug :fetch_session
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug FetchCurrentUser
  end

  pipeline :docs do
    plug DocsMarkdownNegotiation
    plug :accepts, ["html"]
    plug :put_root_layout, html: {AtlasWeb.DocsHTML, :root}
    plug :put_secure_browser_headers
    plug :mark_public_docs
  end

  pipeline :docs_markdown do
    plug :put_secure_browser_headers
    plug :mark_public_docs
  end

  scope "/docs-markdown", AtlasWeb do
    pipe_through :docs_markdown
    get "/", DocsController, :markdown
    get "/*path", DocsController, :markdown
  end

  defp mark_public_docs(conn, _opts) do
    conn
    |> put_resp_header("x-tuist-public", "1")
    |> put_resp_header("x-robots-tag", "index, follow")
  end

  scope "/docs", AtlasWeb do
    pipe_through :docs
    get "/", DocsController, :show
    get "/*path", DocsController, :show
  end

  pipeline :require_auth do
    plug RequireAuth
  end

  pipeline :support_chat do
    plug AllowSupportChatEmbedding
  end

  # This script is requested cross-origin by the Tuist marketing site. It must
  # not run the browser pipeline because its request-forgery protection rejects
  # JavaScript responses to cross-origin requests.
  pipeline :support_chat_embed do
    plug :accepts, ["js"]
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  pipeline :mcp do
    plug MCPAuth
  end

  pipeline :native do
    plug :native_no_store
    plug :accepts, ["json"]
    plug MCPAuth
  end

  defp native_no_store(conn, _opts), do: put_resp_header(conn, "cache-control", "no-store")

  pipeline :inference do
    plug :accepts, ["json", "event-stream"]
    plug InferenceAuthentication
  end

  scope "/", AtlasWeb do
    get "/ready", HealthController, :ready
  end

  # Native app association files and the /open landing are public. They use no
  # Accept negotiation, session, CSRF, or user lookup: Apple's CDN and Android's
  # verifier fetch the association files without them, and the files are 404 until
  # the deployment configures verified app identities.
  pipeline :native_links do
    plug :put_secure_browser_headers
  end

  scope "/.well-known", AtlasWeb do
    pipe_through :native_links

    get "/apple-app-site-association", NativeLinksController, :apple_app_site_association
    get "/assetlinks.json", NativeLinksController, :asset_links
  end

  # Public, credential-free landing for native links. It reads no session, user,
  # or record, and never redirects to the custom scheme automatically.
  scope "/open", AtlasWeb do
    pipe_through :native_links

    get "/:screen", NativeLinksController, :open
    get "/:screen/:id", NativeLinksController, :open
  end

  scope "/.well-known", AtlasWeb do
    pipe_through [:api]

    get "/oauth-authorization-server", WellKnownController, :oauth_authorization_server
    get "/openid-configuration", EnvironmentIdentityController, :discovery
    get "/jwks.json", EnvironmentIdentityController, :jwks
    get "/oauth-protected-resource", WellKnownController, :oauth_protected_resource
    get "/oauth-protected-resource/*resource_path", WellKnownController, :oauth_protected_resource
  end

  scope "/oauth2", AtlasWeb.Oauth do
    pipe_through [:browser]

    get "/authorize", AuthorizeController, :authorize
    post "/authorize", AuthorizeController, :authorize
  end

  scope "/oauth2", AtlasWeb.Oauth do
    pipe_through [:api]

    post "/token", TokenController, :token
    post "/register", RegistrationController, :register
  end

  scope "/" do
    pipe_through [:mcp]

    forward "/mcp", StreamableHTTP, server: Server
  end

  scope "/inference/v1", AtlasWeb do
    pipe_through :inference

    get "/models", InferenceController, :models
    post "/chat/completions", InferenceController, :chat_completions
    post "/embeddings", InferenceController, :embeddings
    post "/systemone", InferenceController, :decisions
    post "/decisions", InferenceController, :decisions
  end

  scope "/api", AtlasWeb do
    pipe_through [:api]

    post "/slack/events", SlackEventsController, :handle
    post "/slack/interactions", SlackEventsController, :interactions
    post "/github/events", GitHubEventsController, :handle
    post "/automation/hooks/:id", AutomationWebhookController, :create
    post "/signals/:id/mcp-events", SignalEventController, :create, log: false
    post "/inbox/emails", InboxEmailsController, :create
    post "/postal/events", PostalEventsController, :handle
    post "/email/subscriptions", GTMSubscriptionController, :create

    # Loops-compatible contact endpoint for the PostHog signup destination.
    # Loops uses PUT to upsert and POST to create; both land here.
    post "/email/contacts/update", GTMContactController, :update
    put "/email/contacts/update", GTMContactController, :update

    # Loops-compatible transactional send, used by the Tuist marketing site for
    # the newsletter confirmation email.
    post "/email/transactional", GTMTransactionalController, :create
    post "/licenses/actions/validate-key", LicenseValidationController, :create

    # Feedback AI agents report through a product's agent integration. The
    # product authenticates its user and calls this with a projected workload
    # token from its cluster (Atlas.WorkloadIdentity), not a shared secret.
    post "/support/agent-feedback", SupportAgentFeedbackController, :create

    # Direct-to-storage document upload used by the `Local` storage backend in
    # dev and test. Production uses S3-compatible presigned URLs instead.
    put "/documents/uploads/local/:token", DocumentUploadController, :put
  end

  scope "/api", AtlasWeb.ErrorsAPI do
    pipe_through [:api]

    post "/:project_id/envelope/", EnvelopeController, :create
  end

  scope "/api/native", AtlasWeb do
    pipe_through :api

    get "/themes", NativeThemesController, :index
  end

  scope "/api/native", AtlasWeb do
    pipe_through :native

    get "/orbit/models", NativeOrbitController, :models
    get "/orbit/threads", NativeOrbitController, :index, log: false
    post "/orbit/threads", NativeOrbitController, :create
    post "/orbit/threads/private", NativeOrbitController, :private
    get "/orbit/threads/:thread_id/environment-commands", NativeEnvironmentCommandsController, :index

    post "/orbit/threads/:thread_id/environment-commands/:command_id/cancel",
         NativeEnvironmentCommandsController,
         :cancel

    patch "/orbit/threads/:id", NativeOrbitController, :update
    patch "/orbit/threads/:id/model", NativeOrbitController, :model
    patch "/orbit/threads/:id/environment", NativeOrbitController, :environment
    get "/orbit/threads/:id/people", NativeOrbitController, :people
    get "/orbit/threads/:id/messages", NativeOrbitController, :messages
    post "/orbit/threads/:id/messages", NativeOrbitController, :post_message
    post "/orbit/threads/:id/attachments", NativeOrbitController, :upload_attachment
    get "/orbit/threads/:id/attachments/:attachment_id", NativeOrbitController, :download_attachment
    delete "/orbit/threads/:id/attachments/:attachment_id", NativeOrbitController, :delete_attachment
    post "/orbit/threads/:id/participants", NativeOrbitController, :add_participant
    delete "/orbit/threads/:id/participants/:user_id", NativeOrbitController, :remove_participant
    post "/orbit/threads/:id/runs/:run_id/cancel", NativeOrbitController, :cancel_run

    post "/moodboard/suggestions", NativeMoodboardController, :suggest, log: false
    put "/moodboard/captures/:request_id", NativeMoodboardController, :capture, log: false

    get "/profile", NativeController, :profile
    patch "/profile", NativeController, :update_profile
    get "/:resource", NativeController, :index
    post "/:resource", NativeController, :create
    get "/:resource/:id", NativeController, :show
    patch "/:resource/:id", NativeController, :update
    delete "/:resource/:id", NativeController, :delete
    post "/:resource/:id/complete", NativeController, :complete
  end

  scope "/api/me", AtlasWeb do
    pipe_through :native

    get "/connections", ConnectionController, :index, log: false
    get "/coding-repositories", CodingRepositoriesController, :index, log: false
    put "/coding-repositories/settings", CodingRepositoriesController, :update, log: false
    get "/business-profile", BusinessProfileController, :show, log: false
    put "/business-profile", BusinessProfileController, :update, log: false
    delete "/connections/:provider", ConnectionController, :delete, log: false
    post "/connections/:provider/authorize", ConnectionController, :prepare, log: false

    get "/environments", EnvironmentsController, :index
    put "/environments/:id", EnvironmentsController, :update
    delete "/environments/:id", EnvironmentsController, :delete
    get "/environments/:id/commands", EnvironmentsController, :commands
    post "/environments/:id/commands/:command_id/claim", EnvironmentsController, :claim
    post "/environments/:id/commands/:command_id/result", EnvironmentsController, :result
    post "/environments/:id/commands/:command_id/progress", EnvironmentsController, :progress

    get "/orbit-live-activity", OrbitLiveActivityController, :show
    put "/orbit-live-activity/:registration_id", OrbitLiveActivityController, :update
    delete "/orbit-live-activity/:registration_id", OrbitLiveActivityController, :delete
  end

  scope "/api/labels/relay/sessions", AtlasWeb do
    pipe_through :api
    get "/:id", LabelRelayController, :status, log: false
    get "/:id/jobs/:image", LabelRelayController, :image, log: false
    post "/:id/relay", LabelRelayController, :relay, log: false
    post "/:id/jobs/:jobId/claim", LabelRelayController, :claim, log: false
    post "/:id/jobs/:jobId/result", LabelRelayController, :result, log: false
  end

  scope "/api", AtlasWeb do
    pipe_through [:api, :mcp]

    for route <- Interfaces.routes() do
      match route.method, route.path, AutomationController, route.operation,
        private: %{automation_parameters: route.parameters},
        log: false
    end

    match :*, "/automation/*path", AutomationController, :unsupported

    get "/native/automation/workflows", NativeAutomationController, :workflows
    get "/native/automation/workflows/:id", NativeAutomationController, :workflow
    post "/native/automation/workflows/:id/run", NativeAutomationController, :run
    get "/native/automation/executions", NativeAutomationController, :executions
    get "/native/automation/executions/:id", NativeAutomationController, :execution
    get "/native/automation/executions/:id/result", NativeAutomationController, :result
    post "/native/automation/executions/:id/control", NativeAutomationController, :control
    get "/native/automation/approvals", NativeAutomationController, :approvals
    get "/native/automation/approvals/:id", NativeAutomationController, :approval
    post "/native/automation/approvals/:id/decision", NativeAutomationController, :decide

    get "/me/time-off", TimeOffController, :index
    post "/me/time-off", TimeOffController, :create
    patch "/me/time-off/:id", TimeOffController, :update
    delete "/me/time-off/:id", TimeOffController, :delete

    get "/me/llm-providers", LLMConnectionsController, :index
    put "/me/llm-providers/claude", LLMConnectionsController, :connect_claude
    post "/me/llm-providers/chatgpt/login", LLMConnectionsController, :start_chatgpt
    post "/me/llm-providers/chatgpt/login/poll", LLMConnectionsController, :poll_chatgpt
    delete "/me/llm-providers/chatgpt/login", LLMConnectionsController, :cancel_chatgpt
    delete "/me/llm-providers/:provider", LLMConnectionsController, :delete

    put "/me/push-devices/:installation_id", PushDevicesController, :update
    delete "/me/push-devices/:installation_id", PushDevicesController, :delete

    get "/notes", NotesController, :index
    post "/notes", NotesController, :create
    get "/notes/search", NotesController, :search
    get "/notes/:id", NotesController, :show
    patch "/notes/:id", NotesController, :update

    get "/feature-interests", FeatureInterestsController, :index
    post "/feature-interests", FeatureInterestsController, :create
    get "/feature-interests/:id", FeatureInterestsController, :show
    get "/accounts/:account_id/feature-interests", FeatureInterestsController, :list_for_account

    post "/accounts/:account_id/timeline-events/:event_id/feature-interests",
         FeatureInterestsController,
         :record_from_event

    patch "/feature-interest-accounts/:id", FeatureInterestsController, :update_account_context
  end

  scope "/", AtlasWeb do
    pipe_through [:api]

    post "/email/subscriptions/unsubscribe/:token", GTMSubscriptionController, :unsubscribe_one_click
  end

  scope "/", AtlasWeb do
    pipe_through [:browser]

    live "/login", LoginLive, :login
    post "/dev/login", AuthController, :dev_login
    get "/email/subscriptions/confirm/:token", GTMSubscriptionController, :confirm
    get "/email/subscriptions/unsubscribe/:token", GTMSubscriptionController, :unsubscribe
    get "/support/chat/verify/:token", SupportChatVerificationController, :confirm

    live_session :public_postmortem, layout: false do
      live "/p/postmortems/:share_token", PostmortemLive.Public
    end

    live_session :public_poc,
      layout: false,
      root_layout: {AtlasWeb.Layouts, :poc_public} do
      live "/p/pocs/:public_token", POCLive.Public
    end

    get "/p/pocs/:public_token/verify", POCPublicController, :verify
    get "/p/pocs/:public_token/session/:request_id", POCPublicController, :session
  end

  scope "/", AtlasWeb do
    pipe_through :support_chat_embed

    get "/support/chat.js", SupportChatEmbedController, :show
  end

  scope "/", AtlasWeb do
    pipe_through [:browser, :support_chat]

    live_session :support_chat, layout: false do
      live "/support/chat", SupportChatLive, :show
    end
  end

  scope "/dashboard-search", AtlasWeb do
    pipe_through :dashboard_search

    post "/", DashboardSearchController, :search, log: false
  end

  scope "/auth", AtlasWeb do
    pipe_through [:browser]

    get "/:provider", AuthController, :request
    get "/:provider/callback", AuthController, :callback
  end

  scope "/", AtlasWeb do
    pipe_through [:browser]

    get "/contracts/templates/:template_set/:filename",
        ContractTemplateDownloadController,
        :show

    # The signed token is the auth; never log it with the request path.
    get "/connections/slack/files/:file_id", SlackFileDownloadController, :show, log: false
    get "/documents/:id/file/:filename", DocumentSignedDownloadController, :show, log: false
  end

  scope "/", AtlasWeb do
    pipe_through [:browser, :require_auth]

    get "/operations/labels/:id/jobs/:jobId/preview", LabelsController, :image, log: false
    get "/commercial/gtm/social/accounts/connect/:kind", SocialAccountController, :authorize, log: false
    # The X and LinkedIn apps' registered callbacks; those grants belong to Atlas social accounts.
    get "/connections/x/callback", SocialAccountController, :callback, log: false, assigns: %{platform: "x"}

    get "/connections/linkedin/callback", SocialAccountController, :callback,
      log: false,
      assigns: %{platform: "linkedin"}

    get "/connections/:provider/authorize", ConnectionController, :authorize, log: false
    get "/connections/:provider/callback", ConnectionController, :callback, log: false

    post "/settings/llm-providers/claude", LLMConnectionsController, :save_claude_browser

    live_session :authenticated_account,
      on_mount: [{AtlasWeb.LayoutLive, :default}],
      layout: {AtlasWeb.Layouts, :account} do
      live "/settings", AccountSettingsLive, :index
      live "/settings/llm-providers", LLMProviderSettingsLive, :index
      live "/settings/connections", ConnectionsLive, :index
      live "/settings/coding", CodingSettingsLive, :index
    end

    live_session :authenticated_dashboard,
      on_mount: [{AtlasWeb.LayoutLive, :default}],
      layout: {AtlasWeb.Layouts, :dashboard} do
      live "/", OverviewLive, :index
      live "/demo", DemoLive, :index
      live "/orbit", OrbitLive, :index
      live "/orbit/:id", OrbitLive, :show
      live "/tasks", TasksLive, :index
      live "/approvals", ApprovalsLive, :index
      live "/approvals/:id", ApprovalsLive, :show
      live "/people", PeopleLive, :index
      live "/people/time-off", TimeOffLive, :index
      live "/people/time-off/settings", TimeOffLive, :settings
      live "/commercial/sales", SalesLive, :index
      live "/commercial/sales/accounts", AccountsLive, :index
      live "/commercial/sales/accounts/:id", AccountLive, :show
      live "/commercial/sales/feature-interests", FeatureInterestsLive, :index
      live "/commercial/sales/feature-interests/:id", FeatureInterestsLive, :show
      live "/commercial/gtm/acquisition", AcquisitionLive, :index
      live "/commercial/gtm/acquisition/channels", AcquisitionLive, :channels
      live "/commercial/gtm/acquisition/campaigns/:campaign", AcquisitionLive, :campaign
      live "/commercial/gtm/content", GTMLive, :content
      live "/commercial/gtm/content/:id", GTMLive, :idea
      live "/commercial/gtm/social", GTMLive, :social
      live "/commercial/gtm/social/performance", SocialPerformanceLive, :index
      live "/commercial/gtm/social/publishing", SocialPublishingLive, :index
      live "/commercial/gtm/social/publishing/new", SocialPublishingLive, :new
      live "/commercial/gtm/social/publishing/:id", SocialPublishingLive, :show
      live "/commercial/gtm/social/:id", GTMLive, :social_idea
      live "/commercial/gtm/outreach", OutreachContactsLive, :index
      live "/commercial/gtm/outreach/:id", OutreachContactsLive, :show
      live "/commercial/support", SupportLive, :index
      live "/commercial/support/:id", SupportLive, :show
      live "/outbound/email", GTMEmailLive, :index
      live "/outbound/email/audiences/:id", GTMEmailLive, :audience
      live "/outbound/email/inbox", EmailMailboxLive, :inbox
      live "/outbound/email/outbox", EmailMailboxLive, :outbox
      live "/outbound/email/outbox/:id", EmailMailboxLive, :sent_email
      live "/library/moodboard", MoodboardLive, :index
      live "/library/moodboard/:id", MoodboardShowLive, :show
      live "/library/notes", NotesLive, :index
      live "/library/notes/new", NotesLive, :new
      live "/library/notes/:id", NotesLive, :show
      live "/engineering/projects", ProjectLive.Index, :index
      live "/engineering/projects/:id", ProjectLive.Show, :show
      live "/engineering/domains", DomainLive.Index, :index
      live "/engineering/domains/:id", DomainLive.Show, :show
      live "/engineering/errors", ErrorsLive.Index, :index
      live "/engineering/errors/:id", ErrorsLive.Show, :show
      live "/engineering/errors/:id/events/:event_id", ErrorsLive.Event, :event
      live "/engineering/postmortems", PostmortemLive.Index
      live "/engineering/postmortems/new", PostmortemLive.Form, :new
      live "/engineering/postmortems/:number", PostmortemLive.Show
      live "/engineering/postmortems/:number/edit", PostmortemLive.Form, :edit
      live "/engineering/specs", SpecLive.Index
      live "/engineering/specs/new", SpecLive.Form, :new
      live "/engineering/specs/:number", SpecLive.Show
      live "/engineering/specs/:number/edit", SpecLive.Form, :edit
      live "/commercial/sales/pocs", POCLive.Index, :index
      live "/commercial/sales/pocs/new", POCLive.Form, :new
      live "/commercial/sales/pocs/:id", POCLive.Show, :show
      live "/commercial/sales/pocs/:id/edit", POCLive.Form, :edit
    end

    live_session :scoped_automation,
      on_mount: [{AtlasWeb.LayoutLive, {:scope, "automation:read"}}],
      layout: {AtlasWeb.Layouts, :dashboard} do
      live "/automation/workflows", AutomationLive, :workflows
      live "/automation/workflows/:id", AutomationLive, :workflow
      live "/automation/behaviors", AutomationLive, :behaviors
      live "/automation/executions", AutomationLive, :executions
      live "/automation/executions/:id", AutomationLive, :execution
      live "/automation/schedules", AutomationLive, :schedules
      live "/automation/webhooks", AutomationLive, :webhooks
      live "/automation/approvals", AutomationLive, :approvals
    end

    live_session :scoped_finance,
      on_mount: [{AtlasWeb.LayoutLive, {:scope, "finance:read"}}],
      layout: {AtlasWeb.Layouts, :dashboard} do
      live "/commercial/finance", FinanceLive, :index
      live "/commercial/finance/vendors", FinanceVendorLive, :index
    end

    live_session :scoped_documents,
      on_mount: [{AtlasWeb.LayoutLive, {:scope, "documents:read"}}],
      layout: {AtlasWeb.Layouts, :dashboard} do
      live "/library/documents", DocumentsLive, :index
      live "/library/documents/:id", DocumentLive, :show
    end

    live_session :scoped_letters,
      on_mount: [{AtlasWeb.LayoutLive, {:scope, "letters:read"}}],
      layout: {AtlasWeb.Layouts, :dashboard} do
      live "/outbound/postal", PostalLive, :index
    end

    live_session :scoped_accounts,
      on_mount: [{AtlasWeb.LayoutLive, {:scope, "accounts:read"}}],
      layout: {AtlasWeb.Layouts, :dashboard} do
      live "/commercial/sales/unverified-mail", UnverifiedInboxMailLive, :index
    end

    live_session :scoped_licenses,
      on_mount: [{AtlasWeb.LayoutLive, {:scope, "licenses:read"}}],
      layout: {AtlasWeb.Layouts, :dashboard} do
      live "/commercial/sales/licenses", LicensesLive, :index
    end

    # Before the assets session, whose `/operations/hardware/:id` also matches `insurance`.
    live_session :scoped_insurance,
      on_mount: [{AtlasWeb.LayoutLive, {:scope, "insurance:read"}}],
      layout: {AtlasWeb.Layouts, :dashboard} do
      live "/operations/hardware/insurance", InsuranceLive, :index
      live "/operations/hardware/insurance/:id", InsuranceShowLive, :show
    end

    live_session :scoped_assets,
      on_mount: [{AtlasWeb.LayoutLive, {:scope, "assets:read"}}],
      layout: {AtlasWeb.Layouts, :dashboard} do
      live "/operations/labels/:id", LabelsLive, :relay
      live "/operations/labels/:id/batches/:batchId/approval", LabelsLive, :approval
      live "/operations/hardware", HardwareLive, :index
      live "/operations/hardware/financings", FinancingsLive, :index
      live "/operations/hardware/financings/:id", FinancingShowLive, :show
      live "/operations/hardware/data-centers", DataCentersLive, :index
      live "/operations/hardware/data-centers/:id", DataCenterShowLive, :show
      live "/operations/hardware/:id", HardwareShowLive, :show
    end

    live_session :scoped_tuist_data,
      on_mount: [{AtlasWeb.LayoutLive, {:scope, "tuist_data:read"}}],
      layout: {AtlasWeb.Layouts, :dashboard} do
      live "/tuist/mcp", AnalyticsLive, :mcp
      live "/analytics/website", AnalyticsLive, :website
      live "/analytics/journeys", AnalyticsLive, :journeys
    end

    live_session :scoped_admin,
      on_mount: [{AtlasWeb.LayoutLive, {:scope, "admin:read"}}],
      layout: {AtlasWeb.Layouts, :dashboard} do
      live "/admin/mcps", MCPLive, :index
      live "/admin/memory", Admin.MemoryLive, :index
      live "/admin/memory/:id", Admin.MemoryLive, :show
      live "/admin/sessions", SessionsLive, :index
      live "/admin/sessions/:id", SessionLive, :show

      scope "/admin", Admin do
        live "/audit", AuditLive, :index
        live "/domain-security", DomainSecurityLive, :index
        live "/domain-security/:id", DomainSecurityLive, :show
        live "/users", UsersLive, :index
        live "/roles", RolesLive, :index
        live "/roles/new", RolesLive, :new
        live "/roles/:id", RolesLive, :edit
        live "/inference", InferenceLive, :index
        live "/inference/profiles", InferenceLive, :index
        live "/inference/profiles/:id", InferenceProfileLive, :show
        live "/inference/providers", InferenceProvidersLive, :index
        live "/inference/tokens/:id", InferenceTokenLive, :show
      end
    end

    # Document download URLs are stable public paths (email attachments, share
    # links). Keep them at /documents/... even though the dashboard view lives
    # under /library/documents.
    get "/documents/:id/download", DocumentDownloadController, :show
    get "/documents/:id/download/:filename", DocumentDownloadController, :show
    # Support message attachment URLs are referenced from delivered emails.
    get "/support/messages/:message_id/original", SupportMessageController, :original
    get "/support/messages/:message_id/attachments", SupportMessageController, :attachment
    get "/support/messages/:message_id/download", SupportMessageController, :download
    get "/support/messages/:message_id/download/:filename", SupportMessageController, :download
    get "/commercial/sales/licenses/:id/air-gapped", LicenseCheckoutController, :show
    # MCP OAuth callback URLs are registered with external providers; do not
    # move.
    get "/mcps/:server_name/authorize", MCPOAuthController, :authorize
    get "/mcps/:server_name/callback", MCPOAuthController, :callback
    get "/slack/install", SlackInstallController, :new
    get "/slack/install/callback", SlackInstallController, :callback
    delete "/logout", AuthController, :delete
  end

  # Legacy redirects — keep executives' muscle memory working after the
  # sidebar/routes reshuffle. These preserve the old top-level entries by
  # bouncing to their new group-qualified home.
  scope "/", AtlasWeb do
    pipe_through [:browser, :require_auth]

    get "/sales", LegacyRedirectController, :sales_index
    get "/sales/*rest", LegacyRedirectController, :sales
    get "/finance", LegacyRedirectController, :finance_index
    get "/finance/*rest", LegacyRedirectController, :finance
    get "/gtm/*rest", LegacyRedirectController, :gtm
    get "/support", LegacyRedirectController, :support_index
    get "/email", LegacyRedirectController, :email_index
    get "/email/audiences/:id", LegacyRedirectController, :email_audience
    get "/postal", LegacyRedirectController, :postal_index
    get "/hardware", LegacyRedirectController, :hardware_index
    get "/hardware/*rest", LegacyRedirectController, :hardware
    get "/documents", LegacyRedirectController, :documents_index
    get "/documents/:id", LegacyRedirectController, :documents_show
    get "/notes", LegacyRedirectController, :notes_index
    get "/notes/new", LegacyRedirectController, :notes_new
    get "/notes/:id", LegacyRedirectController, :notes_show
    get "/mcps", LegacyRedirectController, :mcps_index
    get "/sessions", LegacyRedirectController, :sessions_index
    get "/sessions/:id", LegacyRedirectController, :sessions_show
    get "/memory", LegacyRedirectController, :memory_index
    get "/memory/:id", LegacyRedirectController, :memory_show
  end

  # Admin dashboards (Oban, LiveDashboard) - protected by basic auth
  pipeline :admin_auth do
    plug AdminAuth
  end

  scope "/admin" do
    pipe_through [:browser, :admin_auth]

    live_dashboard "/dashboard", metrics: AtlasWeb.Telemetry
    oban_dashboard("/oban")
  end

  # Enable Swoosh mailbox preview in development
  if Application.compile_env(:atlas, :dev_routes) do
    scope "/dev" do
      pipe_through :browser

      forward "/mailbox", MailboxPreview
    end
  end
end
