defmodule Tuist.MCP.Components.Tools.UpdateProjectTest do
  use TuistTestSupport.Cases.ConnCase, async: true

  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.MCP.Components.Tools.GetProject
  alias Tuist.MCP.Components.Tools.UpdateProject
  alias Tuist.Projects
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: user.account.id)

    %{
      user: user,
      project: project,
      conn: %Plug.Conn{assigns: %{current_user: user}},
      args: %{"account_handle" => user.account.name, "project_handle" => project.name}
    }
  end

  test "sets, reads, preserves, and disables a schedule", %{conn: conn, args: args, project: project} do
    for hours <- [6, 24, 168] do
      result = UpdateProject.call(conn, Map.put(args, "sandbox_prebuild_interval_hours", hours))
      refute result["isError"]
      assert result["structuredContent"]["sandbox_prebuild_interval_hours"] == hours
      assert Projects.get_project_by_id(project.id).sandbox_prebuild_interval_hours == hours
    end

    result = UpdateProject.call(conn, Map.put(args, "default_branch", "trunk"))
    assert result["structuredContent"]["sandbox_prebuild_interval_hours"] == 168
    assert GetProject.call(conn, args)["structuredContent"]["sandbox_prebuild_interval_hours"] == 168

    result = UpdateProject.call(conn, Map.put(args, "sandbox_prebuild_interval_hours", 0))
    refute result["isError"]
    assert result["structuredContent"]["sandbox_prebuild_interval_hours"] == nil
    updated = Projects.get_project_by_id(project.id)
    assert updated.sandbox_prebuild_interval_hours == nil
    assert updated.default_branch == "trunk"
  end

  test "rejects invalid intervals without changing settings", %{conn: conn, args: args, project: project} do
    assert UpdateProject.call(conn, Map.put(args, "sandbox_prebuild_interval_hours", 12))["isError"]
    assert Projects.get_project_by_id(project.id).sandbox_prebuild_interval_hours == nil
  end

  test "rejects another account and read-only credentials", %{args: args, project: project, user: user} do
    other = AccountsFixtures.user_fixture(preload: [:account])
    conn = %Plug.Conn{assigns: %{current_user: other}}
    args = Map.put(args, "sandbox_prebuild_interval_hours", 24)
    assert UpdateProject.call(conn, args)["isError"]

    subject = %AuthenticatedAccount{account: user.account, scopes: ["project:admin:read"], all_projects: true}
    conn = %Plug.Conn{assigns: %{current_subject: subject}}
    assert UpdateProject.call(conn, args)["isError"]
    assert Projects.get_project_by_id(project.id).sandbox_prebuild_interval_hours == nil
  end
end
