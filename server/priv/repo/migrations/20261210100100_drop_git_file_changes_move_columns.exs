defmodule Tuist.Repo.Migrations.DropGitFileChangesMoveColumns do
  @moduledoc """
  Drops what routed and staged Git file changes while they moved from
  ClickHouse: `git_repositories.file_changes_store` (every repository is on
  PostgreSQL) and `git_commit_listings.diff_staged_at` (diffs are staged as
  objects). The previous release's schemas no longer name either column.
  """
  use Ecto.Migration

  def up do
    alter table(:git_repositories) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :file_changes_store
    end

    alter table(:git_commit_listings) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :diff_staged_at
    end
  end

  def down do
    alter table(:git_repositories) do
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :file_changes_store, :string, size: 16, default: "postgres"
    end

    alter table(:git_commit_listings) do
      add :diff_staged_at, :timestamptz
    end
  end
end
