defmodule Tuist.IngestRepo.Migrations.CreateTestEvidenceTables do
  @moduledoc """
  Content-addressed per-test evidence for coverage-based test selection and
  coverage carry (`Tuist.TestImpactAnalysis.TestEvidence`): a test's
  evidence is matched by the content of the files it executed, not by the
  commit it ran at.

  - `test_evidence_filesets`: each distinct set of repository paths a test,
    its suite's setup and its suite's test files executed, once per project
    (`fileset_id`, a hash of the sorted paths), and which of them are test
    code (`test_paths`), whose lines coverage carry leaves out.
  - `test_evidence_versions`: one row per distinct version of a test in a
    scope (scheme and platform hashed into `scope`): its file set and
    `state_digest`, a hash of those paths' Git blobs in path order when the
    test ran, first written when a run first sees it (`created_at`, which
    orders a test's versions), and again by every run that passes on it
    (`confirmed_at`, which keeps a version confirmed every day from
    expiring).
  - `test_evidence_confirmations`: the version's result at one commit, and
    for a pass the line sets its test and its suite's setup ran
    (`test_line_set`, `suite_line_set`, 0 for none, in the week `epoch` of
    `test_impact_line_sets`). Status is last-writer-wins by the run's
    `recorded_at`: a pass writes `passed`, a failure writes `failed` for each
    of the test's newest versions, so the test runs until it passes again.
  - `test_impact_run_selected`: the tests each impact run's decision
    selected, with the reason and the changed file that matched, and the
    skipped ones whose module gained a file (`unaffected`, with that file).
    The other skipped tests are the baseline runs' tests in the requested
    modules that aren't here.

  - `coverage_commit_carry`: where a commit's published reported coverage
    reads its carried lines from (`Tuist.Tests.Coverage.Reported`): the
    fold's carry plan, one row per commit version, so a file's page reads
    its lines without folding again, and after the versions it was planned
    from are gone.

  Only each test's newest 50 versions per scope are kept: a fold deletes
  older ones with their confirmations (`TestEvidence.record/2`). Everything
  else expires 31 days after it was last recorded.
  """
  use Ecto.Migration

  alias Tuist.IngestRepo.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    CREATE TABLE IF NOT EXISTS test_evidence_filesets
    (
      `project_id` Int64,
      `fileset_id` UInt64,
      `paths` Array(String) CODEC(ZSTD(3)),
      `test_paths` Array(String) CODEC(ZSTD(3)),
      `recorded_at` DateTime64(6)
    )
    ENGINE = #{Migration.engine("ReplacingMergeTree(recorded_at)")}
    ORDER BY (project_id, fileset_id)
    TTL toDateTime(recorded_at) + INTERVAL 31 DAY
    """)

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    CREATE TABLE IF NOT EXISTS test_evidence_versions
    (
      `project_id` Int64,
      `scope` UInt64,
      `test_case_id` UUID,
      `fileset_id` UInt64,
      `state_digest` UInt64,
      `module_name` LowCardinality(String),
      `suite_name` String CODEC(ZSTD(3)),
      `created_at` DateTime64(6),
      `confirmed_at` DateTime64(6)
    )
    ENGINE = #{Migration.engine("ReplacingMergeTree(confirmed_at)")}
    ORDER BY (project_id, scope, test_case_id, fileset_id, state_digest)
    TTL toDateTime(confirmed_at) + INTERVAL 31 DAY
    """)

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    CREATE TABLE IF NOT EXISTS test_evidence_confirmations
    (
      `project_id` Int64,
      `scope` UInt64,
      `test_case_id` UUID,
      `fileset_id` UInt64,
      `state_digest` UInt64,
      `commit_sha` String,
      `status` Enum8('passed' = 1, 'failed' = 2),
      `test_run_id` UUID,
      `epoch` Date,
      `test_line_set` UInt64,
      `suite_line_set` UInt64,
      `recorded_at` DateTime64(6)
    )
    ENGINE = #{Migration.engine("ReplacingMergeTree(recorded_at)")}
    ORDER BY (project_id, scope, test_case_id, fileset_id, state_digest, commit_sha)
    TTL toDateTime(recorded_at) + INTERVAL 31 DAY
    """)

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    CREATE TABLE IF NOT EXISTS test_impact_run_selected
    (
      `project_id` Int64,
      `test_impact_run_id` UUID,
      `test_case_id` UUID,
      `module_name` LowCardinality(String),
      `suite_name` String CODEC(ZSTD(3)),
      `reason` LowCardinality(String),
      `matched_path` String CODEC(ZSTD(3)),
      `inserted_at` DateTime64(6)
    )
    ENGINE = #{Migration.engine("ReplacingMergeTree(inserted_at)")}
    ORDER BY (project_id, test_impact_run_id, test_case_id)
    TTL toDateTime(inserted_at) + INTERVAL 31 DAY
    """)

    # The plan's groups are aligned arrays, nearest source first.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    CREATE TABLE IF NOT EXISTS coverage_commit_carry
    (
      `project_id` Int64,
      `git_commit_sha` String,
      `commit_version` Int64,
      `excluded` String CODEC(ZSTD(3)),
      `basis_run_ids` Array(String),
      `source_run_ids` Array(String),
      `sets` Array(Array(Tuple(Date, UInt64))) CODEC(ZSTD(3)),
      `filesets` Array(Array(UInt64)) CODEC(ZSTD(3)),
      `inserted_at` DateTime64(6)
    )
    ENGINE = #{Migration.engine("ReplacingMergeTree(commit_version)")}
    ORDER BY (project_id, git_commit_sha)
    TTL toDateTime(inserted_at) + INTERVAL 31 DAY
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("DROP TABLE IF EXISTS coverage_commit_carry")
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("DROP TABLE IF EXISTS test_impact_run_selected")
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("DROP TABLE IF EXISTS test_evidence_confirmations")
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("DROP TABLE IF EXISTS test_evidence_versions")
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("DROP TABLE IF EXISTS test_evidence_filesets")
  end
end
