defmodule Tuist.MCP.Components.Tools.GetBuildAnalyticsTest do
  use TuistTestSupport.Cases.ConnCase, async: true

  alias Tuist.MCP.Components.Tools.GetBuildAnalytics
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures

  setup do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: user.account.id)
    %{user: user, project: project}
  end

  defp call(user, project, args) do
    GetBuildAnalytics.call(
      %Plug.Conn{assigns: %{current_subject: user}},
      Map.merge(%{"account_handle" => user.account.name, "project_handle" => project.name}, args)
    )
  end

  test "returns the environment's percentiles per day", %{user: user, project: project} do
    two_days_ago = NaiveDateTime.add(NaiveDateTime.utc_now(), -2, :day)

    for {duration, status} <- [{1_000, "success"}, {2_000, "success"}, {3_000, "failure"}] do
      {:ok, _} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          is_ci: true,
          duration: duration,
          status: status,
          inserted_at: two_days_ago
        )
    end

    # A slow local build that the CI view must leave out.
    {:ok, _} =
      RunsFixtures.build_fixture(project_id: project.id, is_ci: false, duration: 900_000, inserted_at: two_days_ago)

    result = call(user, project, %{"period" => "7d", "environment" => "ci"})["structuredContent"]

    assert result["period"] == "7d"
    assert result["summary"]["p50_duration_ms"] == 2_000
    assert result["summary"]["avg_duration_ms"] == 2_000
    assert result["dashboard_url"] =~ "/#{user.account.name}/#{project.name}/builds"
    assert result["trend_label"] == "since last week"

    # The Builds card's counts over the same CI builds, with the success rate as a percentage.
    assert %{"total" => 3, "failed" => 1, "success_rate" => 66.7} = result["builds"]
    assert Enum.sum(result["builds"]["total_values"]) == 3
    assert Enum.sum(result["builds"]["failed_values"]) == 1

    day = two_days_ago |> NaiveDateTime.to_date() |> Date.to_string()
    point = Enum.find(result["points"], &String.starts_with?(&1["date"], day))
    assert point["p50_ms"] == 2_000
    assert point["avg_ms"] == 2_000
    assert Enum.all?(result["points"], &(&1["p99_ms"] <= 3_000))
  end

  test "refuses callers outside the project", %{project: project} do
    result = call(AccountsFixtures.user_fixture(), project, %{})
    assert result["isError"]
    refute Map.has_key?(result, "structuredContent")
  end
end
