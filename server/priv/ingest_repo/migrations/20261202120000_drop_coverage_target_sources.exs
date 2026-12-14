defmodule Tuist.IngestRepo.Migrations.DropCoverageTargetSources do
  @moduledoc """
  Drops `coverage_target_sources`, where coverage found the run that last
  executed a skipped test target under the same selective-testing hash.
  Coverage now evaluates every skipped test against the commit's baseline,
  so no release reads or writes the table. Rolling back recreates it empty.
  """
  use Ecto.Migration

  alias Tuist.IngestRepo.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("DROP TABLE IF EXISTS coverage_target_sources SYNC")
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    CREATE TABLE IF NOT EXISTS coverage_target_sources
    (
      `project_id` Int64,
      `target` String,
      `selective_testing_hash` String,
      `test_run_id` UUID,
      `git_commit_sha` String,
      `git_repository_id` Int64,
      `ran_at` DateTime64(6),
      `inserted_at` DateTime64(6)
    )
    ENGINE = #{Migration.engine("ReplacingMergeTree(ran_at)")}
    ORDER BY (project_id, git_repository_id, target, selective_testing_hash)
    TTL toDateTime(inserted_at) + INTERVAL 31 DAY
    """)
  end
end
