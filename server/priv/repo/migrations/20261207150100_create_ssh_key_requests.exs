defmodule Tuist.Repo.Migrations.CreateSshKeyRequests do
  use Ecto.Migration

  # A key `ssh tuist.run` does not know yet, waiting up to ten minutes for a
  # signed-in member to add it from the link the terminal shows
  # (`Tuist.Accounts.SSHKeyRequest`). Only the code's hash is stored.
  def change do
    create table(:ssh_key_requests, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :code_hash, :binary, null: false
      add :public_key, :text, null: false
      add :fingerprint, :string, null: false
      # The address the SSH client connected from, shown on the page.
      add :remote_ip, :string
      add :expires_at, :timestamptz, null: false

      timestamps(type: :timestamptz, updated_at: false)
    end

    # The table is created empty in the same transaction; no existing
    # readers or writers can be blocked while its indexes are built.
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:ssh_key_requests, [:code_hash])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:ssh_key_requests, [:expires_at])
  end
end
