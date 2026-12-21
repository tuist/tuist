defmodule Tuist.Repo.Migrations.DropLegacyOnceDetails do
  @moduledoc """
  All servers and workers must already use ClickHouse for Struo details.
  This is irreversible: retain the run summaries, not the historical details.
  """
  use Ecto.Migration

  def up do
    # Bound lock waits on once_runs, which still receives live events.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "SET LOCAL lock_timeout = '5s'"

    # Some installations already ran the standalone cleanup script.
    # excellent_migrations:safety-assured-for-next-line table_dropped
    drop_if_exists table(:once_actions)
    # excellent_migrations:safety-assured-for-next-line table_dropped
    drop_if_exists table(:once_cache_events)
    # excellent_migrations:safety-assured-for-next-line table_dropped
    drop_if_exists table(:once_system_samples)

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP TRIGGER IF EXISTS once_guard_legacy_recount ON once_runs"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP FUNCTION IF EXISTS once_guard_legacy_recount()"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP FUNCTION IF EXISTS once_guard_legacy_insert()"
  end
end
