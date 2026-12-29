defmodule Tuist.TestImpactAnalysis.ClickHouseCopies do
  @moduledoc """
  Copies the impact runs, their decisions and the selection diffs that a
  server upgraded from before they moved to PostgreSQL still holds only in
  ClickHouse (`test_impact_runs`, `test_impact_run_selected`,
  `test_impact_diffs`), then drops those tables once PostgreSQL holds every
  row they had.

  The releases that moved them copied them with their own backfills and
  dropped the tables a release later. A server that skips those releases
  (a self-hosted upgrade from before them) runs every migration at once,
  before any job, so the drops now only drop an empty table and this copy,
  queued by `Workers.ClickHouseCopiesWorker`, runs once the server is up.
  On a server whose tables are gone it does nothing.

  The tables are read with raw SQL, at the columns they had when the move
  happened: their schemas no longer exist in the code. A decision
  ClickHouse holds only in part, or whose tests are no longer all in its
  universe (the baseline's tests expired), is copied as none, which is how
  the ClickHouse reader saw it. Rows PostgreSQL already holds are left alone,
  so a pass that stopped halfway or runs twice copies nothing twice.
  """
  import Ecto.Query

  alias Tuist.IngestRepo
  alias Tuist.Repo
  alias Tuist.TestImpactAnalysis.Decision
  alias Tuist.TestImpactAnalysis.DiffRecord
  alias Tuist.TestImpactAnalysis.Run
  alias Tuist.TestImpactAnalysis.RunRecord
  alias Tuist.TestImpactAnalysis.Storage

  require Logger

  @tables ["test_impact_runs", "test_impact_run_selected", "test_impact_diffs"]
  @run_batch 200
  # A released client's diff holds up to 5,000 files, a server's has no cap.
  @diff_batch 50

  @doc "Copies what PostgreSQL lacks. Returns `%{runs: count, diffs: count}`."
  def copy do
    %{
      runs: if(exists?("test_impact_runs"), do: copy_runs(), else: 0),
      diffs: if(exists?("test_impact_diffs"), do: copy_diffs(), else: 0)
    }
  end

  @doc """
  Drops each table once PostgreSQL holds every row it has: the runs (with
  the selected tests, which only their decisions read) and the diffs.
  Returns the tables dropped; a table still missing rows is kept and logged.
  """
  def drop_copied do
    runs_copied? = not exists?("test_impact_runs") or missing_runs() == []
    diffs_copied? = not exists?("test_impact_diffs") or missing_diffs() == []

    droppable =
      if(runs_copied?, do: ["test_impact_runs", "test_impact_run_selected"], else: []) ++
        if diffs_copied?, do: ["test_impact_diffs"], else: []

    if not runs_copied?, do: Logger.warning("Impact runs: keeping ClickHouse's test_impact_runs, not every run is copied")

    if not diffs_copied?,
      do: Logger.warning("Impact diffs: keeping ClickHouse's test_impact_diffs, not every diff is copied")

    # `SYNC` because on a `Replicated` database a plain DROP is queued.
    for table <- droppable, table in @tables, exists?(table) do
      IngestRepo.query!("DROP TABLE IF EXISTS #{table} SYNC", [], timeout: :infinity)
      table
    end
  end

  @doc "Whether the ClickHouse table exists in the ingest database."
  def exists?(table) do
    %{rows: [[count]]} =
      IngestRepo.query!(
        "SELECT count() FROM system.tables WHERE database = currentDatabase() AND name = {name:String}",
        %{
          name: table
        }
      )

    count > 0
  end

  defp copy_runs do
    "SELECT DISTINCT project_id FROM test_impact_runs"
    |> IngestRepo.query!()
    |> Map.fetch!(:rows)
    |> Enum.reduce(0, fn [project_id], total -> total + copy_runs(project_id) end)
  end

  defp copy_runs(project_id) do
    project_id
    |> run_ids()
    |> Enum.chunk_every(@run_batch)
    |> Enum.reduce(0, fn chunk, total ->
      case chunk -- held_runs(chunk) do
        [] -> total
        missing -> total + insert_runs(project_id, missing)
      end
    end)
  end

  defp run_ids(project_id) do
    "SELECT DISTINCT toString(id) FROM test_impact_runs WHERE project_id = {project_id:Int64}"
    |> IngestRepo.query!(%{project_id: project_id})
    |> Map.fetch!(:rows)
    |> Enum.map(&hd/1)
  end

  defp held_runs(ids), do: Repo.all(from(r in RunRecord, where: r.id in ^ids, select: r.id))

  defp missing_runs do
    "SELECT DISTINCT project_id FROM test_impact_runs"
    |> IngestRepo.query!()
    |> Map.fetch!(:rows)
    |> Enum.flat_map(fn [project_id] ->
      project_id |> run_ids() |> Enum.chunk_every(@run_batch) |> Enum.flat_map(&(&1 -- held_runs(&1)))
    end)
  end

  defp insert_runs(project_id, ids) do
    records =
      project_id
      |> read_runs(ids)
      |> Enum.map(fn run -> run |> Storage.record(decision(run)) |> Map.from_struct() |> Map.delete(:__meta__) end)

    {count, _} = Repo.insert_all(RunRecord, records, on_conflict: :nothing, conflict_target: :id)
    count
  end

  @run_columns ~w(head_sha commit_sha baseline_sha git_branch dirty strategy build_system platform build_context
    requested_modules skipped_modules outcome reason matched_path matched_pattern tracked_files paths
    rules_version rule_trace dirty_files dirty_head_blobs baseline_dirty requested_count skipped_count selected_count)a

  defp read_runs(project_id, ids) do
    """
    SELECT toString(id), project_id, inserted_at, arrayMap(x -> toString(x), baseline_run_ids),
      #{Enum.join(@run_columns, ", ")}
    FROM test_impact_runs
    WHERE project_id = {project_id:Int64} AND id IN {ids:Array(UUID)}
    ORDER BY inserted_at DESC
    LIMIT 1 BY id
    """
    |> IngestRepo.query!(%{project_id: project_id, ids: ids})
    |> Map.fetch!(:rows)
    |> Enum.map(fn [id, project_id, inserted_at, baseline_run_ids | values] ->
      fields =
        @run_columns
        |> Enum.zip(values)
        |> Map.new()
        |> Map.update!(:dirty, &truthy?/1)
        |> Map.update!(:baseline_dirty, &truthy?/1)

      struct(
        Run,
        Map.merge(fields, %{id: id, project_id: project_id, inserted_at: inserted_at, baseline_run_ids: baseline_run_ids})
      )
    end)
  end

  defp truthy?(value), do: value in [true, 1]

  # The run's decision as PostgreSQL stores it, when ClickHouse holds it
  # whole: as many selected tests as the run counted.
  defp decision(%Run{outcome: "selected", baseline_run_ids: [_ | _], requested_modules: [_ | _]} = run) do
    stored = selected(run)

    with true <- Enum.count(stored, fn {_id, {reason, _path}} -> reason != "unaffected" end) == run.selected_count,
         universe = Decision.universe_ids(run.project_id, run.baseline_run_ids, run.requested_modules),
         {:ok, decision} <- Decision.encode_stored(stored, universe) do
      decision
    else
      _ -> %{}
    end
  end

  defp decision(_run), do: %{}

  # Read one run at a time: a run holds up to tens of thousands.
  defp selected(run) do
    if exists?("test_impact_run_selected") do
      """
      SELECT toString(test_case_id), reason, matched_path
      FROM test_impact_run_selected FINAL
      WHERE project_id = {project_id:Int64} AND test_impact_run_id = {id:UUID}
      """
      |> IngestRepo.query!(%{project_id: run.project_id, id: run.id})
      |> Map.fetch!(:rows)
      |> Map.new(fn [test, reason, path] -> {test, {reason, path}} end)
    else
      %{}
    end
  end

  defp copy_diffs do
    diff_keys()
    |> Enum.group_by(&elem(&1, 0), &{elem(&1, 1), elem(&1, 2)})
    |> Enum.reduce(0, fn {project_id, keys}, total ->
      held = held_diffs(project_id)

      keys
      |> Enum.reject(&MapSet.member?(held, &1))
      |> Enum.chunk_every(@diff_batch)
      |> Enum.reduce(total, fn chunk, total -> total + insert_diffs(project_id, chunk) end)
    end)
  end

  defp missing_diffs do
    diff_keys()
    |> Enum.group_by(&elem(&1, 0), &{elem(&1, 1), elem(&1, 2)})
    |> Enum.flat_map(fn {project_id, keys} ->
      held = held_diffs(project_id)
      Enum.reject(keys, &MapSet.member?(held, &1))
    end)
  end

  defp diff_keys do
    "SELECT DISTINCT project_id, commit_sha, baseline_sha FROM test_impact_diffs"
    |> IngestRepo.query!()
    |> Map.fetch!(:rows)
    |> Enum.map(&List.to_tuple/1)
  end

  defp held_diffs(project_id) do
    from(d in DiffRecord, where: d.project_id == ^project_id, select: {d.commit_sha, d.baseline_sha})
    |> Repo.all()
    |> MapSet.new()
  end

  defp insert_diffs(project_id, keys) do
    wanted = MapSet.new(keys)

    records =
      """
      SELECT commit_sha, baseline_sha, changed_files, changed_files_count, inserted_at
      FROM test_impact_diffs
      WHERE project_id = {project_id:Int64} AND commit_sha IN {shas:Array(String)}
      ORDER BY inserted_at DESC
      LIMIT 1 BY commit_sha, baseline_sha
      """
      |> IngestRepo.query!(%{project_id: project_id, shas: keys |> Enum.map(&elem(&1, 0)) |> Enum.uniq()})
      |> Map.fetch!(:rows)
      |> Enum.filter(fn [commit, baseline | _] -> MapSet.member?(wanted, {commit, baseline}) end)
      |> Enum.map(fn [commit, baseline, files, count, inserted_at] ->
        %{
          project_id: project_id,
          commit_sha: commit,
          baseline_sha: baseline,
          changed_files: Storage.encode_files(files),
          changed_files_count: count,
          inserted_at: DateTime.from_naive!(inserted_at, "Etc/UTC")
        }
      end)

    {count, _} =
      Repo.insert_all(DiffRecord, records,
        on_conflict: :nothing,
        conflict_target: [:project_id, :commit_sha, :baseline_sha]
      )

    count
  end
end
