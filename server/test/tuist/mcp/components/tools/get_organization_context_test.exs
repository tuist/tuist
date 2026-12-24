defmodule Tuist.MCP.Components.Tools.GetOrganizationContextTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Environment
  alias Tuist.MCP.Components.Tools.GetOrganizationContext
  alias Tuist.MCP.Components.Tools.GetProject
  alias Tuist.MCP.Components.Tools.GetTestRun
  alias Tuist.MCP.Components.Tools.GetXcodeBuild
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures
  alias TuistTestSupport.TelemetryCapture

  setup do
    stub(Environment, :tuist_hosted?, fn -> true end)
    user = AccountsFixtures.user_fixture(preload: [:account])
    account = AccountsFixtures.organization_fixture(creator: user).account
    project = ProjectsFixtures.project_fixture(account: account)
    snapshot(project)
    %{user: user, account: account, project: project, args: %{"account_handle" => account.name}, conn: subject(user)}
  end

  defp subject(user, extra \\ %{}), do: %Plug.Conn{assigns: Map.put(extra, :current_subject, user)}

  defp snapshot(project, attrs \\ %{}) do
    base = %{
      account_id: project.account_id,
      project_id: project.id,
      refreshed_at: DateTime.utc_now(),
      ci_runs: 8,
      flaky: 2,
      sharded: 0,
      slow: 3,
      clean_builds: 4,
      uncached: 2,
      cached: 1
    }

    Repo.insert_all("organization_context_signals", [Map.merge(base, attrs)])
  end

  test "aggregates siblings but excludes stale, foreign and transferred observations", %{
    conn: conn,
    account: account,
    args: args
  } do
    sibling = ProjectsFixtures.project_fixture(account: account)
    snapshot(sibling, %{flaky: 3, sharded: 1})

    snapshot(ProjectsFixtures.project_fixture(account: account), %{
      refreshed_at: DateTime.add(DateTime.utc_now(), -49, :hour)
    })

    foreign = ProjectsFixtures.project_fixture()
    snapshot(foreign)
    snapshot(ProjectsFixtures.project_fixture(), %{account_id: account.id})

    ref = TelemetryCapture.attach_event_handlers([[:tuist, :click_house_repo, :query]])
    result = GetOrganizationContext.call(conn, Map.put(args, "domains", ["testing"]))
    assert JSON.decode!(hd(result["content"])["text"]) == result["structuredContent"]
    assert [testing] = result["structuredContent"]["groups"]
    assert testing["observations"]["projects_with_completed_ci_runs"] == 2
    assert testing["observations"]["completed_ci_runs"] == 16
    assert testing["observations"]["ci_runs_with_flaky_tests"] == 5

    assert testing["observations"]["sharded_ci_runs"] == 1
    refute Map.has_key?(testing, "capabilities")
    refute_received {_, ^ref, _, _}
  end

  test "groups observations by build system and domain", %{conn: conn, account: account, args: args} do
    snapshot(ProjectsFixtures.project_fixture(account: account, build_system: :gradle), %{flaky: 4})
    groups = GetOrganizationContext.call(conn, args)["structuredContent"]["groups"]
    assert length(groups) == 3

    assert Enum.any?(
             groups,
             &match?(%{"build_system" => "gradle", "observations" => %{"ci_runs_with_flaky_tests" => 4}}, &1)
           )

    assert Enum.any?(
             groups,
             &match?(%{"build_system" => "xcode", "observations" => %{"ci_runs_with_flaky_tests" => 2}}, &1)
           )

    assert [%{"domain" => "builds", "observations" => %{"builds_with_cache_hits" => 1}}] =
             GetOrganizationContext.call(conn, Map.put(args, "domains", ["builds"]))["structuredContent"]["groups"]
  end

  test "ordinary reads omit organization data even for an owner", %{
    conn: conn,
    account: account,
    project: project,
    args: args
  } do
    {:ok, build} = RunsFixtures.build_fixture(project_id: project.id, user_id: account.id)
    {:ok, run} = RunsFixtures.test_fixture(project_id: project.id, account_id: account.id)

    for result <- [
          GetProject.call(conn, Map.put(args, "project_handle", project.name)),
          GetXcodeBuild.call(conn, %{"build_run_id" => build.id}),
          GetTestRun.call(conn, %{"test_run_id" => run.id})
        ] do
      assert %{"structuredContent" => %{"id" => _} = data} = result
      refute Map.has_key?(data, "organization_context")
      refute Map.has_key?(data, "side_quests")
    end
  end

  test "requires all-project access and respects domain permissions", %{
    account: account,
    args: args,
    project: project
  } do
    token = %AuthenticatedAccount{
      account: account,
      scopes: ["project:admin:read", "project:tests:read"],
      all_projects: true
    }

    assert [%{"domain" => "testing"}] =
             GetOrganizationContext.call(subject(token), args)["structuredContent"]["groups"]

    restricted = subject(%{token | all_projects: false, project_ids: [project.id]})
    assert GetOrganizationContext.call(restricted, args)["isError"]
  end

  test "excludes operators, public visitors, personal accounts and self-hosted defaults", %{
    user: user,
    args: args,
    conn: conn
  } do
    assert GetOrganizationContext.call(subject(user, %{atlas_operator: user}), args)["isError"]
    assert GetOrganizationContext.call(subject(AccountsFixtures.user_fixture()), args)["isError"]
    personal = AccountsFixtures.personal_user_fixture()
    assert GetOrganizationContext.call(subject(personal), %{"account_handle" => personal.account.name})["isError"]
    stub(Environment, :tuist_hosted?, fn -> false end)
    stub(Environment, :organization_context_opt_in?, fn -> false end)
    assert GetOrganizationContext.call(conn, args)["isError"]
    stub(Environment, :organization_context_opt_in?, fn -> true end)
    assert GetOrganizationContext.call(conn, args)["structuredContent"]["window_days"] == 7
  end
end
