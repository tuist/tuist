defmodule Tuist.Repo.Migrations.AddPersistentToSandboxes do
  use Ecto.Migration

  # A persistent Linux sandbox has no lifetime, sleeps when idle in the
  # archive tier and is never deleted by retention; its archive is billed as
  # storage from `storage_metered_at` (`Tuist.Sandboxes.meter_storage/0`).
  # `retention_days`, when its creator sets one, deletes it after that many
  # days asleep.
  def change do
    alter table(:sandboxes) do
      # A constant default is metadata-only on PostgreSQL 11+, so no table rewrite.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :persistent, :boolean, null: false, default: false
      add :storage_metered_at, :timestamptz
      add :retention_days, :integer
    end
  end
end
