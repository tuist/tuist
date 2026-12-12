defmodule Tuist.Repo.Migrations.AddRunFieldsToCoverageReports do
  @moduledoc """
  Gives each `coverage_reports` row the fields of its test run the coverage
  runs lists filter and order by: when it ran (`ran_at`), its branch, pull
  request and whether its checkout was dirty, so the lists read gathered runs
  from the ledger instead of ClickHouse's `coverage_runs`
  (`Tuist.Tests.Coverage.Commits.run_cursor_page/3`). They are nullable:
  rows written before them, and by servers still on the release before them,
  get them from `test_runs`
  (`Tuist.Tests.Coverage.Workers.ReportsBackfillWorker`, queued by the next
  migration).

  The indexes serve the lists' keyset pages, a branch's or a pull request's
  runs newest first; a commit's are few and found by its SHA's index. The
  pull request index holds only runs that named one, about 60% of them.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    alter table(:coverage_reports) do
      add_if_not_exists :ran_at, :timestamptz
      add_if_not_exists :git_branch, :text
      add_if_not_exists :pull_request_number, :integer
      add_if_not_exists :git_dirty, :boolean
    end

    # The run id orders runs that ran at the same instant, a sharded run's
    # shards, as the lists' keyset does.
    # excellent_migrations:safety-assured-for-next-line many_columns_index
    create_if_not_exists index(
                           :coverage_reports,
                           [:project_id, :git_branch, :ran_at, :test_run_id],
                           name: :coverage_reports_branch_runs_index,
                           concurrently: true
                         )

    # excellent_migrations:safety-assured-for-next-line many_columns_index
    create_if_not_exists index(
                           :coverage_reports,
                           [:project_id, :pull_request_number, :ran_at, :test_run_id],
                           name: :coverage_reports_pull_request_runs_index,
                           where: "pull_request_number > 0",
                           concurrently: true
                         )
  end

  def down do
    drop_if_exists index(:coverage_reports, [:project_id, :git_branch, :ran_at, :test_run_id],
                     name: :coverage_reports_branch_runs_index,
                     concurrently: true
                   )

    drop_if_exists index(
                     :coverage_reports,
                     [:project_id, :pull_request_number, :ran_at, :test_run_id],
                     name: :coverage_reports_pull_request_runs_index,
                     concurrently: true
                   )

    alter table(:coverage_reports) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove_if_exists :ran_at, :timestamptz
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove_if_exists :git_branch, :text
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove_if_exists :pull_request_number, :integer
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove_if_exists :git_dirty, :boolean
    end
  end
end
