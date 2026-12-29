defmodule Tuist.MCP.Components.Tools.GetFlakyTests do
  @moduledoc """
  Get a project's flaky tests as the dashboard's Flaky Tests page shows them:
  the flagged count, flaky test case runs and flaky test runs with their trends,
  and the test cases with the most flaky runs.
  """

  use Tuist.MCP.Tool,
    name: "get_flaky_tests",
    title: "Get Flaky Tests",
    read_only_hint: true,
    authorize: [action: :read, category: :test],
    ui_resource_uri: Tuist.MCP.Components.Resources.FlakyTestsApp.uri(),
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string", "description" => "The account handle."},
        "project_handle" => %{"type" => "string", "description" => "The project handle."},
        "period" => %{
          "type" => "string",
          "enum" => ["7d", "30d", "90d"],
          "description" => "How far back to look. Defaults to 30d."
        },
        "environment" => %{
          "type" => "string",
          "enum" => ["any", "ci", "local"],
          "description" => "Only CI runs, only local runs, or both (the default)."
        },
        "limit" => %{
          "type" => "integer",
          "description" => "How many of the flakiest test cases to return (default: 5, max: 20)."
        }
      },
      "required" => ["account_handle", "project_handle"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string"},
        "project_handle" => %{"type" => "string"},
        "period" => %{"type" => "string"},
        "environment" => %{"type" => "string"},
        "dashboard_url" => %{"type" => "string"},
        "trend_label" => %{"type" => "string", "description" => "What each trend compares against."},
        "flagged_test_cases" => Tuist.MCP.Tool.metric_schema("count", "integer"),
        "flaky_test_case_runs" => Tuist.MCP.Tool.metric_schema("count", "integer"),
        "flaky_test_runs" => Tuist.MCP.Tool.metric_schema("count", "integer"),
        "total_count" => %{"type" => "integer", "description" => "How many test cases are flagged flaky now."},
        "test_cases" => %{
          "type" => "array",
          "description" => "The flagged test cases with the most flaky runs in the period, most first.",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "id" => %{"type" => "string"},
              "name" => %{"type" => "string"},
              "module_name" => %{"type" => "string"},
              "suite_name" => %{"type" => ["string", "null"]},
              "state" => %{"type" => "string", "description" => "enabled, muted or skipped."},
              "flaky_runs_count" => %{"type" => "integer"},
              "marked_flaky_at" => %{"type" => ["string", "null"]},
              "last_flaky_at" => %{"type" => ["string", "null"]},
              "dashboard_url" => %{"type" => "string"}
            },
            "additionalProperties" => false
          }
        }
      },
      "required" => [
        "account_handle",
        "project_handle",
        "period",
        "environment",
        "dashboard_url",
        "trend_label",
        "flagged_test_cases",
        "flaky_test_case_runs",
        "flaky_test_runs",
        "total_count",
        "test_cases"
      ],
      "additionalProperties" => false
    }

  alias Tuist.MCP.Formatter
  alias Tuist.Tests
  alias Tuist.Tests.Analytics

  @periods %{"7d" => 7, "30d" => 30, "90d" => 90}
  @trend_labels %{"7d" => "since last week", "30d" => "since last month", "90d" => "since last period"}

  @impl EMCP.Tool
  def description,
    do:
      "Get a project's flaky tests as on the dashboard's Flaky Tests page: how many test cases are flagged flaky, " <>
        "flaky test case runs and flaky test runs over the period with their trends, and the test cases with the most " <>
        "flaky runs, with their quarantine state. Use it when the user asks which tests are flaky or whether flakiness " <>
        "is getting worse. Hosts that support MCP Apps show the result as a card with a Quarantine button per test, " <>
        "so call it when the user wants to see or act on flaky tests, and still summarize the numbers in your answer."

  def execute(_conn, args, project) do
    period = Map.get(args, "period", "30d")
    environment = Map.get(args, "environment", "any")
    limit = args |> Map.get("limit", 5) |> max(1) |> min(20)
    end_datetime = DateTime.utc_now()

    opts =
      [start_datetime: DateTime.add(end_datetime, -@periods[period], :day), end_datetime: end_datetime] ++
        environment_opts(environment)

    {flaky_test_cases, meta} =
      Tests.list_flaky_test_cases(project.id, %{page: 1, page_size: limit}, opts)

    states = Tests.get_test_case_states(project.id, Enum.map(flaky_test_cases, & &1.id))
    base_url = "/#{project.account.name}/#{project.name}/tests"

    {:ok,
     %{
       account_handle: project.account.name,
       project_handle: project.name,
       period: period,
       environment: environment,
       dashboard_url: Tuist.Environment.app_url(path: "#{base_url}/flaky-tests"),
       trend_label: @trend_labels[period],
       flagged_test_cases: metric(Analytics.flaky_tests_analytics(project.id, opts)),
       flaky_test_case_runs: metric(Analytics.flaky_test_case_runs_analytics(project.id, opts)),
       flaky_test_runs: metric(Analytics.test_run_analytics(project.id, Keyword.put(opts, :is_flaky, true))),
       total_count: meta.total_count,
       test_cases:
         Enum.map(flaky_test_cases, fn test_case ->
           %{
             id: test_case.id,
             name: test_case.name,
             module_name: test_case.module_name,
             suite_name: test_case.suite_name,
             state: states[test_case.id].state,
             flaky_runs_count: test_case.flaky_runs_count,
             marked_flaky_at: Formatter.iso8601(test_case.marked_flaky_at, naive: :utc),
             last_flaky_at: Formatter.iso8601(test_case.last_flaky_at, naive: :utc),
             dashboard_url: Tuist.Environment.app_url(path: "#{base_url}/test-cases/#{test_case.id}")
           }
         end)
     }}
  end

  defp metric(%{count: count, trend: trend, dates: dates, values: values}) do
    %{
      count: count,
      trend: number(trend),
      dates: Enum.map(dates, &to_string/1),
      values: Enum.map(values, &(number(&1) || 0))
    }
  end

  defp environment_opts("ci"), do: [is_ci: true]
  defp environment_opts("local"), do: [is_ci: false]
  defp environment_opts(_), do: []

  defp number(%Decimal{} = value), do: Decimal.to_float(value)
  defp number(value) when is_number(value), do: value
  defp number(_), do: nil
end
