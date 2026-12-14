defmodule Tuist.Repo.Migrations.CreateSimulators do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # One row per cloud simulator: a device created in its own device set on a
  # Mac sandbox of the account (`Tuist.Sandboxes.Simulators`). Deleting the
  # Mac deletes its simulators.
  def change do
    create table(:simulators, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :sandbox_id, references(:sandboxes, type: :uuid, on_delete: :delete_all), null: false
      add :device_type, :text, null: false
      add :device_id, :text
      add :runtime, :text
      add :state, :string, null: false, default: "creating"
      add :last_active_at, :timestamptz, null: false
      add :inserted_at, :timestamptz, null: false
      add :updated_at, :timestamptz, null: false
    end

    create index(:simulators, [:account_id], concurrently: true)
    create index(:simulators, [:sandbox_id], concurrently: true)
    create index(:simulators, [:last_active_at], concurrently: true)
  end
end
