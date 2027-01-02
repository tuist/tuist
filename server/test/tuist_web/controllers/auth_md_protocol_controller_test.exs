defmodule TuistWeb.AuthMdProtocolControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Accounts.AgentRegistration
  alias Tuist.Accounts.AgentRegistrationEvent
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.UserMFA
  alias Tuist.Accounts.Workers.ExpireAgentRegistrationWorker
  alias Tuist.Authentication
  alias Tuist.Repo
  alias Tuist.Time
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistWeb.Authentication, as: WebAuthentication
  alias TuistWeb.AuthenticationPlug
  alias TuistWeb.RateLimit.AgentAuth, as: AgentAuthRateLimit

  @jwt_bearer_grant "urn:ietf:params:oauth:grant-type:jwt-bearer"
  @claim_grant "urn:workos:agent-auth:grant-type:claim"

  setup do
    stub(Tuist.Environment, :agent_auth_trusted_providers, fn -> [] end)
    stub(Tuist.Environment, :app_url, fn -> "https://tuist.dev" end)

    stub(Tuist.Environment, :app_url, fn options ->
      if Keyword.get(options, :route_type) == :app do
        "http://www.example.com"
      else
        "https://tuist.dev#{Keyword.get(options, :path, "")}"
      end
    end)

    stub(AgentAuthRateLimit, :hit, fn _conn -> {:allow, 1} end)
    stub(AgentAuthRateLimit, :hit, fn _conn, _subject -> {:allow, 1} end)
    stub(AgentAuthRateLimit, :hit_registration, fn _conn, _registration_type -> {:allow, 1} end)
    :ok
  end

  test "anonymous browser claim moves the key only to an explicitly authorized organization", %{conn: conn} do
    owner = AccountsFixtures.user_fixture(email_verified_at: DateTime.utc_now(:second))
    user = AccountsFixtures.unlink_user(owner)
    other = AccountsFixtures.organization_fixture()
    registration = conn |> post("/agent/identity", %{"type" => "anonymous"}) |> json_response(200)

    claim =
      build_conn()
      |> post("/agent/identity/claim", %{"claim_token" => registration["claim_token"], "email" => user.email})
      |> json_response(200)
      |> Map.fetch!("claim_attempt")

    page = build_conn() |> log_in_user(user) |> get(claim["verification_uri"])
    body = html_response(page, 200)
    assert body =~ ~s(name="account_handle")
    assert body =~ "Organization handle"

    submit = fn handle ->
      page
      |> recycle()
      |> post("/agent/identity/claim/complete", %{
        "_csrf_token" => extract_hidden_value(body, "_csrf_token"),
        "claim_attempt_token" => extract_hidden_value(body, "claim_attempt_token"),
        "user_code" => claim["user_code"],
        "account_handle" => handle
      })
    end

    assert html_response(submit.(other.account.name), 403) =~ "Organization unavailable"
    assert html_response(submit.(owner.account.name), 200) =~ "Agent authorized"
    stored = Repo.get!(AgentRegistration, String.replace_prefix(registration["registration_id"], "reg_", ""))
    key = Repo.get!(Tuist.Accounts.AccountToken, stored.account_token_id)
    assert key.account_id == owner.account.id and key.created_by_user_id == user.id
    assert key.created_by_account_id == nil

    {:ok, organization} = Accounts.get_organization_by_id(owner.account.organization_id)
    :ok = Accounts.add_user_to_organization(AccountsFixtures.user_fixture(), organization, role: :admin)
    {:ok, _} = Accounts.delete_account_token(key)
    assert {:error, :dependent_credentials} = Accounts.delete_user(user)
    stub(Time, :utc_now, fn -> DateTime.add(stored.claim_token_expires_at, 1, :hour) end)
    assert {:ok, _} = Accounts.delete_user(user)
  end

  test "completes anonymous registration, browser claim, refresh, and revocation", %{conn: conn} do
    registration = conn |> post("/agent/identity", %{"type" => "anonymous"}) |> json_response(200)

    assert registration["registration_type"] == "anonymous"
    assert registration["identity_assertion"]
    assert registration["claim_token"] =~ "clm_"
    assert registration["pre_claim_scopes"] == ["mcp"]

    internal_registration_id = String.replace_prefix(registration["registration_id"], "reg_", "")
    assert_enqueued(worker: ExpireAgentRegistrationWorker, args: %{registration_id: internal_registration_id})

    pre_claim = exchange_assertion(registration["identity_assertion"])
    assert pre_claim["scope"] == "mcp"
    assert %AuthenticatedAccount{} = Authentication.authenticated_subject(pre_claim["access_token"])

    pre_claim_conn = load_mcp_authentication(pre_claim["access_token"])
    assert WebAuthentication.current_user(pre_claim_conn) == nil

    email = AccountsFixtures.unique_user_email()
    user = AccountsFixtures.user_fixture(email: email)

    claim =
      build_conn()
      |> post("/agent/identity/claim", %{
        "claim_token" => registration["claim_token"],
        "email" => email
      })
      |> json_response(200)

    assert claim["status"] == "initiated"
    assert claim["claim_attempt"]["user_code"] =~ ~r/^\d{6}$/

    assert String.starts_with?(
             claim["claim_attempt"]["verification_uri"],
             "http://www.example.com/agent/identity/claim?claim_attempt_token="
           )

    claim_page_conn =
      build_conn()
      |> log_in_user(user)
      |> get(claim["claim_attempt"]["verification_uri"])

    claim_page = html_response(claim_page_conn, 200)
    assert claim_page =~ "Authorize this agent?"
    assert claim_page =~ email
    assert claim_page =~ ~s(id="agent-auth")
    assert claim_page =~ ~s(class="noora-button")
    refute claim_page =~ "<style>"
    refute claim_page =~ claim["claim_attempt"]["user_code"]

    csrf_token = extract_hidden_value(claim_page, "_csrf_token")
    claim_attempt_token = extract_hidden_value(claim_page, "claim_attempt_token")

    authorized_page =
      claim_page_conn
      |> recycle()
      |> post("/agent/identity/claim/complete", %{
        "_csrf_token" => csrf_token,
        "claim_attempt_token" => claim_attempt_token,
        "user_code" => claim["claim_attempt"]["user_code"]
      })
      |> html_response(200)

    assert authorized_page =~ "Agent authorized"
    refute authorized_page =~ ~s(data-part="status-icon")

    already_claimed_page =
      build_conn()
      |> log_in_user(user)
      |> get(claim["claim_attempt"]["verification_uri"])
      |> html_response(200)

    assert already_claimed_page =~ "Already authorized"
    refute already_claimed_page =~ ~s(data-part="status-icon")

    claimed = poll_claim(registration["claim_token"])
    assert claimed["scope"] == "mcp"
    assert claimed["identity_assertion"]

    assert Authentication.authenticated_subject(pre_claim["access_token"]) == nil

    assert %AuthenticatedAccount{issued_by: %{id: issued_by_id}} =
             Authentication.authenticated_subject(claimed["access_token"])

    assert issued_by_id == user.id

    claimed_conn = load_mcp_authentication(claimed["access_token"])
    assert WebAuthentication.current_user(claimed_conn).id == user.id

    event_types =
      Repo.all(
        from(e in AgentRegistrationEvent,
          where: e.agent_registration_id == ^internal_registration_id,
          select: e.event_type
        )
      )

    for event_type <- [
          :created,
          :assertion_issued,
          :token_issued,
          :claim_requested,
          :user_code_minted,
          :claim_confirmed
        ] do
      assert event_type in event_types
    end

    refreshed = exchange_assertion(claimed["identity_assertion"])
    assert refreshed["access_token"] != claimed["access_token"]

    revoke_conn =
      post(build_conn(), "/oauth2/revoke", %{"token" => refreshed["access_token"], "token_type_hint" => "access_token"})

    assert response(revoke_conn, 200) == ""
    assert Authentication.authenticated_subject(refreshed["access_token"]) == nil
    assert Authentication.authenticated_subject(claimed["access_token"])

    hinted_revoke =
      post(build_conn(), "/oauth2/revoke", %{"token" => claimed["access_token"], "token_type_hint" => "refresh_token"})

    assert response(hinted_revoke, 200) == ""
    assert Authentication.authenticated_subject(claimed["access_token"]) == nil
  end

  test "stops honoring the claim token once the outer claim window closes", %{conn: conn} do
    registration = conn |> post("/agent/identity", %{"type" => "anonymous"}) |> json_response(200)
    internal_registration_id = String.replace_prefix(registration["registration_id"], "reg_", "")

    email = AccountsFixtures.unique_user_email()
    user = AccountsFixtures.user_fixture(email: email)

    claim =
      build_conn()
      |> post("/agent/identity/claim", %{"claim_token" => registration["claim_token"], "email" => email})
      |> json_response(200)

    complete_browser_claim(user, claim["claim_attempt"], claim["claim_attempt"]["user_code"])

    assert poll_claim(registration["claim_token"])["scope"] == "mcp"

    AgentRegistration
    |> Repo.get!(internal_registration_id)
    |> Ecto.Changeset.change(
      claim_token_expires_at: DateTime.utc_now() |> DateTime.add(-1, :second) |> DateTime.truncate(:second)
    )
    |> Repo.update!()

    expired =
      build_conn()
      |> post("/oauth2/token", %{"grant_type" => @claim_grant, "claim_token" => registration["claim_token"]})
      |> json_response(400)

    assert expired["error"] == "expired_token"
  end

  test "does not revoke a session when the token is not signed by Tuist", %{conn: conn} do
    registration = conn |> post("/agent/identity", %{"type" => "anonymous"}) |> json_response(200)
    issued = exchange_assertion(registration["identity_assertion"])

    assert %AuthenticatedAccount{} = Authentication.authenticated_subject(issued["access_token"])

    jti = JOSE.JWT.peek_payload(issued["access_token"]).fields["jti"]

    {_alg, forged} =
      {:rsa, 2048}
      |> JOSE.JWK.generate_key()
      |> JOSE.JWT.sign(%{"alg" => "RS256"}, %{"jti" => jti})
      |> JOSE.JWS.compact()

    forged_revoke =
      post(build_conn(), "/oauth2/revoke", %{"token" => forged, "token_type_hint" => "access_token"})

    # Not a Tuist-signed protocol credential, so it falls through to the
    # authorization server flow, which requires client authentication.
    assert json_response(forged_revoke, 400)["error"] == "invalid_request"
    assert %AuthenticatedAccount{} = Authentication.authenticated_subject(issued["access_token"])

    real_revoke =
      post(build_conn(), "/oauth2/revoke", %{"token" => issued["access_token"], "token_type_hint" => "access_token"})

    assert response(real_revoke, 200) == ""
    assert Authentication.authenticated_subject(issued["access_token"]) == nil
  end

  test "agent polls and assertions report a paused signer as retryable" do
    user = AccountsFixtures.user_fixture(preload: [:account], email_verified_at: DateTime.utc_now(:second))

    registration =
      build_conn()
      |> post("/agent/identity", %{"type" => "service_auth", "login_hint" => user.email})
      |> json_response(200)

    complete_browser_claim(user, registration["claim"], registration["claim"]["user_code"])
    Repo.update!(Ecto.Changeset.change(user.account, user_id: nil))
    stub(Tuist.Environment, :personal_grant_signing_key, fn -> nil end)
    poll = %{"grant_type" => @claim_grant, "claim_token" => registration["claim_token"]}
    assert json_response(post(build_conn(), "/oauth2/token", poll), 503)["error"] == "temporarily_unavailable"

    key = JOSE.JWK.generate_key({:okp, :Ed25519})
    stub(Tuist.Environment, :personal_grant_public_key, fn -> JOSE.JWK.to_public(key) end)
    stub(Tuist.Environment, :personal_grant_signing_key, fn -> key end)
    stub(Time, :utc_now, fn -> DateTime.add(DateTime.utc_now(), 10, :second) end)
    claimed = poll_claim(registration["claim_token"])
    stub(Tuist.Environment, :personal_grant_signing_key, fn -> nil end)
    exchange = %{"grant_type" => @jwt_bearer_grant, "assertion" => claimed["identity_assertion"]}
    assert json_response(post(build_conn(), "/oauth2/token", exchange), 503)["error"] == "temporarily_unavailable"
  end

  test "service_auth returns the ceremony immediately and completes through a signed-in session" do
    email = AccountsFixtures.unique_user_email()
    user = AccountsFixtures.user_fixture(email: email)

    registration =
      build_conn()
      |> post("/agent/identity", %{"type" => "service_auth", "login_hint" => email})
      |> json_response(200)

    assert registration["registration_type"] == "service_auth"
    refute Map.has_key?(registration, "identity_assertion")
    assert registration["claim"]["user_code"] =~ ~r/^\d{6}$/

    duplicate_claim =
      build_conn()
      |> post("/agent/identity/claim", %{
        "claim_token" => registration["claim_token"],
        "email" => email
      })
      |> json_response(409)

    assert duplicate_claim["error"] == "claimed_or_in_flight"

    complete_browser_claim(user, registration["claim"], registration["claim"]["user_code"])

    claimed = poll_claim(registration["claim_token"])
    assert claimed["identity_assertion"]

    assert %AuthenticatedAccount{issued_by: %{id: issued_by_id}} =
             Authentication.authenticated_subject(claimed["access_token"])

    assert issued_by_id == user.id
  end

  test "a user code handed to the agent cannot complete the emailed-code claim" do
    email = AccountsFixtures.unique_user_email()
    user = AccountsFixtures.user_fixture(email: email)

    service_auth =
      build_conn()
      |> post("/agent/identity", %{"type" => "service_auth", "login_hint" => email})
      |> json_response(200)

    anonymous = build_conn() |> post("/agent/identity", %{"type" => "anonymous"}) |> json_response(200)

    anonymous_claim =
      build_conn()
      |> post("/agent/identity/claim", %{"claim_token" => anonymous["claim_token"], "email" => email})
      |> json_response(200)

    for {claim_token, user_code} <- [
          {service_auth["claim_token"], service_auth["claim"]["user_code"]},
          {anonymous["claim_token"], anonymous_claim["claim_attempt"]["user_code"]}
        ] do
      response =
        build_conn()
        |> post("/agent/auth/claim/complete", %{"claim_token" => claim_token, "otp" => user_code})
        |> json_response(404)

      assert response["error"] == "invalid_claim_token"
    end

    refute Repo.exists?(from(r in AgentRegistration, where: r.claimed_by_user_id == ^user.id))
  end

  test "requires a recent provider authentication and a user confirmation for first linking", %{conn: conn} do
    email = AccountsFixtures.unique_user_email()
    user = AccountsFixtures.user_fixture(email: email)
    {provider, assertion, jwk} = id_jag(email, "provider-first-link")
    stub(Tuist.Environment, :agent_auth_trusted_providers, fn -> [provider] end)

    identity_conn =
      post(conn, "/agent/identity", %{
        "type" => "identity_assertion",
        "assertion_type" => "urn:ietf:params:oauth:token-type:id-jag",
        "assertion" => assertion
      })

    response = json_response(identity_conn, 401)
    assert response["error"] == "interaction_required"
    assert identity_conn |> get_resp_header("www-authenticate") |> hd() =~ "interaction_required"

    {provider, repeated_assertion, _jwk} = id_jag(email, "provider-first-link-repeated", jwk: jwk)
    stub(Tuist.Environment, :agent_auth_trusted_providers, fn -> [provider] end)

    repeated_response =
      build_conn()
      |> post("/agent/identity", %{
        "type" => "identity_assertion",
        "assertion_type" => "urn:ietf:params:oauth:token-type:id-jag",
        "assertion" => repeated_assertion
      })
      |> json_response(401)

    assert repeated_response["registration_id"] == response["registration_id"]
    assert repeated_response["claim_token"] != response["claim_token"]

    complete_browser_claim(user, repeated_response["claim"], repeated_response["claim"]["user_code"])
    claimed = poll_claim(repeated_response["claim_token"])
    assert claimed["access_token"]

    {provider, stale_assertion, _jwk} = id_jag(AccountsFixtures.unique_user_email(), "stale", auth_age: 7200)
    stub(Tuist.Environment, :agent_auth_trusted_providers, fn -> [provider] end)

    stale_conn =
      post(build_conn(), "/agent/identity", %{
        "type" => "identity_assertion",
        "assertion_type" => "urn:ietf:params:oauth:token-type:id-jag",
        "assertion" => stale_assertion
      })

    stale_response = json_response(stale_conn, 401)
    assert stale_response["error"] == "login_required"
    assert stale_response["max_age"] == 3600
  end

  test "returns a structured error when the identity registration fails unexpectedly", %{conn: conn} do
    email = AccountsFixtures.unique_user_email()
    {provider, assertion, _jwk} = id_jag(email, "provider-insert-failure")
    stub(Tuist.Environment, :agent_auth_trusted_providers, fn -> [provider] end)

    stub(Accounts, :create_protocol_agent_registration, fn _attrs ->
      {:error, Ecto.Changeset.change(%AgentRegistration{})}
    end)

    response =
      conn
      |> post("/agent/identity", %{
        "type" => "identity_assertion",
        "assertion_type" => "urn:ietf:params:oauth:token-type:id-jag",
        "assertion" => assertion
      })
      |> json_response(500)

    assert response["error"] == "server_error"
  end

  test "accepts a signed security event and revokes the whole provider delegation", %{conn: conn} do
    email = AccountsFixtures.unique_user_email()
    {provider, assertion, jwk} = id_jag(email, "provider-registration")
    stub(Tuist.Environment, :agent_auth_trusted_providers, fn -> [provider] end)

    identity =
      conn
      |> post("/agent/identity", %{
        "type" => "identity_assertion",
        "assertion_type" => "urn:ietf:params:oauth:token-type:id-jag",
        "assertion" => assertion
      })
      |> json_response(200)

    token = exchange_assertion(identity["identity_assertion"])["access_token"]
    assert Authentication.authenticated_subject(token)

    event = security_event(jwk, "event-1")

    event_conn =
      build_conn()
      |> put_req_header("content-type", "application/secevent+jwt")
      |> post("/agent/event/notify", event)

    assert response(event_conn, 202) == ""
    assert Authentication.authenticated_subject(token) == nil
    assert exchange_assertion_error(identity["identity_assertion"])["error"] == "invalid_grant"

    replay_conn =
      build_conn()
      |> put_req_header("content-type", "application/secevent+jwt")
      |> post("/agent/event/notify", event)

    assert json_response(replay_conn, 400)["err"] == "invalid_request"

    invalid_key_event = security_event(jwk, "event-invalid-key", kid: "unknown-key")

    invalid_key_conn =
      build_conn()
      |> put_req_header("content-type", "application/secevent+jwt")
      |> post("/agent/event/notify", invalid_key_event)

    assert json_response(invalid_key_conn, 400)["err"] == "invalid_key"
  end

  test "a revoked delegation cannot be claimed again with a still-valid user code", %{conn: conn} do
    email = AccountsFixtures.unique_user_email()
    user = AccountsFixtures.user_fixture(email: email)
    {provider, assertion, jwk} = id_jag(email, "provider-revoked-reclaim")
    stub(Tuist.Environment, :agent_auth_trusted_providers, fn -> [provider] end)

    response =
      conn
      |> post("/agent/identity", %{
        "type" => "identity_assertion",
        "assertion_type" => "urn:ietf:params:oauth:token-type:id-jag",
        "assertion" => assertion
      })
      |> json_response(401)

    claim_page_conn = build_conn() |> log_in_user(user) |> get(response["claim"]["verification_uri"])
    body = html_response(claim_page_conn, 200)

    confirm_params = %{
      "_csrf_token" => extract_hidden_value(body, "_csrf_token"),
      "claim_attempt_token" => extract_hidden_value(body, "claim_attempt_token"),
      "user_code" => response["claim"]["user_code"]
    }

    claim_page_conn |> recycle() |> post("/agent/identity/claim/complete", confirm_params) |> html_response(200)
    assert poll_claim(response["claim_token"])["access_token"]

    event_conn =
      build_conn()
      |> put_req_header("content-type", "application/secevent+jwt")
      |> post("/agent/event/notify", security_event(jwk, "event-revoked-reclaim"))

    assert response(event_conn, 202) == ""

    registration_id = String.replace_prefix(response["registration_id"], "reg_", "")
    assert Repo.get!(AgentRegistration, registration_id).status == :revoked

    claim_page_conn |> recycle() |> post("/agent/identity/claim/complete", confirm_params)

    assert Repo.get!(AgentRegistration, registration_id).status == :revoked
  end

  # Repeated id_jag exchanges reuse the existing delegation rather than inserting
  # a new claimed registration, which is what keeps revoke_provider_delegation/2's
  # per-registration loop off an unbounded set. If this ever starts accumulating,
  # that loop becomes a request-path N+1 and should be bulked.
  test "reuses the existing delegation across repeated identity exchanges" do
    email = AccountsFixtures.unique_user_email()
    {provider, first_assertion, jwk} = id_jag(email, "provider-registration-1")
    stub(Tuist.Environment, :agent_auth_trusted_providers, fn -> [provider] end)
    {_provider, second_assertion, _jwk} = id_jag(email, "provider-registration-2", jwk: jwk)

    tokens =
      Enum.map([first_assertion, second_assertion], fn assertion ->
        identity =
          build_conn()
          |> post("/agent/identity", %{
            "type" => "identity_assertion",
            "assertion_type" => "urn:ietf:params:oauth:token-type:id-jag",
            "assertion" => assertion
          })
          |> json_response(200)

        exchange_assertion(identity["identity_assertion"])["access_token"]
      end)

    registration_ids =
      Repo.all(
        from(r in AgentRegistration,
          where: r.registration_type == :agent_provider and r.subject == "provider-user-1",
          select: r.id
        )
      )

    assert length(registration_ids) == 1
    assert Enum.all?(tokens, &Authentication.authenticated_subject/1)

    event_conn =
      build_conn()
      |> put_req_header("content-type", "application/secevent+jwt")
      |> post("/agent/event/notify", security_event(jwk, "event-multi"))

    assert response(event_conn, 202) == ""

    for token <- tokens do
      assert Authentication.authenticated_subject(token) == nil
    end

    assert Repo.all(from(r in AgentRegistration, where: r.id in ^registration_ids, select: r.status)) ==
             [:revoked]
  end

  test "publishes the service public signing key" do
    jwks = build_conn() |> get("/.well-known/jwks.json") |> json_response(200)

    assert [%{"kty" => "EC", "crv" => "P-256", "kid" => kid, "alg" => "ES256", "use" => "sig"}] =
             Map.get(jwks, "keys", [])

    assert is_binary(kid)
  end

  test "a browser claim is refused once its session was revoked" do
    user = AccountsFixtures.user_fixture()
    registration = build_conn() |> post("/agent/identity", %{"type" => "anonymous"}) |> json_response(200)

    claim =
      build_conn()
      |> post("/agent/identity/claim", %{"claim_token" => registration["claim_token"], "email" => user.email})
      |> json_response(200)

    params = claim["claim_attempt"]["verification_uri"] |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

    session =
      user |> Accounts.generate_user_session_token(%{auth_method: :password}) |> Accounts.get_user_session()

    attrs = %{
      claim_view_token: params["claim_attempt_token"],
      user_code: claim["claim_attempt"]["user_code"],
      user: user,
      user_session: session
    }

    UserMFA.revoke_sessions(user)
    assert {:error, :mfa_required} = Accounts.confirm_protocol_agent_claim(attrs)
    stored = Repo.get!(AgentRegistration, String.replace_prefix(registration["registration_id"], "reg_", ""))
    assert stored.status == :pending
  end

  @tag :agent_claim_mfa
  test "browser claims require authoritative MFA proof but accept a verified session" do
    user = AccountsFixtures.user_fixture()
    registration = build_conn() |> post("/agent/identity", %{"type" => "anonymous"}) |> json_response(200)

    claim =
      build_conn()
      |> post("/agent/identity/claim", %{"claim_token" => registration["claim_token"], "email" => user.email})
      |> json_response(200)

    params = claim["claim_attempt"]["verification_uri"] |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    claim_view_token = params["claim_attempt_token"]

    session =
      user |> Accounts.generate_user_session_token(%{auth_method: :password}) |> Accounts.get_user_session()

    {:ok, factor} = UserMFA.begin_enrollment(user, session)
    code = NimbleTOTP.verification_code(factor.secret, time: Time.utc_now())
    {:ok, %{recovery_codes: [recovery_code | _]}} = UserMFA.confirm_enrollment(user, session, code)

    attrs = %{claim_view_token: claim_view_token, user_code: claim["claim_attempt"]["user_code"], user: user}

    # A stale struct with forged proof must not replace the persisted session.
    assert {:error, :mfa_required} =
             Accounts.confirm_protocol_agent_claim(
               Map.put(attrs, :user_session, %{session | mfa_verified_at: Time.utc_now()})
             )

    other_user = AccountsFixtures.user_fixture()
    other_token = Accounts.generate_user_session_token(other_user, %{auth_method: :password})
    other_session = Accounts.get_user_session(other_token)

    assert {:error, :mfa_required} =
             Accounts.confirm_protocol_agent_claim(Map.put(attrs, :user_session, other_session))

    stored = Repo.get!(AgentRegistration, String.replace_prefix(registration["registration_id"], "reg_", ""))
    assert stored.status == :pending
    assert is_nil(stored.claimed_by_user_id)

    pending =
      post(build_conn(), "/users/log_in", %{
        "user" => %{"email" => user.email, "password" => AccountsFixtures.valid_user_password()}
      })

    assert redirected_to(pending) == "/users/mfa"
    refute get_session(pending, :user_token)

    denied =
      pending
      |> recycle()
      |> post("/agent/identity/claim/complete", %{
        "claim_attempt_token" => claim_view_token,
        "user_code" => claim["claim_attempt"]["user_code"]
      })

    assert redirected_to(denied) == "/users/log_in"
    assert Repo.get!(AgentRegistration, stored.id).status == :pending

    verified = pending |> recycle() |> post("/users/mfa", %{"mfa_code" => recovery_code})
    assert get_session(verified, :user_token)

    conn =
      verified
      |> recycle()
      |> post("/agent/identity/claim/complete", %{
        "claim_attempt_token" => claim_view_token,
        "user_code" => claim["claim_attempt"]["user_code"]
      })

    assert html_response(conn, 200) =~ "Agent authorized"
    assert Repo.get!(AgentRegistration, stored.id).claimed_by_user_id == user.id
  end

  @tag :sso_credential_boundary
  test "agent claim requires this session's issuer, not a historical linked identity" do
    user = AccountsFixtures.user_fixture(email: "member-#{System.unique_integer([:positive])}@authmd-sso-claim.example")

    organization =
      AccountsFixtures.organization_fixture(
        creator: user,
        sso_provider: :okta,
        sso_organization_id: "authmd-sso-claim.example",
        sso_login_domain: "authmd-sso-claim.example",
        sso_login_domain_verified_at: DateTime.truncate(DateTime.utc_now(), :second),
        oauth2_client_id: "local-client",
        oauth2_client_secret: "local-secret"
      )

    {:ok, _} = Accounts.update_organization(organization, %{sso_enforced: true})

    AccountsFixtures.oauth2_identity_fixture(
      user: user,
      provider: :okta,
      provider_organization_id: "authmd-sso-claim.example"
    )

    registration = build_conn() |> post("/agent/identity", %{"type" => "anonymous"}) |> json_response(200)

    claim =
      build_conn()
      |> post("/agent/identity/claim", %{"claim_token" => registration["claim_token"], "email" => user.email})
      |> json_response(200)

    claim_attempt_token =
      claim["claim_attempt"]["verification_uri"] |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

    for workspace <- ["authmd-wrong.example", "authmd-sso-claim.example"] do
      token =
        Accounts.generate_user_session_token(user, %{
          auth_method: :okta,
          provider_organization_id: workspace,
          sso_organization_id: organization.id
        })

      conn =
        build_conn()
        |> init_test_session(%{user_token: token, auth_method: :okta})
        |> post("/agent/identity/claim/complete", %{
          "claim_attempt_token" => claim_attempt_token["claim_attempt_token"],
          "user_code" => claim["claim_attempt"]["user_code"]
        })

      if workspace == "authmd-wrong.example" do
        assert html_response(conn, 403) =~ "Single sign-on required"

        assert Repo.get!(AgentRegistration, String.replace_prefix(registration["registration_id"], "reg_", "")).status ==
                 :pending
      else
        assert html_response(conn, 200) =~ "Agent authorized"
      end
    end
  end

  defp load_mcp_authentication(access_token) do
    conn = %{build_conn() | request_path: "/mcp"}

    conn
    |> put_req_header("authorization", "Bearer #{access_token}")
    |> AuthenticationPlug.call(:load_authenticated_subject)
  end

  defp complete_browser_claim(user, claim, user_code) do
    claim_page_conn = build_conn() |> log_in_user(user) |> get(claim["verification_uri"])
    body = html_response(claim_page_conn, 200)

    claim_page_conn
    |> recycle()
    |> post("/agent/identity/claim/complete", %{
      "_csrf_token" => extract_hidden_value(body, "_csrf_token"),
      "claim_attempt_token" => extract_hidden_value(body, "claim_attempt_token"),
      "user_code" => user_code
    })
    |> html_response(200)
  end

  defp exchange_assertion(assertion) do
    build_conn()
    |> post("/oauth2/token", %{
      "grant_type" => @jwt_bearer_grant,
      "assertion" => assertion,
      "resource" => "http://www.example.com/mcp"
    })
    |> json_response(200)
  end

  defp exchange_assertion_error(assertion) do
    build_conn()
    |> post("/oauth2/token", %{
      "grant_type" => @jwt_bearer_grant,
      "assertion" => assertion,
      "resource" => "http://www.example.com/mcp"
    })
    |> json_response(400)
  end

  defp poll_claim(claim_token) do
    build_conn()
    |> post("/oauth2/token", %{"grant_type" => @claim_grant, "claim_token" => claim_token})
    |> json_response(200)
  end

  defp extract_hidden_value(html, name) do
    [_, value] = Regex.run(~r/name="#{name}" value="([^"]+)"/, html)
    value
  end

  defp id_jag(email, jti, opts \\ []) do
    jwk = Keyword.get_lazy(opts, :jwk, fn -> JOSE.JWK.generate_key({:rsa, 2048}) end)
    {_, public_jwk} = jwk |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
    public_jwk = Map.put(public_jwk, "kid", "auth-md-provider-test-key")

    provider = %{
      "issuer" => "https://agent-provider.authmd-example.com",
      "display_name" => "Example Agent Provider",
      "jwks" => %{"keys" => [public_jwk]},
      "client_ids" => ["test-agent-client"]
    }

    now = DateTime.to_unix(DateTime.utc_now())

    claims = %{
      "iss" => "https://agent-provider.authmd-example.com",
      "sub" => "provider-user-1",
      "aud" => "http://www.example.com",
      "client_id" => "test-agent-client",
      "jti" => jti,
      "iat" => now,
      "exp" => now + 300,
      "auth_time" => now - Keyword.get(opts, :auth_age, 0),
      "email" => email,
      "email_verified" => true
    }

    {provider, sign_provider_jwt(jwk, "oauth-id-jag+jwt", claims), jwk}
  end

  defp security_event(jwk, jti, opts \\ []) do
    now = DateTime.to_unix(DateTime.utc_now())

    sign_provider_jwt(
      jwk,
      "secevent+jwt",
      %{
        "iss" => "https://agent-provider.authmd-example.com",
        "sub" => "provider-user-1",
        "aud" => "http://www.example.com",
        "jti" => jti,
        "iat" => now,
        "events" => %{
          "https://schemas.workos.com/events/agent/auth/identity/assertion/revoked" => %{}
        }
      },
      kid: Keyword.get(opts, :kid, "auth-md-provider-test-key")
    )
  end

  defp sign_provider_jwt(jwk, typ, claims, opts \\ []) do
    jws = %{"alg" => "RS256", "kid" => Keyword.get(opts, :kid, "auth-md-provider-test-key"), "typ" => typ}
    {_, token} = jwk |> JOSE.JWT.sign(jws, JOSE.JWT.from_map(claims)) |> JOSE.JWS.compact()
    token
  end
end
