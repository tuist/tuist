defmodule Tuist.Repo.Migrations.AddUsernameAndIdentityIdToUsers do
  use Ecto.Migration

  def up do
    # Don't queue requests behind DDL waiting on a long transaction.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "SET LOCAL lock_timeout = '500ms'"

    alter table(:users) do
      add :username, :citext
      add :identity_id, :bigint
    end

    # Deploy user-first locking on every writer before enabling this trigger.
    # Handle reservations cascade on account deletion. If the person survives,
    # allow the same user or their original organization to keep the name.
    # Use the constraint old servers handle, including the suffix retry at sign-up.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
    CREATE FUNCTION copy_account_identity_to_user() RETURNS trigger AS $$
    DECLARE
      owner_row record;
    BEGIN
      -- Only username identifies the candidate. Including identity_id <> NEW.id
      -- in the lookup can scan the entire partial identity index on bulk inserts.
      SELECT id, identity_id INTO owner_row FROM users WHERE username = NEW.name;
      IF FOUND AND owner_row.id IS DISTINCT FROM NEW.user_id AND owner_row.identity_id <> NEW.id THEN
        RAISE EXCEPTION 'Account handle is reserved'
          USING ERRCODE = '23505', CONSTRAINT = 'accounts_name_reserved';
      END IF;

      IF NEW.user_id IS NOT NULL THEN
        -- Compare text so a case-only rename also updates the display spelling.
        UPDATE users SET username = NEW.name, identity_id = NEW.id
        WHERE id = NEW.user_id
          AND (username::text IS DISTINCT FROM NEW.name::text OR identity_id IS DISTINCT FROM NEW.id);
      END IF;
      RETURN NEW;
    END;
    $$ LANGUAGE plpgsql
    """

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
    CREATE TRIGGER copy_account_identity_to_user AFTER INSERT OR UPDATE OF name, user_id ON accounts
      FOR EACH ROW EXECUTE FUNCTION copy_account_identity_to_user()
    """
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "SET LOCAL lock_timeout = '500ms'"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP TRIGGER copy_account_identity_to_user ON accounts"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP FUNCTION copy_account_identity_to_user()"

    # Only roll back while accounts are authoritative and no reader depends on these copies.
    alter table(:users) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :username
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :identity_id
    end
  end
end
