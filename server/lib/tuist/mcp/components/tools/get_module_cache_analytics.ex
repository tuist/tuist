defmodule Tuist.MCP.Components.Tools.GetModuleCacheAnalytics do
  @moduledoc """
  Get a project's module cache effectiveness as the dashboard's Module Cache
  page shows it: the hit rate, hits and misses with their trends, and the
  modules that missed most.
  """

  use Tuist.MCP.Tool,
    name: "get_module_cache_analytics",
    title: "Get Module Cache Analytics",
    read_only_hint: true,
    authorize: [action: :read, category: :run],
    ui_resource_uri: Tuist.MCP.Components.Resources.ModuleCacheApp.uri(),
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
        "git_branch" => %{"type" => "string", "description" => "Only runs on this branch."}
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
        "git_branch" => %{"type" => ["string", "null"]},
        "dashboard_url" => %{"type" => "string"},
        "trend_label" => %{"type" => "string", "description" => "What each trend compares against."},
        "hit_rate" =>
          Map.put(
            Tuist.MCP.Tool.metric_schema("value", "number"),
            "description",
            "The share of cacheable modules served from the cache, in percent."
          ),
        "hits" => Tuist.MCP.Tool.metric_schema("value", "number"),
        "misses" => Tuist.MCP.Tool.metric_schema("value", "number"),
        "most_missed" => %{
          "type" => "array",
          "description" =>
            "The modules that missed most in the period. A miss is a self change when the module's own inputs changed, " <>
              "and dependency induced when only a module it depends on changed.",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "name" => %{"type" => "string"},
              "misses" => %{"type" => "integer"},
              "hit_rate" => %{"type" => "number", "description" => "In percent."},
              "self_changes" => %{"type" => "integer"},
              "dependency_induced" => %{"type" => "integer"},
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
        "hit_rate",
        "hits",
        "misses",
        "most_missed"
      ],
      "additionalProperties" => false
    }

  alias Tuist.Builds.Analytics

  @periods %{"7d" => 7, "30d" => 30, "90d" => 90}
  @trend_labels %{"7d" => "since last week", "30d" => "since last month", "90d" => "since last period"}

  @impl EMCP.Tool
  def description,
    do:
      "Get how well a project's module cache (tuist generate and tuist cache binaries) works, as on the dashboard's " <>
        "Module Cache page: the hit rate, cache hits and misses over the period with their trends, and the modules that " <>
        "missed most, split into their own changes and changes upstream. Use it when the user asks whether the cache " <>
        "helps, why builds rebuild modules, or which modules to fix first. Hosts that support MCP Apps show the result " <>
        "as a chart, so call it when the user wants to see the cache's trend, and still summarize the numbers in your answer."

  def execute(_conn, args, project) do
    period = Map.get(args, "period", "30d")
    environment = Map.get(args, "environment", "any")
    git_branch = Map.get(args, "git_branch")
    end_datetime = DateTime.utc_now()

    opts =
      [
        project_id: project.id,
        start_datetime: DateTime.add(end_datetime, -@periods[period], :day),
        end_datetime: end_datetime
      ] ++
        environment_opts(environment) ++ if(git_branch, do: [git_branch: git_branch], else: [])

    hit_rate = Analytics.module_cache_hit_rate_analytics(opts)
    hits = Analytics.module_cache_hits_analytics(opts)
    misses = Analytics.module_cache_misses_analytics(opts)
    base_url = "/#{project.account.name}/#{project.name}/module-cache"

    {:ok,
     %{
       account_handle: project.account.name,
       project_handle: project.name,
       period: period,
       environment: environment,
       git_branch: git_branch,
       dashboard_url: Tuist.Environment.app_url(path: base_url),
       trend_label: @trend_labels[period],
       hit_rate: metric(hit_rate.avg_hit_rate, hit_rate),
       hits: metric(hits.total_count, hits),
       misses: metric(misses.total_count, misses),
       most_missed:
         opts
         |> Keyword.put(:limit, 5)
         |> Analytics.module_invalidations()
         |> Enum.map(fn module ->
           %{
             name: module.name,
             misses: module.invalidations,
             hit_rate: number(module.hit_rate) || 0,
             self_changes: module.self_changes,
             dependency_induced: module.dependency_induced,
             dashboard_url:
               Tuist.Environment.app_url(path: "#{base_url}/modules/#{URI.encode(module.name, &URI.char_unreserved?/1)}")
           }
         end)
     }}
  end

  defp metric(value, %{trend: trend, dates: dates, values: values}) do
    %{
      value: number(value) || 0,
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
