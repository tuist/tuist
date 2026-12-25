defmodule Tuist.Repo.Migrations.AddIdentityIdToUsers do
  use Ecto.Migration

  def up do
    # Don't queue requests behind DDL waiting on a long transaction.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "SET LOCAL lock_timeout = '500ms'"

    alter table(:users) do
      add :identity_id, :bigint
    end

    # Old and new writers link the person through accounts.user_id. A rename
    # must not acquire a user lock while holding the account lock.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
    CREATE FUNCTION copy_account_identity_to_user() RETURNS trigger AS $$
    BEGIN
      UPDATE users SET identity_id = NEW.id
      WHERE id = NEW.user_id AND identity_id IS DISTINCT FROM NEW.id;
      RETURN NEW;
    END;
    $$ LANGUAGE plpgsql
    """

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
    CREATE TRIGGER copy_account_identity_to_user AFTER INSERT OR UPDATE OF user_id ON accounts
      FOR EACH ROW WHEN (NEW.user_id IS NOT NULL) EXECUTE FUNCTION copy_account_identity_to_user()
    """
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "SET LOCAL lock_timeout = '500ms'"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP TRIGGER copy_account_identity_to_user ON accounts"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP FUNCTION copy_account_identity_to_user()"

    # Only roll back while accounts are authoritative and no reader depends on this ID.
    alter table(:users) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :identity_id
    end
  end
end
