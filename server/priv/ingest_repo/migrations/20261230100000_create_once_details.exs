defmodule Tuist.IngestRepo.Migrations.CreateOnceDetails do
  use Ecto.Migration

  alias Tuist.IngestRepo
  alias Tuist.IngestRepo.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    create_details("once_actions", """
    target_execution_id String, capability LowCardinality(String), action_index Int64,
    identifier Nullable(String), display_name Nullable(String), source_files Array(String),
    result LowCardinality(String), was_cached Bool, exit_code Int64, duration_ms Int64,
    worker_id String, prepare_ms Int64, execute_ms Int64, cache_key String,
    started_at Nullable(DateTime64(6)), finished_at DateTime64(6),
    inserted_at DateTime64(6), updated_at DateTime64(6)
    """)

    create_details("once_cache_events", """
    kind LowCardinality(String), target_execution_id Nullable(String), cache_decision_id Nullable(String),
    tier Nullable(String), category Nullable(String), content_hash Nullable(String),
    content_size_bytes Int64, bytes_transferred Int64, duration_ms Int64, outcome Nullable(String),
    observed_at DateTime64(6), inserted_at DateTime64(6), updated_at DateTime64(6)
    """)

    create_details("once_system_samples", """
    at_ms Int64, cpu_percent Float64, memory_bytes Int64, network_in_bytes Int64,
    network_out_bytes Int64, observed_at DateTime64(6)
    """)
  end

  defp create_details(table, fields) do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    IngestRepo.query!("""
    CREATE TABLE IF NOT EXISTS #{table} (
      project_id Int64, once_run_id UUID, run_id String, id UUID, retention_at DateTime64(6), version UInt64,
      #{fields}
    ) ENGINE = #{Migration.engine("ReplacingMergeTree(version)")}
    PARTITION BY toYYYYMM(retention_at) ORDER BY (project_id, once_run_id, id)
    TTL toDateTime(retention_at) + INTERVAL 90 DAY
    """)
  end

  def down do
    for table <- ~w(once_actions once_cache_events once_system_samples) do
      # excellent_migrations:safety-assured-for-next-line raw_sql_executed
      IngestRepo.query!("DROP TABLE IF EXISTS #{table}")
    end
  end
end
