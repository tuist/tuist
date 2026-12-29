defmodule Tuist.Repo.Migrations.CreateCoverageReports do
  @moduledoc """
  `coverage_reports`: each test run's published coverage totals and the
  shard reports they cover (`Tuist.Tests.CoverageReport`), the ledger a
  commit's fold, coverage-based test selection and carry find a run's
  coverage through. `Tuist.Tests.Coverage.Workers.TotalsWorker` writes a row
  once every ClickHouse replica holds the reports' rows, so a reader that
  finds it can read them from any replica. ClickHouse's `coverage_runs`
  keeps an analytics copy, and its rows are copied here once
  (`Tuist.Tests.Coverage.Workers.ReportsBackfillWorker`).

  One row per run, the most complete totals published so far (`version`).
  `git_commit_sha` is 64 characters for a SHA-256 commit, empty for a run
  without one; `build_system`, `coverage_tool` and `git_object_format` are
  names the server knows (`xcode`, `llvm-cov`, `sha256`), and the scheme,
  platform, tool version and coverage paths are the client's, unbounded.
  `report_shards` and `report_inserted_at` pin each shard's report by the
  `inserted_at` its `coverage_run_files` rows share, at microsecond
  precision.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    create_if_not_exists table(:coverage_reports, primary_key: false) do
      add :project_id, references(:projects, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :test_run_id, :uuid, null: false, primary_key: true
      add :git_commit_sha, :string, size: 64, null: false
      add :build_system, :string, size: 32, null: false
      add :coverage_tool, :string, size: 32, null: false
      add :coverage_tool_version, :text, null: false
      add :git_object_format, :string, size: 8, null: false
      add :scheme, :text, null: false
      add :platform, :text, null: false
      add :paths, {:array, :text}, null: false
      add :covered_lines, :bigint, null: false
      add :executable_lines, :bigint, null: false
      add :partial, :boolean, null: false
      add :files, :integer, null: false
      add :version, :bigint, null: false
      add :report_shards, {:array, :integer}, null: false
      add :report_inserted_at, {:array, :timestamptz}, null: false
      add :inserted_at, :timestamptz, null: false
    end

    # The fold reads a commit's runs, and the daily prune deletes by age.
    create_if_not_exists index(:coverage_reports, [:project_id, :git_commit_sha],
                           concurrently: true
                         )

    create_if_not_exists index(:coverage_reports, [:inserted_at], concurrently: true)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line table_dropped
    drop_if_exists table(:coverage_reports)
  end
end
