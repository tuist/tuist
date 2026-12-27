# Idempotent Requests (Context)

This context deduplicates report-creation requests that carry a client-supplied id, so a client can retry a request whose response it lost.

## Responsibilities
- `IdempotentRequests.run/5` claims `(project_id, kind, request_id)` in the PostgreSQL `idempotent_requests` table before the creation runs. A completed claim replays the recorded result; a claim in progress is waited on (10 s) and otherwise answered as `{:error, :in_progress}`, which controllers return as 503 with `retry-after`. A failed or raising creation releases its claim unless it already recorded its result: a creation of arity 1 gets a `record` function and must call it right after the report's main row is written (as `createCommandEvent` does after the command event, and Gradle and Cargo `createBuild` do through `create_build/2`'s `:on_written` after the build row), so a later failing write never makes a retry write the report again. Steps after `record` are not retried, so a failure there leaves the report partial, except that a replay of a claim recorded with `followed_up: false` redoes the follow-ups that deduplicate and then marks it followed up: Gradle publishes `build.failed` and queues the pull request comment, `createCommandEvent` queues the comment. Writes before the main row are not covered: an older CLI's (before 4.110) `createCommandEvent` for `test` creates a test run first, which a retry after the command event failed creates again. A claim older than its 5-minute lease is taken over (a replica killed mid-request blocks retries for at most that long). Only the lease holder completes or releases a claim.
- Users: `createTest` (`"test_run"`, keyed by the request id, not the merged shard run id), `createCommandEvent` (`"command_event"`), Gradle `createBuild` (`"gradle_build"`, authenticated requests only) and Cargo `createBuild` (`"cargo_build"`). The recorded result is the response body; for test runs it also carries the processing job arguments so a retry after a failed `ProcessXcresultWorker` insert schedules it again (`update_result/4` then marks it scheduled). A Mix report records the `Test` body it was answered with (no test case runs) once `IngestTestReportWorker.accept/3` stored it and enqueued its job; when that fails, the claim is released so the retry stores the report again.
- `IdempotentRequests.reserve/3` holds an id for one project across projects, as a row under project id 0 (no project has it), which the primary key makes unique. `createTest` (`"test_run"`), `createCommandEvent` (`"command_event"`) and `Builds.create_build/2` (`"xcode_build"`) call it after their lookup by id misses and before they write the report or accept a Mix one: the lookup can't see a report that is still buffered or queued. Keep that order, so a request refused for a stored report leaves no reservation against its owner. `Workers.PruneWorker` deletes reservations after a day, so they outlast a Mix report's job.
- Ids that are missing or not UUIDs skip the claim and behave as before.
- `Workers.PruneWorker` (every five minutes) deletes claims an hour after they were taken, in batches, and prunes expired `Tuist.Authentication.RefreshReplays` entries.
- The worker also prunes expired browser telemetry receipts in batches of 5,000;
  reschedule when either report claims or browser receipts fill a pruning batch.

## Guardrails
- The ClickHouse writes stay outside any PostgreSQL transaction; the claim is the only coordination.
- Results are stored with `:erlang.term_to_binary/2` and read with `binary_to_term(..., [:safe])`: keep them to plain terms.
- Update `server/data-export.md` when the stored result changes.

## Related Context
- Parent: `server/lib/tuist/AGENTS.md`
- Refresh-token replay window: `server/lib/tuist/authentication/AGENTS.md`
