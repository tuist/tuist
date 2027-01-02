defmodule TuistWeb.Oauth.AuthorizationFlowTest do
  @moduledoc """
  End-to-end coverage of the OAuth grants MCP clients use against
  `/mcp`: dynamic registration, the authorization code exchange, and the
  refresh that keeps a client connected without another browser round trip.

  The refresh leg is the one worth guarding. Atlas ran the same Boruta
  setup and its refresh grant was broken from the day it shipped, unnoticed
  for four months, because the only OAuth test there stopped at the code
  exchange.
  """
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import Ecto.Query

  alias Boruta.Ecto.AccessTokens
  alias Boruta.Ecto.Admin
  alias Boruta.Ecto.Client
  alias Boruta.Ecto.Codes
  alias Boruta.Ecto.Token
  alias Plug.CSRFProtection.InvalidCSRFTokenError
  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Authentication
  alias Tuist.Authentication.PersonalGrant
  alias Tuist.Authentication.RefreshReplays
  alias Tuist.Environment
  alias Tuist.OAuth.Clients
  alias Tuist.OAuth.Introspection
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures

  @redirect_uri "https://claude.ai/api/mcp/auth_callback"
  # The RFC 7636 example pair: registered clients must use S256 PKCE.
  @code_verifier "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
  @code_challenge "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])
    %{conn: log_in_user(conn, user), user: user}
  end

  test "the same client ID negotiates per exchange and rolls back to linked tokens", %{conn: conn, user: user} do
    Repo.update!(Ecto.Changeset.change(user, email_verified_at: DateTime.utc_now(:second)))
    client = app_client()
    key = JOSE.JWK.generate_key({:okp, :Ed25519})
    stub(Environment, :personal_grant_public_key, fn -> JOSE.JWK.to_public(key) end)
    stub(Environment, :personal_grant_signing_key, fn -> key end)
    stub(Environment, :rotate_linked_grants?, fn -> true end)
    pair = exchange_code(client, app_code(conn, client), capable())
    assert {:ok, %{claims: %{"scopes" => ["mcp"]}}} = PersonalGrant.read(pair["access_token"])

    # A released CLI sharing the app's credentials must not see a rejection
    # or spend the grant before the app refreshes it on the proper route.
    assert %{"message" => "Update Tuist" <> _} =
             build_conn()
             |> put_req_header("content-type", "application/json")
             |> post("/api/auth/refresh_token", %{refresh_token: pair["refresh_token"]})
             |> json_response(426)

    for request <- [build_conn(), put_req_header(build_conn(), "x-tuist-identity", "user-v1,unknown")] do
      legacy = exchange_code(client, app_code(conn, client), request)
      assert {:ok, %{"type" => "account"}} = Tuist.Guardian.decode_and_verify(legacy["access_token"])
    end

    stub(Environment, :rotate_linked_grants?, fn -> false end)
    rollback = client |> refresh_conn(pair["refresh_token"], capable()) |> json_response(200)
    assert {:ok, %{"type" => "account", "scopes" => ["mcp"]}} = Tuist.Guardian.decode_and_verify(rollback["access_token"])
  end

  test "detachment before the refresh lock prevents a personal grant rotating back to a linked pair", %{
    conn: conn,
    user: user
  } do
    Repo.update!(Ecto.Changeset.change(user, email_verified_at: DateTime.utc_now(:second)))
    client = app_client()
    key = JOSE.JWK.generate_key({:okp, :Ed25519})
    stub(Environment, :personal_grant_public_key, fn -> JOSE.JWK.to_public(key) end)
    stub(Environment, :personal_grant_signing_key, fn -> key end)
    stub(Environment, :rotate_linked_grants?, fn -> true end)
    %{"refresh_token" => refresh} = exchange_code(client, app_code(conn, client), capable())
    assert {:ok, _} = PersonalGrant.read(refresh, "refresh_token")

    expect(Accounts, :issue_user_credential, fn linked, issue ->
      assert linked.account.id == user.account.id
      Repo.update!(Ecto.Changeset.change(user.account, user_id: nil))
      call_original(Accounts, :issue_user_credential, [linked, issue])
    end)

    assert %{"error" => "invalid_request"} = client |> refresh_conn(refresh) |> json_response(400)
    assert is_nil(Repo.get_by!(Token, refresh_token: refresh).refresh_token_revoked_at)
  end

  test "a legacy refresh crosses the reader rollout without losing its scope or requiring a new login", %{
    conn: conn,
    user: user
  } do
    Repo.update!(Ecto.Changeset.change(user, email_verified_at: DateTime.utc_now(:second)))
    client = app_client()
    %{"access_token" => old, "refresh_token" => refresh} = exchange_code(client, app_code(conn, client))
    assert {:ok, %{"type" => "account"} = original} = Tuist.Guardian.decode_and_verify(old)
    key = JOSE.JWK.generate_key({:okp, :Ed25519})
    stub(Environment, :personal_grant_public_key, fn -> JOSE.JWK.to_public(key) end)
    stub(Environment, :personal_grant_signing_key, fn -> key end)
    stub(Environment, :rotate_linked_grants?, fn -> true end)
    legacy = client |> refresh_conn(refresh) |> json_response(200)
    assert {:ok, %{"type" => "account"}} = Tuist.Guardian.decode_and_verify(legacy["access_token"])
    assert ^legacy = client |> refresh_conn(refresh, capable()) |> json_response(200)
    response = client |> refresh_conn(legacy["refresh_token"], capable()) |> json_response(200)
    assert %{"error" => "invalid_request"} = client |> refresh_conn(legacy["refresh_token"]) |> json_response(400)
    assert ^response = client |> refresh_conn(legacy["refresh_token"], capable()) |> json_response(200)
    assert {:ok, %{claims: claims}} = PersonalGrant.read(response["access_token"])
    assert claims["preferred_username"] == user.account.name
    assert claims["auth_time"] == (original["auth_time"] || original["iat"])
    assert claims["scopes"] == ["mcp"]
    assert {:ok, _} = Tuist.Guardian.decode_and_verify(old)
    Repo.update!(Ecto.Changeset.change(user.account, user_id: nil))
    assert {:ok, %{subject: %{account: nil}}} = PersonalGrant.read(response["access_token"])
    next = client |> refresh_conn(response["refresh_token"], capable()) |> json_response(200)
    assert {:ok, %{claims: rotated}} = PersonalGrant.read(next["access_token"])
    refute Map.has_key?(rotated, "preferred_username")
  end

  test "unlinked MCP clients exchange, refresh and retry without a Tuist identity header", %{conn: conn, user: user} do
    key = JOSE.JWK.generate_key({:okp, :Ed25519})
    stub(Environment, :personal_grant_public_key, fn -> JOSE.JWK.to_public(key) end)
    stub(Environment, :personal_grant_signing_key, fn -> key end)
    Repo.update!(Ecto.Changeset.change(user, email_verified_at: DateTime.truncate(DateTime.utc_now(), :second)))
    Repo.update!(Ecto.Changeset.change(user.account, user_id: nil))
    app = app_client()
    code = app_code(conn, app)
    assert %{"error" => "invalid_request"} = exchange_code(app, code, build_conn(), 400)
    %{"refresh_token" => app_refresh} = exchange_code(app, code, capable())
    assert %{"error" => "invalid_request"} = app |> refresh_conn(app_refresh) |> json_response(400)
    assert %{"access_token" => _} = app |> refresh_conn(app_refresh, capable()) |> json_response(200)

    client = register_client(conn)
    %{"access_token" => access, "refresh_token" => refresh} = exchange_code(client, authorize(conn, client))
    assert {:ok, %{subject: %{account: nil, scopes: ["mcp"]} = subject, claims: claims}} = PersonalGrant.read(access)
    assert claims["sub"] == to_string(user.id)

    assert %{active: true, principal_kind: "user", sub: id, cache_grants: grants} =
             info = Introspection.token_response(access)

    assert id == claims["sub"]
    refute Map.has_key?(info, :username)
    assert {:ok, cache, _} = Tuist.Cache.issue_cache_token(subject)
    assert %{active: true, sub: ^id, cache_grants: ^grants} = Introspection.token_response(cache)
    assert Tuist.Sandboxes.guest_actor(subject, access) == "personal grant of user #{id} through OAuth client #{client}"
    assert {:error, _} = Tuist.Guardian.decode_and_verify(access)
    assert {:error, _} = PersonalGrant.read(refresh)
    assert %{"error" => "invalid_grant"} = client |> refresh_conn(access) |> json_response(400)
    response = client |> refresh_conn(refresh) |> json_response(200)
    assert {:ok, %{claims: next}} = PersonalGrant.read(response["access_token"])
    assert next["auth_time"] == claims["auth_time"]
    stub(Environment, :personal_grant_signing_key, fn -> nil end)
    assert ^response = client |> refresh_conn(refresh) |> json_response(200)

    assert %{"error" => "temporarily_unavailable"} =
             client |> refresh_conn(response["refresh_token"]) |> json_response(503)

    stub(Environment, :personal_grant_signing_key, fn -> key end)
    assert %{"access_token" => _} = client |> refresh_conn(response["refresh_token"]) |> json_response(200)
  end

  test "registers a client, exchanges a code, and refreshes the token", %{conn: conn, user: user} do
    client_id = register_client(conn)
    code = authorize(conn, client_id)

    token_conn =
      post(build_conn(), ~p"/oauth2/token", %{
        "grant_type" => "authorization_code",
        "client_id" => client_id,
        "redirect_uri" => @redirect_uri,
        "code" => code,
        "code_verifier" => @code_verifier
      })

    assert %{"access_token" => access_token, "refresh_token" => refresh_token} =
             json_response(token_conn, 200)

    assert {:ok, claims} = Tuist.Guardian.decode_and_verify(access_token)
    assert claims["user_id"] == user.id
    assert claims["scopes"] == ["mcp"]

    refresh_conn =
      post(build_conn(), ~p"/oauth2/token", %{
        "grant_type" => "refresh_token",
        "client_id" => client_id,
        "refresh_token" => refresh_token
      })

    assert %{"access_token" => refreshed_access_token, "refresh_token" => refreshed_refresh_token} =
             json_response(refresh_conn, 200)

    assert refreshed_access_token != access_token
    assert refreshed_refresh_token != refresh_token

    # An in-flight request can still carry the previous access token after rotation.
    for bearer <- [access_token, refreshed_access_token] do
      assert %AuthenticatedAccount{scopes: ["mcp"], issued_by: issuer, account: account} =
               Authentication.authenticated_subject(bearer)

      assert issuer.id == user.id
      assert account.id == user.account.id
    end

    assert {:ok, refreshed_claims} = Tuist.Guardian.decode_and_verify(refreshed_access_token)
    assert refreshed_claims["user_id"] == user.id
    assert refreshed_claims["scopes"] == ["mcp"]

    # The refreshed token records the JWT it replaced. `previous_token` was
    # `varchar(255)` until it was widened to `text`, which a JWT overflows.
    assert %Token{previous_token: ^access_token} = Repo.get_by!(Token, value: refreshed_access_token)

    # The rotated refresh token has to be redeemable, otherwise a client gets
    # exactly one refresh out of a sign-in.
    assert %{"access_token" => third_access_token} =
             build_conn()
             |> post(~p"/oauth2/token", %{
               "grant_type" => "refresh_token",
               "client_id" => client_id,
               "refresh_token" => refreshed_refresh_token
             })
             |> json_response(200)

    refute third_access_token in [access_token, refreshed_access_token]
  end

  test "requires the sign-in the user's SSO-enforcing organization requires", %{conn: conn, user: user} do
    client_id = register_client(conn)
    organization = AccountsFixtures.organization_fixture()
    :ok = Accounts.add_user_to_organization(user, organization, role: :user)

    organization
    |> Ecto.Changeset.change(sso_enforced: true, sso_provider: :google, sso_organization_id: "oauthflow-example.com")
    |> Repo.update!()

    password_conn = get(conn, ~p"/oauth2/authorize", authorize_params(client_id))

    query = URI.encode_query(authorize_params(client_id))
    assert redirected_to(password_conn) == ~p"/users/auth/google?#{%{return_to: "/oauth2/authorize?#{query}"}}"
    assert "/oauth2/authorize?" <> _ = get_session(password_conn, :user_return_to)

    google_token =
      Accounts.generate_user_session_token(user, %{
        auth_method: :google,
        provider_organization_id: "oauthflow-example.com"
      })

    assert build_conn() |> init_test_session(%{}) |> put_session(:user_token, google_token) |> authorize(client_id)
  end

  describe "consent" do
    test "a GET shows the client and its redirect host without issuing a code", %{conn: conn} do
      client_id = register_client(conn)

      html = conn |> get(~p"/oauth2/authorize", authorize_params(client_id)) |> html_response(200)

      assert html =~ "Claude Code"
      assert html =~ "claude.ai"
      assert html =~ ~s(name="_csrf_token")
      refute Repo.exists?(from(token in Token, where: token.client_id == ^client_id and token.type == "code"))
    end

    test "a cross-site POST without the CSRF token can't approve", %{conn: conn} do
      client_id = register_client(conn)

      assert_raise InvalidCSRFTokenError, fn ->
        conn
        |> Plug.Conn.put_private(:plug_skip_csrf_protection, false)
        |> post(authorize_path(client_id), %{"consent" => "allow"})
      end

      refute Repo.exists?(from(token in Token, where: token.client_id == ^client_id and token.type == "code"))
    end

    test "declining redirects with access_denied and no code", %{conn: conn} do
      client_id = register_client(conn)

      query =
        conn
        |> post(authorize_path(client_id), %{"consent" => "deny"})
        |> redirected_to()
        |> URI.parse()
        |> Map.fetch!(:query)
        |> URI.decode_query()

      assert %{"error" => "access_denied", "state" => "claude-state"} = query
      refute Map.has_key?(query, "code")
    end

    test "a request without scopes is granted only the mcp preset", %{conn: conn} do
      client_id = register_client(conn)

      assert conn |> get(authorize_path(client_id, %{"scope" => ""})) |> html_response(200)

      %{"code" => code} =
        conn
        |> post(authorize_path(client_id, %{"scope" => ""}), %{"consent" => "allow"})
        |> redirected_to()
        |> URI.parse()
        |> Map.fetch!(:query)
        |> URI.decode_query()

      assert %{"access_token" => access_token} = exchange_code(client_id, code)
      assert {:ok, %{"scopes" => ["mcp"]}} = Tuist.Guardian.decode_and_verify(access_token)
    end
  end

  describe "registered client hardening" do
    test "registration accepts only HTTPS, loopback HTTP and app schemes, matched exactly" do
      for redirect_uri <- [
            "http://claude.ai/callback",
            "https://*.evil.example/callback",
            "file://host/callback",
            "https://claude.ai/callback#fragment"
          ] do
        assert %{"error" => "invalid_redirect_uri"} =
                 build_conn()
                 |> post(~p"/oauth2/register", registration_params(redirect_uri))
                 |> json_response(400)
      end

      for redirect_uri <- [
            "https://claude.ai/callback",
            "http://127.0.0.1:4317/callback",
            "http://[::1]:4317/callback",
            "http://localhost:4317/callback",
            "cursor://anysphere.cursor-retrieval/oauth/callback"
          ] do
        assert %{"client_id" => _} =
                 build_conn() |> post(~p"/oauth2/register", registration_params(redirect_uri)) |> json_response(201)
      end
    end

    test "clients registered before the rules can't send codes to a disallowed redirect URI", %{conn: conn} do
      {:ok, client} =
        Admin.create_client(%{
          name: "Legacy",
          redirect_uris: ["http://legacy.example/callback"],
          supported_grant_types: ["authorization_code", "refresh_token"]
        })

      params = Map.put(authorize_params(client.id), "redirect_uri", "http://legacy.example/callback")

      assert %{"error" => "invalid_client"} =
               conn |> get(~p"/oauth2/authorize", params) |> json_response(401)
    end

    test "authorization requires S256 PKCE, also for clients registered without it", %{conn: conn} do
      {:ok, client} =
        Admin.create_client(%{
          name: "Legacy without PKCE",
          redirect_uris: [@redirect_uri],
          supported_grant_types: ["authorization_code", "refresh_token"],
          pkce: false
        })

      for client_id <- [register_client(conn), client.id] do
        without_pkce = Map.drop(authorize_params(client_id), ["code_challenge", "code_challenge_method"])
        plain = Map.put(authorize_params(client_id), "code_challenge_method", "plain")
        no_method = Map.delete(authorize_params(client_id), "code_challenge_method")

        assert %{"error" => "invalid_request"} = conn |> get(~p"/oauth2/authorize", plain) |> json_response(400)
        assert %{"error" => "invalid_request"} = conn |> get(~p"/oauth2/authorize", no_method) |> json_response(400)

        assert %{"error" => "invalid_request"} =
                 conn
                 |> post("/oauth2/authorize?" <> URI.encode_query(without_pkce), %{"consent" => "allow"})
                 |> redirected_to()
                 |> URI.parse()
                 |> Map.fetch!(:query)
                 |> URI.decode_query()

        code = authorize(conn, client_id)

        assert %{"error" => "invalid_request"} =
                 build_conn()
                 |> post(~p"/oauth2/token", %{
                   "grant_type" => "authorization_code",
                   "client_id" => client_id,
                   "redirect_uri" => @redirect_uri,
                   "code" => code
                 })
                 |> json_response(400)
      end
    end
  end

  describe "client jwks_uri" do
    # Registration is anonymous and Boruta fetches `jwks_uri` with a plain
    # Finch GET, so accepting it would let anyone make the server request an
    # arbitrary internal address.
    test "registration rejects it without fetching it, whether or not the rest of the metadata is valid" do
      port = start_loopback_fixture()
      jwks_uri = "http://127.0.0.1:#{port}/probe"

      for redirect_uris <- [["not a uri"], [@redirect_uri]] do
        conn =
          post(build_conn(), ~p"/oauth2/register", %{
            "client_name" => "Probe",
            "redirect_uris" => redirect_uris,
            "grant_types" => ["authorization_code"],
            "response_types" => ["code"],
            "jwks_uri" => jwks_uri
          })

        refute_received {:loopback_fixture_request, _}

        assert %{"error" => "invalid_client_metadata", "error_description" => "jwks_uri is not supported." <> _} =
                 json_response(conn, 400)
      end

      refute Repo.exists?(from(client in Client, where: client.name == "Probe"))
    end

    test "token requests never fetch one stored on an existing client" do
      port = start_loopback_fixture()
      public_jwk = {:rsa, 2048} |> JOSE.JWK.generate_key() |> JOSE.JWK.to_public_map() |> elem(1)

      {:ok, client} =
        Admin.create_client(%{
          name: "Stored jwks_uri",
          confidential: true,
          redirect_uris: [@redirect_uri],
          supported_grant_types: ["authorization_code"],
          token_endpoint_auth_methods: ["private_key_jwt"],
          token_endpoint_jwt_auth_alg: "RS256",
          jwk: Map.put(public_jwk, "alg", "RS256"),
          jwks_uri: "http://127.0.0.1:#{port}/probe"
        })

      # Signed by a key the client doesn't have, so Boruta's verification
      # fails and it falls back to refreshing the client's key from jwks_uri.
      other_key = JOSE.JWK.generate_key({:rsa, 2048})

      {_, assertion} =
        other_key
        |> JOSE.JWT.sign(%{"alg" => "RS256"}, %{
          "iss" => client.id,
          "sub" => client.id,
          "aud" => Boruta.Config.issuer(),
          "exp" => System.system_time(:second) + 60
        })
        |> JOSE.JWS.compact()

      token_conn =
        post(build_conn(), ~p"/oauth2/token", %{
          "grant_type" => "authorization_code",
          "client_id" => client.id,
          "redirect_uri" => @redirect_uri,
          "code" => "unused",
          "code_verifier" => @code_verifier,
          "client_assertion_type" => "urn:ietf:params:oauth:client-assertion-type:jwt-bearer",
          "client_assertion" => assertion
        })

      assert %{"error" => "invalid_client"} = json_response(token_conn, 401)
      refute_received {:loopback_fixture_request, _}
    end
  end

  describe "refreshing with SSO enforcement" do
    test "tokens authorized through the organization's SSO keep its proof and keep refreshing", %{user: user} do
      organization = sso_member_of(user)
      client_id = register_client(build_conn())
      sso_conn = sso_session_conn(user, organization)

      %{"access_token" => access_token, "refresh_token" => refresh_token} =
        exchange_code(client_id, authorize(sso_conn, client_id))

      assert {:ok, %{"sso" => %{"provider" => "google", "provider_organization_id" => "oauthflow-example.com"}}} =
               Tuist.Guardian.decode_and_verify(access_token)

      assert %{"access_token" => refreshed_access_token, "refresh_token" => refreshed_refresh_token} =
               client_id |> refresh_conn(refresh_token) |> json_response(200)

      # The proof carries over to the rotated pair, so later refreshes pass too.
      assert {:ok, %{"sso" => %{"provider_organization_id" => "oauthflow-example.com"}}} =
               Tuist.Guardian.decode_and_verify(refreshed_access_token)

      assert %{"access_token" => _} = client_id |> refresh_conn(refreshed_refresh_token) |> json_response(200)
    end

    test "tokens without SSO proof keep refreshing for users no organization enforces it for", %{
      conn: conn,
      user: user
    } do
      tap(
        AccountsFixtures.organization_fixture(),
        &(:ok = Accounts.add_user_to_organization(user, &1, role: :user))
      )

      client_id = register_client(conn)
      %{"refresh_token" => refresh_token} = exchange_code(client_id, authorize(conn, client_id))

      assert %{"access_token" => _} = client_id |> refresh_conn(refresh_token) |> json_response(200)
    end

    test "tokens issued without SSO proof take the identity the user linked through the provider", %{
      conn: conn,
      user: user
    } do
      client_id = register_client(conn)
      # Authorized from a password session, as every token issued before
      # tokens carried SSO proof was.
      %{"refresh_token" => refresh_token} = exchange_code(client_id, authorize(conn, client_id))
      organization = sso_member_of(user)

      AccountsFixtures.oauth2_identity_fixture(
        user: user,
        provider: :google,
        provider_organization_id: "oauthflow-example.com"
      )

      assert %{"access_token" => access_token, "refresh_token" => refreshed_refresh_token} =
               client_id |> refresh_conn(refresh_token) |> json_response(200)

      for token <- [access_token, refreshed_refresh_token] do
        assert {:ok, %{"sso" => %{"provider" => "google", "organization_id" => organization_id}} = claims} =
                 Tuist.Guardian.decode_and_verify(token)

        assert organization_id == organization.id
        refute Map.has_key?(claims, "sso_grace_until")
      end

      assert %{"access_token" => _} = client_id |> refresh_conn(refreshed_refresh_token) |> json_response(200)
    end

    test "tokens issued without SSO proof refresh for a grace period that never extends, then stop", %{
      conn: conn,
      user: user
    } do
      client_id = register_client(conn)
      %{"refresh_token" => refresh_token} = exchange_code(client_id, authorize(conn, client_id))
      sso_member_of(user)
      now = DateTime.utc_now()

      assert %{"access_token" => access_token, "refresh_token" => first_refresh_token} =
               client_id |> refresh_conn(refresh_token) |> json_response(200)

      assert {:ok, %{"sso_grace_until" => grace_until} = claims} = Tuist.Guardian.decode_and_verify(access_token)
      refute Map.has_key?(claims, "sso")
      assert_in_delta grace_until, DateTime.to_unix(now) + 28 * 24 * 60 * 60, 60

      assert %{"access_token" => second_access_token, "refresh_token" => second_refresh_token} =
               client_id |> refresh_conn(first_refresh_token) |> json_response(200)

      assert {:ok, %{"sso_grace_until" => ^grace_until}} = Tuist.Guardian.decode_and_verify(second_access_token)

      stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, 29, :day) end)

      assert %{"error" => "invalid_grant", "error_description" => "Your organization requires single sign-on." <> _} =
               client_id |> refresh_conn(second_refresh_token) |> json_response(400)

      # The refused token is not spent: signing in through the provider
      # links the identity that lets it refresh again.
      AccountsFixtures.oauth2_identity_fixture(
        user: user,
        provider: :google,
        provider_organization_id: "oauthflow-example.com"
      )

      assert %{"access_token" => _} = client_id |> refresh_conn(second_refresh_token) |> json_response(200)
    end

    test "a legacy refresh without a user claim checks the stored resource owner's SSO before rotation", %{
      conn: conn,
      user: user
    } do
      client_id = register_client(conn)
      %{"refresh_token" => original} = exchange_code(client_id, authorize(conn, client_id))
      sso_member_of(user)

      {:ok, legacy, _} =
        Tuist.Guardian.encode_and_sign(
          user.account,
          %{
            "type" => "account",
            "sso_grace_until" => System.system_time(:second) - 60
          },
          token_type: :refresh_token
        )

      {1, _} = Repo.update_all(from(t in Token, where: t.refresh_token == ^original), set: [refresh_token: legacy])

      assert %{"error" => "invalid_grant", "error_description" => "Your organization requires single sign-on." <> _} =
               client_id |> refresh_conn(legacy) |> json_response(400)

      assert is_nil(Repo.get_by!(Token, refresh_token: legacy).refresh_token_revoked_at)

      AccountsFixtures.oauth2_identity_fixture(
        user: user,
        provider: :google,
        provider_organization_id: "oauthflow-example.com"
      )

      assert %{"access_token" => _} = client_id |> refresh_conn(legacy) |> json_response(200)
    end

    test "a refresh smuggled in an unsigned request object does not skip the SSO check", %{conn: conn, user: user} do
      client_id = register_client(conn)
      %{"refresh_token" => refresh_token} = exchange_code(client_id, authorize(conn, client_id))
      sso_member_of(user)
      stub(Tuist.Time, :utc_now, fn -> DateTime.add(DateTime.utc_now(), 29, :day) end)

      unsigned_request =
        Enum.map_join(
          [%{"alg" => "none"}, %{"grant_type" => "refresh_token", "refresh_token" => refresh_token}],
          ".",
          &(&1 |> JSON.encode!() |> Base.url_encode64(padding: false))
        ) <> "."

      response =
        build_conn()
        |> post(~p"/oauth2/token", %{"client_id" => client_id, "request" => unsigned_request})
        |> json_response(400)

      refute Map.has_key?(response, "access_token")
    end

    test "tokens whose SSO proof no longer matches the organization drop it for a grace period", %{user: user} do
      organization = sso_member_of(user)
      client_id = register_client(build_conn())

      %{"refresh_token" => refresh_token} =
        exchange_code(client_id, authorize(sso_session_conn(user, organization), client_id))

      organization |> Ecto.Changeset.change(sso_organization_id: "other.oauthflow-example.com") |> Repo.update!()

      assert %{"access_token" => access_token} = client_id |> refresh_conn(refresh_token) |> json_response(200)
      assert {:ok, claims} = Tuist.Guardian.decode_and_verify(access_token)
      refute Map.has_key?(claims, "sso")
      assert is_integer(claims["sso_grace_until"])
    end
  end

  test "rejects a code revoked in the database after an earlier lookup", %{conn: conn} do
    client_id = register_client(conn)
    code = authorize(conn, client_id)
    assert Codes.get_by(value: code).revoked_at == nil

    Token
    |> Repo.get_by!(value: code)
    |> Ecto.Changeset.change(revoked_at: DateTime.utc_now())
    |> Repo.update!()

    assert %{"error" => "invalid_grant"} =
             build_conn()
             |> post(~p"/oauth2/token", %{
               "grant_type" => "authorization_code",
               "client_id" => client_id,
               "redirect_uri" => @redirect_uri,
               "code" => code,
               "code_verifier" => @code_verifier
             })
             |> json_response(400)
  end

  test "rejects a refresh token revoked in the database after an earlier lookup", %{conn: conn} do
    client_id = register_client(conn)
    code = authorize(conn, client_id)

    assert %{"refresh_token" => refresh_token} =
             build_conn()
             |> post(~p"/oauth2/token", %{
               "grant_type" => "authorization_code",
               "client_id" => client_id,
               "redirect_uri" => @redirect_uri,
               "code" => code,
               "code_verifier" => @code_verifier
             })
             |> json_response(200)

    assert AccessTokens.get_by(refresh_token: refresh_token).refresh_token_revoked_at == nil

    Token
    |> Repo.get_by!(refresh_token: refresh_token)
    |> Ecto.Changeset.change(refresh_token_revoked_at: DateTime.utc_now())
    |> Repo.update!()

    assert %{"error" => "invalid_grant"} =
             build_conn()
             |> post(~p"/oauth2/token", %{
               "grant_type" => "refresh_token",
               "client_id" => client_id,
               "refresh_token" => refresh_token
             })
             |> json_response(400)
  end

  test "replays a used refresh token's response within the window and rejects it after", %{conn: conn} do
    client_id = register_client(conn)
    other_client_id = register_client(conn)
    %{"refresh_token" => refresh_token} = exchange_code(client_id, authorize(conn, client_id))
    refresh = &refresh_conn(&1, refresh_token)

    first_conn = refresh.(client_id)
    assert %{"access_token" => _, "refresh_token" => rotated_refresh_token} = first = json_response(first_conn, 200)

    # A client whose response was lost gets the same tokens back, and they work.
    replay_conn = refresh.(client_id)
    assert json_response(replay_conn, 200) == first
    assert get_resp_header(replay_conn, "cache-control") == ["no-store"]

    # Another client presenting the token gets nothing.
    assert %{"error" => "invalid_grant"} = json_response(refresh.(other_client_id), 400)

    assert %{"access_token" => _} = second = json_response(refresh_conn(client_id, rotated_refresh_token), 200)
    assert %{"error" => "invalid_grant"} = json_response(refresh.(client_id), 400)
    assert json_response(refresh_conn(client_id, rotated_refresh_token), 200) == second

    after_window = DateTime.add(DateTime.utc_now(), RefreshReplays.window_seconds() + 1, :second)
    stub(Tuist.Time, :utc_now, fn -> after_window end)

    assert %{"error" => "invalid_grant"} = json_response(refresh_conn(client_id, rotated_refresh_token), 400)
  end

  test "a lost response is replayable across the original JWT expiry, but an expired token cannot rotate", %{
    conn: conn,
    user: user
  } do
    client = register_client(conn)

    [spent, unused] =
      for _ <- 1..2 do
        %{"refresh_token" => original} = exchange_code(client, authorize(conn, client))

        {:ok, short, _} =
          Tuist.Guardian.encode_and_sign(user.account, %{"type" => "account"},
            token_type: :refresh_token,
            ttl: {10, :second}
          )

        {1, _} = Repo.update_all(from(t in Token, where: t.refresh_token == ^original), set: [refresh_token: short])
        short
      end

    first = client |> refresh_conn(spent) |> json_response(200)
    later = Guardian.timestamp() + 15
    stub(Guardian, :timestamp, fn -> later end)
    assert {:error, _} = Tuist.Guardian.decode_and_verify(spent)
    assert %{"error" => "invalid_grant"} = client |> refresh_conn(unused) |> json_response(400)
    assert ^first = client |> refresh_conn(spent) |> json_response(200)
  end

  test "revocation ends replay before the retry window closes", %{conn: conn} do
    client_id = register_client(conn)
    %{"refresh_token" => original} = exchange_code(client_id, authorize(conn, client_id))
    %{"refresh_token" => replacement} = json_response(refresh_conn(client_id, original), 200)
    token = AccessTokens.get_by(refresh_token: replacement)
    {:ok, _} = AccessTokens.revoke(token)
    assert %{"error" => "invalid_grant"} = json_response(refresh_conn(client_id, original), 400)
  end

  test "concurrent refreshes of the same token return one pair", %{conn: conn} do
    client_id = register_client(conn)
    code = authorize(conn, client_id)

    assert %{"refresh_token" => refresh_token} =
             build_conn()
             |> post(~p"/oauth2/token", %{
               "grant_type" => "authorization_code",
               "client_id" => client_id,
               "redirect_uri" => @redirect_uri,
               "code" => code,
               "code_verifier" => @code_verifier
             })
             |> json_response(200)

    responses =
      1..4
      |> Enum.map(fn _ ->
        Task.async(fn ->
          build_conn()
          |> post(~p"/oauth2/token", %{
            "grant_type" => "refresh_token",
            "client_id" => client_id,
            "refresh_token" => refresh_token
          })
          |> json_response(200)
        end)
      end)
      |> Task.await_many()

    assert [%{"access_token" => _}] = Enum.uniq(responses)

    # The code exchange minted one access token and the refreshes one more.
    assert Repo.aggregate(
             from(token in Token, where: token.client_id == ^client_id and token.type == "access_token"),
             :count
           ) == 2
  end

  test "the Tuist app client refreshes without its client secret", %{conn: conn} do
    client_id = "00000000-0000-0000-0000-000000000001"
    verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
    stub(Environment, :oauth_client_id, fn -> client_id end)
    stub(Environment, :oauth_client_secret, fn -> "configured-client-secret" end)

    %{"code" => code} =
      conn
      |> get(~p"/oauth2/authorize", %{
        "response_type" => "code",
        "client_id" => client_id,
        "redirect_uri" => "tuist://oauth-callback",
        "state" => "app-state",
        "code_challenge" => :sha256 |> :crypto.hash(verifier) |> Base.url_encode64(padding: false),
        "code_challenge_method" => "S256"
      })
      |> redirected_to()
      |> URI.parse()
      |> Map.fetch!(:query)
      |> URI.decode_query()

    assert %{"refresh_token" => refresh_token} =
             build_conn()
             |> post(~p"/oauth2/token", %{
               "grant_type" => "authorization_code",
               "client_id" => client_id,
               "redirect_uri" => "tuist://oauth-callback",
               "code" => code,
               "code_verifier" => verifier
             })
             |> json_response(200)

    assert %{"access_token" => _, "refresh_token" => _} =
             build_conn()
             |> post(~p"/oauth2/token", %{
               "grant_type" => "refresh_token",
               "client_id" => client_id,
               "refresh_token" => refresh_token
             })
             |> json_response(200)
  end

  test "the Tuist app client can't refresh another client's token or widen its scopes", %{conn: conn} do
    app_client_id = "00000000-0000-0000-0000-000000000001"
    verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
    stub(Environment, :oauth_client_id, fn -> app_client_id end)
    stub(Environment, :oauth_client_secret, fn -> "configured-client-secret" end)

    mcp_client_id = register_client(conn)

    assert %{"refresh_token" => mcp_refresh_token} =
             build_conn()
             |> post(~p"/oauth2/token", %{
               "grant_type" => "authorization_code",
               "client_id" => mcp_client_id,
               "redirect_uri" => @redirect_uri,
               "code" => authorize(conn, mcp_client_id),
               "code_verifier" => @code_verifier
             })
             |> json_response(200)

    assert %{"error" => "invalid_grant"} =
             build_conn()
             |> post(~p"/oauth2/token", %{
               "grant_type" => "refresh_token",
               "client_id" => app_client_id,
               "refresh_token" => mcp_refresh_token
             })
             |> json_response(400)

    %{"code" => code} =
      conn
      |> get(~p"/oauth2/authorize", %{
        "response_type" => "code",
        "client_id" => app_client_id,
        "redirect_uri" => "tuist://oauth-callback",
        "scope" => "mcp",
        "state" => "app-state",
        "code_challenge" => :sha256 |> :crypto.hash(verifier) |> Base.url_encode64(padding: false),
        "code_challenge_method" => "S256"
      })
      |> redirected_to()
      |> URI.parse()
      |> Map.fetch!(:query)
      |> URI.decode_query()

    assert %{"refresh_token" => refresh_token} =
             build_conn()
             |> post(~p"/oauth2/token", %{
               "grant_type" => "authorization_code",
               "client_id" => app_client_id,
               "redirect_uri" => "tuist://oauth-callback",
               "code" => code,
               "code_verifier" => verifier
             })
             |> json_response(200)

    assert %{"error" => "invalid_scope"} =
             build_conn()
             |> post(~p"/oauth2/token", %{
               "grant_type" => "refresh_token",
               "client_id" => app_client_id,
               "refresh_token" => refresh_token,
               "scope" => "project:admin:write project:cache:write"
             })
             |> json_response(400)
  end

  defp sso_member_of(user) do
    organization = AccountsFixtures.organization_fixture()
    :ok = Accounts.add_user_to_organization(user, organization, role: :user)

    # Enabling enforcement through `Accounts` also requires a verified login
    # email domain, which is not what these tests are about.
    organization
    |> Ecto.Changeset.change(sso_enforced: true, sso_provider: :google, sso_organization_id: "oauthflow-example.com")
    |> Repo.update!()
  end

  defp sso_session_conn(user, organization) do
    token =
      Accounts.generate_user_session_token(user, %{
        auth_method: organization.sso_provider,
        provider_organization_id: organization.sso_organization_id
      })

    build_conn() |> init_test_session(%{}) |> put_session(:user_token, token)
  end

  defp capable, do: put_req_header(build_conn(), "x-tuist-identity", "user-v1")

  defp app_client do
    id = "00000000-0000-0000-0000-000000000001"
    stub(Environment, :oauth_client_id, fn -> id end)
    stub(Environment, :oauth_client_secret, fn -> "configured-client-secret" end)
    id
  end

  defp app_code(conn, client) do
    conn
    |> get(~p"/oauth2/authorize", Map.put(authorize_params(client), "redirect_uri", "tuist://oauth-callback"))
    |> redirected_to()
    |> URI.parse()
    |> Map.fetch!(:query)
    |> URI.decode_query()
    |> Map.fetch!("code")
  end

  defp exchange_code(client_id, code, conn \\ build_conn(), status \\ 200) do
    conn
    |> post(~p"/oauth2/token", %{
      "grant_type" => "authorization_code",
      "client_id" => client_id,
      "redirect_uri" => if(Clients.first_party?(client_id), do: "tuist://oauth-callback", else: @redirect_uri),
      "code" => code,
      "code_verifier" => @code_verifier
    })
    |> json_response(status)
  end

  defp refresh_conn(client_id, refresh_token, conn \\ build_conn()) do
    post(conn, ~p"/oauth2/token", %{
      "grant_type" => "refresh_token",
      "client_id" => client_id,
      "refresh_token" => refresh_token
    })
  end

  # A loopback HTTP server that reports every request it receives to the test
  # process and answers 404. Requests are synchronous, so a fetch made while
  # handling a call has been reported by the time the call returns.
  defp start_loopback_fixture do
    test_pid = self()
    {:ok, socket} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(socket)
    spawn_link(fn -> serve_loopback_fixture(socket, test_pid) end)
    port
  end

  defp serve_loopback_fixture(socket, test_pid) do
    with {:ok, client} <- :gen_tcp.accept(socket) do
      # Report the connection even if it never sends a full request.
      request =
        case :gen_tcp.recv(client, 0, 5_000) do
          {:ok, request} -> request
          {:error, reason} -> reason
        end

      send(test_pid, {:loopback_fixture_request, request})
      :gen_tcp.send(client, "HTTP/1.1 404 Not Found\r\ncontent-length: 0\r\nconnection: close\r\n\r\n")
      :gen_tcp.close(client)
      serve_loopback_fixture(socket, test_pid)
    end
  end

  test "Luft signs in as a first-party app without a secret and keeps its access through refresh", %{conn: conn} do
    client_id = Clients.luft_client_id()
    verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"

    query = fn redirect_uri ->
      URI.encode_query(%{
        "response_type" => "code",
        "client_id" => client_id,
        "redirect_uri" => redirect_uri,
        "state" => "luft-state",
        "code_challenge" => :sha256 |> :crypto.hash(verifier) |> Base.url_encode64(padding: false),
        "code_challenge_method" => "S256"
      })
    end

    # The request alone never issues a code: anyone can use Luft's public client ID.
    consent = get(conn, "/oauth2/authorize?" <> query.("luft://oauth-callback"))
    assert html_response(consent, 200) =~ "Sign in to Luft?"
    assert get_resp_header(consent, "cache-control") == ["no-store"]

    approve = fn redirect_uri, consent ->
      post(conn, "/oauth2/authorize?" <> query.(redirect_uri), %{"consent" => consent})
    end

    redirect_query = fn conn -> conn |> redirected_to() |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() end

    # Cancelling returns to the app without a code.
    denied = "luft://oauth-callback" |> approve.("deny") |> redirect_query.()
    assert %{"error" => "access_denied", "state" => "luft-state"} = denied
    refute Map.has_key?(denied, "code")

    # Boruta reads the query, so a client ID in the body can't route around consent.
    for body <- [%{"client_id" => "other"}, %{"client_id" => "other", "consent" => "deny"}] do
      bypass = post(conn, "/oauth2/authorize?" <> query.("luft://oauth-callback"), body)
      refute Map.has_key?(redirect_query.(bypass), "code")
    end

    # The consent form is the only way to approve, so it must keep its CSRF protection.
    assert_raise InvalidCSRFTokenError, fn ->
      conn
      |> Plug.Conn.put_private(:plug_skip_csrf_protection, false)
      |> post("/oauth2/authorize?" <> query.("luft://oauth-callback"), %{"consent" => "allow"})
    end

    # The desktop app's loopback callback may use any port; other redirects are refused.
    assert html_response(get(conn, "/oauth2/authorize?" <> query.("http://127.0.0.1:49152/callback")), 200)

    assert "http://127.0.0.1:49152/callback?" <> _ =
             "http://127.0.0.1:49152/callback" |> approve.("allow") |> redirected_to()

    refute get(conn, "/oauth2/authorize?" <> query.("https://example.com/callback")).status in [200, 302]
    refute approve.("https://example.com/callback", "allow").status == 302

    code_for = fn ->
      "luft://oauth-callback"
      |> approve.("allow")
      |> redirected_to()
      |> URI.parse()
      |> Map.fetch!(:query)
      |> URI.decode_query()
      |> Map.fetch!("code")
    end

    # Without a secret, the PKCE verifier is what proves the caller started the sign-in.
    assert build_conn()
           |> post(~p"/oauth2/token", %{
             "grant_type" => "authorization_code",
             "client_id" => client_id,
             "redirect_uri" => "luft://oauth-callback",
             "code" => code_for.()
           })
           |> json_response(400)

    code = code_for.()

    %{"refresh_token" => refresh_token} =
      build_conn()
      |> post(~p"/oauth2/token", %{
        "grant_type" => "authorization_code",
        "client_id" => client_id,
        "redirect_uri" => "luft://oauth-callback",
        "code" => code,
        "code_verifier" => verifier
      })
      |> json_response(200)

    %{"access_token" => access_token} =
      build_conn()
      |> post(~p"/oauth2/token", %{
        "grant_type" => "refresh_token",
        "client_id" => client_id,
        "refresh_token" => refresh_token
      })
      |> json_response(200)

    assert {:ok, claims} = Tuist.Guardian.decode_and_verify(access_token)
    assert "project:previews:read" in claims["scopes"]

    assert build_conn()
           |> put_req_header("authorization", "Bearer #{access_token}")
           |> get("/api/me/feature-flags")
           |> json_response(200)
  end

  test "Luft can't request scopes, so openid fails cleanly instead of at the token endpoint", %{conn: conn} do
    verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"

    for scope <- ["openid", "mcp", "openid mcp"] do
      path =
        "/oauth2/authorize?" <>
          URI.encode_query(%{
            "response_type" => "code",
            "client_id" => Clients.luft_client_id(),
            "redirect_uri" => "luft://oauth-callback",
            "scope" => scope,
            "state" => "luft-state",
            "code_challenge" => :sha256 |> :crypto.hash(verifier) |> Base.url_encode64(padding: false),
            "code_challenge_method" => "S256"
          })

      for response <- [get(conn, path), post(conn, path, %{"consent" => "allow"})] do
        query = response |> redirected_to() |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
        assert %{"error" => "invalid_scope", "state" => "luft-state"} = query
        refute Map.has_key?(query, "code")
      end
    end
  end

  defp register_client(conn) do
    assert %{"client_id" => client_id} =
             conn
             |> post(~p"/oauth2/register", %{
               "client_name" => "Claude Code",
               "redirect_uris" => [@redirect_uri],
               "grant_types" => ["authorization_code", "refresh_token"],
               "response_types" => ["code"],
               "token_endpoint_auth_method" => "none"
             })
             |> json_response(201)

    client_id
  end

  # Dynamically registered clients get a code only after the user approves
  # the consent page the GET renders, with a POST to the same URL.
  defp authorize(conn, client_id) do
    assert conn |> get(~p"/oauth2/authorize", authorize_params(client_id)) |> html_response(200) =~
             "allow-oauth-consent"

    %{"code" => code} =
      conn
      |> post(authorize_path(client_id), %{"consent" => "allow"})
      |> redirected_to()
      |> URI.parse()
      |> Map.fetch!(:query)
      |> URI.decode_query()

    code
  end

  defp authorize_path(client_id, params \\ %{}) do
    "/oauth2/authorize?" <> URI.encode_query(Map.merge(authorize_params(client_id), params))
  end

  defp registration_params(redirect_uri) do
    %{
      "client_name" => "Redirect URI check",
      "redirect_uris" => [redirect_uri],
      "grant_types" => ["authorization_code", "refresh_token"],
      "response_types" => ["code"],
      "token_endpoint_auth_method" => "none"
    }
  end

  defp authorize_params(client_id) do
    %{
      "response_type" => "code",
      "client_id" => client_id,
      "redirect_uri" => @redirect_uri,
      "scope" => "mcp",
      "state" => "claude-state",
      "code_challenge" => @code_challenge,
      "code_challenge_method" => "S256"
    }
  end
end
