defmodule Tuist.Tests.Coverage.Workers.DeltaMarkersBackfillWorker do
  @moduledoc """
  Copies where each commit's coverage deltas were written into its
  `coverage_commits` row (`deltas_version`, `deltas_ref_id`,
  `deltas_position`), which readers find them through
  (`Tuist.Tests.Coverage.Deltas.current/2`). Before the marker, the newest
  `coverage_commit_targets` version of a commit, with its place, marked it.
  Queued once by the PostgreSQL migration of the release that writes the
  marker, it runs a second pass an hour later for the commits servers still
  on the previous release wrote meanwhile.

  Only a commit whose targets are of the version it publishes is marked, and
  only while it has no marker yet, so a write of this release always wins. A
  replica behind leaves a commit unmarked or marked with an older version,
  which readers take as not current and read from the runs' rows, as they
  did while it was being written.
  """
  # Its own queue, which servers still on the release before it don't run,
  # so they never claim a job they have no worker for.
  use Oban.Worker, queue: :coverage_delta_markers, max_attempts: 20

  import Ecto.Query

  alias Tuist.IngestRepo
  alias Tuist.Repo
  alias Tuist.Tests.CoverageCommit

  require Logger

  @second_pass_delay_seconds 3600
  @rows_per_update 1_000
  @settings [max_threads: 1, max_memory_usage: 256 * 1024 * 1024]

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    marked = Enum.reduce(project_ids(), 0, &(&2 + mark(&1)))
    Logger.info("Coverage deltas: marked #{marked} commits")

    if Map.get(args, "pass", 1) == 1 do
      %{pass: 2} |> new(schedule_in: @second_pass_delay_seconds) |> Oban.insert!()
    end

    :ok
  end

  defp project_ids do
    Repo.all(
      from(c in CoverageCommit, where: c.complete and is_nil(c.deltas_version), distinct: true, select: c.project_id)
    )
  end

  defp mark(project_id) do
    %{rows: rows} =
      IngestRepo.query!(
        """
        SELECT git_commit_sha, max(commit_version), argMax(ref_id, commit_version), argMax(position, commit_version)
        FROM coverage_commit_targets
        WHERE project_id = {project_id:Int64}
        GROUP BY git_commit_sha
        """,
        %{project_id: project_id},
        settings: @settings,
        timeout: 120_000
      )

    rows
    |> Enum.chunk_every(@rows_per_update)
    |> Enum.reduce(0, fn page, total ->
      [shas, versions, ref_ids, positions] = Enum.zip_with(page, & &1)

      %{num_rows: count} =
        Repo.query!(
          """
          UPDATE coverage_commits AS c
          SET deltas_version = m.version, deltas_ref_id = m.ref_id, deltas_position = m.position
          FROM unnest($2::text[], $3::bigint[], $4::bigint[], $5::integer[]) AS m(sha, version, ref_id, position)
          WHERE c.project_id = $1 AND c.git_commit_sha = m.sha AND c.version = m.version AND c.deltas_version IS NULL
          """,
          [project_id, shas, versions, ref_ids, positions]
        )

      total + count
    end)
  end
end
