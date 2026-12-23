defmodule Atlas.Slack.MCPToolsTest do
  use Atlas.MCP.ToolCase
  use Mimic

  alias Atlas.MCP.Proxy
  alias Atlas.Slack.MCPTools
  alias Condukt.Tool

  setup :verify_on_exit!

  test "builds Condukt tools from Atlas MCP descriptors using the supplied claims" do
    user = insert_user!(%{scopes: ["accounts:read"]})
    claims = %{"mcp_tool_groups" => []}

    expect(Proxy, :list_hoisted_tools, fn conn ->
      assert conn.assigns.current_user == user
      assert conn.assigns.mcp_claims == claims
      []
    end)

    tools = MCPTools.tools_for(user, claims)

    assert Enum.any?(tools, &(Tool.name(&1) == "list_accounts"))
    refute Enum.any?(tools, &(Tool.name(&1) == "get_finance_overview"))
  end

  test "shared Slack executive identity cannot discover production flag tools" do
    user = insert_user!(%{role: :executive})
    claims = %{"mcp_tool_groups" => ["observability"], "slack_agent" => "systems_investigator"}
    expect(Proxy, :list_hoisted_tools, fn _conn -> [] end)
    names = user |> MCPTools.tools_for(claims) |> Enum.map(&Tool.name/1)

    for name <-
          ~w(list_tuist_feature_flags get_tuist_feature_flag evaluate_tuist_feature_flags update_tuist_feature_flag
             get_tuist_account get_tuist_runner_concurrency_limits update_tuist_runner_concurrency_limits
             get_tuist_account_plan update_tuist_account_plan
             get_tuist_runner_billing activate_tuist_runner_prepaid_pool top_up_tuist_runner_prepaid_pool
             update_tuist_runner_trial resume_tuist_kura_rollout rollback_tuist_runner_image_line
             lift_tuist_runner_image_line_hold) do
      refute name in names
    end
  end

  test "executes an Atlas MCP tool in process" do
    user = insert_user!(%{scopes: ["accounts:read"]})
    _target = insert_account!(%{account_key: "account:target", name: "Target", segment: :customer})
    _other = insert_account!(%{account_key: "account:other", name: "Other", segment: :customer})

    expect(Proxy, :list_hoisted_tools, fn _conn -> [] end)

    list_accounts =
      user
      |> MCPTools.tools_for(%{"mcp_tool_groups" => []})
      |> Enum.find(&(Tool.name(&1) == "list_accounts"))

    assert {:ok, text} = Tool.execute(list_accounts, %{"query" => "Target"}, %{assigns: %{}})

    assert %{"accounts" => [%{"name" => "Target"}], "count" => 1} = JSON.decode!(text)
  end

  test "returns MCP tool errors without raising" do
    user = insert_user!(%{scopes: ["accounts:read"]})

    expect(Proxy, :list_hoisted_tools, fn _conn -> [] end)

    get_event =
      user
      |> MCPTools.tools_for(%{"mcp_tool_groups" => ["finance"]})
      |> Enum.find(&(Tool.name(&1) == "get_event"))

    assert {:error, message} = Tool.execute(get_event, %{"event_id" => Ecto.UUID.generate()}, %{assigns: %{}})
    assert message =~ "not found"
  end
end
