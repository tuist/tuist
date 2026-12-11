defmodule Tuist.Repo.Migrations.AddDeltasMarkerToCoverageCommits do
  @moduledoc """
  Where a commit's coverage file deltas and targets were last written
  (`Tuist.Tests.Coverage.Deltas`): the commit version they were computed for
  and the place on the first-parent tree they were written at
  (`deltas_ref_id` 0 for a commit with no ref). Recorded only once ClickHouse
  confirmed every replica holds the rows, so a reader that finds the marker
  current reads them from any replica. A fold rewrites the whole row, which
  clears it; a server still on the previous release rewrites the row without
  these columns, and the version check makes its marker stale instead.
  """
  use Ecto.Migration

  def change do
    alter table(:coverage_commits) do
      add :deltas_version, :bigint
      add :deltas_ref_id, :bigint
      add :deltas_position, :integer
    end
  end
end
