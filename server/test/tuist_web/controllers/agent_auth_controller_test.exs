defmodule TuistWeb.AgentAuthControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Bamboo.Test
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.AgentRegistration
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.UserMFA
  alias Tuist.Authentication
  alias Tuist.Repo
  alias Tuist.Time
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistWeb.RateLimit.AgentAuth
  alias TuistWeb.RateLimit.MCP

  @initialize_params %{
    "protocolVersion" => "2025-03-26",
    "capabilities" => %{},
    "clientInfo" => %{"name" => "test", "version" => "0.1.0"}
  }

  setup do
    stub(Tuist.Environment, :mailing_from_address, fn -> "noreply@tuist.dev" end)
    stub(Tuist.Environment, :email_icon_url, fn -> "https://tuist.dev/icon.png" end)
    stub(Tuist.Environment, :agent_auth_trusted_providers, fn -> [] end)
    stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

    stub(Tuist.Environment, :app_url, fn options ->
      if Keyword.get(options, :route_type) == :app do
        "http://www.example.com"
      else
        "https://tuist.dev#{Keyword.get(options, :path, "")}"
      end
    end)

    stub(AgentAuth, :hit, fn _conn -> {:allow, 1} end)
    stub(AgentAuth, :hit, fn _conn, _subject -> {:allow, 1} end)
    stub(AgentAuth, :hit_registration, fn _conn, _registration_type -> {:allow, 1} end)
    :ok
  end

  describe "GET /auth.md" do
    test "returns the auth.md document", %{conn: conn} do
      conn = get(conn, "/auth.md")

      body = response(conn, 200)

      assert get_resp_header(conn, "content-type") == ["text/markdown; charset=utf-8"]
      assert body =~ "# auth.md"
      assert body =~ "ask the user to confirm the exact address explicitly"
      assert body =~ "Discover"
      assert body =~ "Pick a registration method"
      assert body =~ "Claim ceremony"
      assert body =~ "WWW-Authenticate: Bearer resource_metadata="
      assert body =~ "http://www.example.com/agent/identity"
      assert body =~ "grant_type=urn:ietf:params:oauth:grant-type:jwt-bearer"
      assert body =~ "https://tuist.dev/pricing"
      assert body =~ "mailto:contact@tuist.dev"
    end
  end

  describe "POST /agent/auth" do
    test "registers an email-required claim and sends the claim email", %{conn: conn} do
      email = AccountsFixtures.unique_user_email()

      conn =
        post(conn, "/agent/auth", %{
          "type" => "identity_assertion",
          "assertion_type" => "verified_email",
          "assertion" => String.upcase(email),
          "requested_credential_type" => "access_token"
        })

      response = json_response(conn, 200)

      assert response["registration_id"] =~ "reg_"
      assert response["registration_type"] == "email-verification"
      assert response["claim_url"] == "http://www.example.com/agent/auth/claim"
      assert response["claim_token"] =~ "clm_"
      assert response["post_claim_scopes"] == ["mcp"]

      assert_delivered_email_matches(%{
        to: [{_, ^email}],
        subject: "Your Tuist agent sign-in code",
        html_body: html_body
      })

      assert html_body =~ "/agent/auth/claim/view?token="
      refute html_body =~ response["claim_token"]
      refute html_body =~ "<div class=\"otp\">"

      registration_ip = TuistWeb.RemoteIp.get(conn)

      assert %AgentRegistration{email: ^email, registration_ip: ^registration_ip} =
               Repo.get!(AgentRegistration, String.replace_prefix(response["registration_id"], "reg_", ""))
    end

    for type <- ["api_key", "access_token"] do
      test "claiming an account SCIM created by code ends its earlier access and issues a working #{type}", %{conn: conn} do
        email = AccountsFixtures.unique_user_email()
        {:ok, user} = Tuist.SCIM.provision_user(AccountsFixtures.organization_fixture(), %{user_name: email})
        earlier = Accounts.generate_user_session_token(user)

        response =
          conn
          |> post("/agent/auth", %{
            "type" => "identity_assertion",
            "assertion_type" => "verified_email",
            "assertion" => email,
            "requested_credential_type" => unquote(type)
          })
          |> json_response(200)

        assert_delivered_email_matches(%{to: [{_, ^email}], html_body: html_body})

        otp =
          build_conn()
          |> get("/agent/auth/claim/view", %{"token" => extract_claim_view_token(html_body)})
          |> html_response(200)
          |> extract_otp()

        claimed =
          build_conn()
          |> post("/agent/auth/claim/complete", %{"claim_token" => response["claim_token"], "otp" => otp})
          |> json_response(200)

        refute Accounts.get_user_by_session_token(earlier)
        account_id = user.account.id

        assert %AuthenticatedAccount{account: %{id: ^account_id}} =
                 Authentication.authenticated_subject(claimed["credential"])
      end
    end

    test "claiming an unconfirmed account by code drops the password set before confirmation", %{conn: conn} do
      email = AccountsFixtures.unique_user_email()
      password = "StrongP@ssword!2036"
      squatted = AccountsFixtures.user_fixture(email: email, password: password, confirmed_at: nil)

      response =
        conn
        |> post("/agent/auth", %{"type" => "anonymous", "requested_credential_type" => "api_key"})
        |> json_response(200)

      post(build_conn(), "/agent/auth/claim", %{"claim_token" => response["claim_token"], "email" => email})
      assert_delivered_email_matches(%{to: [{_, ^email}], html_body: html_body})

      otp =
        build_conn()
        |> get("/agent/auth/claim/view", %{"token" => extract_claim_view_token(html_body)})
        |> html_response(200)
        |> extract_otp()

      complete_conn =
        post(build_conn(), "/agent/auth/claim/complete", %{"claim_token" => response["claim_token"], "otp" => otp})

      assert json_response(complete_conn, 200)["status"] == "claimed"
      claimed = Accounts.get_user_by_id(squatted.id)
      assert claimed.confirmed_at
      refute Tuist.Accounts.User.valid_password?(claimed, password)
    end

    test "registers an anonymous API key and claims it later", %{conn: conn} do
      stub(Tuist.Environment, :identity_readers_ready?, fn -> false end)
      email = AccountsFixtures.unique_user_email()

      conn =
        post(conn, "/agent/auth", %{
          "type" => "anonymous",
          "requested_credential_type" => "api_key"
        })

      response = json_response(conn, 200)

      assert response["registration_type"] == "anonymous"
      assert response["credential_type"] == "api_key"
      assert response["credential"] =~ "tuist_"
      assert response["scopes"] == ["mcp"]
      assert response["claim_token"] =~ "clm_"

      claim_conn =
        post(build_conn(), "/agent/auth/claim", %{
          "claim_token" => response["claim_token"],
          "email" => email
        })

      assert json_response(claim_conn, 200)["status"] == "initiated"

      assert_delivered_email_matches(%{
        to: [{_, ^email}],
        subject: "Your Tuist agent sign-in code",
        html_body: html_body
      })

      claim_view_token = extract_claim_view_token(html_body)
      claim_view_conn = get(build_conn(), "/agent/auth/claim/view", %{"token" => claim_view_token})
      otp = claim_view_conn |> html_response(200) |> extract_otp()

      complete_conn =
        post(build_conn(), "/agent/auth/claim/complete", %{
          "claim_token" => response["claim_token"],
          "otp" => otp
        })

      assert json_response(complete_conn, 200) == %{
               "registration_id" => response["registration_id"],
               "status" => "claimed"
             }

      assert %AuthenticatedAccount{account: %{user_id: claimed_user_id}, scopes: ["mcp"]} =
               Authentication.authenticated_subject(response["credential"])

      {:ok, claimed_user} = Accounts.get_user_by_email(email)
      assert claimed_user_id == claimed_user.id
      assert {:ok, %{created_by_user_id: nil, creator_kind: nil}} = Accounts.account_token(response["credential"])
    end

    test "rejects anonymous access token registration", %{conn: conn} do
      conn = post(conn, "/agent/auth", %{"type" => "anonymous"})

      assert json_response(conn, 400) == %{
               "error" => "unsupported_credential_type",
               "message" => "Anonymous auth.md registrations require api_key."
             }
    end

    test "registers an agent-verified ID-JAG and returns an access token", %{conn: conn} do
      email = AccountsFixtures.unique_user_email()
      {provider, assertion} = id_jag(email, "jti-agent-verified")
      stub(Tuist.Environment, :agent_auth_trusted_providers, fn -> [provider] end)

      conn =
        post(conn, "/agent/auth", %{
          "type" => "identity_assertion",
          "assertion_type" => "urn:ietf:params:oauth:token-type:id-jag",
          "assertion" => assertion,
          "requested_credential_type" => "access_token"
        })

      response = json_response(conn, 200)

      assert response["registration_type"] == "agent-provider"
      assert response["credential_type"] == "access_token"
      assert response["scopes"] == ["mcp"]

      assert %AuthenticatedAccount{issued_by: %{email: ^email}} =
               Authentication.authenticated_subject(response["credential"])
    end

    test "an agent-verified ID-JAG for an existing account disconnects the sessions its proof ends", %{conn: conn} do
      stub(Tuist.Environment, :tuist_hosted?, fn -> false end)
      stub(Tuist.Environment, :operator_email_domain_configured?, fn -> true end)
      stub(Tuist.Environment, :operator_email_domain, fn -> "tuist.io" end)
      squatted = AccountsFixtures.user_fixture(email: AccountsFixtures.unique_user_email())
      TuistWeb.Endpoint.subscribe(Tuist.Accounts.UserToken.live_socket_id(Accounts.generate_user_session_token(squatted)))
      {provider, assertion} = id_jag(squatted.email, "jti-existing-#{squatted.id}")
      stub(Tuist.Environment, :agent_auth_trusted_providers, fn -> [provider] end)

      conn =
        post(conn, "/agent/auth", %{
          "type" => "identity_assertion",
          "assertion_type" => "urn:ietf:params:oauth:token-type:id-jag",
          "assertion" => assertion,
          "requested_credential_type" => "access_token"
        })

      assert json_response(conn, 200)
      assert_received %Phoenix.Socket.Broadcast{event: "disconnect"}
    end

    test "refuses an unsupported signup domain at claim completion without creating a user", %{conn: conn} do
      stub(Tuist.FeatureFlags, :signup_domain_filter_enabled?, fn -> true end)
      email = "x@agentmail.to"
      assert {:error, :not_found} = Accounts.get_user_by_email(email)
      claim = register_agent(email)

      otp =
        conn |> get("/agent/auth/claim/view", %{"token" => claim.claim_view_token}) |> html_response(200) |> extract_otp()

      response = post(build_conn(), "/agent/auth/claim/complete", %{"claim_token" => claim.claim_token, "otp" => otp})
      assert json_response(response, 403)["error"] == "unsupported_email"
      assert {:error, :not_found} = Accounts.get_user_by_email(email)
    end

    test "the signup filter does not block an existing user", %{conn: conn} do
      user = AccountsFixtures.user_fixture(email: "existing@agentmail.to")
      stub(Tuist.FeatureFlags, :signup_domain_filter_enabled?, fn -> true end)
      claim = register_agent(user.email)

      otp =
        conn |> get("/agent/auth/claim/view", %{"token" => claim.claim_view_token}) |> html_response(200) |> extract_otp()

      response = post(build_conn(), "/agent/auth/claim/complete", %{"claim_token" => claim.claim_token, "otp" => otp})
      assert json_response(response, 200)["status"] == "claimed"
    end

    for path <- ["/agent/auth", "/agent/identity"] do
      test "refuses disposable provider signups on #{path}", %{conn: conn} do
        stub(Tuist.FeatureFlags, :signup_domain_filter_enabled?, fn -> true end)
        email = "person@mailinator.com"
        {provider, assertion} = id_jag(email, UUIDv7.generate())
        stub(Tuist.Environment, :agent_auth_trusted_providers, fn -> [provider] end)

        response =
          post(conn, unquote(path), %{
            "type" => "identity_assertion",
            "assertion_type" => "urn:ietf:params:oauth:token-type:id-jag",
            "assertion" => assertion,
            "requested_credential_type" => "access_token"
          })

        assert json_response(response, 403)["error"] == "unsupported_email"
        assert {:error, :not_found} = Accounts.get_user_by_email(email)
      end
    end

    test "rejects replayed ID-JAG assertions", %{conn: conn} do
      email = AccountsFixtures.unique_user_email()
      {provider, assertion} = id_jag(email, "jti-replayed")
      stub(Tuist.Environment, :agent_auth_trusted_providers, fn -> [provider] end)

      body = %{
        "type" => "identity_assertion",
        "assertion_type" => "urn:ietf:params:oauth:token-type:id-jag",
        "assertion" => assertion,
        "requested_credential_type" => "access_token"
      }

      assert conn |> post("/agent/auth", body) |> json_response(200)
      assert %{"error" => "replay_detected"} = build_conn() |> post("/agent/auth", body) |> json_response(409)
    end

    test "returns 403 sso_required for an SSO-enforced email", %{conn: conn} do
      email = AccountsFixtures.unique_user_email()
      stub(Accounts, :sso_enforced_for_email?, fn ^email -> true end)

      conn =
        post(conn, "/agent/auth", %{
          "type" => "identity_assertion",
          "assertion_type" => "verified_email",
          "assertion" => email,
          "requested_credential_type" => "access_token"
        })

      assert %{"error" => "sso_required"} = json_response(conn, 403)
    end
  end

  describe "POST /agent/auth/claim" do
    test "re-sends the pending claim email", %{conn: conn} do
      email = AccountsFixtures.unique_user_email()
      %{claim_token: claim_token, claim_view_token: first_claim_view_token} = register_agent(email)

      conn =
        post(conn, "/agent/auth/claim", %{
          "claim_token" => claim_token,
          "email" => email
        })

      response = json_response(conn, 200)

      assert response["registration_id"] =~ "reg_"
      assert response["status"] == "initiated"
      assert is_binary(response["claim_attempt_id"])
      assert is_binary(response["expires_at"])

      assert_delivered_email_matches(%{
        to: [{_, ^email}],
        subject: "Your Tuist agent sign-in code",
        html_body: html_body
      })

      second_claim_view_token = extract_claim_view_token(html_body)
      assert second_claim_view_token != first_claim_view_token
    end

    test "returns 400 invalid_email when the supplied email is malformed", %{conn: conn} do
      email = AccountsFixtures.unique_user_email()
      %{claim_token: claim_token} = register_agent(email)

      conn =
        post(conn, "/agent/auth/claim", %{
          "claim_token" => claim_token,
          "email" => "not-an-email"
        })

      assert json_response(conn, 400) == %{
               "error" => "invalid_email",
               "message" => "The claim email must be a valid email address."
             }
    end
  end

  describe "claim completion" do
    test "a detached claimant must select an organization that permits the MCP key", %{conn: conn} do
      owner = AccountsFixtures.user_fixture(email_verified_at: DateTime.utc_now(:second))
      user = AccountsFixtures.unlink_user(owner)
      other = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user, other, role: :viewer)

      registration =
        conn
        |> post("/agent/auth", %{
          "type" => "identity_assertion",
          "assertion_type" => "verified_email",
          "assertion" => user.email,
          "requested_credential_type" => "api_key"
        })
        |> json_response(200)

      assert_delivered_email_matches(%{html_body: html_body})

      otp =
        build_conn()
        |> get("/agent/auth/claim/view", %{"token" => extract_claim_view_token(html_body)})
        |> html_response(200)
        |> extract_otp()

      complete = fn params ->
        post(
          build_conn(),
          "/agent/auth/claim/complete",
          Map.merge(%{"claim_token" => registration["claim_token"], "otp" => otp}, params)
        )
      end

      # Detachment committed after the email lookup but before issuance.
      stub(Accounts, :get_user_by_email, fn _ -> {:ok, owner} end)
      assert json_response(complete.(%{}), 400)["error"] == "organization_required"

      for handle <- [other.account.name, "unknown-workspace", [owner.account.name]] do
        assert json_response(complete.(%{"account_handle" => handle}), 403)["error"] == "organization_denied"
      end

      refute Repo.get_by(AccountToken, created_by_user_id: user.id)
      response = json_response(complete.(%{"account_handle" => owner.account.name}), 200)
      assert {:ok, key} = Accounts.account_token(response["credential"])
      assert key.account_id == owner.account.id
      assert key.created_by_user_id == user.id
      assert key.created_by_account_id == nil
      assert key.scopes == ["mcp"]
    end

    test "a detached provider identity can choose the organization that stores the key", %{conn: conn} do
      owner = AccountsFixtures.user_fixture(email_verified_at: DateTime.utc_now(:second))
      user = AccountsFixtures.unlink_user(owner)
      {provider, assertion} = id_jag(user.email, "workspace-#{user.id}")
      stub(Tuist.Environment, :agent_auth_trusted_providers, fn -> [provider] end)
      stub(Accounts, :get_user_by_email, fn _ -> {:ok, owner} end)

      response =
        conn
        |> post("/agent/auth", %{
          "type" => "identity_assertion",
          "assertion_type" => "urn:ietf:params:oauth:token-type:id-jag",
          "assertion" => assertion,
          "requested_credential_type" => "api_key",
          "account_handle" => owner.account.name
        })
        |> json_response(200)

      assert {:ok, key} = Accounts.account_token(response["credential"])
      assert key.account_id == owner.account.id and key.created_by_user_id == user.id
      assert is_nil(key.created_by_account_id)
    end

    test "refuses an API key for a person who deleted their organization", %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      {:ok, organization} = Accounts.get_organization_by_id(user.account.organization_id)
      Accounts.delete_organization!(organization)

      for {type, status} <- [{"api_key", 403}, {"access_token", 200}] do
        registration =
          conn
          |> post("/agent/auth", %{
            "type" => "identity_assertion",
            "assertion_type" => "verified_email",
            "assertion" => user.email,
            "requested_credential_type" => type
          })
          |> json_response(200)

        assert_delivered_email_matches(%{html_body: html_body})

        otp =
          build_conn()
          |> get("/agent/auth/claim/view", %{"token" => extract_claim_view_token(html_body)})
          |> html_response(200)
          |> extract_otp()

        response =
          build_conn()
          |> post("/agent/auth/claim/complete", %{"claim_token" => registration["claim_token"], "otp" => otp})
          |> json_response(status)

        if type == "api_key", do: assert(response["error"] == "organization_deleted")
      end

      refute Repo.get_by(AccountToken, account_id: user.account.id)
    end

    for credential <- ["access_token", "api_key", "anonymous"] do
      @tag :agent_claim_mfa
      test "requires browser MFA instead of mailbox proof for #{credential} claims", %{conn: conn} do
        user = AccountsFixtures.user_fixture()

        {:ok, {_token, existing_key}} =
          Accounts.create_account_token(%{
            account: user.account,
            created_by_account: user.account,
            name: "existing-agent",
            scopes: ["mcp"],
            all_projects: true
          })

        params =
          if unquote(credential) == "anonymous" do
            %{"type" => "anonymous", "requested_credential_type" => "api_key"}
          else
            %{
              "type" => "identity_assertion",
              "assertion_type" => "verified_email",
              "assertion" => user.email,
              "requested_credential_type" => unquote(credential)
            }
          end

        registration = conn |> post("/agent/auth", params) |> json_response(200)

        if unquote(credential) == "anonymous" do
          assert build_conn()
                 |> post("/agent/auth/claim", %{"claim_token" => registration["claim_token"], "email" => user.email})
                 |> json_response(200)
        end

        assert_delivered_email_matches(%{to: [{_, email}], html_body: html_body})
        assert email == user.email
        claim_view_token = extract_claim_view_token(html_body)

        otp =
          build_conn()
          |> get("/agent/auth/claim/view", %{"token" => claim_view_token})
          |> html_response(200)
          |> extract_otp()

        # Enrollment after registration must still prevent issuance or rebinding.
        session = user |> Accounts.generate_user_session_token(%{auth_method: :password}) |> Accounts.get_user_session()
        {:ok, factor} = UserMFA.begin_enrollment(user, session)
        code = NimbleTOTP.verification_code(factor.secret, time: Time.utc_now())
        assert {:ok, _} = UserMFA.confirm_enrollment(user, session, code)
        tokens_before = Repo.aggregate(AccountToken, :count)

        response =
          build_conn()
          |> post("/agent/auth/claim/complete", %{"claim_token" => registration["claim_token"], "otp" => otp})
          |> json_response(403)

        assert response["error"] == "mfa_required"
        assert response["message"] =~ "browser"
        refute Map.has_key?(response, "credential")
        stored = Repo.get!(AgentRegistration, String.replace_prefix(registration["registration_id"], "reg_", ""))
        assert stored.status == :pending
        assert is_nil(stored.claimed_by_user_id)
        assert Repo.aggregate(AccountToken, :count) == tokens_before

        assert %AuthenticatedAccount{account: %{user_id: user_id}} = Authentication.authenticated_subject(existing_key)
        assert user_id == user.id

        if unquote(credential) == "anonymous" do
          assert %AuthenticatedAccount{account: %{user_id: anonymous_user_id}} =
                   Authentication.authenticated_subject(registration["credential"])

          refute anonymous_user_id == user.id
        end
      end
    end

    test "a paused signer leaves the same OTP usable after recovery", %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account], email_verified_at: DateTime.utc_now(:second))
      Repo.update!(Ecto.Changeset.change(user.account, user_id: nil))
      %{claim_token: token, claim_view_token: view} = register_agent(user.email)
      otp = conn |> get("/agent/auth/claim/view", %{"token" => view}) |> html_response(200) |> extract_otp()
      params = %{"claim_token" => token, "otp" => otp}
      stub(Tuist.Environment, :personal_grant_signing_key, fn -> nil end)
      failed = post(build_conn(), "/agent/auth/claim/complete", params)
      assert json_response(failed, 503)["error"] == "temporarily_unavailable"

      key = JOSE.JWK.generate_key({:okp, :Ed25519})
      stub(Tuist.Environment, :personal_grant_public_key, fn -> JOSE.JWK.to_public(key) end)
      stub(Tuist.Environment, :personal_grant_signing_key, fn -> key end)
      assert json_response(post(build_conn(), "/agent/auth/claim/complete", params), 200)["credential"]
    end

    test "renders the OTP page and exchanges the OTP for an access token", %{conn: conn} do
      email = AccountsFixtures.unique_user_email()
      %{claim_token: claim_token, claim_view_token: claim_view_token} = register_agent(email)

      claim_view_conn = get(conn, "/agent/auth/claim/view", %{"token" => claim_view_token})
      claim_view_body = html_response(claim_view_conn, 200)
      otp = extract_otp(claim_view_body)
      assert claim_view_body =~ ~s(id="agent-auth")
      refute claim_view_body =~ "<style>"

      complete_conn = post(build_conn(), "/agent/auth/claim/complete", %{"claim_token" => claim_token, "otp" => otp})

      response = json_response(complete_conn, 200)

      assert response["registration_id"] =~ "reg_"
      assert response["status"] == "claimed"
      assert response["credential_type"] == "access_token"
      assert response["scopes"] == ["mcp"]
      assert is_binary(response["credential"])

      assert %AuthenticatedAccount{
               account: %{user_id: user_id},
               scopes: ["mcp"],
               all_projects: true,
               issued_by: %{id: issued_by_user_id, email: ^email}
             } = Authentication.authenticated_subject(response["credential"])

      assert user_id == issued_by_user_id
    end

    test "claims a SCIM-created account without the authenticator app its organization set up", %{conn: conn} do
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      email = "agent-owner-#{System.unique_integer([:positive])}@corp.example"
      {:ok, user} = Tuist.SCIM.provision_user(AccountsFixtures.organization_fixture(), %{user_name: email})
      now = DateTime.utc_now(:second)

      Repo.insert!(%UserMFA{
        user_id: user.id,
        secret: "s",
        enrollment_session_hash: "h",
        enrollment_expires_at: now,
        confirmed_at: now
      })

      %{claim_token: claim_token, claim_view_token: claim_view_token} = register_agent(email)
      otp = conn |> get("/agent/auth/claim/view", %{"token" => claim_view_token}) |> html_response(200) |> extract_otp()
      complete_conn = post(build_conn(), "/agent/auth/claim/complete", %{"claim_token" => claim_token, "otp" => otp})

      assert json_response(complete_conn, 200)["status"] == "claimed"
      refute UserMFA.enabled?(user)
    end

    test "issues an access token that supports stateless legacy initialization", %{conn: conn} do
      email = AccountsFixtures.unique_user_email()
      %{claim_token: claim_token, claim_view_token: claim_view_token} = register_agent(email)
      stub(MCP, :hit, fn _conn -> {:allow, 1} end)

      claim_view_conn = get(conn, "/agent/auth/claim/view", %{"token" => claim_view_token})
      claim_view_body = html_response(claim_view_conn, 200)
      otp = extract_otp(claim_view_body)

      complete_conn = post(build_conn(), "/agent/auth/claim/complete", %{"claim_token" => claim_token, "otp" => otp})
      access_token = json_response(complete_conn, 200)["credential"]

      mcp_conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{access_token}")
        |> put_req_header("accept", "application/json, text/event-stream")
        |> put_req_header("content-type", "application/json")
        |> post(
          "/mcp",
          JSON.encode!(%{
            "jsonrpc" => "2.0",
            "id" => 1,
            "method" => "initialize",
            "params" => @initialize_params
          })
        )

      response = json_response(mcp_conn, 200)

      assert response["jsonrpc"] == "2.0"
      assert response["id"] == 1
      assert is_map(response["result"])
      assert is_binary(response["result"]["protocolVersion"])
      assert get_resp_header(mcp_conn, "mcp-session-id") == []
    end
  end

  describe "POST /agent/auth/revoke" do
    for linked <- [true, false] do
      test "agent bearer use does not reset operator dormancy (linked: #{linked})", %{conn: conn} do
        user =
          AccountsFixtures.user_fixture(email: "operator@workforce.example", email_verified_at: DateTime.utc_now(:second))

        if !unquote(linked), do: AccountsFixtures.unlink_user(user)
        key = JOSE.JWK.generate_key({:okp, :Ed25519})
        stub(Tuist.Environment, :personal_grant_public_key, fn -> JOSE.JWK.to_public(key) end)
        stub(Tuist.Environment, :personal_grant_signing_key, fn -> key end)
        {provider, assertion} = id_jag(user.email, "operator-agent")
        stub(Tuist.Environment, :agent_auth_trusted_providers, fn -> [provider] end)

        response =
          conn
          |> post("/agent/auth", %{
            "type" => "identity_assertion",
            "assertion_type" => "urn:ietf:params:oauth:token-type:id-jag",
            "assertion" => assertion,
            "requested_credential_type" => "access_token"
          })
          |> json_response(200)

        now = NaiveDateTime.utc_now(:second)
        Repo.update!(Ecto.Changeset.change(user, last_sign_in_at: NaiveDateTime.add(now, -200, :day)))
        assert %AuthenticatedAccount{} = Authentication.authenticated_subject(response["credential"])
        assert [operator] = Accounts.Dormancy.list_disable_candidates(now, {"workforce.example", []})
        assert operator.id == user.id
      end
    end

    test "a delegation without an owner link is bound to its registration", %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account], email_verified_at: DateTime.utc_now(:second))
      Repo.update!(Ecto.Changeset.change(user.account, user_id: nil))
      key = JOSE.JWK.generate_key({:okp, :Ed25519})
      stub(Tuist.Environment, :personal_grant_public_key, fn -> JOSE.JWK.to_public(key) end)
      stub(Tuist.Environment, :personal_grant_signing_key, fn -> key end)
      {provider, assertion, jwk} = id_jag_with_jwk(user.email, "unlinked-agent")
      stub(Tuist.Environment, :agent_auth_trusted_providers, fn -> [provider] end)

      response =
        conn
        |> post("/agent/auth", %{
          "type" => "identity_assertion",
          "assertion_type" => "urn:ietf:params:oauth:token-type:id-jag",
          "assertion" => assertion,
          "requested_credential_type" => "access_token"
        })
        |> json_response(200)

      token = response["credential"]

      assert %AuthenticatedAccount{account: nil, issued_by: person, agent_registration_id: id} =
               Authentication.authenticated_subject(token)

      assert person.id == user.id
      assert Repo.get!(AgentRegistration, id).claimed_by_user_id == user.id

      build_conn()
      |> put_req_header("content-type", "application/logout+jwt")
      |> post("/agent/auth/revoke", logout_token(jwk, "unlinked-logout"))
      |> json_response(200)

      refute Authentication.authenticated_subject(token)
    end

    test "revokes credentials issued for an agent-verified delegation", %{conn: conn} do
      email = AccountsFixtures.unique_user_email()
      {provider, assertion, jwk} = id_jag_with_jwk(email, "jti-to-revoke")
      stub(Tuist.Environment, :agent_auth_trusted_providers, fn -> [provider] end)

      register_conn =
        post(conn, "/agent/auth", %{
          "type" => "identity_assertion",
          "assertion_type" => "urn:ietf:params:oauth:token-type:id-jag",
          "assertion" => assertion,
          "requested_credential_type" => "access_token"
        })

      access_token = json_response(register_conn, 200)["credential"]
      assert %AuthenticatedAccount{} = Authentication.authenticated_subject(access_token)

      logout_token = logout_token(jwk, "jti-logout")

      revoke_conn =
        build_conn()
        |> put_req_header("content-type", "application/logout+jwt")
        |> post("/agent/auth/revoke", logout_token)

      assert json_response(revoke_conn, 200) == %{"revoked_count" => 1}
      assert Authentication.authenticated_subject(access_token) == nil
    end
  end

  defp register_agent(email) do
    {:ok, result} =
      Accounts.create_agent_registration(%{
        email: email,
        requested_credential_type: :access_token,
        claim_view_url: &"https://tuist.dev/agent/auth/claim/view?token=#{&1}",
        registration_ip: "127.0.0.1"
      })

    assert_delivered_email_matches(%{
      to: [{_, ^email}],
      subject: "Your Tuist agent sign-in code",
      html_body: html_body
    })

    %{
      claim_token: result.claim_token,
      claim_view_token: extract_claim_view_token(html_body)
    }
  end

  defp extract_claim_view_token(html_body) do
    [_, encoded_token] = Regex.run(~r{/agent/auth/claim/view\?token=([^"&]+)}, html_body)
    URI.decode_www_form(encoded_token)
  end

  defp extract_otp(html_body) do
    [_, otp] = Regex.run(~r/<div class="otp"[^>]*>\s*(\d{6})\s*<\/div>/, html_body)
    otp
  end

  defp id_jag(email, jti) do
    {provider, assertion, _jwk} = id_jag_with_jwk(email, jti)
    {provider, assertion}
  end

  defp id_jag_with_jwk(email, jti) do
    jwk = JOSE.JWK.generate_key({:rsa, 2048})
    {_, public_jwk} = jwk |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
    public_jwk = Map.put(public_jwk, "kid", "agent-auth-test-key")

    provider = %{
      "issuer" => "https://agent-provider.example.com",
      "jwks" => %{"keys" => [public_jwk]},
      "client_ids" => ["test-agent-client"]
    }

    {provider, sign_agent_auth_jwt(jwk, "oauth-id-jag+jwt", claims(email, jti)), jwk}
  end

  defp logout_token(jwk, jti) do
    sign_agent_auth_jwt(jwk, "logout+jwt", %{
      "iss" => "https://agent-provider.example.com",
      "sub" => "provider-user-1",
      "aud" => "http://www.example.com",
      "client_id" => "test-agent-client",
      "jti" => jti,
      "iat" => DateTime.to_unix(DateTime.utc_now()),
      "exp" => DateTime.utc_now() |> DateTime.add(300, :second) |> DateTime.to_unix(),
      "events" => %{
        "https://schemas.workos.com/events/agent/auth/identity/assertion/revoked" => %{}
      }
    })
  end

  defp claims(email, jti) do
    %{
      "iss" => "https://agent-provider.example.com",
      "sub" => "provider-user-1",
      "aud" => "http://www.example.com",
      "client_id" => "test-agent-client",
      "jti" => jti,
      "auth_time" => DateTime.to_unix(DateTime.utc_now()),
      "iat" => DateTime.to_unix(DateTime.utc_now()),
      "exp" => DateTime.utc_now() |> DateTime.add(300, :second) |> DateTime.to_unix(),
      "email" => email,
      "email_verified" => true
    }
  end

  defp sign_agent_auth_jwt(jwk, typ, claims) do
    jwt = JOSE.JWT.from_map(claims)
    jws = %{"alg" => "RS256", "kid" => "agent-auth-test-key", "typ" => typ}
    {_, token} = jwk |> JOSE.JWT.sign(jws, jwt) |> JOSE.JWS.compact()
    token
  end
end
