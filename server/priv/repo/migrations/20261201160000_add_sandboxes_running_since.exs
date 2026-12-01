defmodule Tuist.Repo.Migrations.AddSandboxesRunningSince do
  use Ecto.Migration

  def up do
    alter table(:sandboxes) do
      add :running_since, :utc_datetime
    end

    flush()

    # Sandboxes already running start their clock now, so the deploy pauses
    # none of them before a full 12 or 24 hours. A few dozen rows.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(backfill_statement())
  end

  def down do
    alter table(:sandboxes) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :running_since
    end
  end

  def backfill_statement do
    "UPDATE sandboxes SET running_since = date_trunc('second', now() AT TIME ZONE 'UTC') WHERE state = 'running' AND running_since IS NULL"
  end
end
