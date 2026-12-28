-- Per-table privileges for the `tuist_processor` role.
--
-- CNPG creates the role declaratively from
-- `managed.roles[name=tuist_processor]` in the chart-rendered
-- `Cluster` CR; this file adds the per-table GRANTs that the worker
-- needs on top of an empty role. Re-runnable: the GRANT statements are
-- idempotent on a fixed table set.
--
-- Primary applier: `Tuist.Release.do_grant_processor_role/2` re-runs the
-- same grant set as the schema owner on every migrate (gated on
-- TUIST_DATABASE_PROCESSOR_ROLE), so managed CNPG envs stay in sync with
-- schema changes automatically. This file is now the bootstrap/restore
-- fallback for the window before the first migrate runs. Keep the two in
-- sync: a table added to `do_grant_processor_role` belongs here too.
--
-- The grant set tracks the Postgres surface the processor role touches: the
-- build worker (`server/lib/tuist/builds/workers/process_build_worker.ex`)
-- and the xcresult/test ingestion path (`Tuist.Tests.create_test/1` ->
-- `create_test_modules`, which reads `automation_alerts` when scheduling
-- scoped flaky-test evaluations and `webhook_endpoints` when a run
-- introduces a first-run test case), and the snapshot comparison
-- (`server/lib/tuist/snapshots/workers/process_build_worker.ex`), which
-- writes the snapshot tables and walks the commit graph for a baseline. Adding a new Postgres read or write
-- in those paths means adding the corresponding GRANT here and in
-- `do_grant_processor_role` in the same change.
--
-- See infra/cnpg/README.md for how to run this file against a fresh
-- cluster (or after a backup restore).

\if :{?tuist_schema}
\else
\set tuist_schema public
\endif

BEGIN;

-- Re-assert the intersection explicitly. New tables added by future
-- migrations stay off-limits until grants are re-issued here; the
-- REVOKE + re-GRANT pattern keeps the intent obvious.
REVOKE ALL ON ALL TABLES IN SCHEMA :"tuist_schema" FROM tuist_processor;
-- Table-level REVOKE does not remove column-level privileges.
REVOKE ALL (compressed, state, error, updated_at) ON TABLE :"tuist_schema".bazel_profile_uploads FROM tuist_processor;
REVOKE ALL (account_id, event_name, project_id, refresh_before) ON TABLE :"tuist_schema".mcp_event_subscriptions FROM tuist_processor;

GRANT CONNECT ON DATABASE tuist TO tuist_processor;
GRANT USAGE ON SCHEMA :"tuist_schema" TO tuist_processor;

-- Oban coordination. DELETE is needed for Oban.Plugins.Pruner. The flaky
-- correction table is written while processing xcresult test runs. The Bazel
-- tables are the bounded durable staging area consumed by the Bazel test
-- processor. Test ingestion records each coverage report in coverage_receipts
-- and, once ClickHouse replicas hold its rows, its totals in coverage_reports.
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE :"tuist_schema".oban_jobs, :"tuist_schema".oban_peers, :"tuist_schema".test_case_run_flaky_corrections, :"tuist_schema".bazel_test_invocations, :"tuist_schema".bazel_test_results, :"tuist_schema".bazel_test_summaries, :"tuist_schema".snapshot_builds, :"tuist_schema".snapshot_images, :"tuist_schema".snapshot_commits, :"tuist_schema".clickhouse_inserts, :"tuist_schema".coverage_receipts, :"tuist_schema".coverage_reports TO tuist_processor;
GRANT USAGE, SELECT ON SEQUENCE :"tuist_schema".oban_jobs_id_seq TO tuist_processor;

-- Read-only lookups the workers perform. These rows are not written by the
-- processors, hence no INSERT/UPDATE. Build ingestion reads feature_flags to
-- decide whether to collect Xcode build steps, even when the flag is disabled.
-- Test ingestion reads coverage_commits to refold a commit whose coverage is
-- already measured, and the git_* graph tables to count a test case run on a
-- commit the default branch has since reached as not new. The snapshot
-- comparison walks git_commit_parents to find a pull request's baseline.
-- Shard report ingestion reads a new plan's copy in recent_shard_plans first.
GRANT SELECT ON TABLE :"tuist_schema".accounts, :"tuist_schema".projects, :"tuist_schema".automation_alerts, :"tuist_schema".webhook_endpoints, :"tuist_schema".feature_flags, :"tuist_schema".coverage_commits, :"tuist_schema".git_repositories, :"tuist_schema".git_refs, :"tuist_schema".git_commits, :"tuist_schema".git_commit_parents, :"tuist_schema".recent_shard_plans TO tuist_processor;

-- Profile workers read staged uploads, record their terminal state and clear
-- the payload. Upload creation and expiration belong to the web runtime.
GRANT SELECT, UPDATE (compressed, state, error, updated_at) ON TABLE :"tuist_schema".bazel_profile_uploads TO tuist_processor;

-- Ingestion publishes agent events: it checks whether an agent is subscribed
-- and records fan-out dedup keys. Subscription access is column-level so
-- callback URLs and signing secrets stay out of reach.
GRANT SELECT (account_id, event_name, project_id, refresh_before) ON TABLE :"tuist_schema".mcp_event_subscriptions TO tuist_processor;
GRANT SELECT, INSERT ON TABLE :"tuist_schema".mcp_event_job_keys TO tuist_processor;

-- Build ingestion reserves an id it cannot find stored yet.
GRANT SELECT, INSERT ON TABLE :"tuist_schema".idempotent_requests TO tuist_processor;

COMMIT;

-- Sanity check.
SELECT
  grantee, table_name,
  string_agg(privilege_type, ', ' ORDER BY privilege_type) AS privileges
FROM information_schema.role_table_grants
WHERE grantee = 'tuist_processor' AND table_schema = :'tuist_schema'
GROUP BY grantee, table_name
ORDER BY table_name;
