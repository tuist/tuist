defmodule Tuist.Repo.Migrations.CreateTestImpactBaselines do
  @moduledoc """
  `test_impact_baselines`: the commits coverage-based test selection can
  diff against (`Tuist.TestImpactAnalysis.Baselines`), one row per full run
  of a scope (repository, scheme, platform) whose evidence was whole, kept
  31 days. The baseline's runs give the checkout's blobs (theirs, with the
  diff applied) and which tests exist; each test's evidence is in
  ClickHouse by content (`Tuist.TestImpactAnalysis.TestEvidence`).

  Backfilled from the live checkpoints of `test_impact_snapshots`, which
  were written from exactly those runs.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    create_if_not_exists table(:test_impact_baselines, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :repository_id, :bigint, null: false
      add :commit_sha, :string, null: false
      add :scheme, :string, null: false, default: ""
      add :platform, :string, null: false, default: ""
      add :git_branch, :string, null: false, default: ""
      add :test_run_ids, {:array, :uuid}, null: false, default: []
      add :ran_at, :timestamptz, null: false
      add :expires_at, :timestamptz, null: false
      timestamps(type: :timestamptz, updated_at: false)
    end

    create_if_not_exists index(:test_impact_baselines, [:project_id, :repository_id, :commit_sha],
                           concurrently: true
                         )

    create_if_not_exists index(:test_impact_baselines, [:expires_at], concurrently: true)

    # The checkpoint's id stays the baseline's, so a backfill run twice, or
    # a fold that wrote both before the switch, adds nothing.
    # A checkpoint holding copies of targets skipped by hash is no baseline:
    # `20261202120000_delete_carried_test_impact_checkpoints` deleted those
    # before `20261202150000` dropped the column that marked them.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    INSERT INTO test_impact_baselines
      (id, project_id, repository_id, commit_sha, scheme, platform, git_branch, test_run_ids, ran_at, expires_at,
       inserted_at)
    SELECT id, project_id, repository_id, commit_sha, scheme, platform, git_branch, test_run_ids, ran_at, expires_at,
      inserted_at
    FROM test_impact_snapshots
    WHERE kind = 'checkpoint' AND expires_at > now()
    ON CONFLICT (id) DO NOTHING
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line table_dropped
    drop_if_exists table(:test_impact_baselines)
  end
end
