defmodule Tuist.Repo.Migrations.AddOrganizationDeletedAtToAccounts do
  use Ecto.Migration

  # Set when a person deletes the organization they got at sign-up. The row
  # stays as their username and authorship, and owns nothing from then on.
  def change do
    # Every query on `accounts` queues behind a waiting ALTER, so give up and
    # let the deploy retry instead of waiting for a long transaction.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "SET LOCAL lock_timeout = '5s'", "SET LOCAL lock_timeout = '5s'"

    alter table(:accounts) do
      add :organization_deleted_at, :timestamptz
    end
  end
end
