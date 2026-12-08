defmodule Tuist.Repo.Migrations.CreateSandboxPorts do
  use Ecto.Migration

  def change do
    create table(:sandbox_ports, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :sandbox_id, references(:sandboxes, type: :uuid, on_delete: :delete_all), null: false
      add :port, :integer, null: false
      timestamps(type: :timestamptz)
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:sandbox_ports, [:sandbox_id, :port])
    # excellent_migrations:safety-assured-for-next-line check_constraint_added
    create constraint(:sandbox_ports, :valid_port, check: "port BETWEEN 1 AND 65535")

    create table(:sandbox_port_sessions, primary_key: false) do
      add :id, :uuid, primary_key: true

      add :sandbox_port_id, references(:sandbox_ports, type: :uuid, on_delete: :delete_all),
        null: false

      add :user_token_id, references(:users_tokens, on_delete: :delete_all), null: false
      add :token_hash, :binary, null: false
      add :challenge, :string
      add :expires_at, :timestamptz, null: false
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:sandbox_port_sessions, [:token_hash])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:sandbox_port_sessions, [:sandbox_port_id])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:sandbox_port_sessions, [:user_token_id])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:sandbox_port_sessions, [:expires_at])
  end
end
