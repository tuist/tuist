defmodule Tuist.TestImpactAnalysis.RunsBackfill do
  @moduledoc """
  Copies the impact runs that only ClickHouse holds (`test_impact_runs`,
  written by servers before impact runs moved to PostgreSQL) into
  PostgreSQL (`Tuist.TestImpactAnalysis.RunRecord`), with their uncommitted
  files and their decision: the tests `test_impact_run_selected` holds for
  the run, numbered in its universe (`Tuist.TestImpactAnalysis.Decision.encode_stored/2`).

  A decision ClickHouse holds only in part (its storing failed midway, or
  its rows expired), or whose tests are no longer all in the universe (the
  baseline's tests expired), is copied as none, which is how the ClickHouse
  reader saw it. Runs PostgreSQL already holds are left alone, so a pass
  that stopped halfway or runs twice copies nothing twice.
  """
  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.Repo
  alias Tuist.TestImpactAnalysis.Decision
  alias Tuist.TestImpactAnalysis.Run
  alias Tuist.TestImpactAnalysis.RunRecord
  alias Tuist.TestImpactAnalysis.Storage

  @batch 200

  @doc "Copies every project's ClickHouse-only impact runs. Returns how many were copied."
  def run do
    from(r in Run, distinct: true, select: r.project_id)
    |> ClickHouseRepo.all()
    |> Enum.reduce(0, &(&2 + run(&1)))
  end

  @doc "Copies the project's ClickHouse-only impact runs. Returns how many were copied."
  def run(project_id) do
    ids = ClickHouseRepo.all(from(r in Run, where: r.project_id == ^project_id, distinct: true, select: r.id))

    ids
    |> Enum.chunk_every(@batch)
    |> Enum.reduce(0, fn chunk, total ->
      held = MapSet.new(Repo.all(from(r in RunRecord, where: r.id in ^chunk, select: r.id)))

      case Enum.reject(chunk, &MapSet.member?(held, &1)) do
        [] -> total
        missing -> total + copy(project_id, missing)
      end
    end)
  end

  defp copy(project_id, ids) do
    runs =
      from(r in Run,
        where: r.project_id == ^project_id and r.id in ^ids,
        select_merge: %{dirty_files: r.dirty_files, dirty_head_blobs: r.dirty_head_blobs}
      )
      |> ClickHouseRepo.all()
      |> Enum.uniq_by(& &1.id)

    records =
      Enum.map(runs, fn run ->
        run
        |> Storage.record(decision(run))
        |> Map.from_struct()
        |> Map.delete(:__meta__)
      end)

    {count, _} = Repo.insert_all(RunRecord, records, on_conflict: :nothing, conflict_target: :id)
    count
  end

  # The tests `test_impact_run_selected` holds for the run, read one run at
  # a time: a run holds up to tens of thousands.
  defp selected(run) do
    """
    SELECT toString(test_case_id), reason, matched_path
    FROM test_impact_run_selected FINAL
    WHERE project_id = {project_id:Int64} AND test_impact_run_id = {id:UUID}
    """
    |> ClickHouseRepo.query!(%{project_id: run.project_id, id: run.id})
    |> Map.fetch!(:rows)
    |> Map.new(fn [test, reason, path] -> {test, {reason, path}} end)
  end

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
end
