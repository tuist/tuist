defmodule Tuist.Repo.Migrations.AddAutomationToMcpEventSubscriptions do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    alter table(:mcp_event_subscriptions) do
      # Existing subscriptions have no automation. Enforce the reference for new writes.
      add :automation_id,
          references(:automation_alerts, type: :uuid, on_delete: :delete_all, validate: false)
    end

    create index(:mcp_event_subscriptions, [:automation_id, :event_name, :id],
             where: "automation_id IS NOT NULL",
             concurrently: true
           )
  end
end
