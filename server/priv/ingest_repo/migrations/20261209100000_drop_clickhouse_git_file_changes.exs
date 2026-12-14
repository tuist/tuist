defmodule Tuist.IngestRepo.Migrations.DropClickHouseGitFileChanges do
  @moduledoc """
  Drops ClickHouse's `git_file_changes` and `git_commit_diffs`, the file
  changes and staged diffs of repositories still on the ClickHouse store.
  Every repository moved to PostgreSQL in the previous release, whose pods,
  which keep serving while this runs, only read and write these tables for
  a repository still on that store, so they don't notice.

  `git_commit_files` stays one more release: those pods still read a
  commit's listing from it while its file changes aren't written. Nothing
  writes it since the move, and its rows expire after two days.
  """
  use Ecto.Migration

  alias Tuist.IngestRepo

  @disable_ddl_transaction true
  @disable_migration_lock true

  # `SYNC` because on a `Replicated` database a plain DROP is queued.
  def up do
    for table <- ["git_file_changes", "git_commit_diffs"] do
      # excellent_migrations:safety-assured-for-next-line raw_sql_executed
      # excellent_migrations:safety-assured-for-next-line table_dropped
      IngestRepo.query!("DROP TABLE IF EXISTS #{table} SYNC", [], timeout: :infinity)
    end
  end

  def down, do: :ok
end
