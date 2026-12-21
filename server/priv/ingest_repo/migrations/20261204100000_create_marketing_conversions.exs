defmodule Tuist.IngestRepo.Migrations.CreateMarketingConversions do
  @moduledoc """
  One row per browser sign-up or "Talk to us" click, by the public site page
  that led to it. It holds the site, the kind, the page path and the week (its
  Monday): no time, visitor hash, IP address, user agent or account
  identifier, so a row cannot be tied to a visitor or matched to a sign-up.
  Atlas reports which pages lead to sign-ups and booking clicks from it.
  """
  use Ecto.Migration

  alias Tuist.IngestRepo.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    CREATE TABLE IF NOT EXISTS marketing_conversions (
      id UUID,
      site LowCardinality(String),
      kind LowCardinality(String),
      path String,
      week Date
    ) ENGINE = #{Migration.engine("MergeTree")}
    PARTITION BY toYYYYMM(week)
    ORDER BY (site, kind, week)
    TTL week + INTERVAL 730 DAY
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("DROP TABLE IF EXISTS marketing_conversions")
  end
end
