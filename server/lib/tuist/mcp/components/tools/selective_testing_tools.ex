defmodule Tuist.MCP.Components.Tools.SelectiveTestingTools do
  @moduledoc """
  What the tools reading a test run's coverage-based selection share: their
  arguments and the run's loading. The reads and their shapes are the API's
  (`Tuist.Tests.Selections.Query`).
  """

  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Tests

  def properties do
    %{
      "test_run_id" => %{"type" => "string", "description" => "The ID of the test run, or a Tuist dashboard URL."},
      "page" => %{"type" => "integer", "description" => "Page number (default: 1)."},
      "page_size" => %{"type" => "integer", "description" => "Results per page (default: 20, max: 100)."}
    }
  end

  def with_test_run(conn, test_run_id, fun) do
    test_run_id = MCPTool.resource_id(test_run_id)

    with {:ok, test_run, project} <-
           MCPTool.load_and_authorize(
             Tests.get_test(test_run_id),
             conn.assigns,
             :read,
             :test,
             "Test run not found: #{test_run_id}"
           ) do
      fun.(test_run, project)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.ListSelectiveTestingTests do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "list_selective_testing_tests",
    title: "List Selective Testing Tests",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" =>
        Map.merge(Tuist.MCP.Components.Tools.SelectiveTestingTools.properties(), %{
          "decision" => %{
            "type" => "string",
            "enum" => ["selected", "skipped"],
            "description" => "Only the selected or only the skipped tests."
          },
          "reason" => %{
            "type" => "string",
            "description" =>
              "Only the tests with this reason, such as `impacted`, `test_file_changed`, `unaffected`, `module_skipped` or a fallback's reason such as `tracked_file_changed`."
          },
          "search" => %{"type" => "string", "description" => "Part of the module, suite or test name."}
        }),
      "required" => ["test_run_id"]
    },
    ui_resource_uri: Tuist.MCP.Components.Resources.SelectiveTestingApp.uri(),
    output_schema:
      Tuist.MCP.Tool.pagination_metadata_schema()
      |> Tuist.Tests.Selections.Schemas.tests()
      |> Tuist.MCP.Tool.json_schema()
      |> put_in(["properties", "summary"], %{
        "type" => ["object", "null"],
        "description" =>
          "What the run's coverage selection adds up to, as the dashboard's Selective Testing tab shows it; null without one.",
        "properties" => %{
          "requested" => %{"type" => "integer", "description" => "The tests in scope."},
          "selected" => %{"type" => "integer", "description" => "The tests in scope the run executed."},
          "skipped" => %{"type" => "integer", "description" => "The tests the selection skipped."},
          "skip_rate" => %{"type" => "number", "description" => "The skipped share of the tests in scope, in percent."},
          "skipped_modules" => %{"type" => "integer"},
          "modules" => %{"type" => "integer"},
          "skipped_duration_ms" => %{
            "type" => "integer",
            "description" => "The skipped tests' duration in the baseline: the time the selection saved, estimated."
          },
          "fallback_reason" => %{
            "type" => ["string", "null"],
            "description" =>
              "Why coverage couldn't decide and every test ran, such as `tracked_file_changed`; null when it decided."
          },
          "baseline_sha" => %{"type" => ["string", "null"]},
          "dashboard_url" => %{"type" => "string", "description" => "The test run's Selective Testing tab."}
        },
        "additionalProperties" => false
      })

  alias Tuist.MCP.Components.Tools.SelectiveTestingTools
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Tests.Selections
  alias Tuist.Tests.Selections.Query

  @impl EMCP.Tool
  def description,
    do:
      "Explain why coverage-based selection selected or skipped each test, including fallback reasons, matching files, shards and outcomes, " <>
        "with the run's totals: selected, skipped, skip rate and estimated time saved. Empty without coverage-based selection; " <>
        "Xcode module hashes are separate. Hosts that support MCP Apps show the result as a card, so call it when the user " <>
        "asks why tests ran or were skipped, and still answer in words."

  def execute(conn, %{"test_run_id" => test_run_id} = args) do
    SelectiveTestingTools.with_test_run(conn, test_run_id, fn test_run, project ->
      with {:ok, result} <-
             Query.tests(test_run,
               decision: Map.get(args, "decision"),
               reason: Map.get(args, "reason"),
               search: Map.get(args, "search"),
               page: MCPTool.page(args),
               page_size: MCPTool.page_size(args)
             ) do
        {:ok, Map.put(result, :summary, summary(project, test_run))}
      end
    end)
  end

  defp summary(project, test_run) do
    case Selections.run_for_test_run(project.id, test_run) do
      {:ok, run} ->
        summary = Selections.run_summary(run, test_run.id)

        %{
          requested: summary.requested,
          selected: summary.selected,
          skipped: summary.skipped,
          skip_rate: summary.skip_rate,
          skipped_modules: summary.skipped_modules,
          modules: summary.modules,
          skipped_duration_ms: summary.skipped_duration,
          fallback_reason: if(Selections.fallback?(run), do: run.reason),
          baseline_sha: if(Selections.has_baseline?(run), do: run.baseline_sha),
          dashboard_url:
            Tuist.Environment.app_url(
              path: "/#{project.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=test-optimizations"
            )
        }

      _ ->
        nil
    end
  end
end

defmodule Tuist.MCP.Components.Tools.ListSelectiveTestingChangedFiles do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "list_selective_testing_changed_files",
    title: "List Selective Testing Changed Files",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" =>
        Map.put(Tuist.MCP.Components.Tools.SelectiveTestingTools.properties(), "search", %{
          "type" => "string",
          "description" => "Part of the file's path."
        }),
      "required" => ["test_run_id"]
    },
    output_schema:
      Tuist.MCP.Tool.json_schema(
        Tuist.Tests.Selections.Schemas.changed_files(Tuist.MCP.Tool.pagination_metadata_schema())
      )

  alias Tuist.MCP.Components.Tools.SelectiveTestingTools
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Tests.Selections.Query

  @impl EMCP.Tool
  def description,
    do:
      "Rank changed files since the coverage baseline by tests selected. Flags uncommitted changes and files that trigger fallback. An absent baseline or expired diff also returns an empty list."

  def execute(conn, %{"test_run_id" => test_run_id} = args) do
    SelectiveTestingTools.with_test_run(conn, test_run_id, fn test_run, project ->
      Query.changed_files(project, test_run,
        search: Map.get(args, "search"),
        page: MCPTool.page(args),
        page_size: MCPTool.page_size(args)
      )
    end)
  end
end
