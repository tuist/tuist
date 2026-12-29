defmodule TuistWeb.API.SandboxPortsControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Environment
  alias Tuist.Kubernetes.Client
  alias Tuist.MCP.Components.Tools.SandboxTools
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Ports
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.SandboxesFixtures
  alias TuistWeb.Authentication

  setup %{conn: conn} do
    stub(Environment, :tuist_hosted?, fn -> true end)
    stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
    user = AccountsFixtures.user_fixture(preload: [:account])
    sandbox = SandboxesFixtures.sandbox_fixture(account: user.account, platform: :darwin, state: :running)
    conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")
    %{conn: conn, user: user, account: user.account, sandbox: sandbox}
  end

  test "API and MCP expose, list and revoke the same URL", %{conn: conn, account: account, sandbox: sandbox} do
    path = "/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/ports"
    port = conn |> put(path <> "/3200") |> json_response(200)
    assert port["visibility"] == "members"
    assert conn |> put(path <> "/3200") |> json_response(200) == port
    assert %{"ports" => [^port]} = conn |> get(path) |> json_response(200)
    args = %{"account_handle" => account.name, "sandbox_id" => sandbox.id, "port" => 3200}
    assert {:ok, %{url: url, access_token: mcp_token}} = SandboxTools.execute(:expose_port, conn, args)
    assert url == port["url"]
    assert {:ok, _} = Ports.validate_access(port["id"], mcp_token)
    assert {:ok, %{revoked: true}} = SandboxTools.execute(:unexpose_port, conn, args)
    assert %{"ports" => []} = conn |> get(path) |> json_response(200)
    assert conn |> delete(path <> "/3200") |> response(204) == ""
    conn |> put(path <> "/65536") |> json_response(400)
    public = conn |> put(path <> "/3200?visibility=public") |> json_response(200)
    assert public["visibility"] == "public"
    rotated = conn |> put(path <> "/3200?rotate_token=true") |> json_response(200)
    assert rotated["visibility"] == "public"
    refute rotated["access_token"] == public["access_token"]
    assert rotated["access_url"] == rotated["url"] <> "?tuist_port_token=" <> rotated["access_token"]
    conn |> put(path <> "/3200?visibility=everyone") |> json_response(400)
  end

  test "account tokens stay scoped and cannot expose integration guests", %{account: account, sandbox: sandbox} do
    conn =
      build_conn()
      |> assign(:current_subject, %AuthenticatedAccount{account: account, scopes: ["account:sandboxes:write"]})
      |> put_req_header("content-type", "application/json")

    other = SandboxesFixtures.sandbox_fixture(platform: :darwin)
    conn |> put("/api/accounts/#{account.name}/sandboxes/#{other.id}/ports/3200") |> json_response(404)
    env = SandboxesFixtures.agent_environment_fixture(account: account)
    integration = SandboxesFixtures.sandbox_fixture(account: account, platform: :darwin, agent_environment_id: env.id)
    conn |> put("/api/accounts/#{account.name}/sandboxes/#{integration.id}/ports/3200") |> json_response(403)

    conn
    |> assign(:current_subject, %AuthenticatedAccount{account: account, scopes: [:account_read]})
    |> put("/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/ports/3200")
    |> json_response(403)
  end

  test "browser login and gateway redemption grant only one exposure", %{user: user, sandbox: sandbox} do
    {:ok, port} = Ports.expose(sandbox, 3200)
    challenge = Base.encode16(:crypto.hash(:sha256, "nonce"), case: :lower)
    path = "/sandbox-ports/#{port.id}/authorize?challenge=#{challenge}"
    assert redirected_to(get(build_conn(), path)) =~ "/users/log_in"
    conn = build_conn() |> log_in_user(user) |> get(path)
    uri = URI.parse(redirected_to(conn))
    assert uri.host == "#{port.id}.ports.example.net"
    assert uri.path == "/_tuist/auth"
    code = URI.decode_query(uri.query)["code"]

    stub(Environment, :sandbox_ports_service_account_username, fn -> "system:serviceaccount:tuist:ports" end)

    stub(Client, :create_bound_token_review, fn "gateway", "tuist-sandbox-ports", _ ->
      {:ok, %{username: "system:serviceaccount:tuist:ports"}}
    end)

    gateway =
      build_conn()
      |> put_req_header("authorization", "Bearer gateway")
      |> put_req_header("content-type", "application/json")

    payload = %{id: port.id, operation: "redeem", code: code, nonce: "nonce"}
    assert %{"token" => token} = gateway |> post("/_internal/sandboxes/ports", payload) |> json_response(200)
    gateway |> post("/_internal/sandboxes/ports", payload) |> response(401)

    expect(Sandboxes, :open_port, fn admitted, 3200, [resume: false] ->
      assert admitted.id == sandbox.id
      {:ok, %{relay_host: "node.internal", relay_port: 5910, ticket: "single-use"}}
    end)

    connect = %{id: port.id, operation: "connect", token: token}
    assert %{"ticket" => "single-use"} = gateway |> post("/_internal/sandboxes/ports", connect) |> json_response(200)
    sandbox = sandbox |> Ecto.Changeset.change(state: :paused) |> Repo.update!()
    assert %{"reason" => "paused"} = gateway |> post("/_internal/sandboxes/ports", connect) |> json_response(409)

    sandbox
    |> Ecto.Changeset.change(state: :running, expires_at: DateTime.truncate(Tuist.Time.utc_now(), :second))
    |> Repo.update!()

    assert %{"reason" => "expired", "expires_at" => expires_at} =
             gateway |> post("/_internal/sandboxes/ports", connect) |> json_response(409)

    assert is_binary(expires_at)
    :ok = Ports.unexpose(sandbox, 3200)
    gateway |> post("/_internal/sandboxes/ports", connect) |> response(401)
  end

  test "a request to a persistent sandbox's waking exposure resumes it; other exposures stay refused", %{
    conn: conn,
    user: user,
    account: account
  } do
    sandbox = SandboxesFixtures.sandbox_fixture(account: account, platform: :linux, persistent: true, state: :archived)
    path = "/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/ports"
    waking = conn |> put(path <> "/3773?visibility=public&wake=true") |> json_response(200)
    assert waking["wake"] == true
    {:ok, sleeping} = Ports.expose(sandbox, 3000, visibility: "public", by: user)

    plain = SandboxesFixtures.sandbox_fixture(account: account, platform: :linux, state: :running)

    assert %{"code" => "requires_persistent"} =
             conn
             |> put("/api/accounts/#{account.name}/sandboxes/#{plain.id}/ports/3773?wake=true")
             |> json_response(422)

    stub(Environment, :sandbox_ports_service_account_username, fn -> "system:serviceaccount:tuist:ports" end)
    stub(Client, :create_bound_token_review, fn _, _, _ -> {:ok, %{username: "system:serviceaccount:tuist:ports"}} end)

    gateway =
      build_conn()
      |> put_req_header("authorization", "Bearer gateway")
      |> put_req_header("content-type", "application/json")

    expect(Sandboxes, :open_port, fn admitted, 3773, [resume: true] ->
      assert admitted.id == sandbox.id
      {:ok, %{relay_host: "node.internal", relay_port: 5910, ticket: "woken"}}
    end)

    assert %{"ticket" => "woken"} =
             gateway
             |> post("/_internal/sandboxes/ports", %{id: waking["id"], operation: "connect"})
             |> json_response(200)

    assert %{"reason" => "archived"} =
             gateway
             |> post("/_internal/sandboxes/ports", %{id: sleeping.id, operation: "connect"})
             |> json_response(409)
  end

  test "the gateway serves other origins only while a cross-origin exposure is public", %{
    conn: conn,
    user: user,
    account: account
  } do
    sandbox = SandboxesFixtures.sandbox_fixture(account: account, platform: :linux, state: :running)
    path = "/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/ports/3773"

    assert %{"code" => "requires_public"} =
             conn |> put(path <> "?visibility=members&cross_origin=true") |> json_response(422)

    exposed = conn |> put(path <> "?visibility=public&cross_origin=true") |> json_response(200)
    assert exposed["cross_origin"] == true
    {:ok, plain} = Ports.expose(sandbox, 3000, visibility: "public", by: user)

    stub(Environment, :sandbox_ports_service_account_username, fn -> "system:serviceaccount:tuist:ports" end)
    stub(Client, :create_bound_token_review, fn _, _, _ -> {:ok, %{username: "system:serviceaccount:tuist:ports"}} end)
    # A refused request must not reach open_port, which could wake the sandbox.
    stub(Sandboxes, :open_port, fn admitted, port, _ when port in [3773, 3000] ->
      assert admitted.id == sandbox.id
      {:ok, %{relay_host: "node.internal", relay_port: 5910, ticket: "t"}}
    end)

    gateway =
      build_conn()
      |> put_req_header("authorization", "Bearer gateway")
      |> put_req_header("content-type", "application/json")

    cross_origin = fn id, operation ->
      post(gateway, "/_internal/sandboxes/ports", %{id: id, operation: operation, cross_origin: "true"})
    end

    assert %{"ticket" => "t", "cross_origin" => true} =
             "connect" |> then(&cross_origin.(exposed["id"], &1)) |> json_response(200)

    assert %{"cross_origin" => true} = "validate" |> then(&cross_origin.(exposed["id"], &1)) |> json_response(200)
    assert "connect" |> then(&cross_origin.(plain.id, &1)) |> response(401)

    # T3 Code's desktop app strips Origin, so the gateway sees no mark; the
    # confirmation still tells it to keep the guest's CORS headers.
    unmarked = fn id -> post(gateway, "/_internal/sandboxes/ports", %{id: id, operation: "connect"}) end
    assert %{"cross_origin" => true} = exposed["id"] |> unmarked.() |> json_response(200)
    refute plain.id |> unmarked.() |> json_response(200) |> Map.has_key?("cross_origin")

    # Made members again, it keeps the setting but no longer takes other
    # origins, so open streams close on their next validation.
    {:ok, members} = Ports.expose(sandbox, 3773, visibility: "members", by: user)
    assert members.cross_origin
    assert "validate" |> then(&cross_origin.(members.id, &1)) |> response(401)

    token = Ports.access_token(members, user)

    assert gateway
           |> post("/_internal/sandboxes/ports", %{
             id: members.id,
             operation: "connect",
             access_token: token,
             cross_origin: "true"
           })
           |> response(401)
  end

  test "a member's API token reaches the port through the gateway only while they keep access", %{user: user} do
    owner = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture(creator: owner, preload: [:account])
    :ok = Tuist.Accounts.add_user_to_organization(user, organization, role: :user)
    sandbox = SandboxesFixtures.sandbox_fixture(account: organization.account, created_by_user_id: owner.id)
    {:ok, _} = Ports.expose(sandbox, 3000, by: owner)
    member = build_conn() |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")

    assert %{"ports" => [%{"id" => id, "access_token" => token}]} =
             member
             |> get("/api/accounts/#{organization.account.name}/sandboxes/#{sandbox.id}/ports")
             |> json_response(200)

    stub(Environment, :sandbox_ports_service_account_username, fn -> "system:serviceaccount:tuist:ports" end)
    stub(Client, :create_bound_token_review, fn _, _, _ -> {:ok, %{username: "system:serviceaccount:tuist:ports"}} end)

    gateway =
      build_conn()
      |> put_req_header("authorization", "Bearer gateway")
      |> put_req_header("content-type", "application/json")

    validate = %{id: id, operation: "validate", access_token: token}
    gateway |> post("/_internal/sandboxes/ports", validate) |> json_response(200)
    :ok = Tuist.Accounts.remove_user_from_organization(user, organization)
    gateway |> post("/_internal/sandboxes/ports", validate) |> response(401)
  end

  test "an OAuth client's access token ends with the grant it was issued through, over the API and MCP", %{
    user: user,
    sandbox: sandbox
  } do
    # Revocation must be seen at once here, not after the gateway's cache.
    stub(Tuist.KeyValueStore, :get_or_update, fn _key, _opts, fetch -> fetch.() end)
    # Its guest holds no cache credential, so the client's token reaches it.
    sandbox = sandbox |> Ecto.Changeset.change(guest_grant: %{"all_projects" => false, "scopes" => []}) |> Repo.update!()
    {:ok, port} = Ports.expose(sandbox, 3000, by: user)
    {:ok, client} = Tuist.OAuth.Clients.create_client(%{redirect_uris: ["https://example.com/cb"], name: "ports-test"})
    scope = "mcp account:sandboxes:write"

    # A grant with a refresh token, or, as a client without the
    # `refresh_token` grant type gets, a lone expiring access token.
    authorize = fn refreshable ->
      claims = %{
        "type" => "account",
        "user_id" => user.id,
        "client_id" => client.id,
        "scopes" => String.split(scope),
        "all_projects" => true
      }

      {:ok, bearer, _} =
        Tuist.Guardian.encode_and_sign(user.account, claims, token_type: "access_token", ttl: {1, :hour})

      grant =
        Repo.insert!(%Boruta.Ecto.Token{
          type: "access_token",
          value: bearer,
          refresh_token: if(refreshable, do: Ecto.UUID.generate()),
          expires_at: System.system_time(:second) + 3600,
          client_id: client.id,
          sub: to_string(user.id),
          scope: scope
        })

      {grant, bearer}
    end

    api_token = fn bearer ->
      %{"ports" => [%{"access_token" => token}]} =
        build_conn()
        |> put_req_header("authorization", "Bearer #{bearer}")
        |> get("/api/accounts/#{user.account.name}/sandboxes/#{sandbox.id}/ports")
        |> json_response(200)

      token
    end

    mcp_token = fn bearer ->
      subject = %AuthenticatedAccount{
        account: user.account,
        scopes: String.split(scope),
        all_projects: true,
        issued_by: user
      }

      conn =
        :post
        |> build_conn("/mcp")
        |> put_req_header("authorization", "Bearer #{bearer}")
        |> assign(:current_subject, subject)
        |> assign(:current_user, user)

      args = %{"account_handle" => user.account.name, "sandbox_id" => sandbox.id}
      {:ok, %{ports: [%{access_token: token}]}} = SandboxTools.execute(:list_ports, conn, args)
      token
    end

    {grant, bearer} = authorize.(true)
    {_other_grant, other_bearer} = authorize.(true)
    {lone_grant, lone_bearer} = authorize.(false)
    tokens = [api_token.(bearer), mcp_token.(bearer)]
    lone_tokens = [api_token.(lone_bearer), mcp_token.(lone_bearer)]
    other_token = api_token.(other_bearer)

    for token <- tokens ++ lone_tokens, do: assert({:ok, _} = Ports.validate_access(port.id, token))

    grant
    |> Ecto.Changeset.change(revoked_at: DateTime.utc_now(), refresh_token_revoked_at: DateTime.utc_now())
    |> Repo.update!()

    for token <- tokens, do: assert({:error, :unauthorized} = Ports.validate_access(port.id, token))
    assert {:ok, _} = Ports.validate_access(port.id, other_token)
    refute other_token in tokens

    # A lone access token's grant ends when it expires.
    lone_grant |> Ecto.Changeset.change(expires_at: System.system_time(:second) - 1) |> Repo.update!()
    for token <- lone_tokens, do: assert({:error, :unauthorized} = Ports.validate_access(port.id, token))
  end

  test "untrusted gateways and foreign browsers cannot authorize", %{sandbox: sandbox} do
    {:ok, port} = Ports.expose(sandbox, 3200)
    foreign = AccountsFixtures.user_fixture()

    build_conn()
    |> log_in_user(foreign)
    |> get("/sandbox-ports/#{port.id}/authorize?challenge=#{String.duplicate("0", 64)}")
    |> response(404)

    stub(Environment, :sandbox_ports_service_account_username, fn -> "system:serviceaccount:tuist:ports" end)

    stub(Client, :create_bound_token_review, fn _, _, _ -> {:ok, %{username: "system:serviceaccount:untrusted:ports"}} end)

    build_conn()
    |> put_req_header("authorization", "Bearer wrong")
    |> post("/_internal/sandboxes/ports", %{id: port.id, operation: "validate", token: "wrong"})
    |> response(401)
  end
end
