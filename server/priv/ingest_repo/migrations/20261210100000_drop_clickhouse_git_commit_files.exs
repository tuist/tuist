defmodule Tuist.IngestRepo.Migrations.DropClickHouseGitCommitFiles do
  @moduledoc """
  Drops ClickHouse's `git_commit_files`, the listings staged before Git file
  changes moved to PostgreSQL. Nothing has written it since, the previous
  release no longer reads it, and its rows expired after two days.
  """
  use Ecto.Migration

  alias Tuist.IngestRepo

  @disable_ddl_transaction true
  @disable_migration_lock true

  # `SYNC` because on a `Replicated` database a plain DROP is queued.
  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    # excellent_migrations:safety-assured-for-next-line table_dropped
    IngestRepo.query!("DROP TABLE IF EXISTS git_commit_files SYNC", [], timeout: :infinity)
  end

  def down, do: :ok
end
