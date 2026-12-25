# excellent_migrations:safety-assured-for-this-file raw_sql_executed index_concurrently_without_disable_migration_lock
defmodule Tuist.Repo.Migrations.BackfillUsernameAndIdentityIdOnUsers do
  use Ecto.Migration

  # Keep Ecto's advisory lock through the schema_migrations insert so a
  # second runner never mistakes an in-progress build for a failed one.
  @disable_ddl_transaction true

  def up do
    execute(fn -> backfill(repo(), nil) end)

    # Partial indexes keep a rename at NO KEY UPDATE. Repair interrupted
    # builds without dropping a valid index on retry.
    for field <- [:username, :identity_id] do
      name = "users_#{field}_index"

      execute(fn ->
        sql = "SELECT indisvalid FROM pg_index WHERE indexrelid = to_regclass($1)"

        if repo().query!(sql, [name]).rows == [[false]],
          do: repo().query!("DROP INDEX CONCURRENTLY #{name}", [], timeout: :infinity)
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

  defp backfill(repo, cursor) do
    # Walk accounts_user_id_index in bounded pages, including already filled
    # rows on retry. A concurrent rename can fill the whole page while we wait,
    # so advance by the last selected ID even when the UPDATE writes nothing.
    {:ok, %{rows: [[last_id]]}} =
      repo.transaction(fn ->
        repo.query!("SET LOCAL lock_timeout = '1s'")
        repo.query!("SET LOCAL statement_timeout = '5s'")

        repo.query!(
          """
          WITH batch AS (
            SELECT user_id, id, name FROM accounts
            WHERE user_id IS NOT NULL AND ($1::bigint IS NULL OR user_id > $1)
            ORDER BY user_id
            LIMIT 1000
          ), filled AS (
            UPDATE users SET username = batch.name, identity_id = batch.id
            FROM batch WHERE users.id = batch.user_id AND users.identity_id IS NULL
          )
          SELECT max(user_id) FROM batch
          """,
          [cursor],
          prepare: :unnamed
        )
      end)

    if last_id, do: backfill(repo, last_id), else: :ok
  end
end
