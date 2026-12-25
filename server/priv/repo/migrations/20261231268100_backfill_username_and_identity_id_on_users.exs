# excellent_migrations:safety-assured-for-this-file raw_sql_executed index_concurrently_without_disable_migration_lock
defmodule Tuist.Repo.Migrations.BackfillUsernameAndIdentityIdOnUsers do
  use Ecto.Migration

  # Keep Ecto's advisory lock through the schema_migrations insert so a
  # second runner never mistakes an in-progress build for a failed one.
  @disable_ddl_transaction true

  def up do
    execute(fn -> backfill(repo()) end)

    # Partial indexes keep a rename at NO KEY UPDATE. Repair interrupted
    # builds without dropping a valid index on retry.
    for field <- [:username, :identity_id] do
      name = "users_#{field}_index"

      execute(fn ->
        sql = "SELECT indisvalid FROM pg_index WHERE indexrelid = to_regclass($1)"

        if repo().query!(sql, [name]).rows == [[false]],
          do: repo().query!("DROP INDEX CONCURRENTLY #{name}")
      end)

      create_if_not_exists unique_index(:users, [field],
                             where: "#{field} IS NOT NULL",
                             concurrently: true
                           )
    end
  end

  def down do
    drop_if_exists index(:users, [:identity_id], concurrently: true)
    drop_if_exists index(:users, [:username], concurrently: true)
  end

  defp backfill(repo) do
    # A concurrent rename can fill the entire batch while UPDATE waits. The
    # outer predicate protects its spelling; only an empty selection ends us.
    {:ok, %{rows: [[remaining]]}} =
      repo.transaction(fn ->
        repo.query!("SET LOCAL lock_timeout = '1s'")
        repo.query!("SET LOCAL statement_timeout = '5s'")

        repo.query!("""
        WITH batch AS (
          SELECT a.user_id, a.id, a.name
          FROM accounts a JOIN users u ON u.id = a.user_id
          WHERE u.identity_id IS NULL
          ORDER BY a.user_id
          LIMIT 1000
        ), filled AS (
          UPDATE users SET username = batch.name, identity_id = batch.id
          FROM batch WHERE users.id = batch.user_id AND users.identity_id IS NULL
        )
        SELECT EXISTS (SELECT FROM batch)
        """)
      end)

    if remaining, do: backfill(repo), else: :ok
  end
end
