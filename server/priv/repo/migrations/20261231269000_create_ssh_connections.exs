defmodule Tuist.Repo.Migrations.CreateSSHConnections do
  use Ecto.Migration

  def up do
    # The referencing table is empty. Bound the wait for concurrent writes
    # to the parent tables while PostgreSQL installs the foreign keys.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "SET LOCAL lock_timeout = '1s'"

    create table(:ssh_connections, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :key_id, references(:user_ssh_keys, type: :uuid, on_delete: :delete_all), null: false
      add :role_id, references(:roles, on_delete: :delete_all), null: false
      add :session_id, references(:users_tokens, on_delete: :delete_all)
      add :transport_hash, :binary, null: false
      add :confirmation_hash, :binary
      add :confirmed_at, :timestamptz
      add :expires_at, :timestamptz, null: false
    end

    # These indexes are built on a new, empty table.
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:ssh_connections, [:key_id, :transport_hash])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:ssh_connections, [:role_id])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:ssh_connections, [:session_id])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:ssh_connections, [:expires_at])
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "SET LOCAL lock_timeout = '1s'"

    # Only short-lived SSH confirmations are discarded, never the keys.
    # excellent_migrations:safety-assured-for-next-line table_dropped
    drop table(:ssh_connections)
  end
end
