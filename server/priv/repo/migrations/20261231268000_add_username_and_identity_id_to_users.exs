defmodule Tuist.Repo.Migrations.AddUsernameAndIdentityIdToUsers do
  use Ecto.Migration

  def change do
    # Don't queue requests behind DDL waiting on a long transaction.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "SET LOCAL lock_timeout = '500ms'", "SET LOCAL lock_timeout = '500ms'"

    alter table(:users) do
      add :username, :citext
      add :identity_id, :bigint
    end

    # Deploy user-first locking on every writer before enabling this trigger.
    # Compare text so a case-only rename also updates the display spelling.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
            CREATE FUNCTION copy_account_identity_to_user() RETURNS trigger AS $$
            BEGIN
              UPDATE users SET username = NEW.name, identity_id = NEW.id
              WHERE id = NEW.user_id
                AND (username::text IS DISTINCT FROM NEW.name::text OR identity_id IS DISTINCT FROM NEW.id);
              RETURN NEW;
            END;
            $$ LANGUAGE plpgsql
            """,
            "DROP FUNCTION copy_account_identity_to_user()"

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
            CREATE TRIGGER copy_account_identity_to_user AFTER INSERT OR UPDATE OF name, user_id ON accounts
              FOR EACH ROW WHEN (NEW.user_id IS NOT NULL) EXECUTE FUNCTION copy_account_identity_to_user()
            """,
            "DROP TRIGGER copy_account_identity_to_user ON accounts"
  end
end
