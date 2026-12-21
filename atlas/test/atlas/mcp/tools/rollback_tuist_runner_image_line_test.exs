defmodule Atlas.MCP.Tools.RollbackTuistRunnerImageLineTest do
  use Atlas.MCP.ToolCase
  use Mimic

  alias Atlas.Audit
  alias Atlas.MCP
  alias Atlas.MCP.Tools.LiftTuistRunnerImageLineHold
  alias Atlas.MCP.Tools.RollbackTuistRunnerImageLine
  alias Atlas.TuistServer

  setup :verify_on_exit!

  @image "ghcr.io/tuist/tuist-runner@sha256:" <> String.duplicate("1", 64)

  defp args(attrs \\ %{}) do
    Map.merge(%{"line" => "bundle-26.stacked", "image" => @image, "reason" => "Zocdoc clone failures"}, attrs)
  end

  defp approve(user) do
    [approval] = MCP.list_pending_tool_approvals(user, server_names: ["tuist-server"])
    {:ok, _} = MCP.decide_tool_approval(user, approval.id, "approved")
    approval
  end

  test "rolls back only after the caller approves the exact call, with actor and interface from execution" do
    user = insert_user!(%{scopes: ["feature_flags:write"]})
    conn = mcp_conn(user)
    result = %{"hold" => %{"line" => "bundle-26.stacked", "status" => "staging"}}

    expect(TuistServer, :rollback_runner_image_line, fn "bundle-26.stacked", attrs ->
      assert attrs == %{
               "image" => @image,
               "now" => true,
               "reason" => "Zocdoc clone failures",
               "actor" => %{"id" => user.id, "email" => user.email},
               "interface" => "mcp"
             }

      {:ok, result}
    end)

    assert {:error, message} = execute_tool(RollbackTuistRunnerImageLine, conn, args(%{"now" => true}))
    assert message =~ "approval"
    assert approve(user).tool_name == "rollback-runner-image-line"

    assert {:error, _} = execute_tool(RollbackTuistRunnerImageLine, conn, args())
    assert {:ok, ^result} = execute_tool(RollbackTuistRunnerImageLine, conn, args(%{"now" => true}))

    {activities, _} = Audit.list_activities(actor_id: user.id, action: "tuist_runner_image_line.rolled_back")
    assert [ok] = Enum.filter(activities, &(&1.metadata["status"] == "ok"))
    assert ok.target_id == "bundle-26.stacked"
    assert ok.metadata["image"] == @image
  end

  test "lifting a hold goes through its own approval" do
    user = insert_user!(%{scopes: ["feature_flags:write"]})
    conn = mcp_conn(user)

    expect(TuistServer, :lift_runner_image_line_hold, fn "bundle-26.stacked", attrs ->
      assert attrs["reason"] == "fixed in 0.92.0"
      assert attrs["actor"] == %{"id" => user.id, "email" => user.email}
      {:ok, %{"hold" => %{"status" => "lifted"}}}
    end)

    lift = %{"line" => "bundle-26.stacked", "reason" => "fixed in 0.92.0"}
    assert {:error, _} = execute_tool(LiftTuistRunnerImageLineHold, conn, lift)
    assert approve(user).tool_name == "lift-runner-image-line-hold"
    assert {:ok, _} = execute_tool(LiftTuistRunnerImageLineHold, conn, lift)
  end

  test "rejects readers and malformed calls before filing an approval" do
    writer = insert_user!(%{scopes: ["feature_flags:write"]})
    reader = insert_user!(%{scopes: ["feature_flags:read"]})
    reject(TuistServer, :rollback_runner_image_line, 2)

    assert {:error, _} = execute_tool(RollbackTuistRunnerImageLine, mcp_conn(reader), args())

    for attrs <- [
          %{"line" => "bundle-26"},
          %{"image" => "ghcr.io/tuist/tuist-runner:macos-bundle-26-0.90.0"},
          %{"reason" => " "},
          %{"now" => "yes"},
          %{"actor" => %{"id" => Ecto.UUID.generate(), "email" => "forged@tuist.dev"}}
        ] do
      assert {:error, _} = execute_tool(RollbackTuistRunnerImageLine, mcp_conn(writer), args(attrs))
    end

    assert MCP.list_pending_tool_approvals(writer, server_names: ["tuist-server"]) == []
  end
end
