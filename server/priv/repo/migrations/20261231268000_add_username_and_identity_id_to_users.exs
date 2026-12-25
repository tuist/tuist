defmodule Tuist.Repo.Migrations.AddUsernameAndIdentityIdToUsers do
  @moduledoc """
  Gives users their own username and identity ID, which so far only their
  account row held. `identity_id` is that account's ID: login tokens and
  "ran by" records store it, so they keep resolving to the person once the
  account is no longer theirs.
  """
  use Ecto.Migration

  # They hold an identity ID, which outlives the account it came from.
  @credits [
    previews: :created_by_account_id,
    account_tokens: :created_by_account_id,
    artifact_publications: :created_by_account_id,
    snapshot_commits: :approved_by_account_id,
    snapshot_commits: :rejected_by_account_id,
    snapshot_builds: :approved_by_account_id,
    snapshot_builds: :rejected_by_account_id
  ]

  def up do
    for {table, column} <- @credits, do: drop(constraint(table, "#{table}_#{column}_fkey"))

    alter table(:users) do
      add :username, :citext
      add :identity_id, :bigint
    end

    # Servers that only know the account row keep creating and renaming users
    # during a rolling deploy, so the database copies what they write. The
    # comparison is on text because citext ignores a change of casing.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
    CREATE FUNCTION copy_account_identity_to_user() RETURNS trigger AS $$
    BEGIN
      UPDATE users
      SET username = NEW.name, identity_id = NEW.id
      WHERE id = NEW.user_id
        AND (username::text IS DISTINCT FROM NEW.name::text OR identity_id IS DISTINCT FROM NEW.id);
      RETURN NEW;
    END;
    $$ LANGUAGE plpgsql;
    """

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
    CREATE TRIGGER copy_account_identity_to_user AFTER INSERT OR UPDATE OF name, user_id ON accounts
      FOR EACH ROW WHEN (NEW.user_id IS NOT NULL) EXECUTE FUNCTION copy_account_identity_to_user();
    """

    # Who an account ID credits, for `Tuist.Accounts.Actor`. The second half also
    # names people whose identity ID is not filled in yet.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
    CREATE VIEW account_actors AS
      SELECT identity_id AS id, username AS name, id AS user_id
      FROM users
      WHERE identity_id IS NOT NULL
      UNION ALL
      SELECT a.id, a.name, a.user_id
      FROM accounts a
      WHERE NOT EXISTS (SELECT 1 FROM users u WHERE u.identity_id = a.id);
    """
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP VIEW account_actors"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP TRIGGER copy_account_identity_to_user ON accounts"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP FUNCTION copy_account_identity_to_user()"

    alter table(:users) do
      remove :username
      remove :identity_id
    end
  end
end
