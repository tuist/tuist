defmodule Atlas.MCP.Tools.GrantCloudflareTokenZoneDNSEditTest do
  use Atlas.MCP.ToolCase
  use Mimic

  alias Atlas.Audit.Activity
  alias Atlas.Integrations.CloudflareTokens
  alias Atlas.MCP
  alias Atlas.MCP.OAuthSession
  alias Atlas.MCP.Proxy
  alias Atlas.MCP.Proxy.Config
  alias Atlas.MCP.Tools.GrantCloudflareTokenZoneDNSEdit
  alias Atlas.MCP.Tools.ListCloudflareAccountTokens

  setup :verify_on_exit!

  @account "cc0237353f2f825680b0463629cd4a86"
  @token "0123456789abcdef0123456789abcdef"
  @zone_id "3ef99fd00646848da91eafaf704611fd"
  @zone_read "c8fed203ed3043cba015a93ad1616f1f"
  @dns_write "4755a26eedb94da69e1066d98aa820be"
  @args %{"accountId" => @account, "tokenId" => @token, "zone" => "tuist.run"}

  # The DNS token as it is today: DNS Write on tuist.dev only, IP-restricted.
  @existing %{
    "id" => "p1",
    "effect" => "allow",
    "resources" => %{"com.cloudflare.api.account.zone.4421110085237b867a891bd0a40da106" => "*"},
    "permission_groups" => [%{"id" => @zone_read, "name" => "Zone Read"}, %{"id" => @dns_write, "name" => "DNS Write"}]
  }

  setup do
    stub(Config, :get, fn ->
      [
        servers: [
          %{
            "name" => "cloudflare-tokens",
            "url" => "https://mcp.cloudflare.example/mcp",
            "auth_type" => "oauth2",
            "authorization_url" => "https://mcp.cloudflare.example/authorize",
            "token_url" => "https://mcp.cloudflare.example/token",
            "revocation_url" => "https://mcp.cloudflare.example/token",
            "allowed_user_emails" => ["operator@tuist.dev"]
          }
        ]
      ]
    end)

    stub(Proxy, :configured_servers, fn _config ->
      [
        %Proxy.Server{
          name: "cloudflare-tokens",
          url: "https://mcp.cloudflare.example/mcp",
          auth_type: :oauth2,
          token_url: "https://mcp.cloudflare.example/token",
          revocation_url: "https://mcp.cloudflare.example/token",
          allowed_user_emails: ["operator@tuist.dev"]
        }
      ]
    end)

    :ok
  end

  test "adds the zone grant, keeping every other setting, only after the caller approves the exact change" do
    owner = insert_user!(%{email: "operator@tuist.dev"})
    cloudflare([@existing])

    assert {:error, message} = execute_tool(GrantCloudflareTokenZoneDNSEdit, agent_conn(owner), @args)
    assert [approval] = MCP.list_pending_tool_approvals(owner)
    assert message =~ "/approvals/#{approval.id}"
    assert approval.server_name == "cloudflare-tokens"
    assert approval.arguments["policiesBefore"] == [@existing]

    assert [@existing, %{"resources" => %{("com.cloudflare.api.account.zone." <> @zone_id) => "*"}}] =
             approval.arguments["policiesAfter"]

    refute_received {:put, _}

    {:ok, _} = MCP.decide_tool_approval(owner, approval.id, "approved")
    connect(owner)

    # The grant's own session is revoked at Cloudflare and deleted once the PUT lands.
    expect(Req, :post, fn %Req.Request{} = request ->
      assert URI.to_string(request.url) == "https://mcp.cloudflare.example/token"
      assert request.options.form["token"] == "cf-access"
      {:ok, %Req.Response{status: 200, body: ""}}
    end)

    assert {:ok, %{changed: true, zoneId: @zone_id, tokenName: "cloudflare-tuist-dns"}} =
             execute_tool(GrantCloudflareTokenZoneDNSEdit, agent_conn(owner), @args)

    assert_received {:put, body}
    assert body["condition"] == %{"request_ip" => %{"in" => ["91.98.219.17/32"]}}
    assert body["expires_on"] == "2027-06-01T00:00:00Z"
    assert body["status"] == "active"
    assert [@existing, %{"effect" => "allow", "permission_groups" => groups}] = body["policies"]
    assert Enum.map(groups, & &1["id"]) == [@zone_read, @dns_write]

    activity = Atlas.Repo.get_by!(Activity, action: "cloudflare_token.dns_edit_granted", target_id: @token)
    assert activity.metadata["approval_id"] == approval.id
    assert activity.metadata["confirmed"] == true
    assert MCP.get_oauth_session(owner, "cloudflare-tokens") == nil

    # Granted now, so the same call changes nothing and needs no approval.
    assert {:ok, %{changed: false}} = execute_tool(GrantCloudflareTokenZoneDNSEdit, agent_conn(owner), @args)
    refute_received {:put, _}
  end

  test "an approval does not cover a token edited after the request was filed" do
    owner = insert_user!(%{email: "operator@tuist.dev"})
    cloudflare([@existing])

    assert {:error, _} = execute_tool(GrantCloudflareTokenZoneDNSEdit, agent_conn(owner), @args)
    [approval] = MCP.list_pending_tool_approvals(owner)
    {:ok, _} = MCP.decide_tool_approval(owner, approval.id, "approved")

    Process.put(:modified_on, "2026-12-05T12:00:00Z")

    assert {:error, message} = execute_tool(GrantCloudflareTokenZoneDNSEdit, agent_conn(owner), @args)
    assert message =~ "/approvals/"
    refute message =~ approval.id
    refute_received {:put, _}
  end

  test "a PUT Cloudflare accepted is audited with its approval even when the read-back does not show the grant" do
    owner = insert_user!(%{email: "operator@tuist.dev"})
    cloudflare([@existing])
    Process.put(:ignore_put, true)

    assert {:error, _} = execute_tool(GrantCloudflareTokenZoneDNSEdit, agent_conn(owner), @args)
    [approval] = MCP.list_pending_tool_approvals(owner)
    {:ok, _} = MCP.decide_tool_approval(owner, approval.id, "approved")
    connect(owner)

    # A revocation Cloudflare refuses still deletes Atlas's copy.
    expect(Req, :post, fn _request -> {:ok, %Req.Response{status: 503, body: ""}} end)

    assert {:error, message} = execute_tool(GrantCloudflareTokenZoneDNSEdit, agent_conn(owner), @args)
    assert message =~ "does not grant DNS Write"
    assert MCP.get_oauth_session(owner, "cloudflare-tokens") == nil
    assert_received {:put, _}

    activity = Atlas.Repo.get_by!(Activity, action: "cloudflare_token.dns_edit_granted", target_id: @token)
    assert activity.metadata["approval_id"] == approval.id
    assert activity.metadata["confirmed"] == false
  end

  test "a token already covering every zone in the account is left alone" do
    owner = insert_user!(%{email: "operator@tuist.dev"})

    cloudflare([
      %{
        @existing
        | "resources" => %{"com.cloudflare.api.account.#{@account}" => %{"com.cloudflare.api.account.zone.*" => "*"}}
      }
    ])

    assert {:ok, %{changed: false}} = execute_tool(GrantCloudflareTokenZoneDNSEdit, agent_conn(owner), @args)
    assert MCP.list_pending_tool_approvals(owner) == []
  end

  test "a deny policy on the zone is reported instead of adding a grant that would not apply" do
    owner = insert_user!(%{email: "operator@tuist.dev"})
    deny = %{@existing | "id" => "p2", "effect" => "deny", "resources" => %{"com.cloudflare.api.account.zone.*" => "*"}}
    cloudflare([@existing, deny])

    assert {:error, message} = execute_tool(GrantCloudflareTokenZoneDNSEdit, agent_conn(owner), @args)
    assert message =~ "deny policy"
    assert MCP.list_pending_tool_approvals(owner) == []
  end

  test "only the people the connection is reserved for, over their own MCP connection, can use the tools" do
    stranger = insert_user!()
    operator = insert_user!(%{email: "operator@tuist.dev"})
    reject(Proxy, :call_upstream_tool, 4)

    refute CloudflareTokens.allowed_context?(agent_conn(stranger))
    refute CloudflareTokens.allowed_context?(%{assigns: %{current_user: operator, audit_interface: "slack"}})
    assert CloudflareTokens.allowed_context?(agent_conn(operator))

    slack = %{assigns: %{current_user: operator, audit_interface: "slack"}}
    assert {:error, message} = GrantCloudflareTokenZoneDNSEdit.execute(slack, @args)
    assert message =~ "only callable over Atlas MCP"

    assert {:error, _} = GrantCloudflareTokenZoneDNSEdit.execute(agent_conn(operator), %{@args | "zone" => "x"})
  end

  test "lists the account's tokens with their policies" do
    owner = insert_user!(%{email: "operator@tuist.dev"})
    cloudflare([@existing])

    assert {:ok, %{total: 1, tokens: [token]}} =
             execute_tool(ListCloudflareAccountTokens, agent_conn(owner), %{"accountId" => @account})

    assert token["name"] == "cloudflare-tuist-dns"
    assert token["policies"] == [@existing]
  end

  defp connect(user) do
    %OAuthSession{user_id: user.id, server_name: "cloudflare-tokens"}
    |> OAuthSession.changeset(%{
      status: "authorized",
      access_token: "cf-access",
      expires_at: DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second)
    })
    |> Atlas.Repo.insert!()
  end

  defp agent_conn(user), do: %{assigns: %{current_user: user, audit_interface: "mcp"}}

  # Plays Cloudflare's `execute` tool: decodes the one request the code makes
  # and answers it from a token held in the test process.
  defp cloudflare(policies) do
    Process.put(:policies, policies)

    stub(Proxy, :call_upstream_tool, fn "cloudflare-tokens",
                                        _conn,
                                        "execute",
                                        %{"code" => code, "account_id" => @account} ->
      [_, json] = Regex.run(~r/\Aasync \(\) => cloudflare\.request\((.*)\)\z/s, code)
      request = JSON.decode!(json)
      {:ok, %{"content" => [%{"type" => "text", "text" => JSON.encode!(respond(request))}]}}
    end)
  end

  defp respond(%{"method" => "GET", "path" => "/zones", "query" => %{"name" => "tuist.run"}}),
    do: %{"result" => [%{"id" => @zone_id, "name" => "tuist.run"}]}

  defp respond(%{"method" => "GET", "path" => "/accounts/" <> @account <> "/tokens/permission_groups"}),
    do: %{"result" => [%{"id" => @dns_write, "name" => "DNS Write"}, %{"id" => @zone_read, "name" => "Zone Read"}]}

  defp respond(%{"method" => "GET", "path" => "/accounts/" <> @account <> "/tokens/" <> @token}),
    do: %{"result" => token()}

  defp respond(%{"method" => "GET", "path" => "/accounts/" <> @account <> "/tokens"}),
    do: %{"result" => [token()], "result_info" => %{"total_count" => 1}}

  defp respond(%{"method" => "PUT", "path" => "/accounts/" <> @account <> "/tokens/" <> @token, "body" => body}) do
    send(self(), {:put, body})
    if !Process.get(:ignore_put), do: Process.put(:policies, body["policies"])
    %{"result" => token()}
  end

  defp token do
    %{
      "id" => @token,
      "name" => "cloudflare-tuist-dns",
      "status" => "active",
      "modified_on" => Process.get(:modified_on, "2026-01-01T00:00:00Z"),
      "expires_on" => "2027-06-01T00:00:00Z",
      "condition" => %{"request_ip" => %{"in" => ["91.98.219.17/32"]}},
      "policies" => Process.get(:policies)
    }
  end
end
