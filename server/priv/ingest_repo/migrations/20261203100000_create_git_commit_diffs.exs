defmodule Tuist.IngestRepo.Migrations.CreateGitCommitDiffs do
  @moduledoc """
  A commit's files as uploaded by a client that diffed them against a commit
  whose file changes are written (`base_sha`): one row per changed path, an
  empty `git_blob_id` for a path the commit deleted, and `mode` 0 when the
  client didn't say (a coverage-based selection diff, whose path keeps the
  base's mode). Like `git_commit_files`, only where the commit's file changes
  (`git_file_changes`) are written from, minutes after it arrives, so it is
  kept two days.
  """
  use Ecto.Migration

  alias Tuist.IngestRepo.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    execute("""
    CREATE TABLE IF NOT EXISTS git_commit_diffs
    (
      `repository_id` Int64,
      `sha` String,
      `base_sha` String,
      `path` String CODEC(ZSTD(1)),
      `status` LowCardinality(String),
      `git_blob_id` String DEFAULT '',
      `mode` UInt32 DEFAULT 0,
      `inserted_at` DateTime64(6) DEFAULT now()
    )
    ENGINE = #{Migration.engine("ReplacingMergeTree(inserted_at)")}
    PARTITION BY toYYYYMM(inserted_at)
    ORDER BY (repository_id, sha, base_sha, path)
    TTL toDateTime(inserted_at) + INTERVAL 2 DAY
    """)
  end

  def down do
    execute("DROP TABLE IF EXISTS git_commit_diffs")
  end
end
