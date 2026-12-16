defmodule Tuist.Tests.Coverage.Workers.ReportsBackfillWorker do
  @moduledoc """
  Brings every run's published totals into the PostgreSQL ledger,
  `coverage_reports` (`Tuist.Tests.Coverage.record_reports/1`), from
  ClickHouse's `coverage_runs`, which held them before the ledger and an
  analytics copy after it, and which nothing reads any more. Queued by the PostgreSQL migration of the release
  that stopped writing `coverage_runs` (and, on a server upgraded from before
  the ledger, by the migration that created it), it runs a second pass an
  hour later for what servers still on the previous release published
  meanwhile. Each pass:

  1. Copies each run's newest totals in `coverage_runs` (`argMax(…,
     version)`) as they are, pins included, so a run whose totals pin
     nothing reads no rows, as it did. The ledger keeps whichever row ranks
     higher, so a run a report recorded meanwhile keeps its own, and a pass
     that failed halfway or ran twice copies nothing twice. Runs of projects
     that no longer exist are skipped.
  2. Fills the run's own fields the runs lists read (`ran_at`, `git_branch`,
     `pull_request_number`, `git_dirty`) from `test_runs` for the ledger
     rows without them: those written before the columns, copied in step 1,
     or recorded by a server of the previous release. A run `test_runs` no
     longer holds keeps the time its totals were recorded.

  A commit folded between the passes on a server reading the ledger missed
  the runs the previous release published meanwhile, so the second pass
  folds again the commits of the runs it adds. Neither pass drops
  `coverage_runs`: a server rolled back to the previous release still writes
  and reads it, so a later release drops it, copying first.
  """
  # Its own queue, which servers still on the release before it don't run,
  # so they never claim a job whose worker they lack. A server upgraded from
  # before the ledger also has its first pass queued on
  # `coverage_reports_backfill` by that release's migration.
  use Oban.Worker, queue: :coverage_ledger_runs, max_attempts: 20

  import Ecto.Query

  alias Tuist.IngestRepo
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.TestImpactAnalysis.ClickHouseCopies
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Commits
  alias Tuist.Tests.CoverageReport

  require Logger

  @rows_per_insert 1_000
  @second_pass_delay_seconds 3600
  @last_pass 2
  # A page of one project's runs at a time: one thread and a modest ceiling
  # are enough.
  @settings [max_threads: 1, max_block_size: 65_536, max_memory_usage: 256 * 1024 * 1024]
  @copied_fields ~w(build_system coverage_tool coverage_tool_version git_object_format scheme platform paths
                    git_commit_sha covered_lines executable_lines partial files inserted_at report_shards
                    report_inserted_at)a
  # How long before its totals were recorded a run is looked for in
  # `test_runs`: a run's coverage is published minutes after it ran.
  @ran_before_recorded_days 7

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    pass = Map.get(args, "pass", 1)
    copied = if ClickHouseCopies.exists?("coverage_runs"), do: copy_all(pass), else: 0
    filled = fill_run_fields()

    Logger.info("Coverage reports: copied the totals of #{copied} runs into the ledger and filled #{filled} runs")

    if pass < @last_pass do
      %{pass: pass + 1} |> new(schedule_in: @second_pass_delay_seconds) |> Oban.insert!()
    end

    :ok
  end

  defp copy_all(pass) do
    Enum.reduce(project_ids(), 0, &(&2 + copy(&1, pass)))
  end

  defp project_ids do
    in_clickhouse =
      "SELECT DISTINCT project_id FROM coverage_runs"
      |> IngestRepo.query!([], settings: @settings, timeout: 120_000)
      |> Map.fetch!(:rows)
      |> List.flatten()

    Repo.all(from(p in Project, where: p.id in ^in_clickhouse, select: p.id, order_by: p.id))
  end

  # The project's run ids first, then their totals a page at a time, so each
  # page groups only its own runs whatever the project holds.
  defp copy(project_id, pass) do
    %{rows: ids} =
      IngestRepo.query!(
        "SELECT DISTINCT toString(test_run_id) FROM coverage_runs WHERE project_id = {project_id:Int64}",
        %{project_id: project_id},
        settings: @settings,
        timeout: 120_000
      )

    ids
    |> List.flatten()
    |> Enum.chunk_every(@rows_per_insert)
    |> Enum.reduce(0, fn page, copied -> copied + record(project_id, totals(project_id, page), pass) end)
  end

  defp totals(project_id, run_ids) do
    sql = """
    SELECT toString(test_run_id), max(version), #{Enum.map_join(@copied_fields, ", ", &"argMax(#{&1}, version)")}
    FROM coverage_runs
    WHERE project_id = {project_id:Int64} AND test_run_id IN {run_ids:Array(UUID)}
    GROUP BY test_run_id
    """

    %{rows: rows} =
      IngestRepo.query!(sql, %{project_id: project_id, run_ids: run_ids}, settings: @settings, timeout: 120_000)

    Enum.map(rows, fn [test_run_id, version | values] ->
      @copied_fields
      |> Enum.zip(values)
      |> Map.new()
      |> Map.merge(%{project_id: project_id, test_run_id: test_run_id, version: version})
    end)
  end

  # Records the page and returns how many rows it wrote. From the second
  # pass on, the commits of runs the ledger didn't hold fold again.
  defp record(project_id, runs, pass) do
    if pass > 1 do
      before = Coverage.reports(project_id, Enum.map(runs, & &1.test_run_id))

      runs
      |> Enum.reject(&Map.has_key?(before, &1.test_run_id))
      |> Enum.map(& &1.git_commit_sha)
      |> Enum.uniq()
      |> Enum.each(&Commits.enqueue_recompute(project_id, &1))
    end

    Coverage.record_reports(runs)
  end

  defp fill_run_fields do
    from(r in CoverageReport, where: is_nil(r.ran_at), distinct: true, select: r.project_id)
    |> Repo.all()
    |> Enum.reduce(0, &(&2 + fill_run_fields(&1)))
  end

  defp fill_run_fields(project_id) do
    from(r in CoverageReport,
      where: r.project_id == ^project_id and is_nil(r.ran_at),
      select: {r.test_run_id, r.inserted_at}
    )
    |> Repo.all()
    |> Enum.chunk_every(@rows_per_insert)
    |> Enum.reduce(0, fn page, total -> total + fill_page(project_id, page) end)
  end

  defp fill_page(project_id, page) do
    since = page |> Enum.map(&elem(&1, 1)) |> Enum.min(DateTime) |> DateTime.add(-@ran_before_recorded_days, :day)

    %{rows: rows} =
      IngestRepo.query!(
        """
        SELECT toString(id), min(ran_at), argMax(git_dirty, inserted_at), any(git_branch),
               argMax(pull_request_number, inserted_at)
        FROM test_runs
        WHERE project_id = {project_id:Int64} AND id IN {ids:Array(UUID)} AND ran_at >= {since:DateTime64(6)}
        GROUP BY id
        """,
        %{project_id: project_id, ids: Enum.map(page, &elem(&1, 0)), since: DateTime.to_naive(since)},
        settings: @settings,
        timeout: 120_000
      )

    found = Map.new(rows, fn [id | fields] -> {id, fields} end)

    {ids, ran_ats, dirty, branches, numbers} =
      Enum.reduce(Enum.reverse(page), {[], [], [], [], []}, fn {id, recorded_at},
                                                               {ids, ran_ats, dirty, branches, numbers} ->
        [ran_at, git_dirty, git_branch, number] = Map.get(found, id, [nil, false, "", 0])
        ran_at = if ran_at, do: DateTime.from_naive!(ran_at, "Etc/UTC"), else: recorded_at

        {[Ecto.UUID.dump!(id) | ids], [ran_at | ran_ats], [git_dirty | dirty], [git_branch | branches],
         [number | numbers]}
      end)

    %{num_rows: count} =
      Repo.query!(
        """
        UPDATE coverage_reports AS r
        SET ran_at = v.ran_at, git_dirty = v.git_dirty, git_branch = v.git_branch, pull_request_number = v.number
        FROM unnest($2::uuid[], $3::timestamptz[], $4::boolean[], $5::text[], $6::integer[])
          AS v(test_run_id, ran_at, git_dirty, git_branch, number)
        WHERE r.project_id = $1 AND r.test_run_id = v.test_run_id AND r.ran_at IS NULL
        """,
        [project_id, ids, ran_ats, dirty, branches, numbers]
      )

    count
  end
end
