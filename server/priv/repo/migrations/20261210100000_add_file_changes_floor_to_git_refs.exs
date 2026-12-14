defmodule Tuist.Repo.Migrations.AddFileChangesFloorToGitRefs do
  @moduledoc """
  A ref's compaction floor (`Tuist.GitHistory.FileChanges.compact/1`): below
  `file_changes_floor` each path keeps only its newest row, and no commit is
  written, since nothing can read there any more. `file_changes_compacted`
  is how far the deletes below the floor got, so an interrupted compaction
  goes on from there.
  """
  use Ecto.Migration

  def change do
    # A constant default is stored in the catalog (PostgreSQL 11+): no rewrite.
    alter table(:git_refs) do
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :file_changes_floor, :integer, null: false, default: 0
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :file_changes_compacted, :integer, null: false, default: 0
    end
  end
end
