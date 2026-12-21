defmodule Tuist.MCP.Components.Tools.GetTestCaseRun do
  @moduledoc """
  Get detailed information about a specific test case run including failures, repetitions and, when the run's coverage-based selection kept the test, why (its reason and the changed file that matched). Use list_test_case_run_attachments to inspect attachments.
  """

  use Tuist.MCP.Tool,
    name: "get_test_case_run",
    title: "Get Test Case Run",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "test_case_run_id" => %{
          "type" => "string",
          "description" => "The ID of the test case run."
        }
      },
      "required" => ["test_case_run_id"]
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "id" => %{"type" => "string"},
        "test_case_id" => %{"type" => ["string", "null"]},
        "test_run_id" => %{"type" => "string"},
        "name" => %{"type" => "string"},
        "module_name" => %{"type" => "string"},
        "suite_name" => %{"type" => "string"},
        "status" => %{"type" => "string"},
        "duration" => %{"type" => "integer", "description" => "Duration in milliseconds."},
        "is_ci" => %{"type" => "boolean"},
        "is_flaky" => %{"type" => "boolean"},
        "is_new" => %{"type" => "boolean"},
        "scheme" => %{"type" => "string"},
        "git_branch" => %{"type" => "string"},
        "git_commit_sha" => %{"type" => "string"},
        "ran_at" => %{"type" => "string"},
        "failures" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "message" => %{"type" => ["string", "null"]},
              "path" => %{"type" => ["string", "null"]},
              "line_number" => %{"type" => "integer"},
              "issue_type" => %{"type" => "string"}
            },
            "required" => ["message", "path", "line_number", "issue_type"],
            "additionalProperties" => false
          }
        },
        "repetitions" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "repetition_number" => %{"type" => "integer"},
              "source" => %{"type" => "string", "description" => "run for ordinary attempts, stress for stress reruns."},
              "test_case_run_argument_id" => %{
                "type" => ["string", "null"],
                "description" => "Groups attempts for one parameterized input."
              },
              "status" => %{"type" => "string"},
              "duration" => %{"type" => "integer", "description" => "Duration in milliseconds."}
            },
            "required" => ["repetition_number", "source", "test_case_run_argument_id", "status", "duration"],
            "additionalProperties" => false
          }
        },
        "selective_testing" => Tuist.MCP.Tool.json_schema(Tuist.Tests.Selections.Schemas.test_case_run())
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
        "is_new",
        "scheme",
        "git_branch",
        "git_commit_sha",
        "ran_at",
        "failures",
        "repetitions",
        "selective_testing"
      ],
      "additionalProperties" => false
    }

  alias Tuist.MCP.Formatter
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Tests
  alias Tuist.Tests.Selections.Query, as: SelectionQuery

  @impl EMCP.Tool
  def description,
    do:
      "Inspect failures, attempts (ms) and coverage selection reasons. If repetitions is empty, answer retry questions with 'unknown', not 'no': attempts may be unreported. A retry pass needs a failure followed by success for the same argument in source=run. Exclude stress reruns. Attachments: list_test_case_run_attachments."

  def execute(conn, %{"test_case_run_id" => test_case_run_id}) do
    with {:ok, run, _project} <-
           MCPTool.load_and_authorize(
             Tests.get_test_case_run_by_id(test_case_run_id,
               preload: [:failures, :repetitions]
             ),
             conn.assigns,
             :read,
             :test,
             "Test case run not found: #{test_case_run_id}"
           ) do
      {:ok,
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
         is_new: run.is_new,
         scheme: run.scheme,
         git_branch: run.git_branch,
         git_commit_sha: run.git_commit_sha,
         ran_at: Formatter.iso8601(run.ran_at, naive: :utc),
         failures:
           Enum.map(run.failures, fn failure ->
             %{
               message: failure.message,
               path: failure.path,
               line_number: failure.line_number,
               issue_type: failure.issue_type
             }
           end),
         repetitions:
           run.repetitions
           |> Enum.sort_by(&{&1.test_case_run_argument_id, &1.source, &1.repetition_number})
           |> Enum.map(fn repetition ->
             %{
               repetition_number: repetition.repetition_number,
               source: repetition.source,
               test_case_run_argument_id: repetition.test_case_run_argument_id,
               status: to_string(repetition.status),
               duration: repetition.duration
             }
           end),
         selective_testing: SelectionQuery.test_case_run(run)
       }}
    end
  end
end
