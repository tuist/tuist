defmodule TuistWeb.Oauth.WorkloadAuthorizationGrantTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import ExUnit.CaptureLog

  alias Once.Events.V1.GetArgvHashKeyRequest
  alias Tuist.Accounts
  alias Tuist.Accounts.OIDCTrustPolicy
  alias Tuist.Authentication
  alias Tuist.Environment
  alias Tuist.KeyValueStore
  alias Tuist.OAuth2.SSRFGuard
  alias Tuist.OIDC.JWKSClient
  alias Tuist.OnceEvents.RunEventService
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @issuer "https://identity.anthropic.com/issuers/iss_abcdefghijklmnopqrstuv"
  @jwks_url "https://identity.anthropic.com/issuers/iss_abcdefghijklmnopqrstuv/jwks.json"
  @jwt_bearer "urn:ietf:params:oauth:grant-type:jwt-bearer"

  defmodule HeadersAdapter do
    @moduledoc false
    def get_headers(headers), do: headers
  end

  setup_all do
    %{key: JOSE.JWK.generate_key({:ec, "P-256"}), other_key: JOSE.JWK.generate_key({:ec, "P-256"})}
  end

  setup %{key: key} do
    project = ProjectsFixtures.project_fixture(preload: [:account])
    stub(KeyValueStore, :get_or_update, fn _, _, fetch -> fetch.() end)
    stub(SSRFGuard, :pin, fn url -> {:ok, url, "identity.anthropic.com"} end)
    stub_identity_provider(key, @issuer)

    {:ok, policy} =
      Accounts.create_oidc_trust_policy(project.account, %{
        "name" => "Claude Managed Agents",
        "issuer" => @issuer,
        "grant_profile" => "wag",
        "claims" => %{"tenant" => "iss_abcdefghijklmnopqrstuv"}
      })

    %{project: project, account: project.account, policy: policy}
  end

  test "exchanges a grant for a short-lived, read-only token bound to the MCP server", %{
    conn: conn,
    key: key,
    account: account,
    project: project
  } do
    response = conn |> exchange(sign(key, account)) |> json_response(200)

    assert response["token_type"] == "Bearer"
    assert response["expires_in"] == 600
    assert response["scope"] == "mcp"
    refute Map.has_key?(response, "refresh_token")

    {:ok, claims} = Tuist.Guardian.decode_and_verify(response["access_token"])
    assert claims["sub"] == to_string(account.id)
    assert claims["scopes"] == ["mcp"]
    assert claims["all_projects"] == true
    assert claims["resource"] == mcp_resource()
    assert claims["workload_issuer"] == @issuer
    assert claims["workload_subject"] == "agent/agent_011"

    # The token reads the account through `/mcp` and authenticates nowhere else.
    # Callers that don't know the request path, such as sockets and token
    # introspection, never accept it.
    assert Authentication.authenticated_subject(response["access_token"]) == nil

    assert build_conn()
           |> put_req_header("authorization", "Bearer " <> response["access_token"])
           |> get(~p"/api/projects/#{account.name}/#{project.name}")
           |> json_response(401)

    listed = mcp_tool(response["access_token"], "list_projects", %{})
    assert [%{"full_handle" => full_handle}] = listed["structuredContent"]["projects"]
    assert full_handle == "#{account.name}/#{project.name}"

    write =
      mcp_tool(response["access_token"], "update_test_case", %{
        "account_handle" => account.name,
        "project_handle" => project.name,
        "identifier" => "A/b",
        "state" => "muted"
      })

    assert write["isError"]
    assert [%{"text" => denial}] = write["content"]
    assert denial =~ "You do not have access to project: #{account.name}/#{project.name}"
  end

  test "the Once events gRPC service refuses the MCP-bound token", %{conn: conn, key: key, account: account} do
    token = conn |> exchange(sign(key, account)) |> json_response(200) |> Map.fetch!("access_token")
    stream = %GRPC.Server.Stream{adapter: HeadersAdapter, payload: %{"authorization" => "Bearer " <> token}}

    # An accepted credential without a project would be refused for naming none.
    error = assert_raise GRPC.RPCError, fn -> RunEventService.get_argv_hash_key(%GetArgvHashKeyRequest{}, stream) end
    assert error.message == "missing or invalid bearer"
  end

  test "accepts each grant once", %{conn: conn, key: key, account: account} do
    grant = sign(key, account)
    assert conn |> exchange(grant) |> json_response(200)

    assert %{"error" => "invalid_grant", "error_description" => description} =
             build_conn() |> exchange(grant) |> json_response(400)

    assert description =~ "already exchanged"
  end

  test "a jti too long to record is an invalid grant, not a server error", %{conn: conn, key: key, account: account} do
    assert conn |> exchange(sign(key, account, %{"jti" => String.duplicate("a", 255)})) |> json_response(200)

    assert %{"error" => "invalid_grant"} =
             build_conn() |> exchange(sign(key, account, %{"jti" => String.duplicate("b", 256)})) |> json_response(400)
  end

  test "only a grant typed oauth-wag+jwt takes this exchange", %{conn: conn, key: key, account: account} do
    for header <- [%{"typ" => "JWT"}, %{"typ" => nil}] do
      assert %{"error" => "invalid_grant", "error_description" => description} =
               conn |> exchange(sign(key, account, %{}, header)) |> json_response(400)

      assert description == "The identity assertion is invalid or expired."
    end

    assert build_conn()
           |> exchange(sign(key, account, %{}, %{"typ" => "application/OAUTH-WAG+JWT"}))
           |> json_response(200)
  end

  test "rejects grants that are not signed by the issuer's discovered keys or not addressed to Tuist", %{
    conn: conn,
    key: key,
    other_key: other_key,
    account: account
  } do
    issuer = Environment.app_url(route_type: :app)

    for grant <- [
          sign(other_key, account),
          sign(key, account, %{"aud" => issuer <> "/oauth2/token"}),
          sign(key, account, %{"aud" => [issuer, "https://other.example"]}),
          sign(key, account, %{"exp" => System.system_time(:second) - 1}),
          sign(key, account, %{"exp" => System.system_time(:second) + 3600}),
          sign(key, account, %{"jti" => nil})
        ] do
      assert %{"error" => "invalid_grant"} = conn |> exchange(grant) |> json_response(400)
    end
  end

  test "rejects keys whose discovery metadata names another issuer", %{conn: conn, key: key, account: account} do
    stub_identity_provider(key, "https://identity.anthropic.com/issuers/iss_someoneelse")
    assert %{"error" => "invalid_grant"} = conn |> exchange(sign(key, account)) |> json_response(400)
  end

  test "requires the MCP server as the resource and grants only the mcp scope", %{
    conn: conn,
    key: key,
    account: account
  } do
    for resource <- [nil, Environment.app_url(route_type: :app), mcp_resource() <> "/other"] do
      assert %{"error" => "invalid_target"} =
               conn |> exchange(sign(key, account), resource: resource) |> json_response(400)
    end

    assert %{"error" => "invalid_scope"} =
             conn |> exchange(sign(key, account), scope: "tickets:read") |> json_response(400)

    assert %{"error" => "invalid_scope"} =
             conn |> exchange(sign(key, account, %{"scope" => "tickets:read"})) |> json_response(400)

    assert conn |> exchange(sign(key, account), scope: "openid mcp") |> json_response(200)
  end

  test "every grant must name its Tuist account in aud_tenant", %{conn: conn, key: key, account: account} do
    assert %{"error" => "invalid_grant", "error_description" => description} =
             conn |> exchange(sign(key, account, %{"aud_tenant" => nil})) |> json_response(400)

    assert description =~ "aud_tenant"

    # Handles compare case-insensitively, as everywhere else.
    response =
      build_conn() |> exchange(sign(key, account, %{"aud_tenant" => String.upcase(account.name)})) |> json_response(200)

    {:ok, claims} = Tuist.Guardian.decode_and_verify(response["access_token"])
    assert claims["sub"] == to_string(account.id)
  end

  test "another account trusting the same issuer neither blocks nor receives this account's agents", %{
    conn: conn,
    key: key,
    account: account
  } do
    claimant = ProjectsFixtures.project_fixture(preload: [:account]).account

    {:ok, _} =
      Accounts.create_oidc_trust_policy(claimant, %{
        "name" => "Agents",
        "issuer" => @issuer,
        "grant_profile" => "wag",
        "claims" => %{"tenant" => "iss_abcdefghijklmnopqrstuv"}
      })

    response = conn |> exchange(sign(key, account)) |> json_response(200)
    {:ok, claims} = Tuist.Guardian.decode_and_verify(response["access_token"])
    assert claims["sub"] == to_string(account.id)
  end

  test "before the signature verifies, an untrusted issuer and a forged grant get the same answer", %{
    conn: conn,
    key: key,
    other_key: other_key,
    account: account
  } do
    other = ProjectsFixtures.project_fixture(preload: [:account]).account

    describe = fn conn, grant ->
      conn |> exchange(grant) |> json_response(400) |> Map.take(["error", "error_description"])
    end

    # Unsigned probes must not reveal which accounts trust which issuers.
    untrusted = describe.(conn, sign(other_key, other))
    forged = describe.(build_conn(), sign(other_key, account))
    assert untrusted == forged
    refute untrusted["error_description"] =~ other.name

    # A validly signed grant for an account without a policy reads the same too.
    assert describe.(build_conn(), sign(key, other)) == forged
  end

  test "a signed grant from another customer cannot reveal whether the account trusts the issuer", %{
    conn: conn,
    key: key,
    account: account
  } do
    other = ProjectsFixtures.project_fixture(preload: [:account]).account

    claims = %{
      "tenant" => "iss_attacker",
      "sub" => "wimse://identity.anthropic.com/issuers/iss_attacker/agent/agent_evil",
      "agent_id" => "agent_evil"
    }

    mismatch = conn |> exchange(sign(key, account, claims)) |> json_response(400)
    missing = build_conn() |> exchange(sign(key, other, claims)) |> json_response(400)

    assert %{"error" => "invalid_grant", "error_description" => description} = mismatch
    assert mismatch == missing
    refute description =~ account.name
  end

  test "a policy saved without claims before they were required admits no grant", %{
    conn: conn,
    key: key,
    account: account,
    policy: policy
  } do
    Repo.update!(Ecto.Changeset.change(policy, claims: %{}))
    assert %{"error" => "invalid_grant"} = conn |> exchange(sign(key, account)) |> json_response(400)

    # Nor does one pinning only claims the platform's customer chooses.
    Repo.update!(Ecto.Changeset.change(policy, claims: %{"aud_tenant" => account.name}))
    assert %{"error" => "invalid_grant"} = build_conn() |> exchange(sign(key, account)) |> json_response(400)
  end

  test "MCP requests with an exchanged token stay attributable to the agent and policy", %{
    conn: conn,
    key: key,
    account: account,
    policy: policy
  } do
    token = conn |> exchange(sign(key, account)) |> json_response(200) |> Map.fetch!("access_token")
    {:ok, claims} = Tuist.Guardian.decode_and_verify(token)
    {:ok, subject} = Tuist.Guardian.resource_from_claims(claims)

    assert subject.workload_issuer == @issuer
    assert subject.workload_subject == "agent/agent_011"
    assert subject.oidc_trust_policy_id == policy.id

    Tuist.Observability.set_authenticated_subject(subject)
    assert Logger.metadata()[:auth_workload_issuer] == @issuer
    assert Logger.metadata()[:auth_workload_subject] == "agent/agent_011"
    assert Logger.metadata()[:auth_oidc_trust_policy_id] == policy.id
  end

  test "refused exchanges are logged with the grant's identifiers, never the grant", %{
    conn: conn,
    other_key: other_key,
    account: account
  } do
    grant = sign(other_key, account, %{"jti" => "refused-jti"})

    log = capture_log(fn -> assert conn |> exchange(grant) |> json_response(400) end)

    assert log =~ "Refused a workload authorization grant"
    refute log =~ grant
  end

  test "claims narrow a policy to the agents it names", %{conn: conn, key: key, policy: policy, account: account} do
    {:ok, _} = Accounts.delete_oidc_trust_policy(account, policy.id)

    {:ok, _} =
      Accounts.create_oidc_trust_policy(account, %{
        "name" => "Triage workspace",
        "issuer" => @issuer,
        "grant_profile" => "wag",
        "claims" => %{"workspace" => "wrkspc_triage"}
      })

    assert %{"error" => "invalid_grant"} =
             conn |> exchange(sign(key, account, %{"workspace" => "wrkspc_other"})) |> json_response(400)

    assert build_conn() |> exchange(sign(key, account, %{"workspace" => "wrkspc_triage"})) |> json_response(200)
  end

  test "a key the cached set lacks is fetched again, at most once a minute", %{
    conn: conn,
    key: key,
    other_key: new_key,
    account: account
  } do
    stub(KeyValueStore, :get_or_update, fn cache_key, opts, fetch ->
      Mimic.call_original(KeyValueStore, :get_or_update, [cache_key, opts, fetch])
    end)

    # The real cache is shared, so this test's keys live at a URL of their own.
    jwks_url = "https://identity.anthropic.com/rotation/#{account.id}/jwks.json"
    issuer = "https://identity.anthropic.com/issuers/rotation_#{account.id}"

    {:ok, _} =
      Accounts.create_oidc_trust_policy(account, %{
        "name" => "Rotating",
        "issuer" => issuer,
        "jwks_url" => jwks_url,
        "grant_profile" => "wag",
        "claims" => %{"tenant" => "iss_abcdefghijklmnopqrstuv"}
      })

    {:ok, published} = Agent.start_link(fn -> [{key, "old"}] end)
    parent = self()

    stub(JWKSClient, :get, fn ^jwks_url, _opts ->
      send(parent, :jwks_fetch)
      keys = Enum.map(Agent.get(published, & &1), fn {key, kid} -> public_jwk(key, kid) end)
      {:ok, %{status: 200, body: JSON.encode!(%{"keys" => keys})}}
    end)

    grant = fn signing_key, kid ->
      sign(signing_key, account, %{"iss" => issuer}, %{"kid" => kid})
    end

    assert conn |> exchange(grant.(key, "old")) |> json_response(200)
    assert_receive :jwks_fetch

    Agent.update(published, &[{new_key, "new"} | &1])
    assert build_conn() |> exchange(grant.(new_key, "new")) |> json_response(200)
    assert_receive :jwks_fetch

    # The refetched set replaced the cached one.
    assert build_conn() |> exchange(grant.(new_key, "new")) |> json_response(200)
    refute_receive :jwks_fetch

    # Another unknown key ID within the minute doesn't fetch again.
    assert build_conn() |> exchange(grant.(new_key, "made-up")) |> json_response(400)
    refute_receive :jwks_fetch
  end

  test "a failed refetch is held for a minute too, so a failing key URL isn't fetched on every grant", %{
    conn: conn,
    key: key,
    account: account
  } do
    stub(KeyValueStore, :get_or_update, fn cache_key, opts, fetch ->
      Mimic.call_original(KeyValueStore, :get_or_update, [cache_key, opts, fetch])
    end)

    jwks_url = "https://identity.anthropic.com/outage/#{account.id}/jwks.json"
    issuer = "https://identity.anthropic.com/issuers/outage_#{account.id}"

    {:ok, _} =
      Accounts.create_oidc_trust_policy(account, %{
        "name" => "Outage",
        "issuer" => issuer,
        "jwks_url" => jwks_url,
        "grant_profile" => "wag",
        "claims" => %{"tenant" => "iss_abcdefghijklmnopqrstuv"}
      })

    {:ok, available} = Agent.start_link(fn -> true end)
    parent = self()

    stub(JWKSClient, :get, fn ^jwks_url, _opts ->
      send(parent, :jwks_fetch)

      if Agent.get(available, & &1),
        do: {:ok, %{status: 200, body: JSON.encode!(%{"keys" => [public_jwk(key, "old")]})}},
        else: {:error, :timeout}
    end)

    grant = fn kid -> sign(key, account, %{"iss" => issuer}, %{"kid" => kid}) end

    assert conn |> exchange(grant.("old")) |> json_response(200)
    assert_receive :jwks_fetch

    Agent.update(available, fn _ -> false end)
    assert build_conn() |> exchange(grant.("made-up-1")) |> json_response(400)
    assert_receive :jwks_fetch

    assert build_conn() |> exchange(grant.("made-up-2")) |> json_response(400)
    refute_receive :jwks_fetch

    # The cached set still serves grants signed with a known key.
    assert build_conn() |> exchange(grant.("old")) |> json_response(200)
  end

  test "grants that are dated in the future or not asymmetrically signed are refused", %{
    conn: conn,
    key: key,
    account: account
  } do
    now = System.system_time(:second)

    for overrides <- [%{"iat" => now + 120}, %{"nbf" => now + 120}] do
      assert %{"error" => "invalid_grant"} =
               build_conn() |> exchange(sign(key, account, overrides)) |> json_response(400)
    end

    hmac = JOSE.JWK.from_oct(:crypto.strong_rand_bytes(32))

    {_, hs256} =
      hmac
      |> JOSE.JWT.sign(%{"alg" => "HS256", "kid" => "wag-key", "typ" => "oauth-wag+jwt"}, %{
        "iss" => @issuer,
        "aud_tenant" => account.name
      })
      |> JOSE.JWS.compact()

    unsigned =
      Enum.map_join(
        [
          %{"alg" => "none", "typ" => "oauth-wag+jwt"},
          %{"iss" => @issuer, "aud_tenant" => account.name, "sub" => "agent/agent_011"}
        ],
        ".",
        &Base.url_encode64(JSON.encode!(&1), padding: false)
      ) <> "."

    for grant <- [hs256, unsigned] do
      assert %{"error" => "invalid_grant"} = conn |> exchange(grant) |> json_response(400)
    end
  end

  test "the exchange is rate limited per caller and named account, and per caller overall", %{
    conn: conn,
    key: key,
    account: account
  } do
    stub(Environment, :tuist_hosted?, fn -> true end)
    {:ok, counts} = Agent.start_link(fn -> %{} end)

    # A limiter that allows two hits per key, recording each key's limit.
    stub(TuistWeb.RateLimit, :hit, fn key, opts ->
      count = Agent.get_and_update(counts, fn c -> {Map.get(c, key, 0) + 1, Map.update(c, key, 1, &(&1 + 1))} end)
      if count > 2, do: {:deny, opts[:limit]}, else: {:allow, count}
    end)

    # Rotating the unverified aud_tenant doesn't lift the per-caller budget.
    assert build_conn() |> exchange(sign(key, account, %{"aud_tenant" => "a"})) |> json_response(400)
    assert build_conn() |> exchange(sign(key, account, %{"aud_tenant" => "b"})) |> json_response(400)
    assert_error_sent 429, fn -> exchange(conn, sign(key, account, %{"aud_tenant" => "c"})) end

    ip = conn.remote_ip |> :inet.ntoa() |> to_string()
    keys = Agent.get(counts, &Map.keys/1)
    assert "oauth2:wag:#{ip}" in keys
    assert "oauth2:wag:#{ip}:a" in keys
  end

  test "a WAG policy never authorizes the CI token exchange", %{
    conn: conn,
    key: key,
    account: account,
    policy: policy
  } do
    # With a key URL, only the profile filter stands between this policy and
    # the CI exchange: its issuer, audience and (empty) claims all match.
    Repo.update!(Ecto.Changeset.change(policy, jwks_url: @jwks_url))

    {_, ci_token} =
      key
      |> JOSE.JWT.sign(%{"alg" => "ES256", "kid" => "wag-key"}, %{
        "iss" => @issuer,
        "sub" => "agent/agent_011",
        "aud" => Environment.app_url(route_type: :app),
        "exp" => System.system_time(:second) + 60
      })
      |> JOSE.JWS.compact()

    assert conn
           |> put_req_header("content-type", "application/json")
           |> post(~p"/api/auth/oidc/token", %{token: ci_token, account_handle: account.name})
           |> json_response(401)
  end

  test "a CI policy never authorizes the WAG exchange", %{conn: conn, key: key, account: account, policy: policy} do
    {:ok, _} = Accounts.delete_oidc_trust_policy(account, policy.id)

    # Same issuer, keys, audience and a claim the grant carries: only the
    # profile tells it apart.
    {:ok, _} =
      %OIDCTrustPolicy{account_id: account.id}
      |> OIDCTrustPolicy.changeset(%{
        name: "CI",
        issuer: @issuer,
        jwks_url: @jwks_url,
        audience: Environment.app_url(route_type: :app),
        claims: %{"agent_id" => "agent_011"}
      })
      |> Repo.insert()

    assert %{"error" => "invalid_grant"} = conn |> exchange(sign(key, account)) |> json_response(400)
  end

  test "authorization server metadata advertises the grant profile", %{conn: conn} do
    metadata = conn |> get(~p"/.well-known/oauth-authorization-server") |> json_response(200)
    assert "urn:ietf:params:oauth:grant-profile:wag" in metadata["authorization_grant_profiles_supported"]
    assert @jwt_bearer in metadata["grant_types_supported"]
  end

  defp mcp_tool(token, name, arguments) do
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{token}")
      |> put_req_header("content-type", "application/json")
      |> put_req_header("accept", "application/json, text/event-stream")
      |> put_req_header("mcp-protocol-version", "2025-06-18")
      |> post("/mcp", %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "tools/call",
        "params" => %{"name" => name, "arguments" => arguments}
      })

    assert conn.status == 200

    conn.resp_body
    |> String.split("\n")
    |> Enum.find_value(conn.resp_body, fn
      "data: " <> data -> data
      _ -> nil
    end)
    |> JSON.decode!()
    |> Map.fetch!("result")
  end

  defp mcp_resource, do: Environment.app_url(route_type: :app) <> "/mcp"

  defp exchange(conn, grant, opts \\ []) do
    params =
      Map.reject(
        %{
          "grant_type" => @jwt_bearer,
          "assertion" => grant,
          "resource" => Keyword.get(opts, :resource, mcp_resource()),
          "scope" => Keyword.get(opts, :scope)
        },
        fn {_, value} -> is_nil(value) end
      )

    post(conn, ~p"/oauth2/token", params)
  end

  defp stub_identity_provider(key, metadata_issuer) do
    stub(JWKSClient, :get, fn
      @issuer <> "/.well-known/openid-configuration", _opts ->
        {:ok, %{status: 200, body: JSON.encode!(%{"issuer" => metadata_issuer, "jwks_uri" => @jwks_url})}}

      @jwks_url, _opts ->
        {:ok, %{status: 200, body: JSON.encode!(%{"keys" => [public_jwk(key, "wag-key")]})}}

      _url, _opts ->
        {:error, {:unexpected_status, 404}}
    end)
  end

  defp public_jwk(key, kid) do
    {_, public} = key |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
    Map.merge(public, %{"kid" => kid, "alg" => "ES256"})
  end

  # A grant as Claude Managed Agents signs it, for a credential whose
  # `aud_tenant` names `account`.
  defp sign(key, account, overrides \\ %{}, header \\ %{}) do
    now = System.system_time(:second)

    claims =
      %{
        "iss" => @issuer,
        "sub" => "agent/agent_011",
        "aud" => [Environment.app_url(route_type: :app)],
        "iat" => now,
        "nbf" => now - 15,
        "exp" => now + 45,
        "jti" => Ecto.UUID.generate(),
        "tenant" => "iss_abcdefghijklmnopqrstuv",
        "agent_id" => "agent_011",
        "platform" => "managed_agents",
        "aud_tenant" => account.name
      }
      |> Map.merge(overrides)
      |> Map.reject(fn {_, value} -> is_nil(value) end)

    header =
      %{"alg" => "ES256", "kid" => "wag-key", "typ" => "oauth-wag+jwt"}
      |> Map.merge(header)
      |> Map.reject(fn {_, value} -> is_nil(value) end)

    {_, token} = key |> JOSE.JWT.sign(header, claims) |> JOSE.JWS.compact()
    token
  end
end
