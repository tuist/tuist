defmodule Tuist.Repo.Migrations.AddSandboxCreatorOnlyAccess do
  use Ecto.Migration

  # The concurrent index cannot be built inside a transaction.
  @disable_ddl_transaction true
  @disable_migration_lock true

  # Creator-only guest access (`Tuist.Sandboxes.creator_access?/2`): whether
  # only the creator of a plain sandbox may reach inside it, off on every
  # account until an account admin turns it on, and the account token that
  # created a sandbox no user created. Every existing sandbox has none.
  def up do
    alter table(:sandboxes) do
      # Every existing row is NULL, so there is nothing for validation to scan;
      # new rows are still checked.
      add :created_by_account_token_id,
          references(:account_tokens, type: :uuid, on_delete: :nilify_all, validate: false)
    end

    alter table(:accounts) do
      # A constant default is stored in the catalog (PostgreSQL 11+): no rewrite.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :sandbox_creator_only_access, :boolean, null: false, default: false
    end

    flush()

    # Deleting an account token nilifies its sandboxes through this index.
    create index(:sandboxes, [:created_by_account_token_id],
             where: "created_by_account_token_id IS NOT NULL",
             concurrently: true
           )
  end

  def down do
    drop_if_exists index(:sandboxes, [:created_by_account_token_id], concurrently: true)

    # Roll back binaries first; only these new columns are removed.
    alter table(:accounts) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :sandbox_creator_only_access
    end

    alter table(:sandboxes) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :created_by_account_token_id
    end
  end
end
