defmodule TuistWeb.WellKnownController do
  use TuistWeb, :controller

  alias Tuist.Accounts
  alias Tuist.Environment
  alias Tuist.MCP.Server
  alias Tuist.OAuth.Clients
  alias Tuist.OAuth2.SSOClientAssertion
  alias TuistWeb.AgentDiscovery
  alias TuistWeb.AgentSkillsDiscovery
  alias TuistWeb.RequestOrigin

  @openai_apps_challenge_token "YoBqoSMoA-RuEX8RMuCKrLnPCXDYUsYtKg-yjFBHmDQ"
  # Proves to Context7 that we own its library crawled from https://tuist.dev/en/docs/.
  # The key is public by design: Context7 asks owners to publish it.
  @context7_ownership %{
    url: "https://context7.com/websites/tuist_dev_en",
    public_key: "pk_j1C6JsIPmcYwdZliFNUp7"
  }
  @mcp_path "/mcp"
  @oauth_token_path "/oauth2/token"
  @oauth_authorize_path "/oauth2/authorize"
  @oauth_introspect_path "/oauth2/introspect"
  @oauth_registration_path "/oauth2/register"
  @oauth_revocation_path "/oauth2/revoke"
  @agent_auth_identity_path "/agent/identity"
  @agent_auth_claim_path "/agent/identity/claim"
  @agent_auth_events_path "/agent/event/notify"
  @mcp_protocol_version "2026-07-28"

  def api_catalog(conn, _params) do
    origin = RequestOrigin.from_conn(conn)
    catalog = AgentDiscovery.api_catalog(origin)

    conn
    |> put_resp_header("content-type", AgentDiscovery.api_catalog_content_type())
    |> put_resp_header("link", AgentDiscovery.api_catalog_link_header_value())
    |> send_resp(:ok, JSON.encode!(catalog))
  end

  def tuist_discovery(conn, _params) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> json(%{
      network_trusted_report_publishing: Environment.network_trusted_report_publishing_enabled?(),
      network_trusted_cache_access: Environment.network_trusted_cache_access_enabled?(),
      # Luft checks for its public client before it opens the browser,
      # so a server without it can say so instead of failing mid sign-in.
      luft_oauth_client_id: Clients.luft_client_id()
    })
  end

  def agent_skills_index(conn, _params) do
    json(conn, AgentSkillsDiscovery.index())
  end

  @doc """
  Advertises the package registry for this deployment so the command-line
  interface can configure clients without hardcoding a registry path. Keyed
  by ecosystem so future additions do not require a breaking response change.
  Returns 404 when the deployment exposes no registry.
  """
  def registry_discovery(conn, _params) do
    case Tuist.Registry.url() do
      nil ->
        send_resp(conn, :not_found, "")

      url ->
        login_path = (URI.parse(url).path || "") <> "/login"

        json(conn, %{
          "ecosystems" => %{
            "swift" => %{"url" => url, "loginAPIPath" => login_path}
          }
        })
    end
  end

  @doc """
  Discovery document for Struo clients talking to this deployment.

  Servers speaking the Struo event protocol advertise where each protocol
  lives at `/.well-known/struo` (with `/.well-known/once` retained for older clients), and clients
  read it before they pick a URL. Owning the topology on the server side
  means the fleet can move to a dedicated ingest tier, shard per region, or
  decommission a node without a client release.

  Fields are optional. A client that does not find a protocol here should
  fall back to whatever it used before discovery existed, and treat a missing
  field as "not offered." Endpoints are always returned as a list so the
  client picks one per its own policy (latency probe, region hint,
  first-listed). Empty list means "not offered."

  The run's browser link is not advertised here. The protocol reserved the
  templated form in favour of `BatchAck.dashboard_url`, so the server hands
  the client a finished URL once the run is durable rather than a shape the
  client has to fill in.
  """
  def once_discovery(conn, _params) do
    origin = RequestOrigin.from_conn(conn)

    json(conn, %{events: events_endpoints(origin)})
  end

  # The Once event protocol speaks gRPC over HTTP/2. This deployment fronts it
  # on `events.<host>` so a client that discovered a request origin of
  # `https://tuist.dev` learns to open a gRPC channel against
  # `grpcs://events.tuist.dev`. The subdomain is `events.` rather than
  # `build.` because the stream carries build, test, cache, and exec
  # invocations alike. `TUIST_ONCE_EVENTS_ENDPOINTS` overrides the default
  # for split topologies (regional ingest, dedicated tier).
  defp events_endpoints(origin) do
    case System.get_env("TUIST_ONCE_EVENTS_ENDPOINTS") do
      value when is_binary(value) and value != "" ->
        value
        |> String.split(",", trim: true)
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == ""))

      _ ->
        [default_events_endpoint(origin)]
    end
  end

  defp default_events_endpoint(origin) do
    uri = URI.parse(origin)
    scheme = if uri.scheme == "https", do: "grpcs", else: "grpc"
    host = uri.host || "localhost"
    "#{scheme}://events.#{host}"
  end

  def context7_ownership(conn, _params) do
    if Environment.tuist_hosted?() do
      json(conn, @context7_ownership)
    else
      send_resp(conn, :not_found, "")
    end
  end

  def openai_apps_challenge(conn, _params) do
    if Environment.tuist_hosted?() do
      conn
      |> put_resp_content_type("text/plain")
      |> send_resp(:ok, @openai_apps_challenge_token)
    else
      send_resp(conn, :not_found, "")
    end
  end

  @doc """
  Returns the MCP Server Card for agent discovery (SEP-1649).
  """
  def mcp_server_card(conn, _params) do
    server = Server.server()
    origin = RequestOrigin.from_conn(conn)

    capabilities =
      [
        {map_size(server.tools) > 0, :tools},
        {map_size(server.resources) > 0, :resources},
        {map_size(server.prompts) > 0, :prompts}
      ]
      |> Enum.filter(fn {present, _} -> present end)
      |> Map.new(fn {_, name} -> {name, %{}} end)

    card = %{
      version: "1.0",
      protocolVersion: @mcp_protocol_version,
      serverInfo: %{
        name: server.name,
        title: server.title,
        version: server.version
      },
      description: server.description,
      documentationUrl: "#{origin}/en/docs/guides/features/agentic-coding/mcp",
      transport: %{
        type: "streamable-http",
        endpoint: @mcp_path
      },
      capabilities: capabilities,
      authentication: %{
        required: true,
        schemes: ["bearer", "oauth2"]
      },
      instructions: server.instructions,
      tools: ["dynamic"],
      prompts: ["dynamic"]
    }

    conn
    |> put_resp_content_type("application/json")
    |> put_resp_header("access-control-allow-origin", "*")
    |> put_resp_header("access-control-allow-methods", "GET")
    |> put_resp_header("access-control-allow-headers", "Content-Type")
    |> put_resp_header("cache-control", "public, max-age=3600")
    |> json(card)
  end

  @doc """
  Returns OAuth Authorization Server metadata.
  """
  def oauth_authorization_server(conn, _params) do
    issuer = Environment.app_url(route_type: :app)

    configuration = %{
      resource: "#{issuer}#{@mcp_path}",
      authorization_servers: [issuer],
      issuer: issuer,
      authorization_endpoint: "#{issuer}#{@oauth_authorize_path}",
      token_endpoint: "#{issuer}#{@oauth_token_path}",
      revocation_endpoint: "#{issuer}#{@oauth_revocation_path}",
      introspection_endpoint: "#{issuer}#{@oauth_introspect_path}",
      registration_endpoint: "#{issuer}#{@oauth_registration_path}",
      jwks_uri: "#{issuer}/.well-known/jwks.json",
      grant_types_supported: [
        "authorization_code",
        "refresh_token",
        "urn:ietf:params:oauth:grant-type:jwt-bearer",
        "urn:workos:agent-auth:grant-type:claim"
      ],
      # draft-carleton-workload-authz-grant section 8
      authorization_grant_profiles_supported: ["urn:ietf:params:oauth:grant-profile:wag"],
      response_types_supported: ["code"],
      code_challenge_methods_supported: ["S256"],
      scopes_supported: ["mcp"],
      bearer_methods_supported: ["header"],
      introspection_endpoint_auth_methods_supported: [
        "client_secret_basic",
        "client_secret_post",
        "client_secret_jwt",
        "private_key_jwt"
      ],
      token_endpoint_auth_methods_supported: [
        "none",
        "client_secret_basic",
        "client_secret_post",
        "client_secret_jwt",
        "private_key_jwt"
      ],
      agent_auth: agent_auth_metadata(issuer)
    }

    conn
    |> put_resp_content_type("application/json")
    |> json(configuration)
  end

  def jwks(conn, _params) do
    conn
    |> put_resp_content_type("application/json")
    |> put_resp_header("cache-control", "public, max-age=3600")
    |> json(Accounts.agent_auth_service_jwks())
  end

  @doc """
  Publishes the keys Tuist signs `private_key_jwt` client assertions with, for
  organizations whose identity provider fetches the client's JWKS. During a
  rotation both the signing key and the next key are listed.
  """
  def sso_client_jwks(conn, _params) do
    conn
    |> put_resp_header("cache-control", "public, max-age=3600")
    |> json(SSOClientAssertion.jwks())
  end

  @doc """
  Serves the self-signed certificate of one published signing key as PEM, for
  identity providers such as Microsoft Entra ID that take an uploaded
  certificate instead of a JWKS.
  """
  def sso_client_certificate(conn, %{"kid" => kid}) do
    kid = String.trim_trailing(kid, ".pem")

    case SSOClientAssertion.certificate_pem(kid) do
      {:ok, pem} ->
        # The key ID prefix matches the one the settings page shows, so admins can
        # tell the certificates of a rotation apart.
        filename = "tuist-sso-client-#{String.slice(kid, 0, 8)}.pem"

        conn
        |> put_resp_content_type("application/x-pem-file")
        |> put_resp_header("content-disposition", ~s(attachment; filename="#{filename}"))
        |> put_resp_header("cache-control", "public, max-age=3600")
        |> send_resp(:ok, pem)

      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "No published SSO client certificate has this key ID."})
    end
  end

  @doc """
  Returns OAuth Protected Resource metadata.
  """
  def oauth_protected_resource(conn, params) do
    app_url = Environment.app_url(route_type: :app)

    case Map.get(params, "resource_path", []) do
      [] ->
        conn
        |> put_resp_content_type("application/json")
        |> json(oauth_protected_resource_metadata(app_url, "", "Tuist"))

      ["mcp"] ->
        conn
        |> put_resp_content_type("application/json")
        |> json(oauth_protected_resource_metadata(app_url, @mcp_path, "Tuist MCP"))

      _ ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "not_found"})
    end
  end

  @doc """
  Serves the Apple App Site Association file dynamically based on the environment.
  """
  def apple_app_site_association(conn, _params) do
    app_id = get_app_id()

    association = %{
      applinks: %{
        apps: [],
        details: [
          %{
            appID: app_id,
            paths: ["NOT /*/*/previews/latest", "NOT /*/*/previews/*/*", "/*/*/previews/*"]
          }
        ]
      }
    }

    json(conn, association)
  end

  def assetlinks(conn, _params) do
    json(conn, [
      %{
        relation: ["delegate_permission/common.handle_all_urls"],
        target: %{
          namespace: "android_app",
          package_name: "dev.tuist.app",
          sha256_cert_fingerprints: android_cert_fingerprints()
        }
      }
    ])
  end

  defp android_cert_fingerprints do
    release = "D9:94:6C:7F:C9:CA:86:91:38:26:7C:21:BC:C9:92:10:91:DB:A7:31:C5:AE:8E:05:30:89:5B:11:94:CF:E2:2D"

    if Environment.prod?() do
      [release]
    else
      [
        release,
        # Debug signing certificate fingerprint used in development builds
        "FE:7D:E5:E6:63:5D:E6:2B:7F:20:C0:2A:E3:B4:1F:81:3A:26:1D:96:2F:E5:57:FF:A1:7F:E2:5B:CF:63:E4:77"
      ]
    end
  end

  defp get_app_id do
    team_id = "U6LC622NKF"

    bundle_id =
      cond do
        Environment.stag?() -> "dev.tuist.app.staging"
        Environment.can?() -> "dev.tuist.app.canary"
        true -> "dev.tuist.app"
      end

    "#{team_id}.#{bundle_id}"
  end

  defp oauth_protected_resource_metadata(resource_identifier, resource_path, resource_name) do
    %{
      resource: "#{resource_identifier}#{resource_path}",
      resource_name: resource_name,
      resource_logo_uri: "#{resource_identifier}/images/tuist_logo_32x32@2x.png",
      resource_documentation: "#{resource_identifier}/en/docs/guides/features/agentic-coding/mcp",
      authorization_servers: [resource_identifier],
      bearer_methods_supported: ["header"],
      scopes_supported: ["mcp"],
      agent_auth: agent_auth_metadata(resource_identifier)
    }
  end

  defp agent_auth_metadata(issuer) do
    %{
      skill: "#{issuer}/auth.md",
      identity_endpoint: "#{issuer}#{@agent_auth_identity_path}",
      claim_endpoint: "#{issuer}#{@agent_auth_claim_path}",
      events_endpoint: "#{issuer}#{@agent_auth_events_path}",
      identity_types_supported: ["anonymous", "identity_assertion", "service_auth"],
      identity_assertion: %{
        assertion_types_supported: ["urn:ietf:params:oauth:token-type:id-jag"]
      },
      events_supported: ["https://schemas.workos.com/events/agent/auth/identity/assertion/revoked"],
      compatibility: %{
        legacy_registration_endpoint: "#{issuer}/agent/auth",
        legacy_claim_endpoint: "#{issuer}/agent/auth/claim"
      }
    }
  end
end
