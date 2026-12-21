defmodule Tuist.IngestRepo.Migrations.CreateMcpEvents do
  use Ecto.Migration

  alias Tuist.IngestRepo.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    CREATE TABLE IF NOT EXISTS mcp_events (
      timestamp DateTime64(6, 'UTC'),
      kind LowCardinality(String),
      tool LowCardinality(String),
      client LowCardinality(String),
      outcome LowCardinality(String),
      duration_us UInt64,
      input_bytes UInt64,
      output_bytes UInt64,
      empty_result UInt8,
      catalog_size UInt32,
      catalog Array(String),
      session String,
      input_tag String
    ) ENGINE = #{Migration.engine("MergeTree")}
    PARTITION BY toYYYYMM(timestamp)
    ORDER BY (kind, toDate(timestamp), session, timestamp)
    TTL toDateTime(timestamp) + INTERVAL 30 DAY
    """)

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    CREATE TABLE IF NOT EXISTS mcp_daily (
      day Date,
      kind LowCardinality(String),
      tool LowCardinality(String),
      client LowCardinality(String),
      outcome LowCardinality(String),
      events SimpleAggregateFunction(sum, UInt64),
      inputs SimpleAggregateFunction(sum, UInt64),
      outputs SimpleAggregateFunction(sum, UInt64),
      tokens SimpleAggregateFunction(sum, UInt64),
      empties SimpleAggregateFunction(sum, UInt64),
      catalog_sizes SimpleAggregateFunction(sum, UInt64),
      offered AggregateFunction(groupUniqArrayArray, Array(String)),
      latency AggregateFunction(quantilesTDigest(0.5, 0.95, 0.99), UInt64)
    ) ENGINE = #{Migration.engine("AggregatingMergeTree")}
    PARTITION BY toYYYYMM(day)
    ORDER BY (kind, day, tool, client, outcome)
    TTL day + INTERVAL 12 MONTH
    """)

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    CREATE MATERIALIZED VIEW IF NOT EXISTS mcp_daily_mv TO mcp_daily AS
    SELECT toDate(timestamp) AS day, kind, tool, client, outcome,
           count() AS events, sum(input_bytes) AS inputs, sum(output_bytes) AS outputs,
           sum(if(kind = 'call', intDiv(input_bytes + 3, 4), 0) + intDiv(output_bytes + 3, 4)) AS tokens,
           sum(empty_result) AS empties, sum(catalog_size) AS catalog_sizes,
           groupUniqArrayArrayState(catalog) AS offered,
           quantilesTDigestState(0.5, 0.95, 0.99)(duration_us) AS latency
    FROM mcp_events
    GROUP BY day, kind, tool, client, outcome
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("DROP VIEW IF EXISTS mcp_daily_mv")
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("DROP TABLE IF EXISTS mcp_daily")
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("DROP TABLE IF EXISTS mcp_events")
  end
end
