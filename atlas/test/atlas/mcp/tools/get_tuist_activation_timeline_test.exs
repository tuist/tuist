defmodule Atlas.MCP.Tools.GetTuistActivationTimelineTest do
  use Atlas.MCP.ToolCase

  import Mimic

  alias Atlas.MCP.Tools.GetTuistActivationTimeline
  alias Atlas.TuistServer

  setup :set_mimic_from_context
  setup :verify_on_exit!

  test "returns account milestones without exposing the joined projects" do
    stub(TuistServer, :configured?, fn -> true end)

    expect(TuistServer, :query, fn _, _ ->
      {:ok,
       %{
         "rows" => [
           %{
             "project_ids" => "[12,39]",
             "first_job_started_at" => "2026-11-03T09:00:00Z",
             "first_job_succeeded_at" => "2026-11-03T09:07:00Z",
             "second_success_day_at" => nil
           }
         ]
       }}
    end)

    expect(TuistServer, :clickhouse_query, fn _, opts ->
      assert opts[:params] == %{
               "project_ids" => [12, 39],
               "start_at" => "2026-11-01 00:00:00",
               "end_at" => "2026-11-05 00:00:00"
             }

      {:ok,
       %{
         "truncated" => false,
         "rows" => [
           %{"system" => "gradle", "first_observed_at" => "2026-11-01 10:00:00", "first_remote_hit_at" => nil}
         ]
       }}
    end)

    expect(TuistServer, :clickhouse_query, fn _, opts ->
      assert opts[:params] == %{
               "account_id" => 7,
               "start_at" => "2026-11-01 00:00:00",
               "end_at" => "2026-11-05 00:00:00"
             }

      {:ok,
       %{
         "truncated" => false,
         "rows" => [
           %{"event" => "simulator_app_launched", "first_at" => "2026-11-04 13:00:00.000000"},
           %{"event" => "api_command_succeeded", "first_at" => "2026-11-04 12:00:00.000000"},
           %{"event" => "simulator_app_launched", "first_at" => "2026-11-02 08:00:00.000000"}
         ]
       }}
    end)

    assert {:ok, %{account_id: 7, runners: runners, cache: [cache], sandboxes: sandboxes}} =
             execute_tool(GetTuistActivationTimeline, %{}, %{
               "account_id" => 7,
               "start_date" => "2026-11-01",
               "end_date" => "2026-11-04"
             })

    refute Map.has_key?(runners, "project_ids")
    assert runners["first_job_succeeded_at"] == "2026-11-03T09:07:00Z"
    assert cache["first_observed_at"] == "2026-11-01 10:00:00"
    assert is_nil(cache["first_remote_hit_at"])

    assert sandboxes == %{
             first_api_command_succeeded_at: "2026-11-04 12:00:00.000000",
             second_api_command_success_day_at: nil,
             first_simulator_app_launched_at: "2026-11-02 08:00:00.000000",
             second_simulator_app_launch_day_at: "2026-11-04 13:00:00.000000"
           }
  end

  test "rejects a window longer than 30 days" do
    assert {:error, "Provide an inclusive date window of at most 30 days, in order."} =
             execute_tool(GetTuistActivationTimeline, %{}, %{
               "account_id" => 7,
               "start_date" => "2026-11-01",
               "end_date" => "2026-12-01"
             })
  end
end
