defmodule Tuist.Repo.Migrations.AddActivationProvenanceToSandboxCommands do
  use Ecto.Migration

  def change do
    alter table(:sandbox_commands) do
      # PostgreSQL stores the constant default without rewriting existing rows.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :track_activation, :boolean, default: false, null: false
    end
  end
end
