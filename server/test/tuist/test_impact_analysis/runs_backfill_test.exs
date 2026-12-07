defmodule Tuist.TestImpactAnalysis.RunsBackfillTest do
  use TuistTestSupport.Cases.DataCase, async: false

  import Ecto.Query

  alias Tuist.IngestRepo
  alias Tuist.Repo
  alias Tuist.TestImpactAnalysis.Decision
  alias Tuist.TestImpactAnalysis.RunRecord
  alias Tuist.TestImpactAnalysis.RunsBackfill
  alias Tuist.TestImpactAnalysis.Storage
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.TestSelectionFixtures

  setup do
    %{project: ProjectsFixtures.project_fixture()}
  end

  test "copies the runs only ClickHouse holds, with a decision only when ClickHouse holds it whole", %{
    project: project
  } do
    complete = decided_run(project, "Search", ["test_load()", "test_gone()"], ["test_refresh()"])
    partial = decided_run(project, "Billing", ["test_total()", "test_tax()"], ["test_reset()"])

    dirty =
      TestSelectionFixtures.run_fixture(
        project_id: project.id,
        outcome: "fallback",
        baseline_sha: nil,
        dirty: true,
        dirty_files: [%{path: "App/Cart.swift", status: "M", blob: "b2"}],
        tracked_files: ["Package.resolved"]
      )

    {:ok, complete_stored} = RunRecord |> Repo.get!(complete.id) |> decode()
    complete_decision = Repo.get!(RunRecord, complete.id).decision

    # What a server on the previous release wrote: the run and its selected
    # tests in ClickHouse only; one of the partial run's selected tests never
    # reached it.
    write_to_clickhouse(complete, complete_stored)
    {:ok, partial_stored} = RunRecord |> Repo.get!(partial.id) |> decode()
    write_to_clickhouse(partial, partial_stored |> Enum.drop(1) |> Map.new())
    write_to_clickhouse(dirty, %{})

    Repo.delete_all(from(r in RunRecord, where: r.id in ^[complete.id, partial.id, dirty.id]))

    assert RunsBackfill.run(project.id) == 3

    assert Repo.get!(RunRecord, complete.id).decision == complete_decision
    assert {:ok, %{selected_count: 2}} = Storage.get_run(project.id, complete.id)

    assert %{decision: nil, universe_count: 0} = Repo.get!(RunRecord, partial.id)
    assert {:ok, %{selected_count: 2, outcome: "selected"}} = Storage.get_run(project.id, partial.id)

    assert Storage.dirty_files(project.id, dirty.id) == [%{path: "App/Cart.swift", status: "M", blob: "b2"}]
    assert Storage.tracked_files(project.id, [dirty.id]) == {["Package.resolved"], []}

    # A second pass copies nothing.
    assert RunsBackfill.run(project.id) == 0
  end

  test "leaves the runs PostgreSQL already holds alone", %{project: project} do
    run = TestSelectionFixtures.run_fixture(project_id: project.id, outcome: "fallback", tracked_files: ["Podfile.lock"])
    write_to_clickhouse(%{run | tracked_files: ["Package.resolved"]}, %{})

    assert RunsBackfill.run(project.id) == 0
    assert Storage.tracked_files(project.id, [run.id]) == {["Podfile.lock"], []}
  end

  defp decided_run(project, module, selected, skipped) do
    TestSelectionFixtures.run_fixture(
      project_id: project.id,
      baseline_sha: "base-#{module}",
      selected:
        Enum.map(selected, &%{module_name: "#{module}Tests", suite_name: "#{module}Suite", name: &1, reason: "impacted"}),
      skipped: Enum.map(skipped, &%{module_name: "#{module}Tests", suite_name: "#{module}Suite", name: &1})
    )
  end

  defp decode(record) do
    run = Storage.to_run(record)
    Decision.decode(run, Decision.universe_ids(run.project_id, run.baseline_run_ids, run.requested_modules))
  end

  defp write_to_clickhouse(run, stored) do
    dirty_files = Storage.dirty_files(run.project_id, run.id)

    {:ok, _} =
      IngestRepo.insert(%{
        run
        | rule_trace: Enum.map(run.rule_trace, &{&1.rule, &1.selected, &1.skipped, &1.verdict}),
          dirty_files: Enum.map(dirty_files, &{&1.path, &1.status, &1.blob}),
          dirty_head_blobs: Enum.map(dirty_files, fn _ -> "" end)
      })

    if stored != %{} do
      IngestRepo.query!(
        """
        INSERT INTO test_impact_run_selected
          (project_id, test_impact_run_id, test_case_id, module_name, suite_name, reason, matched_path, inserted_at)
        SELECT {project_id:Int64}, {run_id:UUID}, toUUID(t.1), '', '', t.2, t.3, now64(6)
        FROM (SELECT arrayJoin({tests:Array(Tuple(String, String, String))}) AS t)
        """,
        %{
          project_id: run.project_id,
          run_id: run.id,
          tests: Enum.map(stored, fn {id, {reason, path}} -> {id, to_string(reason), path || ""} end)
        }
      )
    end
  end
end
