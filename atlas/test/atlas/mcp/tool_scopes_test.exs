defmodule Atlas.MCP.ToolScopesTest do
  use Atlas.MCP.ToolCase
  use Mimic

  alias Atlas.Authorization
  alias Atlas.Authorization.Roles
  alias Atlas.MCP.Proxy
  alias Atlas.MCP.Server
  alias Atlas.MCP.ToolScopes
  alias Atlas.Orbit.ToolPolicy

  setup do
    stub(Proxy, :list_hoisted_tools, fn _conn -> [] end)
    :ok
  end

  test "every registered tool is classified with known scopes, and nothing else is" do
    registered = Server.tool_modules() |> Enum.map(& &1.name()) |> Enum.uniq() |> Enum.sort()
    assert ToolScopes.all() |> Map.keys() |> Enum.sort() == registered

    assert ToolScopes.all() |> Map.values() |> Enum.concat() |> Enum.uniq() |> Kernel.--(Authorization.all_scopes()) ==
             []
  end

  test "a tool nobody classified is refused, even to a caller holding every scope" do
    conn = mcp_conn(insert_user!(%{role: :executive}))
    all = ToolScopes.all()
    stub(ToolScopes, :fetch, fn name -> all |> Map.delete("list_accounts") |> Map.fetch(name) end)

    refute "list_accounts" in listed(conn)
    assert "get_account" in listed(conn)
    assert call(conn, "list_accounts")["error"]["message"] =~ "not available"
  end

  test "a caller without a role can neither see nor call tools that read or change company data" do
    account = insert_account!(%{name: "Before"})
    insert_invoice!(account)
    conn = mcp_conn(insert_user!())
    names = listed(conn)

    for {name, args, scope} <- [
          {"list_invoices", %{"source" => "all"}, "finance:read"},
          {"list_account_invoices", %{"account_id" => account.id}, "finance:read"},
          {"get_account", %{"account_id" => account.id}, "accounts:read"},
          {"get_sales_pipeline", %{}, "accounts:read"},
          {"capture_account_context", %{}, "accounts:write"},
          {"update_account", %{"account_id" => account.id, "name" => "After"}, "accounts:write"},
          {"list_email_subscribers", %{}, "gtm:read"},
          {"list_error_issues", %{}, "engineering:read"},
          {"recall_memory", %{"query" => "pricing"}, "notes:read"}
        ] do
      refute name in names
      assert call(conn, name, args)["error"]["message"] =~ scope
    end

    assert Repo.reload!(account).name == "Before"
    assert "list_tasks" in names
    assert %{"result" => %{"structuredContent" => %{"tasks" => _}}} = call(conn, "list_tasks")
  end

  test "a prompt requires the scopes of the tool with its name" do
    account = insert_account!(%{name: "Secret Customer"})

    get = fn conn ->
      Server.handle_message(conn, %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "prompts/get",
        "params" => %{"name" => "generate_enterprise_contract", "arguments" => %{"account" => account.id}}
      })
    end

    list = fn conn ->
      Server.handle_message(conn, %{"jsonrpc" => "2.0", "id" => 1, "method" => "prompts/list"})["result"]["prompts"]
    end

    stranger = mcp_conn(insert_user!())
    assert get.(stranger)["error"]["message"] =~ "accounts:read"
    assert list.(stranger) == []

    member = mcp_conn(insert_user!(%{scopes: Roles.member_scopes()}))
    assert inspect(get.(member)["result"]) =~ "Secret Customer"
    assert [%{"name" => "generate_enterprise_contract"}] = list.(member)
  end

  test "a read scope lists an area's reads and refuses its writes" do
    account = insert_account!(%{name: "Before"})
    conn = mcp_conn(insert_user!(%{scopes: ["accounts:read"]}))

    assert "get_account" in listed(conn)
    refute "update_account" in listed(conn)
    assert %{"result" => %{"structuredContent" => _}} = call(conn, "get_account", %{"account_id" => account.id})
    assert call(conn, "update_account", %{"account_id" => account.id, "name" => "After"})["error"]
    assert Repo.reload!(account).name == "Before"
  end

  test "account readers can query coverage but cannot submit evidence" do
    account = insert_account!()
    conn = mcp_conn(insert_user!(%{scopes: ["accounts:read"]}))
    assert "get_sales_pipeline" in listed(conn)
    refute "capture_account_context" in listed(conn)
    assert ToolPolicy.policy()["get_sales_pipeline"] == ["accounts:read"]
    result = call(conn, "get_sales_pipeline", %{"account_id" => account.id})["result"]["structuredContent"]
    assert result["quality"]["pending_groups"] == 1
  end

  test "shadow reports require both account and invoice access" do
    args = %{"account_id" => insert_account!().id}

    for scope <- ~w(accounts:read finance:read) do
      conn = mcp_conn(insert_user!(%{scopes: [scope]}))
      refute "get_shadow_obligations" in listed(conn)
      assert call(conn, "get_shadow_obligations", args)["error"]
    end

    conn = mcp_conn(insert_user!(%{scopes: ~w(accounts:read finance:read)}))
    assert call(conn, "get_shadow_obligations", args)["result"]["structuredContent"]["gaps"] == ["not_checked"]
  end

  test "Members keep account work and lose only the areas their role leaves out" do
    account = insert_account!()
    insert_invoice!(account)
    conn = mcp_conn(insert_user!(%{scopes: Roles.member_scopes()}))

    for {name, args} <- [
          {"get_account", %{"account_id" => account.id}},
          {"list_account_service_levels", %{"account_id" => account.id}},
          {"update_account", %{"account_id" => account.id, "name" => "Renamed"}}
        ] do
      assert %{"result" => %{"structuredContent" => _}} = call(conn, name, args)
    end

    assert call(conn, "list_invoices", %{"source" => "all"})["error"]["message"] =~ "finance:read"
  end

  test "Pip is never offered a tool the server would then refuse" do
    for {name, audience} <- ToolPolicy.policy() do
      {:ok, required} = ToolScopes.fetch(name)
      assert required -- Authorization.expand(audience) == [], name
    end
  end

  defp listed(conn) do
    response = Server.handle_message(conn, %{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"})
    Enum.map(response["result"]["tools"], & &1["name"])
  end

  defp call(conn, name, args \\ %{}) do
    Server.handle_message(conn, %{
      "jsonrpc" => "2.0",
      "id" => 1,
      "method" => "tools/call",
      "params" => %{"name" => name, "arguments" => args}
    })
  end
end
