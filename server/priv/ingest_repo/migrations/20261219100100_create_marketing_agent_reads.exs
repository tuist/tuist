defmodule Tuist.IngestRepo.Migrations.CreateMarketingAgentReads do
  @moduledoc """
  One row per page of a public site (tuist.dev marketing and documentation
  pages) that a Cloudflare-verified bot or agent fetched, such as ChatGPT-User
  reading a guide to answer someone. These fetches run no JavaScript, so the
  pageview beacon never sees them. A row holds the site, the page path and
  locale, Cloudflare's verified bot category and the bot's product name from
  its user agent: no IP address, full user agent or identifier. Atlas reports
  what agents read next to human traffic from it.
  """
  use Ecto.Migration

  alias Tuist.IngestRepo.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    CREATE TABLE IF NOT EXISTS marketing_agent_reads (
      id UUID,
      site LowCardinality(String),
      path String,
      locale LowCardinality(String),
      category LowCardinality(String),
      agent LowCardinality(String),
      inserted_at DateTime64(6)
    ) ENGINE = #{Migration.engine("MergeTree")}
    PARTITION BY toYYYYMM(inserted_at)
    ORDER BY (site, category, inserted_at)
    TTL toDateTime(inserted_at) + INTERVAL 730 DAY
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("DROP TABLE IF EXISTS marketing_agent_reads")
  end
end
