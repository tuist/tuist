defmodule Tuist.Tests.Coverage.Workers.ReportsBackfillWorkerTest do
  # Creates and drops ClickHouse's `coverage_runs`, which the ClickHouse
  # sandbox's transaction can't hold.
  use ExUnit.Case, async: false
  use Oban.Testing, repo: Tuist.Repo

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias Tuist.IngestRepo
  alias Tuist.Repo
  alias Tuist.TestImpactAnalysis.ClickHouseCopies
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Workers.CommitWorker
  alias Tuist.Tests.Coverage.Workers.ReportsBackfillWorker
  alias Tuist.Tests.CoverageReport
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures

  setup do
    repo = Sandbox.start_owner!(Repo, shared: true)
    ingest = Sandbox.start_owner!(IngestRepo, shared: true, sandbox: false)
    create_coverage_runs()

    on_exit(fn ->
      IngestRepo.query!("DROP TABLE IF EXISTS coverage_runs SYNC")
      Sandbox.stop_owner(ingest)
      Sandbox.stop_owner(repo)
    end)

    %{project: ProjectsFixtures.project_fixture()}
  end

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

  defp insert_totals(rows) do
    lines =
      Enum.map_join(rows, "\n", fn row ->
        row
        |> Map.update!(:inserted_at, &NaiveDateTime.to_string/1)
        |> Map.update!(:report_inserted_at, fn ats -> Enum.map(ats, &NaiveDateTime.to_string/1) end)
        |> JSON.encode!()
      end)

    IngestRepo.query!("INSERT INTO coverage_runs FORMAT JSONEachRow\n" <> lines)
  end

  defp ledger(test_run_id), do: Repo.one(from(r in CoverageReport, where: r.test_run_id == ^test_run_id))

  test "copies each run's newest totals and fills the run's fields, keeping coverage_runs", %{project: project} do
    copied = UUIDv7.generate()
    newer_in_ledger = UUIDv7.generate()
    ran_at = ~N[2026-12-01 09:58:00.000000]

    RunsFixtures.test_fixture(
      id: copied,
      project_id: project.id,
      git_commit_sha: "c1",
      git_branch: "feature",
      is_pull_request: true,
      pull_request_number: 12,
      git_dirty: true,
      ran_at: ran_at,
      test_modules: []
    )

    insert_totals([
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
             report_inserted_at: [~U[2026-12-01 10:00:00.123456Z], ~U[2026-12-01 10:05:00.654321Z]],
             git_branch: "feature",
             pull_request_number: 12,
             git_dirty: true
           } = ledger(copied)

    assert ledger(copied).ran_at == DateTime.from_naive!(ran_at, "Etc/UTC")

    # A run `test_runs` doesn't hold keeps the time its totals were recorded.
    assert %{covered_lines: 7, version: 3, git_branch: "", pull_request_number: 0, git_dirty: false} =
             ledger(newer_in_ledger)

    assert ledger(newer_in_ledger).ran_at == ~U[2026-12-01 10:00:00.000000Z]
    assert_enqueued(worker: ReportsBackfillWorker, args: %{pass: 2})

    # The first pass refolds nothing and keeps the table.
    refute_enqueued(worker: CommitWorker)
    assert ClickHouseCopies.exists?("coverage_runs")

    # A run the previous release published after the first pass, which a
    # commit folded meanwhile missed.
    late = UUIDv7.generate()
    insert_totals([totals(project, late, 1, %{git_commit_sha: "c2"})])

    assert :ok = perform_job(ReportsBackfillWorker, %{pass: 2})
    assert %{git_commit_sha: "c2"} = ledger(late)
    assert Repo.aggregate(from(r in CoverageReport, where: r.project_id == ^project.id), :count) == 3
    assert [%{args: %{"git_commit_sha" => "c2"}}] = all_enqueued(worker: CommitWorker)
    # A server rolled back to the previous release still writes and reads it.
    assert ClickHouseCopies.exists?("coverage_runs")
  end

  test "copies the totals a rolled-back server wrote over the ledger's older ones, skipping projects that are gone", %{
    project: project
  } do
    run = UUIDv7.generate()
    Coverage.record_reports([totals(project, run, 1, %{})])
    insert_totals([totals(project, run, 5, %{covered_lines: 2})])
    insert_totals([totals(%{id: -1}, UUIDv7.generate(), 1, %{})])

    assert :ok = perform_job(ReportsBackfillWorker, %{pass: 2})
    assert %{version: 5, covered_lines: 2} = ledger(run)
    assert Repo.aggregate(CoverageReport, :count) == 1
    assert ClickHouseCopies.exists?("coverage_runs")
  end

  # The table as the release before this one left it.
  defp create_coverage_runs do
    IngestRepo.query!("""
    CREATE TABLE IF NOT EXISTS coverage_runs (
      project_id Int64, test_run_id UUID, build_system LowCardinality(String) DEFAULT 'xcode',
      coverage_tool LowCardinality(String) DEFAULT '', coverage_tool_version LowCardinality(String) DEFAULT '',
      git_object_format LowCardinality(String) DEFAULT '', scheme String DEFAULT '', git_commit_sha String DEFAULT '',
      covered_lines UInt64, executable_lines UInt64, partial Bool DEFAULT false, version UInt64,
      inserted_at DateTime64(6) DEFAULT now(), files UInt32 DEFAULT 0, platform LowCardinality(String) DEFAULT '',
      report_shards Array(UInt32), report_inserted_at Array(DateTime64(6)), paths Array(String) DEFAULT []
    ) ENGINE = ReplacingMergeTree(version) ORDER BY (project_id, test_run_id)
    """)
  end
end
