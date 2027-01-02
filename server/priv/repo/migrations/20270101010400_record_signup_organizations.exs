defmodule Tuist.Repo.Migrations.RecordSignupOrganizations do
  use Ecto.Migration

  def change do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "SET LOCAL lock_timeout = '1s'", "SET LOCAL lock_timeout = '1s'"

    alter table(:accounts) do
      # PostgreSQL 11+ stores a constant default in metadata without rewriting existing rows.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :signup_organization, :boolean, null: false, default: false
    end
  end
end
