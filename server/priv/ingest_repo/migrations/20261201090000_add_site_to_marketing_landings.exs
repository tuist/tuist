defmodule Tuist.IngestRepo.Migrations.AddSiteToMarketingLandings do
  @moduledoc """
  Which site a campaign landing arrived on. Existing rows and tuist.dev's own
  landings are `tuist.dev`; landings on struo.run are recorded from its
  pageview beacon's campaign entrances.
  """
  use Ecto.Migration

  def up do
    execute("""
    ALTER TABLE marketing_landings
      ADD COLUMN IF NOT EXISTS site LowCardinality(String) DEFAULT 'tuist.dev'
    """)
  end

  def down do
    execute("ALTER TABLE marketing_landings DROP COLUMN IF EXISTS site")
  end
end
