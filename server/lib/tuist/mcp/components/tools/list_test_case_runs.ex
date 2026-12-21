defmodule Tuist.MCP.Components.Tools.ListTestCaseRuns do
  @moduledoc """
  List test case runs, optionally filtered by test case or test run.
  """

  use Tuist.MCP.Tool,
    name: "list_test_case_runs",
    title: "List Test Case Runs",
    read_only_hint: true,
    authorize: [action: :read, category: :test],
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{
          "type" => "string",
          "description" => "The account handle (organization or user)."
        },
        "project_handle" => %{
          "type" => "string",
          "description" => "Project segment of the dashboard path /{account_handle}/{project_handle}."
        },
        "test_case_id" => %{
          "type" => "string",
          "description" => "Filter by test case ID."
        },
        "test_run_id" => %{
          "type" => "string",
          "description" => "Filter by test run ID."
        },
        "flaky" => %{
          "type" => "boolean",
          "description" => "Set true for executions marked flaky in that run, regardless of the test's current flag."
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
      "required" => ["account_handle", "project_handle"]
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "test_case_runs" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "id" => %{"type" => "string", "description" => "Execution ID for get_test_case_run."},
              "test_case_id" => %{"type" => ["string", "null"]},
              "test_run_id" => %{"type" => "string"},
              "name" => %{"type" => "string"},
              "module_name" => %{"type" => "string"},
              "suite_name" => %{"type" => "string"},
              "status" => %{"type" => "string"},
              "duration" => %{"type" => "integer", "description" => "Duration in milliseconds."},
              "is_ci" => %{"type" => "boolean"},
              "is_flaky" => %{"type" => "boolean"},
              "git_branch" => %{"type" => "string"},
              "git_commit_sha" => %{"type" => "string"},
              "ran_at" => %{"type" => "string"}
            },
            "required" => [
              "id",
              "test_case_id",
              "test_run_id",
              "name",
              "module_name",
              "suite_name",
              "status",
              "duration",
              "is_ci",
              "is_flaky",
              "git_branch",
              "git_commit_sha",
              "ran_at"
            ],
            "additionalProperties" => false
          }
        },
        "pagination_metadata" => Tuist.MCP.Tool.pagination_metadata_schema()
      },
      "required" => ["test_case_runs", "pagination_metadata"],
      "additionalProperties" => false
    }

  alias Tuist.MCP.Formatter
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Tests

  @impl EMCP.Tool
  def description,
    do:
      "List execution IDs, outcomes and durations (ms). Filter by test_run_id and flaky for one run, or test_case_id for history. Flakiness can span runs. Report success as passed, never passed on retry without checking get_test_case_run repetitions."

  def execute(_conn, args, project) do
    page = MCPTool.page(args)
    page_size = MCPTool.page_size(args)
    filters = build_filters(project.id, args)

    {runs, meta} =
      Tests.list_test_case_runs(%{
        filters: filters,
        order_by: [:inserted_at],
        order_directions: [:desc],
        page: page,
        page_size: page_size
      })

    {:ok,
     %{
       test_case_runs:
         Enum.map(runs, fn run ->
           %{
             id: run.id,
             test_case_id: run.test_case_id,
             test_run_id: run.test_run_id,
             name: run.name,
             module_name: run.module_name,
             suite_name: run.suite_name,
             status: to_string(run.status),
             duration: run.duration,
             is_ci: run.is_ci,
             is_flaky: run.is_flaky,
             git_branch: run.git_branch,
             git_commit_sha: run.git_commit_sha,
             ran_at: Formatter.iso8601(run.ran_at, naive: :utc)
           }
         end),
       pagination_metadata: MCPTool.pagination_metadata(meta)
     }}
  end

  defp build_filters(project_id, args) do
    base = [%{field: :project_id, op: :==, value: project_id}]

    base =
      case Map.get(args, "test_case_id") do
        nil -> base
        value -> base ++ [%{field: :test_case_id, op: :==, value: value}]
      end

    base =
      case Map.get(args, "test_run_id") do
        nil -> base
        value -> base ++ [%{field: :test_run_id, op: :==, value: value}]
      end

    if Map.get(args, "flaky") do
      base ++ [%{field: :is_flaky, op: :==, value: true}]
    else
      base
    end
  end
end
