defmodule Tuist.Repo.Migrations.AddSimulatorHostToSandboxes do
  use Ecto.Migration

  def change do
    alter table(:sandboxes) do
      # A constant default is metadata-only on PostgreSQL 11+, so no table rewrite.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :simulator_host, :boolean, null: false, default: false
    end
  end
end
