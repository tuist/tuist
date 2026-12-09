defmodule Tuist.TestImpactAnalysis.DiffsBackfill do
  @moduledoc """
  Copies the diffs that only ClickHouse holds (`test_impact_diffs`, written
  by servers before diffs moved to PostgreSQL) into PostgreSQL
  (`Tuist.TestImpactAnalysis.DiffRecord`), keeping when each was inserted so
  the daily prune expires it when ClickHouse's time-to-live would have.
  Diffs PostgreSQL already holds are left alone (a newer server wrote them),
  so a pass that stopped halfway or runs twice copies nothing twice.
  """
  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.Repo
  alias Tuist.TestImpactAnalysis.Diff
  alias Tuist.TestImpactAnalysis.DiffRecord
  alias Tuist.TestImpactAnalysis.Storage

  # Diffs read from ClickHouse at a time: a released client's diff holds up
  # to 5,000 files, a server's has no cap.
  @batch 50

  @doc "Copies every ClickHouse-only diff. Returns how many were copied."
  def run do
    from(d in Diff, distinct: true, select: {d.project_id, d.commit_sha, d.baseline_sha})
    |> ClickHouseRepo.all()
    |> Enum.group_by(&elem(&1, 0), &{elem(&1, 1), elem(&1, 2)})
    |> Enum.reduce(0, fn {project_id, keys}, total -> total + run(project_id, keys) end)
  end

  defp run(project_id, keys) do
    held =
      from(d in DiffRecord, where: d.project_id == ^project_id, select: {d.commit_sha, d.baseline_sha})
      |> Repo.all()
      |> MapSet.new()

    keys
    |> Enum.reject(&MapSet.member?(held, &1))
    |> Enum.chunk_every(@batch)
    |> Enum.reduce(0, fn chunk, total -> total + copy(project_id, chunk) end)
  end

  defp copy(project_id, keys) do
    wanted = MapSet.new(keys)
    shas = keys |> Enum.map(&elem(&1, 0)) |> Enum.uniq()

    records =
      from(d in Diff, where: d.project_id == ^project_id and d.commit_sha in ^shas, order_by: [desc: d.inserted_at])
      |> ClickHouseRepo.all()
      |> Enum.filter(&MapSet.member?(wanted, {&1.commit_sha, &1.baseline_sha}))
      |> Enum.uniq_by(&{&1.commit_sha, &1.baseline_sha})
      |> Enum.map(fn diff ->
        %{
          project_id: project_id,
          commit_sha: diff.commit_sha,
          baseline_sha: diff.baseline_sha,
          changed_files: Storage.encode_files(diff.changed_files),
          changed_files_count: diff.changed_files_count,
          inserted_at: DateTime.from_naive!(diff.inserted_at, "Etc/UTC")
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
