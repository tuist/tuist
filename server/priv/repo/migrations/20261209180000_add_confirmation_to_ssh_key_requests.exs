defmodule Tuist.Repo.Migrations.AddConfirmationToSshKeyRequests do
  use Ecto.Migration

  # An approved request waits for the terminal that started it to type the
  # confirmation code the approving browser shows, so a link forwarded to
  # someone else never adds the forwarder's key to their profile
  # (`Tuist.Accounts.SSHKeyRequest`). The approval keeps the approver and the
  # sign-in it was made with until the terminal confirms or the request expires.
  def change do
    alter table(:ssh_key_requests) do
      add :user_id, references(:users, on_delete: :delete_all)
      add :name, :string
      add :confirmation_hash, :binary
      # A constant default is metadata-only on PostgreSQL 11 and later.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :confirmation_attempts, :integer, null: false, default: 0
      add :auth_provider, :string
      add :auth_provider_organization_id, :string
      add :auth_organization_id, :integer
      add :mfa_verified_at, :timestamptz
      add :approved_at, :timestamptz
    end
  end
end
