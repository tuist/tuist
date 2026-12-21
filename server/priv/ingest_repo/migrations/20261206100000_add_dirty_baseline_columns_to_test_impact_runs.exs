defmodule Tuist.IngestRepo.Migrations.AddDirtyBaselineColumnsToTestImpactRuns do
  @moduledoc """
  Two columns on `test_impact_runs` that let a run from a checkout with
  uncommitted changes become a baseline (`Tuist.TestImpactAnalysis.Checkout`):

  - `dirty_head_blobs`: for each of `dirty_files`, in the same order, the
    checked-out commit's blob of the path (empty when the working tree added
    it or the client didn't say), so a later checkout that doesn't hold the
    change is compared with what it does hold. Kept with `dirty_files`, for
    the file retention.
  - `baseline_dirty`: the run's baseline had uncommitted changes, so its diff
    was laid over them and stored under the run, like a dirty checkout's
    (`Tuist.TestImpactAnalysis.Runs.diff_sha/1`).

  Adding columns with defaults only changes metadata.
  """
  use Ecto.Migration

  alias Tuist.Environment

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    days = Environment.coverage_retention_days().files

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    ALTER TABLE test_impact_runs ADD COLUMN IF NOT EXISTS dirty_head_blobs
      Array(String) DEFAULT []
      TTL toDateTime(inserted_at) + INTERVAL #{days} DAY
    """)

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(
      "ALTER TABLE test_impact_runs ADD COLUMN IF NOT EXISTS baseline_dirty Bool DEFAULT false"
    )
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE test_impact_runs DROP COLUMN IF EXISTS dirty_head_blobs")
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE test_impact_runs DROP COLUMN IF EXISTS baseline_dirty")
  end
end
