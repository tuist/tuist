defmodule Tuist.IngestRepo.Migrations.AddBotCategoryToMarketingPageviews do
  @moduledoc """
  The verified bot category Cloudflare gave the browser that sent a pageview
  beacon (`TuistWeb.RemoteIp.cloudflare_bot_category/1`), such as
  "AI Assistant" for an agent that runs JavaScript and identifies itself.
  '' for every other view, which is nearly all of them, and for rows before
  it, so Atlas counts a view as human only when it is ''.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    ALTER TABLE marketing_pageviews
    ADD COLUMN IF NOT EXISTS bot_category LowCardinality(String) DEFAULT ''
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE marketing_pageviews DROP COLUMN IF EXISTS bot_category")
  end
end
