-- Per-database privileges for the `tuist_ops_ro` role.
--
-- The role is created declaratively by CNPG via
-- `managed.roles[name=tuist_ops_ro]`, deliberately without
-- `pg_read_all_data`: that would also read credentials such as
-- `oauth_tokens.value`, bearer tokens the API accepts. Its SELECTs are
-- column grants that `Tuist.Release.migrate/0` derives on every migrate
-- (every column except those `Tuist.Ops.Database.secret_column?/2` marks).
-- This file is only a bootstrap fallback: it ensures the role can `CONNECT`
-- and explicitly revokes write privileges.
--
-- Used by the internal Atlas SQL runner (which logs in as this role), the
-- Grafana PDC tunnel, and break-glass psql sessions
-- (`kubectl cnpg psql ... -U tuist_ops_ro`).

\if :{?tuist_schema}
\else
\set tuist_schema public
\endif

BEGIN;

GRANT CONNECT ON DATABASE tuist TO tuist_ops_ro;
GRANT USAGE ON SCHEMA :"tuist_schema" TO tuist_ops_ro;
GRANT USAGE ON SCHEMA pg_catalog TO tuist_ops_ro;
GRANT USAGE ON SCHEMA information_schema TO tuist_ops_ro;

REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER
  ON ALL TABLES IN SCHEMA :"tuist_schema" FROM tuist_ops_ro;
ALTER DEFAULT PRIVILEGES IN SCHEMA :"tuist_schema"
  REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER
  ON TABLES FROM tuist_ops_ro;

COMMIT;

-- Sanity check.
SELECT rolname, rolcanlogin, rolsuper, rolcreatedb, rolcreaterole
FROM pg_roles
WHERE rolname = 'tuist_ops_ro';
