defmodule Tuist.Repo.Migrations.ConnectVaultsToChecks do
  @moduledoc """
  Lets a vault be connected to the checks of a GitHub repository
  (`Tuist.Secrets.Connection`), which `Tuist.Checks` runs with or without a
  Tuist project. Both sides keep GitHub's ID of the repository, so another one
  that takes over its name receives nothing.
  """
  use Ecto.Migration

  # Only administrators create connections, so the table is tiny.
  # excellent_migrations:safety-assured-for-this-file check_constraint_added
  # excellent_migrations:safety-assured-for-this-file index_not_concurrently
  # excellent_migrations:safety-assured-for-this-file raw_sql_executed
  # Only a rollback removes columns.
  # excellent_migrations:safety-assured-for-this-file column_removed

  def up do
    alter table(:check_runs) do
      add :github_repository_id, :bigint
    end

    alter table(:secret_vault_connections) do
      add :github_repository_id, :bigint
      add :repository, :string
    end

    drop constraint(:secret_vault_connections, :secret_vault_connections_one_target)

    # Checks name one repository and never stand for all of them. Every other
    # feature names a project, or all of them.
    create constraint(:secret_vault_connections, :secret_vault_connections_one_target,
             check: """
             CASE WHEN feature = 'checks'
               THEN github_repository_id IS NOT NULL AND repository IS NOT NULL AND project_id IS NULL AND NOT everywhere
               ELSE github_repository_id IS NULL AND repository IS NULL AND (project_id IS NULL) = everywhere
             END
             """
           )

    drop index(:secret_vault_connections, [:vault_id],
           name: :secret_vault_connections_target_index
         )

    create unique_index(
             :secret_vault_connections,
             [
               "vault_id",
               "feature",
               "coalesce(project_id, 0)",
               "coalesce(github_repository_id, 0)"
             ],
             name: :secret_vault_connections_target_index
           )
  end

  def down do
    execute "DELETE FROM secret_vault_connections WHERE feature = 'checks'"

    drop index(:secret_vault_connections, [:vault_id],
           name: :secret_vault_connections_target_index
         )

    drop constraint(:secret_vault_connections, :secret_vault_connections_one_target)

    alter table(:secret_vault_connections) do
      remove :github_repository_id
      remove :repository
    end

    create constraint(:secret_vault_connections, :secret_vault_connections_one_target,
             check: "(project_id IS NULL) = everywhere"
           )

    create unique_index(
             :secret_vault_connections,
             ["vault_id", "feature", "coalesce(project_id, 0)"],
             name: :secret_vault_connections_target_index
           )

    alter table(:check_runs) do
      remove :github_repository_id
    end
  end
end
