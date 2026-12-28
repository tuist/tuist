defmodule Tuist.Repo.Migrations.AddReceivesSecretsToRunnerRemoteBuilds do
  use Ecto.Migration

  # Whether the build gets the account's build secrets: only when whoever
  # queued it may manage them. Builds queued before this run without them.
  def change do
    alter table(:runner_remote_builds) do
      # PostgreSQL 16 stores this constant default without rewriting existing rows.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :receives_secrets, :boolean, null: false, default: false
    end
  end
end
