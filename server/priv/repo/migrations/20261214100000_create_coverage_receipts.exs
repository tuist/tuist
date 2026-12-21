defmodule Tuist.Repo.Migrations.CreateCoverageReceipts do
  @moduledoc """
  `coverage_receipts`: the ClickHouse rows a coverage report, an accepted
  test report or a command event wrote, which a commit's fold reads only
  once every replica holds them (`Tuist.Tests.CoverageReceipt`). Replaces
  `clickhouse_inserts`, which the previous release's servers keep writing
  during the rollout and a later release drops.

  `key` names what wrote the rows: a shard report as `test_run_id/shard`
  (47 characters at most: a UUID, a slash and a 32-bit shard index), an
  accepted report by its id (a UUID, or a shard's upload id with its attempt
  and revision, 58 at most) and a command event by its UUID. `kind` is one
  of `report`, `accepted` and `event`. `git_commit_sha` is 64 characters for
  a SHA-256 commit and empty for a run without one. `receipts` maps each
  ClickHouse table to the `inserted_at` and row count of the rows written,
  and `totals`, for a report that stored coverage files, holds the shard's
  totals the gate publishes. Rows are short-lived: the daily retention drops
  them after a day.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    create_if_not_exists table(:coverage_receipts, primary_key: false) do
      add :project_id, references(:projects, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :key, :string, size: 64, null: false, primary_key: true
      add :kind, :string, size: 8, null: false
      add :test_run_id, :uuid
      add :shard_index, :integer
      add :git_commit_sha, :string, size: 64, null: false
      add :receipts, :map, null: false, default: %{}
      add :totals, :map
      add :written_at, :timestamptz
      add :replicated_at, :timestamptz
      add :inserted_at, :timestamptz, null: false
    end

    # A commit's fold reads what of the commit hasn't replicated yet.
    create_if_not_exists index(:coverage_receipts, [:project_id, :git_commit_sha],
                           where: "replicated_at IS NULL",
                           name: :coverage_receipts_pending_index,
                           concurrently: true
                         )

    # The gate merges a run's shard reports, and the daily prune deletes by age.
    create_if_not_exists index(:coverage_receipts, [:project_id, :test_run_id],
                           concurrently: true
                         )

    create_if_not_exists index(:coverage_receipts, [:inserted_at], concurrently: true)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line table_dropped
    drop_if_exists table(:coverage_receipts)
  end
end
