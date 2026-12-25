defmodule Tuist.Authentication.PersonalGrantTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Boruta.Ecto.Token
  alias Tuist.Accounts
  alias Tuist.Accounts.AgentAuth
  alias Tuist.Accounts.AgentAuthCredential
  alias Tuist.Accounts.AgentRegistration
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Authentication
  alias Tuist.Authentication.SubjectCache
  alias Tuist.Authorization
  alias Tuist.Environment
  alias Tuist.Guardian
  alias Tuist.OAuth.Clients
  alias Tuist.Repo
  alias Tuist.Sandboxes.Ports
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.SandboxesFixtures

  setup do
    key = JOSE.JWK.generate_key({:okp, :Ed25519})
    stub(Environment, :personal_grant_public_key, fn -> JOSE.JWK.to_public(key) end)
    user = AccountsFixtures.user_fixture(preload: [:account])
    {:ok, client} = Clients.create_client(%{name: "personal", redirect_uris: ["https://example.com/cb"]})
    now = System.system_time(:second)

    claims = %{
      "iss" => "tuist",
      "aud" => "tuist-api",
      "type" => "personal",
      "typ" => "access_token",
      "sub" => to_string(user.id),
      "user_id" => user.id,
      "jti" => UUIDv7.generate(),
      "iat" => now,
      "auth_time" => now - 100,
      "exp" => now + 600,
      "client_id" => client.id,
      "scopes" => ["mcp"],
      "all_projects" => true
    }

    %{key: key, claims: claims, user: user, client: client}
  end

  defp sign(key, claims) do
    {_, token} = key |> JOSE.JWT.sign(%{"alg" => "EdDSA", "typ" => "tuist-personal+jwt"}, claims) |> JOSE.JWS.compact()
    token
  end

  defp oauth(ctx, attrs \\ %{}, scope \\ "mcp") do
    token = sign(ctx.key, Map.merge(ctx.claims, attrs))

    Repo.insert!(%Token{
      value: token,
      client_id: ctx.client.id,
      sub: to_string(ctx.user.id),
      type: "access_token",
      scope: scope,
      expires_at: ctx.claims["exp"]
    })

    token
  end

  test "an unrelated account with the same numeric ID never becomes the subject", ctx do
    id = 9_000_000_000 + System.unique_integer([:positive])
    user = Repo.insert!(%Accounts.User{id: id, email: "person#{id}@example.com"})
    Repo.insert!(%Accounts.Account{id: id, name: "other#{id}", billing_email: ctx.user.email})
    claims = %{ctx.claims | "user_id" => id, "sub" => to_string(id)}
    token = oauth(%{ctx | user: user, claims: claims})
    refute Authentication.authenticated_subject(token)
    linked = Repo.insert!(%Accounts.Account{user_id: id, name: "person#{id}", billing_email: user.email})
    assert %AuthenticatedAccount{account: account} = Authentication.authenticated_subject(token)
    assert account.id == linked.id
  end

  test "only the dedicated verifier accepts the scoped credential", ctx do
    token = oauth(ctx)
    assert {:error, _} = Guardian.decode_and_verify(token)
    assert {:ok, claims} = Authentication.access_claims(token)
    assert claims == ctx.claims

    assert %AuthenticatedAccount{issued_by: issuer, account: account, scopes: ["mcp"]} =
             Authentication.authenticated_subject(token)

    assert issuer.id == ctx.user.id
    assert account.id == ctx.user.account.id

    refute Authorization.Checks.scopes_granted(
             Authentication.authenticated_subject(token),
             account,
             "account:organizations:write"
           )

    stub(Environment, :personal_grant_public_key, fn -> nil end)
    refute Authentication.authenticated_subject(token)
    stub(Environment, :personal_grant_public_key, fn -> JOSE.JWK.to_public(JOSE.JWK.generate_key({:okp, :Ed25519})) end)
    refute Authentication.authenticated_subject(token)
  end

  test "a signed but inconsistent grant cannot fall back to another principal", ctx do
    other = AccountsFixtures.user_fixture()

    for attrs <- [
          %{"type" => "account"},
          %{"typ" => "refresh_token"},
          %{"typ" => "cache"},
          %{"iss" => "other"},
          %{"aud" => "other"},
          %{"exp" => ctx.claims["iat"]},
          %{"nbf" => ctx.claims["exp"]},
          %{"sub" => to_string(other.id)},
          %{"user_id" => other.id},
          %{"client_id" => Ecto.UUID.generate()},
          %{"agent_registration_id" => UUIDv7.generate()},
          %{"scopes" => ["ci"]},
          %{"all_projects" => "true"},
          %{"project_ids" => [1]}
        ] do
      assert {:error, :invalid_personal_grant} = Authentication.access_claims(oauth(ctx, attrs))
    end

    for field <- ~w(user_id auth_time client_id scopes exp) do
      refute Authentication.authenticated_subject(sign(ctx.key, Map.delete(ctx.claims, field)))
    end
  end

  test "the signed scopes remain subject to the user's current role", ctx do
    org = AccountsFixtures.organization_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: org.account.id, visibility: :private)
    Accounts.add_user_to_organization(ctx.user, org, role: :admin)
    token = oauth(ctx, %{"scopes" => ["project:runs:write"]}, "project:runs:write")
    subject = Authentication.authenticated_subject(token)
    assert :ok = Authorization.authorize(:run_create, subject, project)
    assert :ok = Accounts.remove_user_from_organization(ctx.user, org, may_change_admins: true)
    refute Authorization.Checks.scopes_permit(subject, project, "project:runs:write")
    Accounts.add_user_to_organization(ctx.user, org, role: :viewer)
    assert {:error, :forbidden} = Authorization.authorize(:run_create, subject, project)
  end

  test "MCP never receives a user fallback for a project-limited grant", ctx do
    allowed = ProjectsFixtures.project_fixture(account_id: ctx.user.account.id)
    restricted = oauth(ctx, %{"all_projects" => false, "project_ids" => [allowed.id]})

    mcp = fn token ->
      :post
      |> build_conn("/mcp")
      |> put_req_header("authorization", "Bearer #{token}")
      |> TuistWeb.AuthenticationPlug.call(:load_authenticated_subject)
    end

    assert mcp.(oauth(ctx)).assigns.current_user.id == ctx.user.id
    refute mcp.(restricted).assigns[:current_subject]
    refute mcp.(restricted).assigns[:current_user]
  end

  test "a resource-bound token cannot be used off its path", ctx do
    token = oauth(ctx, %{"resource" => "https://tuist.dev/mcp"})
    refute Authentication.authenticated_subject(token)
    assert %{subject: subject, expires_at: expiry} = Authentication.authenticated_subject_snapshot(token)
    assert expiry == ctx.claims["exp"]
    assert Authentication.resource_allowed?(subject, "/mcp")
    refute Authentication.resource_allowed?(subject, "/mcp-other")
  end

  test "UserInfo requires a valid personal bearer even when Boruta has the token", ctx do
    stub(Environment, :oidc_signing_key, fn -> "configured" end)
    attrs = %{"scopes" => ["openid", "email"]}
    token = oauth(ctx, attrs, "openid email")
    bound = oauth(ctx, Map.put(attrs, "resource", "https://tuist.dev/mcp"), "openid email")

    info = fn bearer ->
      build_conn() |> put_req_header("authorization", "Bearer #{bearer}") |> get("/oauth2/userinfo")
    end

    assert json_response(info.(token), 200)["sub"] == ctx.claims["sub"]
    assert json_response(info.(bound), 401)
    stub(Environment, :personal_grant_public_key, fn -> nil end)
    assert json_response(info.(token), 401)
    stub(Environment, :personal_grant_public_key, fn -> JOSE.JWK.to_public(ctx.key) end)
    Repo.update!(Ecto.Changeset.change(ctx.user, active: false))
    assert json_response(info.(token), 401)
  end

  test "a port issued from an older access token ends with the rotated grant", ctx do
    stub(Environment, :tuist_hosted?, fn -> true end)
    stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
    stub(Tuist.KeyValueStore, :get_or_update, fn _, _, fetch -> fetch.() end)
    sandbox = SandboxesFixtures.sandbox_fixture(account: ctx.user.account, platform: :darwin, state: :running)
    {:ok, port} = Ports.expose(sandbox, 3000, by: ctx.user)
    scope = "account:sandboxes:write"
    token = oauth(ctx, %{"scopes" => [scope]}, scope)
    old = Repo.get_by!(Token, value: token)

    Repo.update!(
      Ecto.Changeset.change(old, refresh_token: Ecto.UUID.generate(), refresh_token_revoked_at: DateTime.utc_now())
    )

    current =
      Repo.insert!(%Token{
        type: "access_token",
        value: Ecto.UUID.generate(),
        refresh_token: Ecto.UUID.generate(),
        previous_token: token,
        client_id: old.client_id,
        sub: old.sub,
        scope: scope,
        expires_at: old.expires_at
      })

    viewer = token |> Authentication.authenticated_subject() |> Ports.viewer(token)
    assert %AuthenticatedAccount{} = viewer
    access = Ports.access_token(port, viewer)
    assert {:ok, _} = Ports.validate_access(port.id, access)
    Repo.update!(Ecto.Changeset.change(current, revoked_at: DateTime.utc_now()))
    assert {:error, :unauthorized} = Ports.validate_access(port.id, access)
  end

  test "revocation is immediate for fresh reads and bounded for cached reads", ctx do
    token = sign(ctx.key, ctx.claims)
    refute Authentication.authenticated_subject(token)
    assert ^token = oauth(ctx)
    opts = [monotonic: fn -> 0 end, wall: fn -> ctx.claims["iat"] * 1000 end]
    assert {:ok, %{valid_until: 60_000} = snapshot} = SubjectCache.fetch(token, opts)
    Repo.update!(Ecto.Changeset.change(Repo.get_by!(Token, value: token), revoked_at: DateTime.utc_now()))
    refute Authentication.authenticated_subject(token)
    assert {:ok, ^snapshot} = SubjectCache.fetch(token, opts)
    assert {:ok, nil} = SubjectCache.fetch(token, Keyword.put(opts, :monotonic, fn -> 60_000 end))
  end

  test "both credential boundaries use the original sign-in, and suspended users cannot authenticate", ctx do
    token = oauth(ctx)
    revoked_at = DateTime.from_unix!(ctx.claims["iat"] - 50)

    for record <- [ctx.user, ctx.user.account] do
      assert Authentication.authenticated_subject(token)
      revoked = Repo.update!(Ecto.Changeset.change(record, credentials_revoked_at: revoked_at))
      refute Authentication.authenticated_subject(token)
      Repo.update!(Ecto.Changeset.change(revoked, credentials_revoked_at: nil))
    end

    Repo.update!(Ecto.Changeset.change(ctx.user, active: false))
    refute Authentication.authenticated_subject(token)
  end

  test "a claimed agent requires its own live registration and credential", ctx do
    now = DateTime.utc_now(:second)

    registration =
      Repo.insert!(%AgentRegistration{
        registration_type: :anonymous,
        status: :claimed,
        requested_credential_type: :access_token,
        claim_token_hash: :crypto.strong_rand_bytes(32),
        claim_token_expires_at: DateTime.add(now, 3600),
        claimed_at: now,
        claimed_by_user_id: ctx.user.id
      })

    claims = ctx.claims |> Map.delete("client_id") |> Map.put("agent_registration_id", registration.id)
    token = sign(ctx.key, claims)
    refute Authentication.authenticated_subject(token)

    Repo.insert!(%AgentAuthCredential{
      agent_registration_id: registration.id,
      jti: claims["jti"],
      expires_at: DateTime.add(now, 3600)
    })

    assert %AuthenticatedAccount{connection: {:agent_registration, id}} = Authentication.authenticated_subject(token)
    assert id == registration.id
    # An OAuth token with the same identifier belongs to a different issuer path.
    assert :not_found = AgentAuth.revoke_protocol_access_token(oauth(ctx))
    assert Authentication.authenticated_subject(token)
    other = AccountsFixtures.user_fixture()
    reassigned = Repo.update!(Ecto.Changeset.change(registration, claimed_by_user_id: other.id))
    refute Authentication.authenticated_subject(token)
    Repo.update!(Ecto.Changeset.change(reassigned, claimed_by_user_id: ctx.user.id))
    assert :ok = AgentAuth.revoke_protocol_access_token(token)
    refute Authentication.authenticated_subject(token)
  end
end
