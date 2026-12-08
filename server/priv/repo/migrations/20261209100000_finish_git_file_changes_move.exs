defmodule Tuist.Repo.Migrations.FinishGitFileChangesMove do
  @moduledoc """
  Every repository keeps its file changes in PostgreSQL, and nothing reads
  `git_repositories.file_changes_store` any more. The servers of the
  previous release, which keep serving while this runs, still read it, so
  it defaults to `postgres` (a repository a new server creates meanwhile
  stays on PostgreSQL for them) and is dropped in a later release, with
  `git_commit_listings.diff_staged_at`.

  A server upgraded past the release that moved them without running it
  still has repositories on ClickHouse (`file_changes_store` nil): their
  listings point at rows PostgreSQL doesn't have, so they are deleted and
  the clients upload those commits' files again, and the move's queued job,
  whose worker no longer exists, is removed.
  """
  use Ecto.Migration

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE git_repositories ALTER COLUMN file_changes_store SET DEFAULT 'postgres'")

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    DELETE FROM git_commit_listings l USING git_repositories r
    WHERE r.id = l.repository_id AND r.file_changes_store IS NULL
    """)

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(
      "UPDATE git_repositories SET file_changes_store = 'postgres' WHERE file_changes_store IS NULL"
    )

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    DELETE FROM oban_jobs
    WHERE worker = 'Tuist.GitHistory.Workers.FileChangesBackfillWorker'
      AND state IN ('available', 'scheduled', 'retryable')
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("ALTER TABLE git_repositories ALTER COLUMN file_changes_store DROP DEFAULT")
  end
end
