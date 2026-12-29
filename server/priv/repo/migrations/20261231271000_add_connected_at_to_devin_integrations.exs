defmodule Tuist.Repo.Migrations.AddConnectedAtToDevinIntegrations do
  use Ecto.Migration

  def change do
    # Give up on a long wait for the table lock and let the deploy retry.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "SET LOCAL lock_timeout = '5s'", "SET LOCAL lock_timeout = '5s'"

    alter table(:devin_integrations) do
      # When the current connection started. Reconnecting keeps the row, so a
      # Devin session's grant issued before it is refused (`Tuist.Guardian`).
      add :connected_at, :timestamptz
    end
  end
end
