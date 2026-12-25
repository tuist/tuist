# Writes only the two columns the previous migration added, in batches that each
# hold their row locks for one statement.
# excellent_migrations:safety-assured-for-this-file raw_sql_executed
defmodule Tuist.Repo.Migrations.BackfillUsernameAndIdentityIdOnUsers do
  @moduledoc """
  Copies every user's username and identity ID from their account. Each batch
  commits on its own and takes only users without an identity ID, so a run that
  stops continues where it left off.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  @batch_size 1000

  def up do
    execute(fn -> backfill(repo(), @batch_size) end)

    create_if_not_exists unique_index(:users, [:username], concurrently: true)
    create_if_not_exists unique_index(:users, [:identity_id], concurrently: true)
  end

  def down do
    drop_if_exists index(:users, [:identity_id], concurrently: true)
    drop_if_exists index(:users, [:username], concurrently: true)
  end

  @doc false
  def backfill(repo, batch_size) do
    # A rename that commits while a batch waits for its user has already copied
    # the new name, and the batch then skips that user.
    %{num_rows: updated} =
      repo.query!(
        """
        UPDATE users
        SET username = batch.name, identity_id = batch.account_id
        FROM (
          SELECT a.user_id, a.id AS account_id, a.name
          FROM accounts a
          JOIN users u ON u.id = a.user_id
          WHERE u.identity_id IS NULL
          ORDER BY a.user_id
          LIMIT $1
        ) AS batch
        WHERE users.id = batch.user_id AND users.identity_id IS NULL
        """,
        [batch_size],
        timeout: :infinity
      )

    if updated > 0, do: backfill(repo, batch_size), else: :ok
  end
end
