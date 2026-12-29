defmodule Tuist.MCP.Components.Tools.GetBuildTrace do
  @moduledoc "Get a download link for a build's timeline as a Chrome Trace Event JSON file, for Xcode, Gradle, Bazel, and Mix builds. Download it with curl or similar (the link needs no other credentials and expires after an hour), then open it at https://ui.perfetto.dev or query it with Perfetto's trace_processor. Steps are packed into lanes by parallelism, with CPU and memory counters when the build recorded machine metrics. Use list_<build system>_build_steps to page through steps in the conversation instead."
  use Tuist.MCP.Tool,
    name: "get_build_trace",
    title: "Get Build Trace",
    read_only_hint: true,
    ui_resource_uri: Tuist.MCP.Components.Resources.BuildTimelineApp.uri(),
    authorize: [action: :read, category: :build],
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string", "description" => "The account handle."},
        "project_handle" => %{"type" => "string", "description" => "The project handle."},
        "build_id" => %{
          "type" => "string",
          "description" => "The build run ID (the invocation ID for Bazel), or the build's Tuist dashboard URL."
        }
      },
      "required" => ["account_handle", "project_handle", "build_id"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "trace_url" => %{"type" => "string"},
        "expires_at" => %{"type" => "string"},
        "format" => %{"type" => "string"},
        "build_system" => %{"type" => "string"},
        "timeline" => %{
          "type" => "object",
          "description" =>
            "The build's longest steps, packed into lanes by parallelism, for a quick look in the conversation. Times are milliseconds from the build's start.",
          "properties" => %{
            "duration_ms" => %{"type" => "number"},
            "step_count" => %{
              "type" => "integer",
              "description" => "Every recorded step, of which steps holds the longest."
            },
            "lane_count" => %{"type" => "integer"},
            "steps" => %{
              "type" => "array",
              "items" => %{
                "type" => "object",
                "properties" => %{
                  "name" => %{"type" => "string"},
                  "target" => %{"type" => ["string", "null"]},
                  "category" => %{"type" => "string"},
                  "status" => %{"type" => ["string", "null"]},
                  "start_ms" => %{"type" => "number"},
                  "duration_ms" => %{"type" => "number"},
                  "lane" => %{"type" => "integer"}
                },
                "required" => ["name", "target", "category", "status", "start_ms", "duration_ms", "lane"],
                "additionalProperties" => false
              }
            },
            "cpu" => %{
              "type" => "array",
              "description" => "CPU usage samples as [offset_ms, percent], when the build recorded machine metrics.",
              "items" => %{"type" => "array", "items" => %{"type" => "number"}}
            }
          },
          "required" => ["duration_ms", "step_count", "lane_count", "steps", "cpu"],
          "additionalProperties" => false
        }
      },
      "required" => ["trace_url", "expires_at", "format", "build_system", "timeline"],
      "additionalProperties" => false
    }

  alias Tuist.Builds.Trace
  alias Tuist.MCP.Tool, as: MCPTool

  @impl EMCP.Tool
  def description,
    do:
      @moduledoc <>
        " The result also holds the longest steps as `timeline`. Hosts that support MCP Apps draw it as a timeline, " <>
        "so call it when the user wants to see where a build spends its time, and still name the slowest steps in your answer."

  @max_steps 300
  @max_cpu_samples 120

  def execute(_conn, args, project) do
    id = MCPTool.resource_id(Map.get(args, "build_id"))

    case Trace.get_build(project, id) do
      {:ok, build} ->
        {:ok,
         %{
           trace_url: "#{Tuist.Environment.app_url()}/build-traces/#{Trace.sign_token(project, id)}",
           expires_at: DateTime.utc_now() |> DateTime.add(Trace.token_max_age()) |> DateTime.to_iso8601(),
           format: "chrome-trace-event-json",
           build_system: to_string(project.build_system),
           timeline: timeline(Trace.load(build))
         }}

      _ ->
        {:error, "Build not found: #{id}"}
    end
  end

  # The longest steps, packed into lanes the way `Trace.encode/2` packs them,
  # so a card can draw the build without downloading the whole trace.
  defp timeline(timeline) do
    {steps, lane_ends} =
      timeline.events
      |> Enum.sort_by(& &1.duration_ms, :desc)
      |> Enum.take(@max_steps)
      |> Enum.sort_by(&{&1.start_ms, &1.event_id})
      |> Enum.map_reduce(%{}, fn event, lane_ends ->
        finish = event.start_ms + event.duration_ms
        lane = Enum.find(0..map_size(lane_ends), &(Map.get(lane_ends, &1, event.start_ms) <= event.start_ms))

        step = %{
          name: event.title,
          target: blank_to_nil(Map.get(event, :target)),
          category: to_string(event.category),
          status: event |> Map.get(:status) |> blank_to_nil() |> then(&(&1 && to_string(&1))),
          start_ms: event.start_ms,
          duration_ms: event.duration_ms,
          lane: lane
        }

        {step, Map.put(lane_ends, lane, finish)}
      end)

    samples = Map.get(timeline, :machine_metrics, [])
    every = max(1, ceil(length(samples) / @max_cpu_samples))

    %{
      duration_ms: timeline.duration || 0,
      step_count: length(timeline.events),
      lane_count: map_size(lane_ends),
      steps: steps,
      cpu:
        samples
        |> Enum.take_every(every)
        |> Enum.map(&[&1.offset_ms, Map.get(&1, :cpu_usage_percent) || 0])
    }
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value
end
