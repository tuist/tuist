defmodule Tuist.IngestRepo.Migrations.CreateMarketingPageviews do
  @moduledoc """
  One row per page a browser rendered on a public site (tuist.dev marketing and
  documentation pages, struo.run), reported by a cookieless beacon. It holds the
  site, the page path, whether the view entered the site from outside (a visit),
  the referring host and the campaign: no IP address, user agent or identifier,
  so a row cannot be tied to a visitor. Atlas reports traffic per page from it.
  """
  use Ecto.Migration

  alias Tuist.IngestRepo
  alias Tuist.IngestRepo.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    IngestRepo.query!("""
    CREATE TABLE IF NOT EXISTS marketing_pageviews (
      id UUID,
      site LowCardinality(String),
      path String,
      locale LowCardinality(String),
      entrance Bool,
      referrer_host LowCardinality(String),
      source LowCardinality(String),
      medium LowCardinality(String),
      campaign String,
      content String,
      inserted_at DateTime64(6)
    ) ENGINE = #{Migration.engine("MergeTree")}
    PARTITION BY toYYYYMM(inserted_at)
    ORDER BY (site, inserted_at)
    TTL toDateTime(inserted_at) + INTERVAL 730 DAY
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    IngestRepo.query!("DROP TABLE IF EXISTS marketing_pageviews")
  end
end
