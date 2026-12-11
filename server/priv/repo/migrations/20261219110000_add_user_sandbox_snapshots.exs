defmodule Tuist.Repo.Migrations.AddUserSandboxSnapshots do
  use Ecto.Migration

  # The concurrent indexes cannot be built inside a transaction.
  @disable_ddl_transaction true
  @disable_migration_lock true

  # Snapshots an account takes of its own sandboxes through the API
  # (`Tuist.Sandboxes.snapshot/3`). An expiry marks one: Amp's and Claude
  # Code's snapshots expire by use instead. Every existing row has none.
  def up do
    alter table(:sandbox_disk_snapshots) do
      add :expires_at, :timestamptz
      add :name, :string
      # What the source sandbox's guest could hold (`sandboxes.guest_grant`),
      # which a sandbox created from it inherits.
      add :guest_grant, :map
      # Every existing row is NULL, so there is nothing for validation to scan.
      add :created_by_user_id, references(:users, on_delete: :nilify_all, validate: false)

      add :created_by_account_token_id,
          references(:account_tokens, type: :uuid, on_delete: :nilify_all, validate: false)
    end

    flush()

    # The account's snapshots, newest first, and the expiry sweep.
    create index(:sandbox_disk_snapshots, [:account_id, :inserted_at],
             where: "expires_at IS NOT NULL",
             name: :sandbox_disk_snapshots_user_index,
             concurrently: true
           )

    create index(:sandbox_disk_snapshots, [:expires_at],
             where: "expires_at IS NOT NULL",
             concurrently: true
           )

    # Deleting a user or an account token nilifies its snapshots through these.
    create index(:sandbox_disk_snapshots, [:created_by_user_id],
             where: "created_by_user_id IS NOT NULL",
             concurrently: true
           )

    create index(:sandbox_disk_snapshots, [:created_by_account_token_id],
             where: "created_by_account_token_id IS NOT NULL",
             concurrently: true
           )
  end

  def down do
    drop_if_exists index(:sandbox_disk_snapshots, [:created_by_account_token_id],
                     concurrently: true
                   )

    drop_if_exists index(:sandbox_disk_snapshots, [:created_by_user_id], concurrently: true)
    drop_if_exists index(:sandbox_disk_snapshots, [:expires_at], concurrently: true)

    drop_if_exists index(:sandbox_disk_snapshots, [:account_id, :inserted_at],
                     name: :sandbox_disk_snapshots_user_index,
                     concurrently: true
                   )

    # Roll back binaries first; only these new columns are removed.
    alter table(:sandbox_disk_snapshots) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :created_by_account_token_id
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :created_by_user_id
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :guest_grant
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :name
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :expires_at
    end
  end
end
