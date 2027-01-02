defmodule Tuist.Repo.Migrations.PreserveCrossWorkspacePreviews do
  use Ecto.Migration

  def change do
    # Replace only the author constraint, in one transaction. The project
    # remains responsible for deleting its own previews.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "SET LOCAL lock_timeout = '1s'", "SET LOCAL lock_timeout = '1s'"

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute constraint_sql("SET NULL"), constraint_sql("CASCADE")
  end

  defp constraint_sql(action) do
    """
    ALTER TABLE previews DROP CONSTRAINT previews_created_by_account_id_fkey,
      ADD CONSTRAINT previews_created_by_account_id_fkey FOREIGN KEY (created_by_account_id)
      REFERENCES accounts(id) ON DELETE #{action} NOT VALID
    """
  end
end
