defmodule Tuist.IngestRepo.Migrations.CreateSandboxEgressEvents do
  use Ecto.Migration

  alias Tuist.IngestRepo.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # What restricted Linux sandboxes looked up and connected to
  # (`Tuist.Sandboxes.EgressLog`): each row sums one node's count of one
  # destination and verdict over about 15 seconds. Kept 30 days.
  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    CREATE TABLE IF NOT EXISTS sandbox_egress_events (
      account_id Int64,
      sandbox_id UUID,
      kind LowCardinality(String),
      host String,
      addr String,
      port UInt16,
      protocol LowCardinality(String),
      verdict LowCardinality(String),
      count UInt64,
      first_seen DateTime64(3, 'UTC'),
      last_seen DateTime64(3, 'UTC'),
      inserted_at DateTime64(6, 'UTC')
    ) ENGINE = #{Migration.engine("MergeTree")}
    PARTITION BY toYYYYMM(last_seen)
    ORDER BY (account_id, sandbox_id, last_seen)
    TTL toDateTime(last_seen) + INTERVAL 30 DAY
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("DROP TABLE IF EXISTS sandbox_egress_events")
  end
end
