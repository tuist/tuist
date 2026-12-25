# excellent_migrations:safety-assured-for-this-file raw_sql_executed index_concurrently_without_disable_migration_lock
defmodule Tuist.Repo.Migrations.BackfillIdentityIdOnUsers do
  use Ecto.Migration

  # Keep Ecto's advisory lock through the schema_migrations insert so a
  # second runner never mistakes an in-progress build for a failed one.
  @disable_ddl_transaction true

  def up do
    execute(fn -> backfill(repo(), nil) end)

    # Repair an interrupted build without dropping a valid index on retry.
    execute(fn ->
      sql =
        "SELECT indisvalid FROM pg_index WHERE indexrelid = to_regclass('users_identity_id_index')"

      if repo().query!(sql).rows == [[false]] do
        repo().query!("DROP INDEX CONCURRENTLY users_identity_id_index", [], timeout: :infinity)
      end
    end)

    create_if_not_exists unique_index(:users, [:identity_id],
                           where: "identity_id IS NOT NULL",
                           concurrently: true
                         )
  end

  def down do
    drop_if_exists index(:users, [:identity_id], concurrently: true)
  end

  defp backfill(repo, cursor) do
    # Walk accounts_user_id_index in bounded pages, including already filled
    # rows on retry. Advance by the last selected ID even if nothing changed.
    {:ok, %{rows: [[last_id]]}} =
      repo.transaction(fn ->
        repo.query!("SET LOCAL lock_timeout = '1s'")
        repo.query!("SET LOCAL statement_timeout = '5s'")

        repo.query!(
          """
          WITH batch AS (
            SELECT user_id, id FROM accounts
            WHERE user_id IS NOT NULL AND ($1::bigint IS NULL OR user_id > $1)
            ORDER BY user_id
            LIMIT 1000
          ), filled AS (
            UPDATE users SET identity_id = batch.id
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
