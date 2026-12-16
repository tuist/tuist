defmodule Tuist.IngestRepo.Migrations.AddVisitorHashToMarketingPageviews do
  @moduledoc """
  A pageview's daily visitor hash: the first 16 bytes, hex-encoded, of a
  SHA-256 over a random salt of the UTC day, the site, the client's IP address
  and its user agent (`Tuist.Marketing.Attribution.visitor_hash/4`). The salt
  is deleted shortly after its day ends, so the hash only tells whether two
  views of one day came from the same browser and address. Rows before it, and
  views recorded while the shared salt was unavailable, hold ''.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    ALTER TABLE marketing_pageviews
    ADD COLUMN IF NOT EXISTS visitor_hash String DEFAULT ''
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE marketing_pageviews DROP COLUMN IF EXISTS visitor_hash")
  end
end
