defmodule Tuist.Tests.Coverage.Workers.TotalsWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: false

  import Ecto.Query

  alias Tuist.ClickHouse.Insert
  alias Tuist.ClickHouse.Inserts
  alias Tuist.ClickHouseRepo
  alias Tuist.IngestRepo
  alias Tuist.Repo
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Evidence
  alias Tuist.Tests.Coverage.Receipts
  alias Tuist.Tests.Coverage.Workers.CommitWorker
  alias Tuist.Tests.Coverage.Workers.TotalsWorker
  alias Tuist.Tests.CoverageRun
  alias Tuist.Tests.CoverageRunFile
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CoverageFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: user.account.id)
    %{account: user.account, project: project}
  end

  test "publishes a run's totals at once when every replica holds its rows", %{account: account, project: project} do
    run =
      CoverageFixtures.run_with_coverage(project, account, [CoverageFixtures.file("Sources/A.swift", [1, 0])], %{
        recompute: false,
        coverage_evidence: %{
          paths: ["Sources/A.swift"],
          scopes: [%{kind: "test", module: "App", suite: "", name: "testA()", files: [0]}]
        }
      })

    assert [%{covered_lines: 1, executable_lines: 2}] = totals(run.id)
    assert %{"coverage_files" => _, "coverage_run_files" => _} = Receipts.report_tables(project.id, run.id, 0)
    refute Repo.exists?(from(i in Insert, where: i.key == ^Coverage.report_key(run.id, 0)))
    refute_enqueued(worker: TotalsWorker)
  end

  test "holds the totals back until the replica holds the evidence the shard stored", %{project: project} do
    {_key, run} = run_row(project)
    Receipts.put_report(project.id, run.test_run_id, 0, "coverage_files", ~N[2026-11-24 10:00:00.000001])

    TotalsWorker.publish(run, 0, NaiveDateTime.utc_now(), 0)

    assert totals(run.test_run_id) == []
    [job] = all_enqueued(worker: TotalsWorker)
    assert perform_job(TotalsWorker, job.args) == {:snooze, 5}
    refute ledger(run.test_run_id)

    Evidence.record(%{id: run.test_run_id, project_id: project.id, git_commit_sha: "c1"}, %{
      paths: ["Sources/A.swift"],
      scopes: [%{kind: "test", module: "App", suite: "", name: "testA()", files: [0]}]
    })

    assert perform_job(TotalsWorker, job.args) == :ok
    assert [%{version: 7}] = totals(run.test_run_id)
    assert %{version: 7, covered_lines: 1, executable_lines: 2} = ledger(run.test_run_id)
    assert_enqueued(worker: CommitWorker, args: %{project_id: project.id, git_commit_sha: "c1"})
  end

  test "holds the totals back until the replica holds every shard report they pin", %{project: project} do
    {_key, run} = run_row(project)
    other_shard_at = ~N[2026-11-24 10:00:00.000001]
    run = %{run | report_shards: [1], report_inserted_at: [other_shard_at]}

    TotalsWorker.publish(run, 0, NaiveDateTime.utc_now(), 0)

    assert totals(run.test_run_id) == []
    [job] = all_enqueued(worker: TotalsWorker)
    assert perform_job(TotalsWorker, job.args) == {:snooze, 5}

    insert_report_row(project, run.test_run_id, 1, other_shard_at, executable_lines: 2)

    assert perform_job(TotalsWorker, job.args) == :ok
    assert [%{report_shards: [1], report_inserted_at: [^other_shard_at]}] = totals(run.test_run_id)
  end

  test "snoozes when the replicas don't confirm the totals' quorum in time, then publishes", %{project: project} do
    {_key, run} = run_row(project)
    Receipts.put_report(project.id, run.test_run_id, 0, "coverage_files", ~N[2026-11-24 10:00:00.000001])
    TotalsWorker.publish(run, 0, NaiveDateTime.utc_now(), 0)
    [job] = all_enqueued(worker: TotalsWorker)

    Evidence.record(%{id: run.test_run_id, project_id: project.id, git_commit_sha: "c1"}, %{
      paths: ["Sources/A.swift"],
      scopes: [%{kind: "test", module: "App", suite: "", name: "testA()", files: [0]}]
    })

    # The replica that took the row keeps it; the others didn't confirm it.
    Mimic.stub(IngestRepo, :insert_all, &Mimic.call_original(IngestRepo, :insert_all, [&1, &2, &3]))

    Mimic.expect(IngestRepo, :insert_all, fn CoverageRun, rows, opts ->
      Mimic.call_original(IngestRepo, :insert_all, [CoverageRun, rows, opts])

      raise Ch.Error,
        code: 319,
        message: "Unknown quorum status. Reason: Timeout while waiting for quorum. (UNKNOWN_STATUS_OF_INSERT)"
    end)

    assert perform_job(TotalsWorker, job.args) == {:snooze, 5}
    refute ledger(run.test_run_id)
    refute_enqueued(worker: CommitWorker, args: %{project_id: project.id, git_commit_sha: "c1"})

    assert perform_job(TotalsWorker, job.args) == :ok
    assert ledger(run.test_run_id)
    assert_enqueued(worker: CommitWorker, args: %{project_id: project.id, git_commit_sha: "c1"})
  end

  test "publishes nothing for a report a newer report of the same shard replaced", %{project: project} do
    {_key, run} = run_row(project)
    reported_at = NaiveDateTime.utc_now()
    Receipts.put_report(project.id, run.test_run_id, 0, "coverage_files", ~N[2026-11-24 10:00:00.000001])
    TotalsWorker.publish(run, 0, reported_at, 0)
    [job] = all_enqueued(worker: TotalsWorker)

    Receipts.put_report(project.id, run.test_run_id, 0, "coverage_run_files", NaiveDateTime.add(reported_at, 1))

    assert perform_job(TotalsWorker, job.args) == :ok
    assert totals(run.test_run_id) == []
  end

  test "publishes the totals anyway once it waited ten minutes", %{project: project} do
    {_key, run} = run_row(project)
    Receipts.put_report(project.id, run.test_run_id, 0, "coverage_files", ~N[2026-11-24 10:00:00.000001])
    TotalsWorker.publish(run, 0, NaiveDateTime.utc_now(), 0)
    [job] = all_enqueued(worker: TotalsWorker)

    assert TotalsWorker.perform(%{job | inserted_at: DateTime.add(DateTime.utc_now(), -11, :minute)}) == :ok
    assert [_] = totals(run.test_run_id)
  end

  # A report a server of the release before receipts wrote recorded its rows
  # in `clickhouse_inserts` only; a job this release runs still waits for them.
  test "waits for a report the previous release recorded in clickhouse_inserts, and marks it synced", %{
    project: project
  } do
    {key, run} = run_row(project)
    Inserts.record("coverage_files", key, project.id, ~N[2026-11-24 10:00:00.000001])

    TotalsWorker.publish(run, 0, NaiveDateTime.utc_now(), 0)
    [job] = all_enqueued(worker: TotalsWorker)
    assert perform_job(TotalsWorker, job.args) == {:snooze, 5}

    insert_evidence(project, run.test_run_id, ~N[2026-11-24 10:00:00.000001])
    assert perform_job(TotalsWorker, job.args) == :ok
    assert ledger(run.test_run_id)
    assert Repo.one(from(i in Insert, where: i.key == ^key, select: i.synced_at))
  end

  # While both releases run, the request storing the evidence and the job
  # publishing the run files can land on servers of different releases.
  test "waits for evidence the previous release recorded when this release recorded the run files", %{
    project: project
  } do
    {key, run} = run_row(project)
    reported_at = NaiveDateTime.utc_now()
    Inserts.record("coverage_files", key, project.id, ~N[2026-11-24 10:00:00.000001])
    Receipts.put_report(project.id, run.test_run_id, 0, "coverage_run_files", reported_at)

    TotalsWorker.publish(run, 0, reported_at, 0)
    [job] = all_enqueued(worker: TotalsWorker)
    assert perform_job(TotalsWorker, job.args) == {:snooze, 5}

    insert_evidence(project, run.test_run_id, ~N[2026-11-24 10:00:00.000001])
    assert perform_job(TotalsWorker, job.args) == :ok
    assert ledger(run.test_run_id)
  end

  test "readers take the report the totals pin, not a newer one the totals don't cover yet", %{
    account: account,
    project: project
  } do
    run = CoverageFixtures.run_with_coverage(project, account, [CoverageFixtures.file("Sources/A.swift", [1, 0])])
    assert [%{report_shards: [0], report_inserted_at: [pinned]}] = totals(run.id)

    # A retried shard's rows, on this replica before its totals are written.
    insert_report_row(project, run.id, 0, NaiveDateTime.add(pinned, 1), executable_lines: 9)

    assert [%{executable_lines: 2}] = Coverage.merged_files(project.id, run.id)
  end

  test "raw queries pick the reports report_files_for_runs reads: the pinned ones only", %{
    account: account,
    project: project
  } do
    run = CoverageFixtures.run_with_coverage(project, account, [CoverageFixtures.file("Sources/A.swift", [1, 0])])
    [%{report_inserted_at: [pinned]}] = totals(run.id)
    # A retried shard 0 and a shard 1 the totals don't cover yet.
    insert_report_row(project, run.id, 0, NaiveDateTime.add(pinned, 1), executable_lines: 9)
    insert_report_row(project, run.id, 1, NaiveDateTime.add(pinned, 1), executable_lines: 9)

    # Totals that pin nothing: no report of the run is read.
    unpinned_run_id = UUIDv7.generate()
    {_key, row} = run_row(project)
    CoverageFixtures.coverage_runs([%{row | test_run_id: unpinned_run_id}])
    insert_report_row(project, unpinned_run_id, 0, ~N[2026-11-24 10:00:01.000000], executable_lines: 9)

    run_ids = [run.id, unpinned_run_id]

    %{rows: raw} =
      IngestRepo.query!(
        """
        SELECT DISTINCT toString(test_run_id), shard_index, inserted_at FROM coverage_run_files
        WHERE project_id = {project_id:Int64} AND test_run_id IN {run_ids:Array(UUID)}
          AND #{Coverage.pinned_reports_sql("run_pins")}
        """,
        %{project_id: project.id, run_ids: run_ids, run_pins: Coverage.report_pins(project.id, run_ids)}
      )

    read =
      ClickHouseRepo.all(
        from(f in Coverage.report_files_for_runs(project.id, run_ids, lines: false),
          distinct: true,
          select: [f.test_run_id, f.shard_index, f.inserted_at]
        )
      )

    assert raw == [[run.id, 0, pinned]]
    assert read == raw
  end

  # A test's evidence row for the shard, as a report of the previous release stored it.
  defp insert_evidence(project, test_run_id, inserted_at) do
    IngestRepo.insert_all(Tuist.Tests.CoverageFile, [
      %{
        project_id: project.id,
        test_run_id: test_run_id,
        shard_index: 0,
        scope_kind: "test",
        scope_id: "App\x1Ftest",
        path: "Sources/A.swift",
        git_blob_id: "",
        targets: [],
        covered_lines: 0,
        executable_lines: 0,
        line_numbers: [],
        execution_counts: [],
        branch_line_numbers: [],
        branch_covered: [],
        branch_total: [],
        function_names: [],
        function_line_numbers: [],
        function_execution_counts: [],
        function_covered_lines: [],
        function_executable_lines: [],
        inserted_at: inserted_at
      }
    ])
  end

  defp insert_report_row(project, test_run_id, shard_index, inserted_at, executable_lines: executable_lines) do
    IngestRepo.insert_all(CoverageRunFile, [
      %{
        project_id: project.id,
        test_run_id: test_run_id,
        shard_index: shard_index,
        path: "Sources/A.swift",
        layout_id: 0,
        build_system: "xcode",
        partial: false,
        in_repository: true,
        is_test: false,
        targets: ["App"],
        git_commit_sha: "c1",
        covered_lines: 0,
        executable_lines: executable_lines,
        execution_counts: [],
        function_execution_counts: [],
        function_covered_lines: [],
        inserted_at: inserted_at
      }
    ])
  end

  defp run_row(project) do
    test_run_id = UUIDv7.generate()

    run = %{
      project_id: project.id,
      test_run_id: test_run_id,
      build_system: "xcode",
      coverage_tool: "llvm-cov",
      coverage_tool_version: "",
      git_object_format: "sha1",
      scheme: "App",
      platform: "ios",
      git_commit_sha: "c1",
      covered_lines: 1,
      executable_lines: 2,
      files: 1,
      partial: false,
      version: 7,
      inserted_at: NaiveDateTime.utc_now(),
      report_shards: [],
      report_inserted_at: []
    }

    {Coverage.report_key(test_run_id, 0), run}
  end

  defp totals(test_run_id), do: ClickHouseRepo.all(from(c in CoverageRun, where: c.test_run_id == ^test_run_id))

  defp ledger(test_run_id), do: Repo.one(from(r in Tuist.Tests.CoverageReport, where: r.test_run_id == ^test_run_id))
end
