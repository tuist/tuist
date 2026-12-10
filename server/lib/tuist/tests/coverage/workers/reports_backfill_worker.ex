defmodule Tuist.Tests.Coverage.Workers.ReportsBackfillWorker do
  @moduledoc """
  Copies the run totals published to ClickHouse's `coverage_runs` into the
  PostgreSQL ledger, `coverage_reports` (`Tuist.Tests.Coverage.record_reports/1`),
  so readers can find every run's coverage there. Queued once by the
  PostgreSQL migration of the release that writes the ledger, it runs a
  second pass an hour later for the totals servers still on the previous
  release published meanwhile.

  Each run's newest totals (`argMax(…, version)`) are copied as they are,
  pins included, so a run whose totals pin nothing reads no rows, as it did.
  The ledger keeps whichever row ranks higher, so a run a report recorded
  meanwhile keeps its own, and a pass that failed halfway or ran twice
  copies nothing twice. Runs of projects that no longer exist are skipped.

  A commit folded between the passes on a server reading the ledger missed
  the runs the previous release published meanwhile, so the second pass
  folds again the commits of the runs it adds.
  """
  # Its own queue, which servers still on the release before it don't run,
  # so they never claim a job they have no worker for.
  use Oban.Worker, queue: :coverage_reports_backfill, max_attempts: 20

  import Ecto.Query

  alias Tuist.IngestRepo
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Commits
  alias Tuist.Tests.CoverageRun

  require Logger

  @rows_per_insert 1_000
  @second_pass_delay_seconds 3600
  # A page of one project's runs at a time: one thread and a modest ceiling
  # are enough.
  @settings [max_threads: 1, max_block_size: 65_536, max_memory_usage: 256 * 1024 * 1024]
  @copied_fields CoverageRun.__schema__(:fields) -- [:project_id, :test_run_id, :version]

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    pass = Map.get(args, "pass", 1)
    copied = Enum.reduce(project_ids(), 0, &(&2 + copy(&1, pass)))

    Logger.info("Coverage reports: copied the totals of #{copied} runs into the ledger")

    if pass == 1 do
      %{pass: 2} |> new(schedule_in: @second_pass_delay_seconds) |> Oban.insert!()
    end

    :ok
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
    |> Enum.reduce(0, fn page, total -> total + record(project_id, totals(project_id, page), pass) end)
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

  defp record(_project_id, runs, 1), do: Coverage.record_reports(runs)

  defp record(project_id, runs, _pass) do
    recorded = project_id |> Coverage.reports(Enum.map(runs, & &1.test_run_id)) |> Map.keys() |> MapSet.new()
    count = Coverage.record_reports(runs)

    runs
    |> Enum.reject(&MapSet.member?(recorded, &1.test_run_id))
    |> Enum.map(& &1.git_commit_sha)
    |> Enum.uniq()
    |> Enum.each(&Commits.enqueue_recompute(project_id, &1))

    count
  end
end
