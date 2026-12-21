defmodule Tuist.MCP.Components.Tools.GetTestCase do
  @moduledoc """
  Get detailed information about a test case including reliability and flakiness metrics.
  """

  use Tuist.MCP.Tool,
    name: "get_test_case",
    title: "Get Test Case",
    read_only_hint: true,
    ui_resource_uri: Tuist.MCP.Components.Resources.TestCaseApp.uri(),
    schema: %{
      "type" => "object",
      "properties" => %{
        "test_case_id" => %{
          "type" => "string",
          "description" => "The ID of the test case. Required when not using identifier lookup."
        },
        "account_handle" => %{
          "type" => "string",
          "description" => "The account handle (organization or user). Required for identifier lookup."
        },
        "project_handle" => %{
          "type" => "string",
          "description" =>
            "Project segment of the dashboard path /{account_handle}/{project_handle}. Required for identifier lookup."
        },
        "identifier" => %{
          "type" => "string",
          "description" =>
            "Test case identifier in Module/Suite/TestCase or Module/TestCase format. " <>
              "A nested Swift Testing suite is its whole path (Module/Outer/Inner/TestCase); " <>
              "a `/` or `%` inside the module or test name can be percent-encoded (%2F, %25). " <>
              "Required when not using test_case_id. Must be combined with account_handle and project_handle."
        }
      }
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "id" => %{"type" => "string"},
        "name" => %{"type" => "string"},
        "module_name" => %{"type" => "string"},
        "suite_name" => %{"type" => "string"},
        "is_flaky" => %{"type" => "boolean"},
        "state" => %{"type" => "string"},
        "last_status" => %{"type" => "string"},
        "last_duration" => %{"type" => "integer", "description" => "Duration in milliseconds."},
        "avg_duration" => %{"type" => "integer", "description" => "Duration in milliseconds."},
        "reliability_rate" => %{"type" => ["number", "null"]},
        "flakiness_rate" => %{"type" => "number"},
        "total_runs" => %{"type" => "integer"},
        "failed_runs" => %{"type" => "integer"},
        "account_handle" => %{"type" => "string"},
        "project_handle" => %{"type" => "string"},
        "dashboard_url" => %{"type" => "string"},
        "recent_runs" => %{
          "type" => "array",
          "description" => "The test case's latest 30 runs, oldest first.",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "id" => %{"type" => "string"},
              "status" => %{"type" => "string"},
              "is_flaky" => %{"type" => "boolean"},
              "is_ci" => %{"type" => "boolean"},
              "git_branch" => %{"type" => "string"},
              "duration" => %{"type" => "integer"},
              "ran_at" => %{"type" => "string"}
            },
            "required" => ["id", "status", "is_flaky", "is_ci", "git_branch", "duration", "ran_at"],
            "additionalProperties" => false
          }
        },
        "analytics" => %{
          "type" => "object",
          "description" =>
            "The last 30 days, as on the dashboard's Analytics card: runs, flakiness rate (%), reliability (%) and durations (ms), " <>
              "each with its change from the 30 days before as a percentage (null without a baseline), and per-bucket series for charts.",
          "properties" => %{
            "trend_label" => %{"type" => "string"},
            "runs" => %{"type" => "object"},
            "flakiness_rate" => %{"type" => "object"},
            "reliability" => %{"type" => "object"},
            "duration" => %{"type" => "object"},
            "series" => %{"type" => "object"}
          },
          "required" => ["trend_label", "runs", "flakiness_rate", "reliability", "duration", "series"]
        }
      },
      "required" => [
        "id",
        "name",
        "module_name",
        "suite_name",
        "is_flaky",
        "state",
        "last_status",
        "last_duration",
        "avg_duration",
        "reliability_rate",
        "flakiness_rate",
        "total_runs",
        "failed_runs",
        "account_handle",
        "project_handle",
        "dashboard_url",
        "recent_runs",
        "analytics"
      ],
      "additionalProperties" => false
    }

  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Tests
  alias Tuist.Tests.Analytics

  @authorization_action :read
  @authorization_category :test

  @impl EMCP.Tool
  def description,
    do:
      "Get one test's current state, run and failure counts, reliability, flakiness rate and last and average durations in ms, its latest 30 runs, " <>
        "and its last 30 days with trends and per-day series. " <>
        "In clients that support MCP Apps, the result also renders as a card with those analytics, its latest runs and a Quarantine button the user can press, " <>
        "so call it when the user asks whether a test is flaky or what to do about it, and still explain the numbers."

  @impl EMCP.Tool
  def call(conn, %{"test_case_id" => test_case_id}) when is_binary(test_case_id) do
    case MCPTool.load_and_authorize(
           Tests.get_test_case_by_id(test_case_id),
           conn.assigns,
           @authorization_action,
           @authorization_category,
           "Test case not found: #{test_case_id}"
         ) do
      {:ok, test_case, project} -> reply_with_test_case(test_case, project)
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  def call(conn, %{"identifier" => identifier} = args) when is_binary(identifier) do
    with {:ok, {module_name, suite_name, name}} <- parse_identifier(identifier),
         {:ok, project} <-
           MCPTool.resolve_and_authorize_project(
             args,
             conn.assigns,
             @authorization_action,
             @authorization_category
           ),
         {:ok, test_case} <- find_test_case_by_name(project.id, module_name, suite_name, name) do
      reply_with_test_case(test_case, project)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  def call(_conn, _args) do
    EMCP.Tool.error("Provide either test_case_id, or identifier with account_handle and project_handle.")
  end

  # The module is the first part and the test the last; everything between is
  # the suite, since a nested Swift Testing suite is recorded as `Outer/Inner`.
  # A part can percent-encode a `/` or `%` it holds, as tuist_ex does for Mix
  # describe names such as `create_order/2`.
  defp parse_identifier(identifier) do
    case identifier |> String.split("/") |> Enum.map(&decode_identifier_part/1) do
      [module_name, name] -> {:ok, {module_name, nil, name}}
      [module_name | [_, _ | _] = rest] -> {:ok, {module_name, rest |> Enum.drop(-1) |> Enum.join("/"), List.last(rest)}}
      _ -> {:error, "Invalid identifier format. Use Module/Suite/TestCase or Module/TestCase."}
    end
  end

  defp decode_identifier_part(part), do: Regex.replace(~r/%2F|%25/i, part, &if(&1 == "%25", do: "%", else: "/"))

  defp find_test_case_by_name(project_id, module_name, suite_name, name) do
    filters =
      [
        %{field: :module_name, op: :==, value: module_name},
        %{field: :name, op: :==, value: name}
      ] ++ if(suite_name, do: [%{field: :suite_name, op: :==, value: suite_name}], else: [])

    {test_cases, _meta} =
      Tests.list_test_cases(project_id, %{
        filters: filters,
        page: 1,
        page_size: 1
      })

    case test_cases do
      [test_case | _] -> {:ok, test_case}
      [] -> {:error, "Test case not found: #{module_name}/#{suite_name || name}"}
    end
  end

  defp recent_runs(test_case) do
    {runs, _meta} =
      Tests.list_test_case_runs(%{
        filters: [
          %{field: :project_id, op: :==, value: test_case.project_id},
          %{field: :test_case_id, op: :==, value: test_case.id}
        ],
        order_by: [:ran_at],
        order_directions: [:desc],
        page: 1,
        page_size: 30
      })

    runs
    |> Enum.reverse()
    |> Enum.map(fn run ->
      %{
        id: run.id,
        status: to_string(run.status),
        is_flaky: run.is_flaky,
        is_ci: run.is_ci,
        git_branch: run.git_branch,
        duration: run.duration,
        ran_at: Tuist.MCP.Formatter.iso8601(run.ran_at, naive: :utc)
      }
    end)
  end

  # The test case page's Analytics card at its default range, the last 30 days:
  # the same queries, with each trend against the 30 days before, so the card
  # and the dashboard state the same numbers. The previous window ends a
  # microsecond before this one opens, as on the page, so no run counts twice.
  defp period_analytics(test_case, project) do
    now = DateTime.utc_now()
    start_datetime = DateTime.add(now, -30, :day)
    opts = [start_datetime: start_datetime]

    previous_opts = [
      start_datetime: DateTime.add(start_datetime, -30, :day),
      end_datetime: DateTime.add(start_datetime, -1, :microsecond)
    ]

    branch = project.default_branch || "main"
    current = Analytics.test_case_analytics_by_id(project.id, test_case.id, opts)
    previous = Analytics.test_case_analytics_by_id(project.id, test_case.id, previous_opts)
    reliability = Analytics.test_case_reliability_by_id(project.id, test_case.id, branch, opts)
    previous_reliability = Analytics.test_case_reliability_by_id(project.id, test_case.id, branch, previous_opts)
    runs = Analytics.test_case_run_series_by_id(project.id, test_case.id, opts)
    durations = Analytics.test_case_duration_series_by_id(project.id, test_case.id, opts)
    reliabilities = Analytics.test_case_reliability_series_by_id(project.id, test_case.id, branch, opts)

    %{
      trend_label: "since last month",
      runs: %{
        total: current.total_count,
        failed: current.outcome_counts.failed,
        flaky: current.outcome_counts.flaky,
        trend: trend(previous, previous.total_count, current.total_count)
      },
      flakiness_rate: %{
        value: flakiness_rate(current),
        trend: trend(previous, flakiness_rate(previous), flakiness_rate(current))
      },
      reliability: %{
        value: reliability,
        trend:
          if(reliability && previous_reliability,
            do: Analytics.trend(previous_value: previous_reliability, current_value: reliability)
          )
      },
      duration: %{
        avg: current.avg_duration,
        p50: current.p50_duration,
        p90: current.p90_duration,
        p99: current.p99_duration,
        trend: trend(previous, previous.avg_duration, current.avg_duration)
      },
      series: %{
        dates: Enum.map(runs.dates, &to_string/1),
        successful: runs.successful_counts,
        failed: runs.failed_counts,
        flaky: runs.flaky_counts,
        quarantined: runs.quarantined_counts,
        skipped: runs.skipped_counts,
        flakiness_rates: runs.flakiness_rates,
        reliability_rates: reliabilities.values,
        avg_durations: durations.values,
        p50_durations: durations.p50_values,
        p90_durations: durations.p90_values,
        p99_durations: durations.p99_values
      }
    }
  end

  defp flakiness_rate(%{total_count: 0}), do: 0.0
  defp flakiness_rate(%{flaky_count: flaky, total_count: total}), do: Float.round(flaky / total * 100, 1)

  # A window with no runs is not a baseline, so it gives no trend rather than a change of nothing.
  defp trend(%{total_count: 0}, _previous, _current), do: nil
  defp trend(_analytics, previous, current), do: Analytics.trend(previous_value: previous, current_value: current)

  defp reply_with_test_case(test_case, project) do
    analytics = Analytics.test_case_analytics_by_id(test_case.project_id, test_case.id)

    reliability_rate =
      Analytics.test_case_reliability_by_id(test_case.project_id, test_case.id, project.default_branch || "main")

    flakiness_rate = Analytics.get_test_case_flakiness_rate(test_case)

    data = %{
      id: test_case.id,
      name: test_case.name,
      module_name: test_case.module_name,
      suite_name: test_case.suite_name,
      is_flaky: test_case.is_flaky,
      state: test_case.state || "enabled",
      last_status: to_string(test_case.last_status),
      last_duration: test_case.last_duration,
      avg_duration: test_case.avg_duration,
      reliability_rate: reliability_rate,
      flakiness_rate: flakiness_rate,
      total_runs: analytics.total_count,
      failed_runs: analytics.failed_count,
      account_handle: project.account.name,
      project_handle: project.name,
      dashboard_url:
        Tuist.Environment.app_url(path: "/#{project.account.name}/#{project.name}/tests/test-cases/#{test_case.id}"),
      recent_runs: recent_runs(test_case),
      analytics: period_analytics(test_case, project)
    }

    MCPTool.json_response(data, __MODULE__)
  end
end
