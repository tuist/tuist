-- Run on PostgreSQL only after all servers and workers use ClickHouse for Struo
-- details. Pre-upgrade migrations run while the previous release still needs them.
BEGIN;
SET LOCAL lock_timeout = '5s';
DROP TABLE IF EXISTS public.once_actions, public.once_cache_events, public.once_system_samples;
DROP TRIGGER IF EXISTS once_guard_legacy_recount ON public.once_runs;
DROP FUNCTION IF EXISTS public.once_guard_legacy_recount();
DROP FUNCTION IF EXISTS public.once_guard_legacy_insert();
COMMIT;
