defmodule Tuist.TestImpactAnalysis.DiffsBackfillTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.IngestRepo
  alias Tuist.TestImpactAnalysis.Diff
  alias Tuist.TestImpactAnalysis.DiffRecord
  alias Tuist.TestImpactAnalysis.DiffsBackfill
  alias Tuist.TestImpactAnalysis.Storage
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  test "copies the diffs only ClickHouse holds, keeping when they were inserted" do
    project = ProjectsFixtures.project_fixture()
    inserted_at = ~N[2026-12-01 10:00:00.000000]

    # Written by a server on the previous release: ClickHouse only.
    IngestRepo.insert_all(Diff, [
      %{
        project_id: project.id,
        commit_sha: "c2:run:overlay",
        baseline_sha: "c1",
        changed_files: [{"App/Cart.swift", "M", "b2", ["AppTests"]}, {"README.md", "D", "", []}],
        changed_files_count: 7_000,
        inserted_at: inserted_at
      }
    ])

    # Written by this release to both; PostgreSQL's copy is the newer one.
    :ok =
      Storage.put_diff(%{
        project_id: project.id,
        commit_sha: "c3",
        baseline_sha: "c1",
        changed_files: [%{path: "New.swift", status: "A", blob: "n1"}]
      })

    IngestRepo.insert_all(Diff, [
      %{
        project_id: project.id,
        commit_sha: "c3",
        baseline_sha: "c1",
        changed_files: [{"Old.swift", "A", "o1", []}],
        changed_files_count: 1,
        inserted_at: inserted_at
      }
    ])

    assert DiffsBackfill.run() >= 1

    assert {:ok, diff} = Storage.get_diff(project.id, "c2:run:overlay", "c1")
    assert diff.changed_files_count == 7_000

    assert diff.changed_files == [
             %{path: "App/Cart.swift", status: "M", blob: "b2", affected_modules: ["AppTests"]},
             %{path: "README.md", status: "D", blob: "", affected_modules: []}
           ]

    assert Tuist.Repo.get_by!(DiffRecord, project_id: project.id, commit_sha: "c2:run:overlay").inserted_at ==
             DateTime.from_naive!(inserted_at, "Etc/UTC")

    assert {:ok, %{changed_files: [%{path: "New.swift"}]}} = Storage.get_diff(project.id, "c3", "c1")

    # A second pass copies nothing again.
    before = Tuist.Repo.aggregate(DiffRecord, :count)
    DiffsBackfill.run()
    assert Tuist.Repo.aggregate(DiffRecord, :count) == before
  end
end
