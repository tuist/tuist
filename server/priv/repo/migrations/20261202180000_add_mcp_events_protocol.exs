defmodule Tuist.Repo.Migrations.AddMcpEventsProtocol do
  use Ecto.Migration

  def change do
    alter table(:mcp_event_subscriptions) do
      # PostgreSQL 16 uses a metadata-only constant default for existing rows.
      # Keep old writers and subscriptions on their original contract.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :protocol, :string, null: false, default: "legacy"
    end
  end
end
