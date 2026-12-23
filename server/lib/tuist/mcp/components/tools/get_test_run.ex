defmodule Tuist.MCP.Components.Tools.GetTestRun do
  @moduledoc """
  Get detailed metrics for a specific test run.
  """

  use Tuist.MCP.Tool,
    name: "get_test_run",
    title: "Get Test Run",
    read_only_hint: true,
    ui_resource_uri: Tuist.MCP.Components.Resources.TestRunApp.uri(),
    schema: %{
      "type" => "object",
      "properties" => %{
        "test_run_id" => %{
          "type" => "string",
          "description" => "The ID of the test run."
        }
      },
      "required" => ["test_run_id"]
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "id" => %{"type" => "string"},
        "actor" => Tuist.MCP.Tool.report_actor_schema(),
        "status" => %{"type" => "string"},
        "duration" => %{"type" => "integer", "description" => "Duration in milliseconds."},
        "is_ci" => %{"type" => "boolean"},
        "is_flaky" => %{"type" => "boolean"},
        "scheme" => %{"type" => "string"},
        "git_branch" => %{"type" => "string"},
        "git_commit_sha" => %{"type" => "string"},
        "ran_at" => %{"type" => "string"},
        "total_test_count" => %{"type" => "integer"},
        "failed_test_count" => %{"type" => "integer"},
        "flaky_test_count" => %{"type" => "integer"},
        "avg_test_duration" => %{"type" => "number", "description" => "Duration in milliseconds."},
        "result_bundle_url" => %{"type" => "string"},
        "shard_result_bundles" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "shard_index" => %{"type" => "integer"},
              "status" => %{"type" => "string"},
              "reported_at" => %{"type" => "string"},
              "result_bundle_url" => %{"type" => "string"}
            },
            "required" => ["shard_index", "status", "reported_at", "result_bundle_url"],
            "additionalProperties" => false
          }
        },
        "session_url" => %{"type" => ["string", "null"]},
        "dashboard_url" => %{"type" => "string"},
        "failures" => %{
          "type" => "array",
          "description" => "Up to 10 failing test cases, newest first, with their first failure.",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "test_case_run_id" => %{"type" => "string"},
              "module_name" => %{"type" => "string"},
              "suite_name" => %{"type" => ["string", "null"]},
              "name" => %{"type" => "string"},
              "is_flaky" => %{"type" => "boolean"},
              "message" => %{"type" => ["string", "null"]},
              "path" => %{"type" => ["string", "null"]},
              "line_number" => %{"type" => ["integer", "null"]}
            },
            "required" => [
              "test_case_run_id",
              "module_name",
              "suite_name",
              "name",
              "is_flaky",
              "message",
              "path",
              "line_number"
            ],
            "additionalProperties" => false
          }
        },
        "coverage" => Tuist.MCP.Tool.json_schema(Tuist.Tests.Coverage.Schemas.run_coverage()),
        "selective_testing" => Tuist.MCP.Tool.json_schema(Tuist.Tests.Selections.Schemas.test_run())
      },
      "required" => [
        "id",
        "status",
        "duration",
        "is_ci",
        "is_flaky",
        "scheme",
        "git_branch",
        "git_commit_sha",
        "ran_at",
        "total_test_count",
        "failed_test_count",
        "flaky_test_count",
        "avg_test_duration",
        "result_bundle_url",
        "shard_result_bundles",
        "session_url",
        "dashboard_url",
        "failures",
        "coverage",
        "selective_testing"
      ],
      "additionalProperties" => false
    }

  alias Tuist.CommandEvents
  alias Tuist.MCP.Authorization
  alias Tuist.MCP.Formatter
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Storage
  alias Tuist.Tests
  alias Tuist.Tests.Analytics
  alias Tuist.Tests.Coverage.Query, as: CoverageQuery
  alias Tuist.Tests.Selections.Query, as: SelectionQuery

  # Shorter than the hour `list_test_case_run_attachments` hands out: these URLs
  # ride along with metadata the caller may only have wanted the numbers from,
  # so they land in transcripts unasked-for and should stop working sooner.
  @artifact_url_expires_in 900

  @impl EMCP.Tool
  def description,
    do:
      "Get one test run's status, duration (ms), failed and flaky counts, coverage and selective testing strategy, baseline and counts. " <>
        "A null selective_testing means the summary is unavailable, not that selection was disabled. Flaky counts alone don't explain a failure. " <>
        "The .xcresult includes failure details, attachments and timings. For sharded runs result_bundle_url points to the first reporting shard; " <>
        "shard_result_bundles lists recorded reports with status, including retries. Session logs require a linked CLI command and access to write runs. " <>
        "Download URLs expire in 15 minutes and may return 404 for missing or pruned artifacts. " <>
        "failures lists up to 10 failing tests with their first failure. In clients that support MCP Apps, the result also renders as a summary card, " <>
        "so call it when the user asks how a run went or why it failed, and still explain the failures."

  def execute(conn, %{"test_run_id" => test_run_id}) do
    with {:ok, run, project} <-
           MCPTool.load_and_authorize(
             Tests.get_test(test_run_id),
             conn.assigns,
             :read,
             :test,
             "Test run not found: #{test_run_id}"
           ) do
      metrics = Analytics.get_test_run_metrics(run)

      {:ok,
       %{
         id: run.id,
         actor: Tuist.ReportActor.actor(run),
         status: to_string(run.status),
         duration: run.duration,
         is_ci: run.is_ci,
         is_flaky: run.is_flaky,
         scheme: run.scheme,
         git_branch: run.git_branch,
         git_commit_sha: run.git_commit_sha,
         ran_at: Formatter.iso8601(run.ran_at, naive: :utc),
         total_test_count: metrics.total_count,
         failed_test_count: metrics.failed_count,
         flaky_test_count: metrics.flaky_count,
         avg_test_duration: metrics.avg_duration,
         result_bundle_url: artifact_url(CommandEvents.get_result_bundle_key(run.id, project), project.account),
         shard_result_bundles: shard_result_bundles(run, project),
         session_url: session_url(conn.assigns, run, project),
         dashboard_url:
           Tuist.Environment.app_url(path: "/#{project.account.name}/#{project.name}/tests/test-runs/#{run.id}"),
         failures: failures(run, metrics.failed_count),
         coverage: CoverageQuery.test_run(run),
         selective_testing: SelectionQuery.test_run(run)
       }}
    end
  end

  # The same lookup as the dashboard's Failures tab, cut to what a card shows.
  defp failures(_run, 0), do: []

  defp failures(run, _failed_count) do
    {test_case_runs, _meta} =
      Tests.list_test_case_runs(
        %{
          filters: [
            %{field: :test_run_id, op: :==, value: run.id},
            %{field: :status, op: :==, value: "failure"}
          ],
          page: 1,
          page_size: 10,
          order_by: [:inserted_at],
          order_directions: [:desc]
        },
        test_run: run,
        preload: [:failures]
      )

    Enum.map(test_case_runs, fn test_case_run ->
      failure = List.first(test_case_run.failures || [])

      %{
        test_case_run_id: test_case_run.id,
        module_name: test_case_run.module_name,
        suite_name: blank_to_nil(test_case_run.suite_name),
        name: test_case_run.name,
        is_flaky: test_case_run.is_flaky,
        message: failure && blank_to_nil(failure.message),
        path: failure && blank_to_nil(failure.path),
        line_number: failure && failure.line_number
      }
    end)
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  # Each shard uploads its bundle under the ID it reported with, not the merged run's.
  defp shard_result_bundles(run, project) do
    run
    |> Tests.shard_reports()
    |> Enum.map(fn report ->
      %{
        shard_index: report.shard_index,
        status: report.status,
        reported_at: Formatter.iso8601(report.reported_at, naive: :utc),
        result_bundle_url:
          artifact_url(CommandEvents.get_result_bundle_key(report.source_test_run_id, project), project.account)
      }
    end)
  end

  # The CLI uploads the session archive under the ID of the command event that
  # ran the tests, not the test run's, the same lookup the dashboard makes.
  defp session_url(assigns, run, project) do
    with true <- Authorization.authorize_request(assigns, :read_session, project, :run),
         {:ok, command_event} <- CommandEvents.get_command_event_by_test_run_id(run.id, project_id: run.project_id) do
      artifact_url(CommandEvents.get_session_key(command_event.id, project), project.account)
    else
      _ -> nil
    end
  end

  # Signing is a local HMAC, so carrying the URLs costs the caller nothing over
  # the metrics they already asked for. Checking whether the object is really
  # there would cost a storage round trip on every call, which is why the
  # description says a missing artifact surfaces as a 404 on download instead.
  defp artifact_url(object_key, account) do
    Storage.generate_download_url(object_key, account,
      expires_in: @artifact_url_expires_in,
      content_disposition: ~s(attachment; filename="#{Path.basename(object_key)}")
    )
  end
end
