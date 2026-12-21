defmodule Tuist.MCP.Components.Tools.GetBuildAnalytics do
  @moduledoc """
  Get a project's build duration over time, with the p50, p90 and p99 percentiles and the average per day, the series the dashboard's Builds page charts.
  """

  use Tuist.MCP.Tool,
    name: "get_build_analytics",
    title: "Get Build Analytics",
    read_only_hint: true,
    authorize: [action: :read, category: :build],
    ui_resource_uri: Tuist.MCP.Components.Resources.BuildAnalyticsApp.uri(),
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
          "description" => "Only CI builds, only local builds, or both (the default)."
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
        "build_system" => %{"type" => "string"},
        "period" => %{"type" => "string"},
        "environment" => %{"type" => "string"},
        "dashboard_url" => %{"type" => "string"},
        "summary" => %{
          "type" => "object",
          "description" =>
            "Each statistic over the whole period, in milliseconds, with its change from the previous period of the same length as a percentage.",
          "properties" => %{
            "avg_duration_ms" => %{"type" => "number"},
            "p50_duration_ms" => %{"type" => ["number", "null"]},
            "p90_duration_ms" => %{"type" => ["number", "null"]},
            "p99_duration_ms" => %{"type" => ["number", "null"]},
            "avg_trend" => %{"type" => ["number", "null"]},
            "p50_trend" => %{"type" => ["number", "null"]},
            "p90_trend" => %{"type" => ["number", "null"]},
            "p99_trend" => %{"type" => ["number", "null"]}
          },
          "additionalProperties" => false
        },
        "trend_label" => %{"type" => "string", "description" => "What each trend compares against."},
        "builds" => %{
          "type" => "object",
          "description" =>
            "The dashboard's Builds widgets: build and failed build counts and the success rate (%) over the period, " <>
              "each with its change from the previous period as a percentage, and their series per bucket.",
          "properties" => %{
            "total" => %{"type" => "integer"},
            "total_trend" => %{"type" => ["number", "null"]},
            "failed" => %{"type" => "integer"},
            "failed_trend" => %{"type" => ["number", "null"]},
            "success_rate" => %{"type" => "number"},
            "success_rate_trend" => %{"type" => ["number", "null"]},
            "dates" => %{"type" => "array", "items" => %{"type" => "string"}},
            "total_values" => %{"type" => "array", "items" => %{"type" => "number"}},
            "failed_values" => %{"type" => "array", "items" => %{"type" => "number"}},
            "success_rate_values" => %{"type" => "array", "items" => %{"type" => "number"}}
          },
          "additionalProperties" => false
        },
        "points" => %{
          "type" => "array",
          "description" => "One point per day, in milliseconds; 0 where no build ran.",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "date" => %{"type" => "string"},
              "avg_ms" => %{"type" => "number"},
              "p50_ms" => %{"type" => "number"},
              "p90_ms" => %{"type" => "number"},
              "p99_ms" => %{"type" => "number"}
            },
            "required" => ["date", "avg_ms", "p50_ms", "p90_ms", "p99_ms"],
            "additionalProperties" => false
          }
        }
      },
      "required" => [
        "account_handle",
        "project_handle",
        "build_system",
        "period",
        "environment",
        "dashboard_url",
        "summary",
        "trend_label",
        "builds",
        "points"
      ],
      "additionalProperties" => false
    }

  alias Tuist.Builds.Analytics, as: XcodeAnalytics
  alias Tuist.Gradle.Analytics, as: GradleAnalytics

  @periods %{"7d" => 7, "30d" => 30, "90d" => 90}
  @trend_labels %{"7d" => "since last week", "30d" => "since last month", "90d" => "since last period"}

  @impl EMCP.Tool
  def description,
    do:
      "Get a project's build duration over time for Xcode, Gradle and Mix projects: the p50, p90 and p99 percentiles " <>
        "and the average per day, each period total, and its change from the previous period, plus the build count, failed builds " <>
        "and success rate with their trends, as on the dashboard's Builds card. Use it to answer whether " <>
        "builds are getting slower. Hosts that support MCP Apps show the result as a chart, so call it when the user " <>
        "wants to see build times or a trend, and still summarize the numbers in your answer."

  def execute(_conn, args, project) do
    period = Map.get(args, "period", "30d")
    environment = Map.get(args, "environment", "any")

    case analytics(project.build_system) do
      nil ->
        {:error, "Build analytics are available for Xcode, Gradle and Mix projects."}

      {module, extra_opts} ->
        end_datetime = DateTime.utc_now()

        opts =
          [start_datetime: DateTime.add(end_datetime, -@periods[period], :day), end_datetime: end_datetime] ++
            extra_opts ++ environment_opts(environment)

        avg = module.build_duration_analytics(project.id, opts)
        total = module.build_analytics(project.id, opts)
        failed = module.build_analytics(project.id, Keyword.put(opts, :status, "failure"))
        success = module.build_success_rate_analytics(project.id, opts)
        [p50, p90, p99] = Enum.map([0.5, 0.9, 0.99], &module.build_percentile_durations(project.id, &1, opts))

        {:ok,
         %{
           account_handle: project.account.name,
           project_handle: project.name,
           build_system: to_string(project.build_system),
           period: period,
           environment: environment,
           dashboard_url: Tuist.Environment.app_url(path: "/#{project.account.name}/#{project.name}/builds"),
           summary: %{
             avg_duration_ms: number(avg.total_average_duration),
             p50_duration_ms: number(p50.total_percentile_duration),
             p90_duration_ms: number(p90.total_percentile_duration),
             p99_duration_ms: number(p99.total_percentile_duration),
             avg_trend: number(avg.trend),
             p50_trend: number(p50.trend),
             p90_trend: number(p90.trend),
             p99_trend: number(p99.trend)
           },
           trend_label: @trend_labels[period],
           builds: builds(total, failed, success),
           points:
             [avg.dates, avg.values, p50.values, p90.values, p99.values]
             |> Enum.zip()
             |> Enum.map(fn {date, a, q50, q90, q99} ->
               %{
                 date: to_string(date),
                 avg_ms: number(a) || 0,
                 p50_ms: number(q50) || 0,
                 p90_ms: number(q90) || 0,
                 p99_ms: number(q99) || 0
               }
             end)
         }}
    end
  end

  defp builds(total, failed, success) do
    %{
      total: total.count,
      total_trend: number(total.trend),
      failed: failed.count,
      failed_trend: number(failed.trend),
      success_rate: Float.round(number(success.success_rate) * 100.0, 1),
      success_rate_trend: number(success.trend),
      dates: Enum.map(total.dates, &to_string/1),
      total_values: Enum.map(total.values, &(number(&1) || 0)),
      failed_values: Enum.map(failed.values, &(number(&1) || 0)),
      success_rate_values: Enum.map(success.values, &Float.round((number(&1) || 0.0) * 100.0, 1))
    }
  end

  defp analytics(:xcode), do: {XcodeAnalytics, []}
  defp analytics(:gradle), do: {GradleAnalytics, []}
  defp analytics(:mix), do: {GradleAnalytics, [schema: Tuist.Mix.Build]}
  defp analytics(_), do: nil

  defp environment_opts("ci"), do: [is_ci: true]
  defp environment_opts("local"), do: [is_ci: false]
  defp environment_opts(_), do: []

  defp number(%Decimal{} = value), do: Decimal.to_float(value)
  defp number(value) when is_number(value), do: value
  defp number(_), do: nil
end
