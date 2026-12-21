defmodule Tuist.MCP.Components.Tools.GetFlakyTestsTest do
  use TuistTestSupport.Cases.ConnCase, async: false

  alias Tuist.MCP.Components.Tools.GetFlakyTests
  alias Tuist.Tests
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures

  setup do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: user.account.id)
    %{user: user, project: project}
  end

  defp call(user, project, args) do
    GetFlakyTests.call(
      %Plug.Conn{assigns: %{current_subject: user}},
      Map.merge(%{"account_handle" => user.account.name, "project_handle" => project.name}, args)
    )
  end

  # A test case that passed and then failed on the same commit: one flaky run.
  defp flaky_test_case(project, name, runs) do
    test_modules = fn status ->
      [%{name: "AppTests", status: status, duration: 500, test_cases: [%{name: name, status: status, duration: 250}]}]
    end

    test_runs =
      for i <- 1..runs, status <- ["success", "failure"] do
        {:ok, test_run} =
          RunsFixtures.test_fixture(
            project_id: project.id,
            account_id: project.account_id,
            git_commit_sha: "sha-#{name}-#{i}",
            is_ci: true,
            status: status,
            ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), if(status == "success", do: -3600, else: -60)),
            test_modules: test_modules.(status)
          )

        test_run
      end

    {[test_case_run | _], _} =
      Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: hd(test_runs).id}]})

    {:ok, _} = Tests.update_test_case(test_case_run.test_case_id, %{is_flaky: true})
    test_case_run.test_case_id
  end

  test "returns the flakiest test cases with their state and the page's counts", %{user: user, project: project} do
    once = flaky_test_case(project, "testOnce", 1)
    twice = flaky_test_case(project, "testTwice", 2)
    {:ok, _} = Tests.update_test_case(once, %{state: "muted"})
    RunsFixtures.optimize_test_case_runs()

    result = call(user, project, %{"period" => "7d"})["structuredContent"]

    assert result["trend_label"] == "since last week"
    assert result["dashboard_url"] =~ "/#{user.account.name}/#{project.name}/tests/flaky-tests"
    assert result["total_count"] == 2
    assert result["flagged_test_cases"]["count"] == 2
    assert result["flaky_test_case_runs"]["count"] == 3

    # Most flaky runs first, each with the state the card's Quarantine button toggles.
    assert [
             %{"id" => ^twice, "name" => "testTwice", "flaky_runs_count" => 2, "state" => "enabled"},
             %{"id" => ^once, "name" => "testOnce", "flaky_runs_count" => 1, "state" => "muted"}
           ] = result["test_cases"]

    assert [%{"id" => ^twice}] = call(user, project, %{"limit" => 1})["structuredContent"]["test_cases"]
  end

  test "refuses callers outside the project", %{project: project} do
    result = call(AccountsFixtures.user_fixture(), project, %{})
    assert result["isError"]
    refute Map.has_key?(result, "structuredContent")
  end
end
