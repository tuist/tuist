defmodule Tuist.Repo.Migrations.CreateDevinIntegrations do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create table(:devin_integrations, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :api_token, :binary
      add :token_fingerprint, :string
      add :enabled, :boolean, null: false, default: true
      add :linux_outpost_id, :string
      add :macos_outpost_id, :string
      add :xcode_version, :string
      add :max_sessions, :integer, null: false, default: 10
      add :last_error, :text
      add :last_polled_at, :timestamptz
      timestamps(type: :timestamptz)
    end

    create unique_index(:devin_integrations, [:account_id], concurrently: true)
    create unique_index(:devin_integrations, [:token_fingerprint], concurrently: true)
    # Tuist creates or reuses the outposts by name, so a second Tuist account
    # connecting the same Devin account would serve the same queues.
    create unique_index(:devin_integrations, [:linux_outpost_id], concurrently: true)
    create unique_index(:devin_integrations, [:macos_outpost_id], concurrently: true)

    alter table(:sandboxes) do
      add :devin_integration_id, references(:devin_integrations, type: :uuid, on_delete: :nothing)
      add :devin_session_id, :string
    end

    create unique_index(:sandboxes, [:devin_integration_id, :devin_session_id],
             concurrently: true,
             where: "devin_integration_id IS NOT NULL"
           )
  end
end
