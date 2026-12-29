defmodule Tuist.Repo.Migrations.CreateUserSshKeys do
  use Ecto.Migration

  # SSH public keys a user adds to their profile to reach their accounts'
  # sandboxes with plain `ssh` (`Tuist.Accounts.UserSSHKey`). A key belongs to
  # one user, so the fingerprint alone identifies who is connecting.
  def change do
    create table(:user_ssh_keys, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :public_key, :text, null: false
      add :fingerprint, :string, null: false
      add :last_used_at, :timestamptz
      # The sign-in that added the key, so each connection rechecks the
      # target organization's current SSO and two-factor policy against it.
      add :auth_provider, :string
      add :auth_provider_organization_id, :string
      add :auth_organization_id, :bigint
      add :mfa_verified_at, :timestamptz

      timestamps(type: :timestamptz)
    end

    # The table is created empty in the same transaction; no existing
    # readers or writers can be blocked while its indexes are built.
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:user_ssh_keys, [:fingerprint])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:user_ssh_keys, [:user_id])
  end
end
