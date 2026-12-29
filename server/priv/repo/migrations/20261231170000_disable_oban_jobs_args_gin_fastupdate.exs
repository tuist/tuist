defmodule Tuist.Repo.Migrations.DisableObanJobsArgsGinFastupdate do
  use Ecto.Migration

  # With `fastupdate` on, new `oban_jobs_args_index` entries go to an
  # unsorted pending list that every lookup reads in full, and the planner
  # charges each pending page to the index's cost. Inserts flush the list
  # at gin_pending_list_limit (4 MB), but they skip the flush while VACUUM,
  # autovacuum or ANALYZE is merging it, so a slow merge lets it grow
  # without bound. On 2026-12-16 it reached about 48 MB, the index looked
  # dearer than a full scan of oban_jobs, and every unique-job check scanned
  # the table: two production outages. With fastupdate off, inserts write
  # straight into the index and there is no list to grow. Oban's insert
  # rate makes the per-insert cost negligible.
  #
  # Changing fastupdate takes ACCESS EXCLUSIVE on the index, which every
  # oban_jobs insert and lookup needs, so give up after 5 s instead of
  # queuing them behind it. log_autovacuum_min_duration = 0 makes every
  # autovacuum of the table log its timing, which nothing recorded during
  # the incident. Both are reloptions: no rewrite, instant once locked.
  # Entries already pending (at most the 4 MB limit) stay until the next
  # autovacuum merges them; merging here would hold the exclusive lock.
  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "SET LOCAL lock_timeout = '5s'"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "ALTER INDEX IF EXISTS oban_jobs_args_index SET (fastupdate = off)"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "ALTER TABLE oban_jobs SET (log_autovacuum_min_duration = 0)"
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "SET LOCAL lock_timeout = '5s'"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "ALTER INDEX IF EXISTS oban_jobs_args_index RESET (fastupdate)"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "ALTER TABLE oban_jobs RESET (log_autovacuum_min_duration)"
  end
end
