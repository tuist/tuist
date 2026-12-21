defmodule Tuist.Repo.Migrations.CreateTestImpactDiffs do
  @moduledoc """
  `test_impact_diffs`: the files that changed between an impact run's
  baseline and its checkout (`Tuist.TestImpactAnalysis.DiffRecord`), written
  by the runs request and read back by the Changed files tab, the fold's
  carry and the listings request, so it lives where a committed write is
  visible to every reader. ClickHouse's table of the same name keeps a copy
  for the servers still on the previous release, and its rows are copied
  here once (`Tuist.TestImpactAnalysis.DiffsBackfill`).

  `commit_sha` is the checked-out commit, or for a dirty checkout
  `<commit>:<run id>[:overlay]` (`Tuist.TestImpactAnalysis.Runs.diff_sha/1`):
  64 characters for a SHA-256 commit, 36 for the run's UUID, 8 for
  `:overlay` and one per separator, 109 at most. `changed_files` is the list
  compressed by `:erlang.term_to_binary/2`, so it's stored as it is rather
  than compressed again.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    create_if_not_exists table(:test_impact_diffs, primary_key: false) do
      add :project_id, references(:projects, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :commit_sha, :string, size: 109, null: false, primary_key: true
      add :baseline_sha, :string, size: 64, null: false, primary_key: true
      add :changed_files, :binary, null: false
      add :changed_files_count, :integer, null: false
      add :inserted_at, :timestamptz, null: false
    end

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE test_impact_diffs ALTER COLUMN changed_files SET STORAGE EXTERNAL")

    # The daily prune deletes by age.
    create_if_not_exists index(:test_impact_diffs, [:inserted_at], concurrently: true)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line table_dropped
    drop_if_exists table(:test_impact_diffs)
  end
end
