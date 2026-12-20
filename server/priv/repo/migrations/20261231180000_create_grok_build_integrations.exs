defmodule Tuist.Repo.Migrations.CreateGrokBuildIntegrations do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create table(:grok_build_integrations, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :api_key, :binary
      add :key_fingerprint, :string
      add :enabled, :boolean, null: false, default: true
      add :grok_team_id, :string
      add :xcode_version, :string
      add :max_sessions, :integer, null: false, default: 10
      add :last_error, :text
      add :last_polled_at, :timestamptz
      timestamps(type: :timestamptz)
    end

    create unique_index(:grok_build_integrations, [:account_id], concurrently: true)
    create unique_index(:grok_build_integrations, [:key_fingerprint], concurrently: true)

    # Tuist registers the same pool names in every Grok Build team, so a second
    # Tuist account connecting the same team would serve the same queues.
    create unique_index(:grok_build_integrations, [:grok_team_id], concurrently: true)

    alter table(:sandboxes) do
      add :grok_build_integration_id,
          references(:grok_build_integrations, type: :uuid, on_delete: :nothing)

      add :grok_build_agent_id, :string
      add :grok_build_worker_id, :string
    end

    create unique_index(:sandboxes, [:grok_build_integration_id, :grok_build_agent_id],
             concurrently: true,
             where: "grok_build_integration_id IS NOT NULL"
           )
  end
end
