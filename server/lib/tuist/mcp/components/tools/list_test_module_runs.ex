defmodule Tuist.MCP.Components.Tools.ListTestModuleRuns do
  @moduledoc """
  List test module runs for a specific test run. The test_run_id can also be a Tuist dashboard URL, e.g. https://tuist.dev/{account}/{project}/tests/test-runs/{id}.
  """

  use Tuist.MCP.Tool,
    name: "list_test_module_runs",
    title: "List Test Module Runs",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "test_run_id" => %{
          "type" => "string",
          "description" => "The ID of the test run, or a Tuist dashboard URL."
        },
        "status" => %{
          "type" => "string",
          "description" => "Filter by status: success or failure."
        },
        "page" => %{
          "type" => "integer",
          "description" => "Page number (default: 1)."
        },
        "page_size" => %{
          "type" => "integer",
          "description" => "Results per page (default: 20, max: 100)."
        }
      },
      "required" => ["test_run_id"]
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "modules" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "name" => %{"type" => "string"},
              "status" => %{"type" => "string"},
              "is_flaky" => %{"type" => "boolean"},
              "duration" => %{"type" => "integer", "description" => "Duration in milliseconds."},
              "test_suite_count" => %{"type" => "integer"},
              "test_case_count" => %{"type" => "integer"},
              "avg_test_case_duration" => %{"type" => "integer", "description" => "Duration in milliseconds."}
            },
            "required" => [
              "name",
              "status",
              "is_flaky",
              "duration",
              "test_suite_count",
              "test_case_count",
              "avg_test_case_duration"
            ],
            "additionalProperties" => false
          }
        },
        "pagination_metadata" => Tuist.MCP.Tool.pagination_metadata_schema()
      },
      "required" => ["modules", "pagination_metadata"],
      "additionalProperties" => false
    }

  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Tests

  @impl EMCP.Tool
  def description, do: "Compare modules in one test run by status, flakiness, test and suite counts and duration (ms)."

  def execute(conn, %{"test_run_id" => test_run_id} = args) do
    test_run_id = MCPTool.resource_id(test_run_id)

    with {:ok, _run, _project} <-
           MCPTool.load_and_authorize(
             Tests.get_test(test_run_id),
             conn.assigns,
             :read,
             :test,
             "Test run not found: #{test_run_id}"
           ) do
      filters = [%{field: :test_run_id, op: :==, value: test_run_id}]

      filters =
        case Map.get(args, "status") do
          nil -> filters
          status -> filters ++ [%{field: :status, op: :==, value: status}]
        end

      page = MCPTool.page(args)
      page_size = MCPTool.page_size(args)

      {modules, meta} =
        Tests.list_test_module_runs(%{
          filters: filters,
          order_by: [:duration],
          order_directions: [:desc],
          page: page,
          page_size: page_size
        })

      {:ok,
       %{
         modules:
           Enum.map(modules, fn mod ->
             %{
               name: mod.name,
               status: to_string(mod.status),
               is_flaky: mod.is_flaky,
               duration: mod.duration,
               test_suite_count: mod.test_suite_count,
               test_case_count: mod.test_case_count,
               avg_test_case_duration: mod.avg_test_case_duration
             }
           end),
         pagination_metadata: MCPTool.pagination_metadata(meta)
       }}
    end
  end
end
