defmodule Tuist.Repo.Migrations.AddRepositorySetups do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # A repository setup (`kind` `repository_setup`) is an agent environment
  # that holds only a repository and the macOS setup script that prepares
  # the Macs created for it through the sandbox API. It has no Anthropic
  # environment, so those two columns become optional; one setup per
  # account and repository.
  def up do
    alter table(:sandbox_agent_environments) do
      add :repository, :text

      # Dropping NOT NULL only changes the catalog; the table is not rewritten.
      # excellent_migrations:safety-assured-for-next-line column_type_changed
      modify :anthropic_environment_id, :string, null: true, from: {:string, null: false}
      # excellent_migrations:safety-assured-for-next-line column_type_changed
      modify :environment_key, :binary, null: true, from: {:binary, null: false}
    end

    create unique_index(:sandbox_agent_environments, [:account_id, :repository],
             name: :sandbox_agent_environments_repository_setup_index,
             where: "kind = 'repository_setup'",
             concurrently: true
           )
  end

  def down do
    drop index(:sandbox_agent_environments, [:account_id, :repository],
           name: :sandbox_agent_environments_repository_setup_index,
           concurrently: true
         )

    # Repository setups have no Anthropic environment. Their snapshots keep
    # their rows with the environment nilified and expire as usual.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DELETE FROM sandbox_agent_environments WHERE kind = 'repository_setup'"

    alter table(:sandbox_agent_environments) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :repository
      # excellent_migrations:safety-assured-for-next-line column_type_changed not_null_added
      modify :anthropic_environment_id, :string, null: false, from: {:string, null: true}
      # excellent_migrations:safety-assured-for-next-line column_type_changed not_null_added
      modify :environment_key, :binary, null: false, from: {:binary, null: true}
    end
  end
end
