defmodule Tuist.MCP.Components.Tools.GetModuleCacheAnalyticsTest do
  use TuistTestSupport.Cases.ConnCase, async: false

  alias Tuist.MCP.Components.Tools.GetModuleCacheAnalytics
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CommandEventsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: user.account.id)
    %{user: user, project: project}
  end

  defp call(user, project, args) do
    GetModuleCacheAnalytics.call(
      %Plug.Conn{assigns: %{current_subject: user}},
      Map.merge(%{"account_handle" => user.account.name, "project_handle" => project.name}, args)
    )
  end

  test "returns the hit rate, hits and misses of the environment's runs", %{user: user, project: project} do
    two_days_ago = NaiveDateTime.add(NaiveDateTime.utc_now(), -2, :day)

    # 3 of 4 cacheable modules hit on CI.
    CommandEventsFixtures.command_event_fixture(
      project_id: project.id,
      is_ci: true,
      cacheable_targets: ["A", "B", "C", "D"],
      local_cache_target_hits: ["A"],
      remote_cache_target_hits: ["B", "C"],
      created_at: two_days_ago
    )

    # A local run that missed everything, which the CI view must leave out.
    CommandEventsFixtures.command_event_fixture(
      project_id: project.id,
      is_ci: false,
      cacheable_targets: ["A", "B", "C", "D"],
      created_at: two_days_ago
    )

    result = call(user, project, %{"period" => "7d", "environment" => "ci"})["structuredContent"]

    assert result["dashboard_url"] =~ "/#{user.account.name}/#{project.name}/module-cache"
    assert result["trend_label"] == "since last week"
    assert result["hit_rate"]["value"] == 75.0
    assert result["hits"]["value"] == 3
    assert result["misses"]["value"] == 1
    assert length(result["hit_rate"]["dates"]) == length(result["hits"]["values"])
    assert is_list(result["most_missed"])

    assert call(user, project, %{"period" => "7d"})["structuredContent"]["hit_rate"]["value"] == 37.5
  end

  test "refuses callers outside the project", %{project: project} do
    result = call(AccountsFixtures.user_fixture(), project, %{})
    assert result["isError"]
    refute Map.has_key?(result, "structuredContent")
  end
end
