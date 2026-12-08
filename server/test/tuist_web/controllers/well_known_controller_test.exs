defmodule TuistWeb.WellKnownControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Environment
  alias Tuist.MCP.Server
  alias Tuist.OAuth.Clients
  alias TuistWeb.AgentSkillsDiscovery

  setup do
    stub(Environment, :app_url, fn -> "https://tuist.dev" end)

    stub(Environment, :app_url, fn options ->
      if Keyword.get(options, :route_type) == :app do
        "http://www.example.com"
      else
        "https://tuist.dev#{Keyword.get(options, :path, "")}"
      end
    end)

    :ok
  end

  describe "GET /.well-known/tuist.json" do
    test "advertises the current instance policy without authentication or caching", %{conn: conn} do
      for {reporting, cache} <- [{false, false}, {true, false}, {false, true}, {true, true}] do
        stub(Environment, :network_trusted_report_publishing_enabled?, fn -> reporting end)
        stub(Environment, :network_trusted_cache_access_enabled?, fn -> cache end)
        response = get(conn, "/.well-known/tuist.json")

        assert json_response(response, 200) == %{
                 "network_trusted_report_publishing" => reporting,
                 "network_trusted_cache_access" => cache,
                 "luft_oauth_client_id" => Clients.luft_client_id()
               }

        assert get_resp_header(response, "cache-control") == ["no-store"]
        assert get_resp_header(response, "set-cookie") == []
      end
    end
  end

  describe "GET /.well-known/api-catalog" do
    test "returns a linkset API catalog", %{conn: conn} do
      conn =
        conn
        |> put_req_header("accept", "application/linkset+json")
        |> get("/.well-known/api-catalog")

      assert response(conn, 200)

      assert get_resp_header(conn, "content-type") == [
               ~s(application/linkset+json; profile="https://www.rfc-editor.org/info/rfc9727")
             ]

      assert get_resp_header(conn, "link") == [
               ~s(</.well-known/api-catalog>; rel="api-catalog"; type="application/linkset+json"; profile="https://www.rfc-editor.org/info/rfc9727")
             ]

      assert JSON.decode!(conn.resp_body) == %{
               "linkset" => [
                 %{
                   "anchor" => "http://www.example.com/api",
                   "service-desc" => [
                     %{
                       "href" => "http://www.example.com/api/spec",
                       "type" => "application/json"
                     }
                   ],
                   "service-doc" => [
                     %{
                       "href" => "http://www.example.com/api/docs",
                       "type" => "text/html"
                     }
                   ],
                   "status" => [
                     %{
                       "href" => "http://www.example.com/ready"
                     }
                   ]
                 }
               ]
             }
    end

    test "returns the API catalog without requiring an explicit linkset accept header", %{conn: conn} do
      conn = get(conn, "/.well-known/api-catalog")

      assert response(conn, 200)

      assert get_resp_header(conn, "content-type") == [
               ~s(application/linkset+json; profile="https://www.rfc-editor.org/info/rfc9727")
             ]

      assert JSON.decode!(conn.resp_body) == %{
               "linkset" => [
                 %{
                   "anchor" => "http://www.example.com/api",
                   "service-desc" => [
                     %{
                       "href" => "http://www.example.com/api/spec",
                       "type" => "application/json"
                     }
                   ],
                   "service-doc" => [
                     %{
                       "href" => "http://www.example.com/api/docs",
                       "type" => "text/html"
                     }
                   ],
                   "status" => [
                     %{
                       "href" => "http://www.example.com/ready"
                     }
                   ]
                 }
               ]
             }
    end

    test "includes an api-catalog link header on HEAD requests", %{conn: conn} do
      conn = head(conn, "/.well-known/api-catalog")

      assert response(conn, 200) == ""

      assert get_resp_header(conn, "link") == [
               ~s(</.well-known/api-catalog>; rel="api-catalog"; type="application/linkset+json"; profile="https://www.rfc-editor.org/info/rfc9727")
             ]
    end
  end

  describe "GET /.well-known/agent-skills/index.json" do
    test "returns the agent skills discovery index", %{conn: conn} do
      conn = get(conn, "/.well-known/agent-skills/index.json")

      assert json_response(conn, 200) == AgentSkillsDiscovery.index()
    end
  end

  describe "GET /.well-known/registry.json" do
    test "advertises the swift ecosystem and derives its login path", %{conn: conn} do
      stub(Tuist.Registry, :url, fn -> "https://registry.tuist.dev/api/registry/swift" end)

      conn = get(conn, "/.well-known/registry.json")

      assert json_response(conn, 200) == %{
               "ecosystems" => %{
                 "swift" => %{
                   "url" => "https://registry.tuist.dev/api/registry/swift",
                   "loginAPIPath" => "/api/registry/swift/login"
                 }
               }
             }
    end

    test "serves JSON to clients that send an application/json Accept header", %{conn: conn} do
      stub(Tuist.Registry, :url, fn -> "https://registry.tuist.dev/swift" end)

      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> get("/.well-known/registry.json")

      assert json_response(conn, 200) == %{
               "ecosystems" => %{
                 "swift" => %{
                   "url" => "https://registry.tuist.dev/swift",
                   "loginAPIPath" => "/swift/login"
                 }
               }
             }
    end

    test "404s when the deployment exposes no registry", %{conn: conn} do
      stub(Tuist.Registry, :url, fn -> nil end)

      conn = get(conn, "/.well-known/registry.json")

      assert response(conn, 404) == ""
    end
  end

  describe "GET /.well-known/once" do
    test "advertises the events.<host> gRPC endpoint by default", %{conn: conn} do
      stub(System, :get_env, fn
        "TUIST_ONCE_EVENTS_ENDPOINTS" -> nil
        name -> System.get_env(name)
      end)

      conn = get(conn, "/.well-known/once")

      response = json_response(conn, 200)
      assert %{"events" => [url]} = response
      assert url =~ ~r/^grpcs?:\/\/events[.-]/
      refute Map.has_key?(response, "live_url_template")
    end

    test "returns the endpoints named by TUIST_ONCE_EVENTS_ENDPOINTS when configured", %{conn: conn} do
      stub(System, :get_env, fn
        "TUIST_ONCE_EVENTS_ENDPOINTS" -> "grpcs://ingest-eu.tuist.dev, grpcs://ingest-us.tuist.dev"
        name -> System.get_env(name)
      end)

      conn = get(conn, "/.well-known/once")

      assert %{
               "events" => [
                 "grpcs://ingest-eu.tuist.dev",
                 "grpcs://ingest-us.tuist.dev"
               ]
             } = json_response(conn, 200)
    end

    # Managed envs (staging, canary) run on subdomains like
    # `staging.tuist.dev`, where the string-prefix default would advertise
    # a hostname that doesn't line up with the real ingress at
    # `events-staging.tuist.dev` (dash, not dot). Those deployments MUST
    # set `TUIST_ONCE_EVENTS_ENDPOINTS` explicitly from Helm; this test
    # pins the contract that the override wins on a sub-prefix origin
    # without freezing the exact shape of the (apex-only) default, so a
    # future controller improvement that natively advertises
    # `events-<env>.<apex>` can land without breaking the test.
    test "override wins on sub-prefix hosts", %{conn: conn} do
      stub(System, :get_env, fn
        "TUIST_ONCE_EVENTS_ENDPOINTS" -> nil
        name -> System.get_env(name)
      end)

      conn_without_override =
        conn
        |> put_req_header("x-forwarded-proto", "https")
        |> put_req_header("x-forwarded-host", "staging.tuist.dev")
        |> get("/.well-known/once")

      assert %{"events" => [default_url]} = json_response(conn_without_override, 200)
      # Default must at least carry the `events` subdomain prefix (dot or
      # dash); exact shape intentionally unpinned so a future native
      # sub-prefix fix doesn't need a test rewrite.
      assert default_url =~ ~r/^grpcs?:\/\/events[.-]/

      stub(System, :get_env, fn
        "TUIST_ONCE_EVENTS_ENDPOINTS" -> "grpcs://events-staging.tuist.dev"
        name -> System.get_env(name)
      end)

      conn_with_override =
        conn
        |> put_req_header("x-forwarded-proto", "https")
        |> put_req_header("x-forwarded-host", "staging.tuist.dev")
        |> get("/.well-known/once")

      assert %{"events" => ["grpcs://events-staging.tuist.dev"]} =
               json_response(conn_with_override, 200)
    end
  end

  describe "GET /.well-known/struo" do
    test "advertises the same event service as legacy Once discovery", %{conn: conn} do
      stub(System, :get_env, fn
        "TUIST_ONCE_EVENTS_ENDPOINTS" -> "grpcs://ingest-eu.tuist.dev, grpcs://ingest-us.tuist.dev"
        name -> System.get_env(name)
      end)

      expected = %{"events" => ["grpcs://ingest-eu.tuist.dev", "grpcs://ingest-us.tuist.dev"]}

      for path <- ["/.well-known/struo", "/.well-known/once"] do
        response = conn |> put_req_header("accept", "application/json") |> get(path)
        assert json_response(response, 200) == expected
      end
    end
  end

  describe "GET /.well-known/mcp/server-card.json" do
    test "returns the MCP server card", %{conn: conn} do
      conn = get(conn, "/.well-known/mcp/server-card.json")

      response = json_response(conn, 200)
      server = Server.server()

      assert get_resp_header(conn, "content-type") == ["application/json; charset=utf-8"]
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
      assert get_resp_header(conn, "cache-control") == ["public, max-age=3600"]
      refute Map.has_key?(response, "$schema")
      assert response["version"] == "1.0"
      assert response["protocolVersion"] == "2026-07-28"
      assert response["serverInfo"]["name"] == server.name
      assert response["serverInfo"]["version"] == server.version
      assert response["serverInfo"]["version"] == "1.101.0"
      assert response["serverInfo"]["title"] == "Tuist"
      assert response["transport"]["type"] == "streamable-http"
      assert response["transport"]["endpoint"] == "/mcp"
      assert response["capabilities"]["tools"] == %{}
      assert response["capabilities"]["prompts"] == %{}

      assert response["authentication"] == %{
               "required" => true,
               "schemes" => ["bearer", "oauth2"]
             }

      assert response["instructions"] == server.instructions

      assert response["instructions"] =~
               "This server uses OAuth 2.0 with dynamic client registration; the client completes the standard browser authorization flow."

      refute response["instructions"] =~ "auth_md"
      refute response["instructions"] =~ "agent_auth.skill"
      assert response["tools"] == ["dynamic"]
      assert response["prompts"] == ["dynamic"]
    end
  end

  describe "GET /en/docs/context7.json" do
    test "serves the Context7 ownership file instead of a docs page on Tuist-hosted deployments", %{conn: conn} do
      expect(Environment, :tuist_hosted?, fn -> true end)

      conn = get(conn, "/en/docs/context7.json")

      assert json_response(conn, 200) == %{
               "url" => "https://context7.com/websites/tuist_dev_en",
               "public_key" => "pk_j1C6JsIPmcYwdZliFNUp7"
             }
    end

    test "returns not found for on-premise deployments", %{conn: conn} do
      expect(Environment, :tuist_hosted?, fn -> false end)

      conn = get(conn, "/en/docs/context7.json")

      assert response(conn, 404) == ""
    end
  end

  describe "GET /.well-known/openai-apps-challenge" do
    test "returns the OpenAI Apps challenge token for Tuist-hosted deployments", %{conn: conn} do
      expect(Environment, :tuist_hosted?, fn -> true end)

      conn = get(conn, "/.well-known/openai-apps-challenge")

      assert response(conn, 200) == "YoBqoSMoA-RuEX8RMuCKrLnPCXDYUsYtKg-yjFBHmDQ"
      assert get_resp_header(conn, "content-type") == ["text/plain; charset=utf-8"]
    end

    test "returns the OpenAI Apps challenge token when the Accept header is text/plain", %{conn: conn} do
      expect(Environment, :tuist_hosted?, fn -> true end)

      conn =
        conn
        |> put_req_header("accept", "text/plain")
        |> get("/.well-known/openai-apps-challenge")

      assert response(conn, 200) == "YoBqoSMoA-RuEX8RMuCKrLnPCXDYUsYtKg-yjFBHmDQ"
      assert get_resp_header(conn, "content-type") == ["text/plain; charset=utf-8"]
    end

    test "returns not found for on-premise deployments", %{conn: conn} do
      expect(Environment, :tuist_hosted?, fn -> false end)

      conn = get(conn, "/.well-known/openai-apps-challenge")

      assert response(conn, 404) == ""
    end
  end

  describe "GET /.well-known/oauth-authorization-server" do
    test "returns OAuth authorization server metadata", %{conn: conn} do
      conn = get(conn, "/.well-known/oauth-authorization-server")

      response = json_response(conn, 200)

      assert response["issuer"] == "http://www.example.com"
      assert response["authorization_endpoint"] == "http://www.example.com/oauth2/authorize"
      assert response["token_endpoint"] == "http://www.example.com/oauth2/token"
      assert response["revocation_endpoint"] == "http://www.example.com/oauth2/revoke"
      assert response["jwks_uri"] == "http://www.example.com/.well-known/jwks.json"
      assert response["introspection_endpoint"] == "http://www.example.com/oauth2/introspect"
      assert response["registration_endpoint"] == "http://www.example.com/oauth2/register"
      assert response["scopes_supported"] == ["mcp"]

      assert response["agent_auth"] == %{
               "skill" => "http://www.example.com/auth.md",
               "identity_endpoint" => "http://www.example.com/agent/identity",
               "claim_endpoint" => "http://www.example.com/agent/identity/claim",
               "events_endpoint" => "http://www.example.com/agent/event/notify",
               "identity_types_supported" => ["anonymous", "identity_assertion", "service_auth"],
               "identity_assertion" => %{
                 "assertion_types_supported" => ["urn:ietf:params:oauth:token-type:id-jag"]
               },
               "events_supported" => ["https://schemas.workos.com/events/agent/auth/identity/assertion/revoked"],
               "compatibility" => %{
                 "legacy_registration_endpoint" => "http://www.example.com/agent/auth",
                 "legacy_claim_endpoint" => "http://www.example.com/agent/auth/claim"
               }
             }
    end

    test "keeps the configured canonical origin behind a forwarding proxy", %{conn: conn} do
      conn =
        conn
        |> put_req_header("x-forwarded-proto", "https")
        |> put_req_header("x-forwarded-host", "self-hosted.example.com")
        |> put_req_header("x-forwarded-port", "443")
        |> get("/.well-known/oauth-authorization-server")

      response = json_response(conn, 200)

      assert response["issuer"] == "http://www.example.com"
      assert response["authorization_endpoint"] == "http://www.example.com/oauth2/authorize"
      assert response["token_endpoint"] == "http://www.example.com/oauth2/token"
      assert response["introspection_endpoint"] == "http://www.example.com/oauth2/introspect"
      assert response["registration_endpoint"] == "http://www.example.com/oauth2/register"
      assert response["agent_auth"]["skill"] == "http://www.example.com/auth.md"
      assert response["agent_auth"]["identity_endpoint"] == "http://www.example.com/agent/identity"
      assert response["agent_auth"]["claim_endpoint"] == "http://www.example.com/agent/identity/claim"
      assert response["agent_auth"]["events_endpoint"] == "http://www.example.com/agent/event/notify"
    end
  end

  describe "GET /.well-known/oauth-protected-resource" do
    test "returns host-level protected resource metadata", %{conn: conn} do
      conn = get(conn, "/.well-known/oauth-protected-resource")

      response = json_response(conn, 200)

      assert response["resource"] == "http://www.example.com"
      assert response["resource_name"] == "Tuist"
      assert response["authorization_servers"] == ["http://www.example.com"]
      assert response["bearer_methods_supported"] == ["header"]
      assert response["scopes_supported"] == ["mcp"]
      assert response["agent_auth"]["skill"] == "http://www.example.com/auth.md"
      assert response["agent_auth"]["identity_endpoint"] == "http://www.example.com/agent/identity"

      assert response["agent_auth"]["identity_assertion"]["assertion_types_supported"] == [
               "urn:ietf:params:oauth:token-type:id-jag"
             ]

      assert response["resource_documentation"] ==
               "http://www.example.com/en/docs/guides/features/agentic-coding/mcp"
    end
  end

  describe "GET /.well-known/oauth-protected-resource/mcp" do
    test "returns MCP protected resource metadata", %{conn: conn} do
      conn = get(conn, "/.well-known/oauth-protected-resource/mcp")

      response = json_response(conn, 200)

      assert response["resource"] == "http://www.example.com/mcp"
      assert response["resource_name"] == "Tuist MCP"
      assert response["authorization_servers"] == ["http://www.example.com"]
      assert response["bearer_methods_supported"] == ["header"]
      assert response["scopes_supported"] == ["mcp"]
      assert response["agent_auth"]["claim_endpoint"] == "http://www.example.com/agent/identity/claim"

      assert response["resource_documentation"] ==
               "http://www.example.com/en/docs/guides/features/agentic-coding/mcp"
    end

    test "keeps the configured canonical resource when reached through an alias", %{conn: conn} do
      conn =
        conn
        |> Map.put(:host, "custom.tuist.dev")
        |> Map.put(:port, 8443)
        |> get("/.well-known/oauth-protected-resource/mcp")

      response = json_response(conn, 200)

      assert response["resource"] == "http://www.example.com/mcp"
      assert response["resource_name"] == "Tuist MCP"
      assert response["authorization_servers"] == ["http://www.example.com"]
    end

    test "returns not found for unsupported protected resources", %{conn: conn} do
      conn = get(conn, "/.well-known/oauth-protected-resource/api")

      assert json_response(conn, 404) == %{"error" => "not_found"}
    end
  end

  describe "GET /.well-known/apple-app-site-association" do
    test "returns the apple app site association JSON", %{conn: conn} do
      conn = get(conn, "/.well-known/apple-app-site-association")

      assert json_response(conn, 200) == %{
               "applinks" => %{
                 "apps" => [],
                 "details" => [
                   %{
                     "appID" => "U6LC622NKF.dev.tuist.app",
                     "paths" => ["NOT /*/*/previews/latest", "NOT /*/*/previews/*/*", "/*/*/previews/*"]
                   }
                 ]
               }
             }

      assert get_resp_header(conn, "content-type") == ["application/json; charset=utf-8"]
    end

    test "shared mobile canonical URLs use the existing preview web route" do
      fixtures =
        __DIR__
        |> Path.join("../../../../app/Fixtures/Navigation/routes.json")
        |> File.read!()
        |> JSON.decode!()

      for fixture <- fixtures["previews"] do
        canonical = URI.parse(fixture["canonical"])
        base_path = fixture["server"] |> URI.parse() |> Map.fetch!(:path) |> then(&String.trim_trailing(&1 || "", "/"))
        path = String.replace_prefix(canonical.path, base_path, "")
        account = fixture["account"]
        project = fixture["project"]
        id = fixture["id"]

        assert path == ~p"/#{account}/#{project}/previews/#{id}"
        route = Phoenix.Router.route_info(TuistWeb.Router, "GET", path, canonical.host)
        assert route.plug == Phoenix.LiveView.Plug
        decoded_params = Map.new(route.path_params, fn {key, value} -> {key, URI.decode(value)} end)
        assert decoded_params == %{"account_handle" => account, "project_handle" => project, "id" => id}
      end
    end
  end

  describe "GET /.well-known/assetlinks.json" do
    test "returns Android asset links with release fingerprint", %{conn: conn} do
      conn = get(conn, "/.well-known/assetlinks.json")

      response = json_response(conn, 200)

      assert [link] = response
      assert link["relation"] == ["delegate_permission/common.handle_all_urls"]
      assert link["target"]["namespace"] == "android_app"
      assert link["target"]["package_name"] == "dev.tuist.app"
      assert is_list(link["target"]["sha256_cert_fingerprints"])

      assert "D9:94:6C:7F:C9:CA:86:91:38:26:7C:21:BC:C9:92:10:91:DB:A7:31:C5:AE:8E:05:30:89:5B:11:94:CF:E2:2D" in link[
               "target"
             ]["sha256_cert_fingerprints"]
    end
  end

  describe "GET /.well-known/sso-client-jwks.json and /.well-known/sso-client-certificates/:kid" do
    test "publishes every SSO signing key and serves each key's certificate", %{conn: conn} do
      signing_key = X509.PrivateKey.new_rsa(2048)
      next_key = X509.PrivateKey.new_rsa(2048)

      stub(Environment, :sso_client_assertion_private_keys, fn ->
        X509.PrivateKey.to_pem(signing_key) <> X509.PrivateKey.to_pem(next_key)
      end)

      %{"keys" => [signing_jwk, next_jwk]} = conn |> get("/.well-known/sso-client-jwks.json") |> json_response(200)

      assert Enum.all?([signing_jwk, next_jwk], &(not Map.has_key?(&1, "d")))

      certificate_conn = get(conn, "/.well-known/sso-client-certificates/#{next_jwk["kid"]}.pem")

      assert response(certificate_conn, 200) =~ "-----BEGIN CERTIFICATE-----"

      assert get_resp_header(certificate_conn, "content-disposition") == [
               ~s(attachment; filename="tuist-sso-client-#{String.slice(next_jwk["kid"], 0, 8)}.pem")
             ]

      certificate = X509.Certificate.from_pem!(certificate_conn.resp_body)
      assert X509.Certificate.public_key(certificate) == X509.PublicKey.derive(next_key)
    end

    test "returns not found for an unpublished key", %{conn: conn} do
      stub(Environment, :sso_client_assertion_private_keys, fn -> nil end)

      assert conn |> get("/.well-known/sso-client-jwks.json") |> json_response(200) == %{"keys" => []}
      assert conn |> get("/.well-known/sso-client-certificates/unknown.pem") |> json_response(404)
    end
  end
end
