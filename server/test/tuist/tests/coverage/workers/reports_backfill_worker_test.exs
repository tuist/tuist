defmodule Tuist.Tests.Coverage.Workers.ReportsBackfillWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: false

  import Ecto.Query

  alias Tuist.IngestRepo
  alias Tuist.Repo
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Workers.CommitWorker
  alias Tuist.Tests.Coverage.Workers.ReportsBackfillWorker
  alias Tuist.Tests.CoverageReport
  alias Tuist.Tests.CoverageRun
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  defp totals(project, test_run_id, version, attrs) do
    Map.merge(
      %{
        project_id: project.id,
        test_run_id: test_run_id,
        build_system: "xcode",
        coverage_tool: "llvm-cov",
        coverage_tool_version: "",
        git_object_format: "sha1",
        scheme: "App",
        platform: "ios",
        paths: [],
        git_commit_sha: "c1",
        covered_lines: 1,
        executable_lines: 2,
        files: 1,
        partial: true,
        version: version,
        inserted_at: ~N[2026-12-01 10:00:00.000000],
        report_shards: [0],
        report_inserted_at: [~N[2026-12-01 10:00:00.123456]]
      },
      attrs
    )
  end

  defp ledger(test_run_id), do: Repo.one(from(r in CoverageReport, where: r.test_run_id == ^test_run_id))

  test "copies each run's newest totals, keeping the ledger rows that rank higher" do
    project = ProjectsFixtures.project_fixture()
    copied = UUIDv7.generate()
    newer_in_ledger = UUIDv7.generate()

    IngestRepo.insert_all(CoverageRun, [
      totals(project, copied, 1, %{}),
      # The second shard's report, the most complete totals of the run.
      totals(project, copied, 2, %{
        covered_lines: 5,
        executable_lines: 9,
        partial: false,
        report_shards: [0, 1],
        report_inserted_at: [~N[2026-12-01 10:00:00.123456], ~N[2026-12-01 10:05:00.654321]]
      }),
      totals(project, newer_in_ledger, 1, %{covered_lines: 1})
    ])

    # A report a server on the new release recorded meanwhile.
    Coverage.record_reports([totals(project, newer_in_ledger, 3, %{covered_lines: 7})])

    assert :ok = perform_job(ReportsBackfillWorker, %{pass: 1})

    assert %{
             covered_lines: 5,
             executable_lines: 9,
             partial: false,
             version: 2,
             report_shards: [0, 1],
             report_inserted_at: [~U[2026-12-01 10:00:00.123456Z], ~U[2026-12-01 10:05:00.654321Z]]
           } = ledger(copied)

    assert %{covered_lines: 7, version: 3} = ledger(newer_in_ledger)
    assert_enqueued(worker: ReportsBackfillWorker, args: %{pass: 2})

    # The first pass refolds nothing: the previous release folded those runs.
    refute_enqueued(worker: CommitWorker)

    # A run the previous release published after the first pass, which a
    # commit folded meanwhile missed.
    late = UUIDv7.generate()
    IngestRepo.insert_all(CoverageRun, [totals(project, late, 1, %{git_commit_sha: "c2"})])

    assert :ok = perform_job(ReportsBackfillWorker, %{pass: 2})
    assert %{git_commit_sha: "c2"} = ledger(late)
    assert Repo.aggregate(from(r in CoverageReport, where: r.project_id == ^project.id), :count) == 3
    assert [%{args: %{"git_commit_sha" => "c2"}}] = all_enqueued(worker: CommitWorker)
  end
end
