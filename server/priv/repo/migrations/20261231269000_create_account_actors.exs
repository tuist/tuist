# excellent_migrations:safety-assured-for-this-file raw_sql_executed
defmodule Tuist.Repo.Migrations.CreateAccountActors do
  use Ecto.Migration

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
    execute "SET LOCAL lock_timeout = '500ms'"

    # Both branches must use the same ID type so page-sized IN filters can
    # reach the indexes below the UNION ALL.
    execute """
    CREATE VIEW account_actors AS
      SELECT identity_id AS id, username AS name, id AS user_id
      FROM users WHERE identity_id IS NOT NULL
      UNION ALL
      SELECT a.id, a.name, a.user_id FROM accounts a
      WHERE NOT EXISTS (SELECT 1 FROM users u WHERE u.identity_id = a.id)
    """

    # An identity may outlive its account. Lock the credited row against
    # concurrent deletion, including for writes from the previous release.
    # The snapshot processor cannot lock users itself. Restrict the owner's
    # privileges to these triggers and resolve tables in the migration schema.
    %{rows: [[schema]]} = repo().query!("SELECT quote_ident(current_schema())")

    for column <- Keyword.values(@credits) |> Enum.uniq() do
      execute """
      CREATE FUNCTION check_#{column}() RETURNS trigger AS $$
      BEGIN
        PERFORM 1 FROM users WHERE identity_id = NEW.#{column} FOR KEY SHARE;
        IF NOT FOUND THEN
          PERFORM 1 FROM accounts WHERE id = NEW.#{column} FOR KEY SHARE;
          IF NOT FOUND THEN
            RAISE foreign_key_violation USING MESSAGE = 'Unknown author', CONSTRAINT = TG_NAME;
          END IF;
        END IF;
        RETURN NEW;
      END;
      $$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, #{schema}, pg_temp
      """

      execute "REVOKE ALL ON FUNCTION check_#{column}() FROM PUBLIC"
    end

    # No table scan on upgrade. Preserve the previous CASCADE for previews
    # and SET NULL for the other credits when the author goes away.
    execute """
    CREATE FUNCTION delete_actor_credits() RETURNS trigger AS $$
    DECLARE actor_id bigint;
    BEGIN
      IF TG_TABLE_NAME = 'accounts' THEN
        actor_id := OLD.id;
        IF EXISTS (SELECT 1 FROM users WHERE identity_id = actor_id) THEN
          RETURN OLD;
        END IF;
      ELSE
        actor_id := OLD.identity_id;
      END IF;
      DELETE FROM previews WHERE created_by_account_id = actor_id;
      UPDATE account_tokens SET created_by_account_id = NULL WHERE created_by_account_id = actor_id;
      UPDATE artifact_publications SET created_by_account_id = NULL WHERE created_by_account_id = actor_id;
      UPDATE snapshot_commits SET approved_by_account_id = NULL WHERE approved_by_account_id = actor_id;
      UPDATE snapshot_commits SET rejected_by_account_id = NULL WHERE rejected_by_account_id = actor_id;
      UPDATE snapshot_builds SET approved_by_account_id = NULL WHERE approved_by_account_id = actor_id;
      UPDATE snapshot_builds SET rejected_by_account_id = NULL WHERE rejected_by_account_id = actor_id;
      RETURN OLD;
    END;
    $$ LANGUAGE plpgsql
    """

    for table <- [:accounts, :users] do
      execute "CREATE TRIGGER delete_actor_credits AFTER DELETE ON #{table} FOR EACH ROW EXECUTE FUNCTION delete_actor_credits()"
    end

    for {table, column} <- @credits do
      drop constraint(table, "#{table}_#{column}_fkey")

      execute """
      CREATE TRIGGER #{table}_#{column}_fkey BEFORE INSERT OR UPDATE OF #{column} ON #{table}
      FOR EACH ROW WHEN (NEW.#{column} IS NOT NULL) EXECUTE FUNCTION check_#{column}()
      """
    end
  end

  # Roll the application back first. Validation deliberately fails atomically
  # rather than erasing credits if a later release has removed personal accounts.
  def down do
    execute "SET LOCAL lock_timeout = '500ms'"

    for {table, column} <- @credits do
      execute "DROP TRIGGER #{table}_#{column}_fkey ON #{table}"
      action = if table == :previews, do: "CASCADE", else: "SET NULL"

      execute """
      ALTER TABLE #{table} ADD CONSTRAINT #{table}_#{column}_fkey
      FOREIGN KEY (#{column}) REFERENCES accounts(id) ON DELETE #{action}
      """
    end

    for column <- Keyword.values(@credits) |> Enum.uniq(),
        do: execute("DROP FUNCTION check_#{column}()")

    for table <- [:accounts, :users], do: execute("DROP TRIGGER delete_actor_credits ON #{table}")
    execute "DROP FUNCTION delete_actor_credits()"
    execute "DROP VIEW account_actors"
  end
end
