# excellent_migrations:safety-assured-for-this-file raw_sql_executed
defmodule Tuist.Repo.Migrations.BackfillUsernameAndIdentityIdOnUsers do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    execute(fn -> backfill(repo()) end)

    # An interrupted concurrent build can leave an invalid index. Rebuild it
    # on retry. Partial indexes avoid making these columns foreign key targets
    # and taking FOR UPDATE instead of NO KEY UPDATE on every rename.
    for field <- [:username, :identity_id] do
      drop_if_exists index(:users, [field], concurrently: true)
      create unique_index(:users, [field], where: "#{field} IS NOT NULL", concurrently: true)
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
