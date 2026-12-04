defmodule Tuist.Repo.Migrations.AddSandboxMemberLimits do
  use Ecto.Migration

  # The concurrent index cannot be built inside a transaction, and the
  # constraints are validated after their DDL lock is released.
  @disable_ddl_transaction true
  @disable_migration_lock true

  # Per-member sandbox limits (`Tuist.Sandboxes.Concurrency`): the Tuist user
  # a sandbox counts against, and how many running sandboxes each member of
  # the account may hold. The limit is off on every account until an account
  # admin turns it on, and every existing sandbox has no creator.
  def up do
    alter table(:sandboxes) do
      # Every existing row is NULL, so there is nothing for validation to scan;
      # new rows are still checked.
      add :created_by_user_id, references(:users, on_delete: :nilify_all, validate: false)
    end

    alter table(:accounts) do
      # A constant default is stored in the catalog (PostgreSQL 11+): no rewrite.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :sandbox_member_limit_enabled, :boolean, null: false, default: false
      add :sandbox_member_running_limit, :integer
    end

    flush()

    # Deleting a user nilifies their sandboxes through this index, and
    # admission counts a member's running sandboxes by it.
    create index(:sandboxes, [:account_id, :created_by_user_id],
             where: "created_by_user_id IS NOT NULL",
             concurrently: true
           )

    # NOT VALID avoids a table scan under the DDL lock; validation follows separately.
    # excellent_migrations:safety-assured-for-next-line check_constraint_added
    create constraint(:accounts, :accounts_sandbox_member_running_limit_positive,
             check: "sandbox_member_running_limit > 0",
             validate: false
           )

    # The limit is kept while it is off, so turning it back on restores it,
    # but it can only be on with a limit.
    # excellent_migrations:safety-assured-for-next-line check_constraint_added
    create constraint(:accounts, :accounts_sandbox_member_limit_set_when_enabled,
             check:
               "NOT sandbox_member_limit_enabled OR sandbox_member_running_limit IS NOT NULL",
             validate: false
           )

    flush()

    for constraint <- [
          :accounts_sandbox_member_running_limit_positive,
          :accounts_sandbox_member_limit_set_when_enabled
        ] do
      # excellent_migrations:safety-assured-for-next-line raw_sql_executed
      execute "ALTER TABLE accounts VALIDATE CONSTRAINT #{constraint}"
    end
  end

  def down do
    drop_if_exists index(:sandboxes, [:account_id, :created_by_user_id], concurrently: true)

    # Roll back binaries first; only these new settings are removed.
    alter table(:accounts) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :sandbox_member_limit_enabled
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :sandbox_member_running_limit
    end

    alter table(:sandboxes) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :created_by_user_id
    end
  end
end
