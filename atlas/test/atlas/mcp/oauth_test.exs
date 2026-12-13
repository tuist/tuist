defmodule Atlas.MCP.OAuthTest do
  use Atlas.DataCase, async: true
  use Mimic

  alias Atlas.Audit
  alias Atlas.Audit.Activity
  alias Atlas.MCP
  alias Atlas.MCP.OAuth
  alias Atlas.MCP.OAuthSession
  alias Atlas.MCP.Proxy.Config
  alias Atlas.MCP.Proxy.Server
  alias Atlas.Repo
  alias Atlas.Users.User

  setup :verify_on_exit!

  setup do
    user =
      %User{}
      |> User.changeset(%{email: "mcp-oauth-#{System.unique_integer()}@example.com", name: "MCP OAuth"})
      |> Repo.insert!()

    server = %Server{
      name: "grafana",
      url: "https://mcp.grafana.example/mcp",
      auth_type: :oauth2,
      token_url: "https://grafana.example/oauth/token",
      client_id: "atlas",
      client_secret: "secret"
    }

    {:ok, user: user, server: server}
  end

  test "records an authorization without storing bearer credentials in the audit trail", %{user: user, server: server} do
    assert {:ok, session} =
             MCP.upsert_oauth_session(user, server, %{
               access_token: "access-token",
               refresh_token: "refresh-token",
               expires_at: ~U[2026-08-24 12:00:00Z],
               scopes: ["dashboards:read"]
             })

    activity = Repo.get_by!(Activity, action: "mcp_oauth_session.authorized", target_id: session.id)
    assert activity.actor_id == user.id
    assert activity.metadata["server_name"] == "grafana"
    refute Map.has_key?(activity.metadata, "access_token")
    refute Map.has_key?(activity.metadata, "refresh_token")
  end

  test "returns a valid access token without refreshing", %{user: user, server: server} do
    insert_session!(user, server, %{
      access_token: "valid-token",
      refresh_token: "refresh-token",
      expires_at: DateTime.utc_now() |> DateTime.add(600, :second) |> DateTime.truncate(:second)
    })

    assert {:ok, "valid-token"} = MCP.access_token_for(user, server)
  end

  test "refreshes an expired session and stores the new token", %{user: user, server: server} do
    insert_session!(user, server, %{
      access_token: "expired-token",
      refresh_token: "refresh-token",
      expires_at: DateTime.utc_now() |> DateTime.add(-60, :second) |> DateTime.truncate(:second)
    })

    expect(Req, :post, fn %Req.Request{} = request ->
      assert URI.to_string(request.url) == "https://grafana.example/oauth/token"
      assert request.options.form["grant_type"] == "refresh_token"
      assert request.options.form["refresh_token"] == "refresh-token"
      assert request.options.form["client_id"] == "atlas"
      assert request.options.form["client_secret"] == "secret"

      {:ok,
       %Req.Response{
         status: 200,
         body: %{
           "access_token" => "fresh-token",
           "refresh_token" => "fresh-refresh-token",
           "expires_in" => 3600,
           "scope" => "dashboards:read"
         }
       }}
    end)

    assert {:ok, "fresh-token"} = MCP.access_token_for(user, server)

    session = MCP.get_oauth_session(user, "grafana")
    assert session.access_token == "fresh-token"
    assert session.refresh_token == "fresh-refresh-token"
    assert session.scopes == ["dashboards:read"]

    activity = Repo.get_by!(Activity, action: "mcp_oauth_session.refreshed", target_id: session.id)
    refute Map.has_key?(activity.metadata, "access_token")
    refute Map.has_key?(activity.metadata, "refresh_token")
  end

  test "marks refresh failures as needing authorization", %{user: user, server: server} do
    insert_session!(user, server, %{
      access_token: "expired-token",
      refresh_token: "refresh-token",
      expires_at: DateTime.utc_now() |> DateTime.add(-60, :second) |> DateTime.truncate(:second)
    })

    expect(Req, :post, fn %Req.Request{} ->
      {:ok, %Req.Response{status: 401, body: %{"error" => "invalid_grant"}}}
    end)

    assert {:error, {:refresh_failed, {:http, 401, %{"error" => "invalid_grant"}}}} =
             Audit.with_context(%{actor: user, interface: "mcp"}, fn ->
               MCP.access_token_for(user, server)
             end)

    session = MCP.get_oauth_session(user, "grafana")
    assert session.status == "needs_authorization"
    assert session.access_token == nil
    assert session.last_error =~ "invalid_grant"

    activity = Repo.get_by!(Activity, action: "mcp_oauth_session.authorization_required", target_id: session.id)
    assert activity.interface == "mcp"
    assert activity.actor_id == user.id
  end

  test "transient token refresh failures preserve the connection and can recover without reauthorization", %{
    user: user,
    server: server
  } do
    session =
      insert_session!(user, server, %{
        access_token: "expired-token",
        refresh_token: "refresh-token",
        expires_at: DateTime.utc_now() |> DateTime.add(-60, :second) |> DateTime.truncate(:second)
      })

    for failure <- [
          {:ok, %Req.Response{status: 429, body: "rate limited"}},
          {:ok, %Req.Response{status: 503, body: "unavailable"}},
          {:error, %Req.TransportError{reason: :timeout}}
        ] do
      expect(Req, :post, fn _ -> failure end)
      assert {:error, :refresh_unavailable} = MCP.access_token_for(user, server)
      persisted = Repo.get!(OAuthSession, session.id)
      assert persisted.status == "authorized"
      assert persisted.refresh_token == "refresh-token"
      assert persisted.access_token == "expired-token"
      refute Repo.get_by(Activity, action: "mcp_oauth_session.authorization_required", target_id: session.id)
    end

    expect(Req, :post, fn request ->
      assert request.options.form["refresh_token"] == "refresh-token"
      {:ok, %Req.Response{status: 200, body: %{"access_token" => "recovered", "expires_in" => 3600}}}
    end)

    assert {:ok, "recovered"} = MCP.access_token_for(user, server)
  end

  test "uses a shared OAuth session for other users when configured", %{user: owner, server: server} do
    other_user = insert_user!("mcp-shared-other@example.com")
    server = %{server | shared_oauth: true}

    insert_session!(owner, server, %{
      access_token: "shared-token",
      refresh_token: "refresh-token",
      expires_at: DateTime.utc_now() |> DateTime.add(600, :second) |> DateTime.truncate(:second)
    })

    assert {:ok, "shared-token"} = MCP.access_token_for(other_user, server)
  end

  test "does not expose shared OAuth sessions without an authenticated user", %{user: owner, server: server} do
    server = %{server | shared_oauth: true}

    insert_session!(owner, server, %{
      access_token: "shared-token",
      refresh_token: "refresh-token",
      expires_at: DateTime.utc_now() |> DateTime.add(600, :second) |> DateTime.truncate(:second)
    })

    assert {:error, :unsupported_auth_type} = MCP.access_token_for(nil, server)
  end

  test "uses the configured shared OAuth user when present", %{user: owner, server: server} do
    other_user = insert_user!("mcp-configured-shared-other@example.com")
    server = %{server | shared_oauth: true, shared_oauth_user_email: owner.email}

    insert_session!(owner, server, %{
      access_token: "owner-token",
      refresh_token: "refresh-token",
      expires_at: DateTime.utc_now() |> DateTime.add(600, :second) |> DateTime.truncate(:second)
    })

    insert_session!(other_user, server, %{
      access_token: "other-token",
      refresh_token: "refresh-token",
      expires_at: DateTime.utc_now() |> DateTime.add(600, :second) |> DateTime.truncate(:second)
    })

    assert {:ok, "owner-token"} = MCP.access_token_for(other_user, server)
  end

  test "does not fall back to another shared session when the configured shared OAuth user is missing", %{
    user: owner,
    server: server
  } do
    other_user = insert_user!("mcp-missing-shared-other@example.com")
    server = %{server | shared_oauth: true, shared_oauth_user_email: "missing@example.com"}

    insert_session!(owner, server, %{
      access_token: "owner-token",
      refresh_token: "refresh-token",
      expires_at: DateTime.utc_now() |> DateTime.add(600, :second) |> DateTime.truncate(:second)
    })

    assert {:error, :authorization_required} = MCP.access_token_for(other_user, server)
  end

  test "refreshes expiring OAuth sessions through a row lock", %{user: user, server: server} do
    insert_session!(user, server, %{
      access_token: "expiring-token",
      refresh_token: "refresh-token",
      expires_at: DateTime.utc_now() |> DateTime.add(300, :second) |> DateTime.truncate(:second)
    })

    stub(Config, :get, fn ->
      [servers: [server]]
    end)

    expect(Req, :post, fn %Req.Request{} = request ->
      assert URI.to_string(request.url) == "https://grafana.example/oauth/token"
      assert request.options.form["grant_type"] == "refresh_token"

      {:ok,
       %Req.Response{
         status: 200,
         body: %{
           "access_token" => "proactive-token",
           "refresh_token" => "proactive-refresh-token",
           "expires_in" => 3600
         }
       }}
    end)

    assert {:ok, %{refreshed: 1, skipped: 0, failed: 0}} = MCP.refresh_expiring_oauth_sessions()

    session = MCP.get_oauth_session(user, "grafana")
    assert session.access_token == "proactive-token"
    assert session.refresh_token == "proactive-refresh-token"

    activity = Repo.get_by!(Activity, action: "mcp_oauth_session.refreshed", target_id: session.id)
    assert activity.interface == "worker"
  end

  test "does not refresh sessions outside the proactive window", %{user: user, server: server} do
    insert_session!(user, server, %{
      access_token: "valid-token",
      refresh_token: "refresh-token",
      expires_at: DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second)
    })

    stub(Config, :get, fn ->
      [servers: [server]]
    end)

    reject(&Req.post/1)

    assert {:ok, %{refreshed: 0, skipped: 0, failed: 0}} = MCP.refresh_expiring_oauth_sessions()
    assert MCP.get_oauth_session(user, "grafana").access_token == "valid-token"
  end

  test "registers a dynamic client when no static client is configured", %{user: user} do
    server = %Server{
      name: "grafana",
      url: "https://mcp.grafana.example/mcp",
      auth_type: :oauth2,
      authorization_url: "https://grafana.example/oauth/authorize",
      token_url: "https://grafana.example/oauth/token",
      registration_url: "https://grafana.example/oauth/register",
      scopes: ["grafana:read", "grafana:write"]
    }

    expect(Req, :post, fn %Req.Request{} = request ->
      assert URI.to_string(request.url) == "https://grafana.example/oauth/register"
      assert request.options.json["client_name"] == "Atlas grafana"
      assert request.options.json["redirect_uris"] == ["http://localhost:3030/mcps/grafana/callback"]
      assert request.options.json["grant_types"] == ["authorization_code", "refresh_token"]
      assert request.options.json["token_endpoint_auth_method"] == "none"

      {:ok, %Req.Response{status: 201, body: %{"client_id" => "dynamic-client"}}}
    end)

    assert {:ok, url} =
             OAuth.authorization_url(
               server,
               user,
               "http://localhost:3030/mcps/grafana/callback",
               "/admin/mcps"
             )

    params = url |> URI.parse() |> then(&URI.decode_query(&1.query))

    assert String.starts_with?(url, "https://grafana.example/oauth/authorize?")
    assert params["client_id"] == "dynamic-client"
    assert params["redirect_uri"] == "http://localhost:3030/mcps/grafana/callback"
    assert params["scope"] == "grafana:read grafana:write"
  end

  test "registers a dynamic client whose JSON response is labelled text/plain", %{user: user} do
    server = %Server{
      name: "ovh-servers",
      url: "https://mcp.us.ovhcloud.example/mcp/v1_dedicated_server",
      auth_type: :oauth2,
      authorization_url: "https://mcp.us.ovhcloud.example/oauth-proxy/authorization",
      token_url: "https://mcp.us.ovhcloud.example/oauth-proxy/token",
      registration_url: "https://mcp.us.ovhcloud.example/oauth-proxy/register",
      scopes: ["all"]
    }

    expect(Req, :post, fn %Req.Request{} ->
      {:ok,
       %Req.Response{
         status: 201,
         headers: %{"content-type" => ["text/plain; charset=utf-8"]},
         body: ~s({"client_id":"ovh-client","client_secret":"ovh-secret"})
       }}
    end)

    assert {:ok, url} =
             OAuth.authorization_url(server, user, "http://localhost:3030/mcps/ovh-servers/callback", "/admin/mcps")

    params = url |> URI.parse() |> then(&URI.decode_query(&1.query))
    assert params["client_id"] == "ovh-client"
  end

  describe "max_scopes" do
    setup do
      stub(Config, :get, fn ->
        [
          servers: [
            %{
              name: "cloudflare",
              url: "https://cf.example/mcp",
              auth_type: "oauth2",
              authorization_url: "https://cf.example/authorize",
              token_url: "https://cf.example/token",
              client_id: "atlas",
              scopes: ["user:read", "analytics.read"],
              max_scopes: ["user:read", "account:read", "analytics.read"]
            }
          ]
        ]
      end)

      {:ok, server} = MCP.get_server("cloudflare")
      {:ok, server: server}
    end

    test "connects when every granted scope is allowed", %{user: user} do
      expect_token_response(%{"scope" => "user:read analytics.read"})

      assert {:ok, session, "/admin/mcps"} = callback(user)
      assert session.scopes == ["user:read", "analytics.read"]
    end

    # The consent page can grant more than Atlas asked for; a write scope must
    # never reach storage, where the proxy would use it.
    test "refuses a grant holding a scope outside the list and stores nothing", %{user: user} do
      expect_token_response(%{"scope" => "user:read analytics.read zone.write"})

      assert {:error, {:scope_exceeded, ["zone.write"]}} = callback(user)
      assert MCP.get_oauth_session(user, "cloudflare") == nil
    end

    test "refuses a grant that does not report its scopes", %{user: user} do
      expect_token_response(%{})

      assert {:error, :scope_not_reported} = callback(user)
      assert MCP.get_oauth_session(user, "cloudflare") == nil
    end

    test "a refresh that comes back wider needs authorization again", %{user: user, server: server} do
      insert_session!(user, server, %{
        access_token: "expired-token",
        refresh_token: "refresh-token",
        scopes: ["user:read"],
        expires_at: DateTime.utc_now() |> DateTime.add(-60, :second) |> DateTime.truncate(:second)
      })

      expect_token_response(%{"scope" => "user:read zone-waf.write"})

      assert {:error, {:refresh_failed, {:scope_exceeded, ["zone-waf.write"]}}} = MCP.access_token_for(user, server)

      session = MCP.get_oauth_session(user, "cloudflare")
      assert session.status == "needs_authorization"
      assert session.access_token == nil
    end
  end

  # A grant that can rewrite or roll every account API token must not outlive
  # the hour its access token lasts: Atlas keeps no refresh token for it, so the
  # refresh worker cannot keep it alive and a copy of the database cannot either.
  describe "discard_refresh_token" do
    setup do
      stub(Config, :get, fn ->
        [
          servers: [
            %{
              name: "cloudflare",
              url: "https://cf.example/mcp",
              auth_type: "oauth2",
              authorization_url: "https://cf.example/authorize",
              token_url: "https://cf.example/token",
              client_id: "atlas",
              scopes: ["user:read", "offline_access", "account-api-tokens.write"],
              max_scopes: ["user:read", "offline_access", "account-api-tokens.write"],
              revocation_url: "https://cf.example/revoke",
              discard_refresh_token: true
            }
          ]
        ]
      end)

      {:ok, server} = MCP.get_server("cloudflare")
      {:ok, server: server}
    end

    test "keeps the access token and discards the refresh token", %{user: user, server: server} do
      expect_token_response(%{"scope" => "user:read offline_access account-api-tokens.write"})

      assert {:ok, session, "/admin/mcps"} = callback(user)
      assert session.access_token == "cf-token"
      assert MCP.get_oauth_session(user, "cloudflare").refresh_token == nil

      # The refresh worker has nothing to keep alive.
      assert {:ok, %{refreshed: 0, failed: 0}} = MCP.refresh_expiring_oauth_sessions(threshold_seconds: 7200)

      # Once the hour is up the person connects again.
      Repo.update!(Ecto.Changeset.change(session, expires_at: DateTime.add(session.expires_at, -7200, :second)))
      assert {:error, :authorization_required} = MCP.access_token_for(user, server)
    end

    # Sessions connected before the option kept their refresh token. Neither
    # refresh path may use it: they revoke it and require a new connection.
    test "the refresh worker never refreshes a session stored before the option", %{user: user, server: server} do
      legacy_session!(user, server, 300)
      expect_revocations()

      assert {:ok, %{refreshed: 0}} = MCP.refresh_expiring_oauth_sessions()
      assert_ended_at_cloudflare()
      assert_needs_authorization(user)
    end

    test "an expired session stored before the option is not refreshed on use", %{user: user, server: server} do
      legacy_session!(user, server, -60)
      expect_revocations()

      assert {:error, :authorization_required} = MCP.access_token_for(user, server)
      assert_ended_at_cloudflare()
      assert_needs_authorization(user)
    end

    test "the one-off cleanup revokes and deletes only sessions holding a refresh token", %{user: user, server: server} do
      legacy_session!(user, server, 3600)
      other = insert_user!("mcp-oauth-#{System.unique_integer()}@example.com")
      insert_session!(other, server, %{access_token: "current-access", expires_at: ~U[2099-01-01 00:00:00Z]})
      expect_revocations()

      assert %{ended: 1, revoked: 1} = MCP.end_discarded_refresh_sessions()
      assert_ended_at_cloudflare()
      assert MCP.get_oauth_session(user, "cloudflare") == nil
      assert MCP.get_oauth_session(other, "cloudflare").access_token == "current-access"
      assert Repo.get_by(Activity, action: "mcp_oauth_session.ended", target_label: "cloudflare").metadata["revoked"]
    end
  end

  defp legacy_session!(user, server, expires_in) do
    insert_session!(user, server, %{
      access_token: "legacy-access",
      refresh_token: "legacy-refresh",
      scopes: ["user:read", "offline_access", "account-api-tokens.write"],
      expires_at: DateTime.utc_now() |> DateTime.add(expires_in, :second) |> DateTime.truncate(:second)
    })
  end

  # Only revocations reach Cloudflare: a refresh_token grant fails the test.
  defp expect_revocations do
    expect(Req, :post, 2, fn %Req.Request{} = request ->
      assert URI.to_string(request.url) == "https://cf.example/revoke"
      refute request.options.form["grant_type"]
      send(self(), {:revoked, request.options.form["token"], request.options.form["token_type_hint"]})
      {:ok, %Req.Response{status: 200, body: ""}}
    end)
  end

  defp assert_ended_at_cloudflare do
    assert_received {:revoked, "legacy-access", "access_token"}
    assert_received {:revoked, "legacy-refresh", "refresh_token"}
  end

  defp assert_needs_authorization(user) do
    session = MCP.get_oauth_session(user, "cloudflare")
    assert session.status == "needs_authorization"
    assert session.access_token == nil
    assert session.refresh_token == nil
  end

  defp expect_token_response(extra) do
    expect(Req, :post, fn %Req.Request{} = request ->
      assert URI.to_string(request.url) == "https://cf.example/token"

      {:ok,
       %Req.Response{
         status: 200,
         body: Map.merge(%{"access_token" => "cf-token", "refresh_token" => "cf-refresh", "expires_in" => 3600}, extra)
       }}
    end)
  end

  defp callback(user) do
    state =
      Phoenix.Token.sign(AtlasWeb.Endpoint, "mcp-oauth-state", %{
        "server" => "cloudflare",
        "user_id" => user.id,
        "code_verifier" => "verifier",
        "client_id" => "atlas",
        "client_secret" => nil,
        "return_to" => "/admin/mcps"
      })

    OAuth.handle_callback(
      user,
      "cloudflare",
      %{"state" => state, "code" => "code"},
      "http://localhost/mcps/cloudflare/callback"
    )
  end

  defp insert_session!(user, server, attrs) do
    defaults = %{
      status: "authorized",
      token_type: "Bearer",
      scopes: []
    }

    %OAuthSession{user_id: user.id, server_name: server.name}
    |> OAuthSession.changeset(Map.merge(defaults, attrs))
    |> Repo.insert!()
  end

  defp insert_user!(email) do
    %User{}
    |> User.changeset(%{email: email, name: "MCP OAuth"})
    |> Repo.insert!()
  end
end
