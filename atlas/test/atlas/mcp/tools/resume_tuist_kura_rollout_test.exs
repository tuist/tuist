defmodule Atlas.MCP.Tools.ResumeTuistKuraRolloutTest do
  use Atlas.MCP.ToolCase
  use Mimic

  alias Atlas.Audit
  alias Atlas.MCP
  alias Atlas.MCP.Tools.ResumeTuistKuraRollout
  alias Atlas.TuistServer

  setup :verify_on_exit!

  @rollout_id "0b9c6f4e-2a71-4d3c-9a55-6a1f4f0e2d11"

  defp args(attrs \\ %{}) do
    Map.merge(
      %{
        "id" => @rollout_id,
        "expected_paused_at" => "2026-11-30T19:02:11Z",
        "reason" => "Spread hold lifted, wave 0 can converge"
      },
      attrs
    )
  end

  defp resumed do
    %{
      "rollout" => %{"id" => @rollout_id, "status" => "running"},
      "waves" => [],
      "unconverged_servers" => [],
      "unconverged_server_count" => 0,
      "events" => [%{"action" => "resumed"}]
    }
  end

  test "resumes only after the caller approves the exact call, with actor and interface from execution" do
    user = insert_user!(%{scopes: ["feature_flags:write"]})
    conn = mcp_conn(user)
    result = resumed()

    expect(TuistServer, :resume_kura_rollout, fn @rollout_id, attrs ->
      assert attrs == %{
               "expected_paused_at" => "2026-11-30T19:02:11Z",
               "reason" => "Spread hold lifted, wave 0 can converge",
               "actor" => %{"id" => user.id, "email" => user.email},
               "interface" => "mcp"
             }

      {:ok, result}
    end)

    assert {:error, message} = execute_tool(ResumeTuistKuraRollout, conn, args())
    assert message =~ "approval"
    [approval] = MCP.list_pending_tool_approvals(user, server_names: ["tuist-server"])
    assert approval.tool_name == "resume-kura-rollout"
    {:ok, _} = MCP.decide_tool_approval(user, approval.id, "approved")

    assert {:ok, ^result} = execute_tool(ResumeTuistKuraRollout, conn, args())

    {activities, _} = Audit.list_activities(actor_id: user.id, action: "tuist_kura_rollout.resumed")
    assert [ok] = Enum.filter(activities, &(&1.metadata["status"] == "ok"))
    assert ok.target_id == @rollout_id
    assert ok.metadata["expected_paused_at"] == "2026-11-30T19:02:11Z"
    assert ok.metadata["reason"] == "Spread hold lifted, wave 0 can converge"
  end

  test "an approval covers only its exact arguments and is spent once" do
    user = insert_user!(%{scopes: ["feature_flags:write"]})
    conn = mcp_conn(user)
    expect(TuistServer, :resume_kura_rollout, 1, fn @rollout_id, _attrs -> {:ok, resumed()} end)

    assert {:error, _} = execute_tool(ResumeTuistKuraRollout, conn, args())
    [approval] = MCP.list_pending_tool_approvals(user, server_names: ["tuist-server"])
    {:ok, _} = MCP.decide_tool_approval(user, approval.id, "approved")

    assert {:error, message} =
             execute_tool(ResumeTuistKuraRollout, conn, args(%{"expected_paused_at" => "2026-11-30T20:00:00Z"}))

    assert message =~ "approval"
    assert {:ok, _} = execute_tool(ResumeTuistKuraRollout, conn, args())
    assert {:error, message} = execute_tool(ResumeTuistKuraRollout, conn, args())
    assert message =~ "approval"
  end

  test "readers, worker, API and shared Slack contexts cannot resume" do
    writer = insert_user!(%{scopes: ["feature_flags:write"]})
    reader = insert_user!(%{scopes: ["feature_flags:read"]})
    reject(TuistServer, :resume_kura_rollout, 2)

    conns = [
      mcp_conn(reader),
      %{},
      %{assigns: %{current_user: writer, audit_interface: "worker"}},
      %{assigns: %{current_user: writer, audit_interface: "api"}},
      %{assigns: %{current_user: writer, audit_interface: "slack"}},
      %{assigns: %{current_user: writer, mcp_claims: %{"slack_agent" => "systems_investigator"}}}
    ]

    for conn <- conns do
      assert {:error, _} = execute_tool(ResumeTuistKuraRollout, conn, args())
    end

    assert MCP.list_pending_tool_approvals(writer, server_names: ["tuist-server"]) == []
  end

  test "rejects malformed calls and forged provenance before filing an approval" do
    user = insert_user!(%{scopes: ["feature_flags:write"]})
    conn = mcp_conn(user)
    reject(TuistServer, :resume_kura_rollout, 2)

    for attrs <- [
          %{"id" => "not-a-uuid"},
          %{"expected_paused_at" => "yesterday"},
          %{"reason" => " "},
          %{"reason" => String.duplicate("a", 1001)},
          %{"actor" => %{"id" => Ecto.UUID.generate(), "email" => "forged@tuist.dev"}},
          %{"interface" => "api"}
        ] do
      assert {:error, _} = execute_tool(ResumeTuistKuraRollout, conn, args(attrs))
    end

    for field <- ~w(id expected_paused_at reason) do
      assert {:error, _} = execute_tool(ResumeTuistKuraRollout, conn, Map.delete(args(), field))
    end

    assert MCP.list_pending_tool_approvals(user, server_names: ["tuist-server"]) == []
  end
end
