# Runner cache volume metadata

`../cache_volumes.ex` owns allocation, publication, invalidation and analytics;
these schemas persist volume identities and per-job uses.

- Account-scope all browser reads and writes. Agent reports, uploads and
  publications are separately authenticated and bound to the node that received
  the allocation. Read-only image `retain` and `download` requests may name a use
  from any node: hosts prefetch a custom HEAD (`prefetch_heads/4`, listed by
  `VolumePrefetch`) under the use that published it.
- `Volume.paths` is what the host reported when publishing the saved head (nil
  when unknown, as from an older agent); `sandbox_caches/2` ranks volumes by it
  the way the sandbox guest binds them, so keep the two in step.
- `prefetch_heads/4` lists, for a macOS host of a class or a Linux host of a
  fleet (Linux job shapes share its nodes), first up to 32
  `prewarm` HEADs (volumes at least two workflow runs used in the last seven
  days and unused for four hours) and then up to 64 `recent` HEADs (used in the
  last day). Each list takes the accounts in turn, most recently active first,
  and each account's volumes most recently used first. An idle volume's HEAD
  cannot change before its next job, so one download per host covers the whole
  idle period, including a weekend. Two runs leave out keys one run made for
  itself (every `e2e-reuse-*` key). Hosts download into free space, making room
  only from lineages their listing leaves out, which they also evict first. Each
  host gets only the repositories `VolumePlacement` places on it: every volume of
  an account's repository goes to the same hosts, half again as many as the
  repository's jobs ran on at once over the week (rounded up; a job spans from
  its first use to the later of its last use's end and the job's completion, so
  a cold checkout ended at once still counts) and at least two,
  since holders also run other repositories' jobs; an account with no job on the
  fleet for four days gets only the two, so its copies elsewhere give way. Picked by rendezvous
  hashing weighted by advertised cache capacity, and the caps apply per host.
  Dispatch then leaves a young job to an idle holder (`VolumeAffinities`). A
  schedule learned per
  weekday and UTC hour covered none of the customer first-of-day starts from
  2026-10-08 to 10-22, whose start times move by hours from day to day. The
  `reason` reaches the hosts' `tuist_runner_cache_volume_prefetched_bytes_total`
  metric. macOS hosts ask `GET /api/internal/runners/cache-masters` with their
  per-machine token; the Linux agent asks
  `GET /api/internal/runners/cache-volumes/masters?node_name=` with the agent
  token every Linux node shares, which only answers for Linux fleets.
- Every macOS job keeps its Xcode and module caches on the `tuist-xcode`
  (30 GB by default) and `tuist-module` (20 GB) custom volumes, which take
  requested sizes like any custom volume and which the module-cache and xcode-cache actions, Buildkite plugins and GitLab snippets
  attach. Dispatch stamps only the account label; the cache signing grant
  follows trust. The dashboard
  names the volumes "Xcode cache" and "Module cache". There is no built-in
  per-account cache volume: HEADs, orphans and `runner-volume-masters` objects
  belong to custom volumes only.
- `recent_job_volume_ids/3` predicts a queued job's custom volumes for dispatch
  affinity and for the macOS Pod placement preferences in the scaling signals:
  the volumes jobs of the same repository, workflow name and job name attached
  since a cutoff, and `[]` for a job of the repository that completed in that
  time without attaching any; dispatch predicts a job with neither (a new or
  renamed workflow or job) to attach every volume of the repository.
  `volume_predictions/1` gives each live volume its saved head's generation and
  the cache disk room a host reserves for it (what it
  is expected to write, as runner-cache's `Identity.ExpectedBytes` computes it
  from the capacity and the saved head's size, or the checkout growth
  reservation; keep the two in step). It starts from the account's
  volumes so the uses `(volume_id, inserted_at)` index applies.
  `VolumeAffinities` caches both per account and repository: the history,
  which joins a week of uses to their jobs, for 15 minutes, and the volumes'
  heads, which steering compares with what nodes hold, for one minute.
  `allocated_reserved_bytes/2` is the same room for the volumes running jobs
  already allocated, which `VolumeAffinities` subtracts from a host's advertised
  capacity so affinity never prefers a host that cannot fit a job's volumes.
- A report's `mounted_generation` records the older saved generation a host
  mounted when the use's base was not local; only values below the base are kept.
  On custom volumes, completion discards such uses so a newer head is never
  replaced by content built on an older copy. Docker and checkout uses are
  exempt: Docker merges with the head and a checkout publishes the host's
  master. `older_copy?/1` also drives the "Older copy" dashboard badge and the
  API status description.
- A cold report's `cold_reason` records why the use started empty: a use
  without a base gets `no_saved_copy`, whatever the host says; otherwise the
  host's reason (runner-cache's `Cold*` reasons: `downloading`, `not_on_host`,
  `evicted_<eviction reason>`), kept only when known. A `deleted` report of a
  use that never attached (a checkout the host could not give) keeps only an
  explicit reason (`not_on_host`, `no_saved_copy` or `refused`) and leaves
  `warm` unknown, since hosts end uses they served the same way. The first
  reason stays. `cold_reason_description/1` adds it to the API status
  description.
- Increment generation under the volume row lock on deletion.
  Publication takes the same lock, so old clones cannot resurrect cleared data.
- The live executed-job binding and `Identity` provider adapter determine scope
  and trust for GitHub, Buildkite, GitLab and Bitrise. Never authorize from job variables.
  Provider/instance/immutable scope join account/key/platform/architecture/UID in identity.
  PRs can read private clones; publication requires a successful eligible job
  and local fencing. Preserve legacy GitHub volume UUIDs when changing identity.
  See `infra/runners-controller/cache-volume-integrations.md` for provider policies.
- Capture Buildkite's normalized cache identity before returning its acquisition
  token. The Stacks job payload returns 404 once the agent has acquired the job.
  Persist only scope and save permission on the account-owned job mapping, never
  the provider environment, commands or credentials. Failed refresh clears the
  snapshot; missing snapshots and disabled installations decline attachment.
- GitLab's verified job response supplies trigger type in `pipeline.source`.
  Fall back to the top-level `source` only when that nested field is
  absent. Missing, unknown or denied nested sources never grant save permission.
- An open Linux or macOS session awaiting its verified execution binding returns pending
  (425 to the authenticated agent). The Linux and macOS agents wait 25 seconds
  per Pod, shared by its checkout and volumes, and ask once after that;
  unknown/closed sessions and denied provider identities remain unavailable.
  An unbound session also enqueues `ExecutionLookupWorker`, which reads the
  job GitHub's API names the runner on and records it through
  `Dispatch.record_execution/3`, because webhook delivery can lag by minutes.
  The API lags too, so a miss snoozes and asks again every two seconds for 20
  seconds; keep that window inside the agent's wait.
  The API's job status can still read `queued` for minutes after the job
  started, so a `queued` job carrying the runner's name binds too; the log line
  `recorded execution from GitHub API` says which status bound it.
  An agent that is still answered 425 at its deadline reports `execution_pending`
  (macOS reason, Linux 425 to the guest), never `denied`.
- The one job-supplied input that may bind a session is a GitHub Actions OIDC
  token the job minted for the `tuist-runner-cache` audience
  (`Runners.ExecutionTokens`). The job-started hook requests it when the
  workflow grants `id-token: write`, before any attach, and the agent forwards it
  unread to `/runners/cache-volumes/execution`. Its `check_run_id` must be a
  GitHub job of the session's account in the claimed repository, not yet
  completed and bound to no other session, and the session must not be bound to
  another job: a token names no runner, so it never overrides GitHub's report.
  The check and the bind run under the per-account lock GitHub's reports take. With `FeatureFlags.runner_oidc_execution_enabled?/1`
  it binds through `Dispatch.record_execution/3`; without it the job is only
  logged (`execution token names a job (not binding)`) beside the session's
  binding. Never accept any other claim or variable from the job this way.
  A token that binds also stores its claims on the session
  (`execution_identity`, tied to the job it named), which `Identity.resolve/1`
  reads only while the account has the flag. It takes a
  push, schedule, workflow_dispatch or merge_group job's identity from them without reading
  the run; only the default branch comes from GitHub's repository (cached for
  five minutes), or from the volumes' recorded `default_branch` when GitHub cannot
  answer. Only a `refs/heads/` ref saves as the default branch; a tag of the same
  name never does. A merge_group job reports the repository as its own head even for
  a fork's pull request, so `Identity.resolve/1` keeps the writer branch of a
  `gh-readonly-queue/` ref only when the job's profile lets it save and after
  reading, from GitHub, that every pull request
  between the base branch and the ref comes from the repository (cached per ref for
  an hour). Anything it cannot read, and any other provider's queue build, never saves.
  `same_repository` stays true for such a job, so it is not enough to trust the
  job's code: `cache_grant/1` and dispatch also call `Identity.verify_merge_queue/1`
  before minting the cache-signing grant, whatever the job's profile or event, and
  log each refusal with its run and reason. A pull request job still reads the run to tell a fork apart, and when
  GitHub cannot answer it attaches read-only (`same_repository` false, no writer
  branch), so its custom volumes and checkout still read and its Docker volume
  stays unavailable. A checkout needs a known default branch.
- GitLab's identity is captured right after the job is acquired, by
  `Workers.CaptureGitLabIdentityWorker` (`Identity.capture_gitlab/1`,
  `runner_gitlab_jobs.cache_volume_identity`), so allocation does not call
  GitLab; it resolves live only when that capture has not landed, and uses the
  stored identity only while the assignment holds its payload. The worker is
  enqueued in the assignment's transaction; keep GitLab calls out of the
  acquisition itself: a GitLab failure there must never fail the job.
- Logical invalidation and acknowledged physical deletion are distinct states.
- Preserve unknown metrics. Reported logical usage is not unique physical allocation.
- Size measurements are appended on the first report, changed used/capacity
  bytes, and acknowledged deletion, inside the same transaction as the use.
  Identical reports must not duplicate measurements. Preserve historical values
  and nulls. Account totals include pending deletion and expose unmeasured-copy
  counts; never present partial sums as complete storage. Measurement history
  follows usage retention and is not yet a billing ledger.
- Keep `server/data-export.md` current and test lifecycle changes against Postgres.

- Storage history is an account-scoped hourly rollup of per-copy measurement deltas for the selected date range (seven days by default). Seed it with earlier reports, carry unchanged sizes forward, preserve unknown fields, and subtract confirmed deletions. Do not sum repeated reports as new storage or present this series as billable usage.

- Allocation picks each use's capacity (`runner_cache_volume_uses.volume_bytes`).
  The host sends `requested_volume_bytes` (whole GB, 1 to 100; anything else is no
  request) and `max_volume_bytes` (absent: 32 GB). Each key has a default capacity
  (`default_volume_bytes/1`): 30 GB for `tuist-xcode` and keyed
  `tuist-xcode-<key>` Xcode caches, 20 GB for every other key.
  With a saved head the capacity is the larger of the lineage capacity (the head
  use's `volume_bytes`, else the key default) and the request; without one it is
  the request or the key default. A capacity above the host maximum rolls back and
  answers 507 `capacity`. Uses that may publish record their request on the volume
  (`requested_volume_bytes`); a smaller one is the pending size shown until the
  volume next starts empty. Allocations and prefetch listings send `volume_bytes`
  and the head use's measured `head_size_bytes`.
- Allocation clears a custom volume whose saved head measured at 80% or more of
  the capacity chosen for the job (`full?/2`) once a use cloned from that head, or
  from the head's own parent (a sibling that saved replaced the head the others
  filled), reached 99% of its own (`out_of_space?/2`), under the same row lock and with the
  same generation bump as deletion, then sizes the use as for an empty volume.
  The decision precedes the host-maximum check, so a refused job changes nothing.
  Unknown sizes never clear. The dashboard warns on heads nearly full at the
  capacity the next job gets and on failed jobs whose copy reached 99%.

- Evict cache data after seven days without a mount. Refresh last_used_at only
  on the first valid attachment report for a use, never allocation, heartbeats
  or publication. A five-minute sweep and allocation/report paths invalidate
  expired generations under the volume lock; keep live copies until fenced and
  track physical deletion separately. Reusing an evicted identity starts cold.
- The same sweep retires a copy no host has reported for a day
  (`retire_unreported/1`), except the volume's saved head: it is deleted as an
  acknowledged deletion would delete it, so storage and used space stop counting
  it. A host that still reports a retired copy is told to `delete` it.

- Volume-count history includes unmeasured allocations and counts each volume only once across its concurrent retained copies. Byte history remains unknown until measured. Gauge trends compare the selected period end with its start (the previous period end). Require a recorded baseline at the boundary for a calculated comparison; never substitute the first later measurement for missing history. The UI follows Jobs by rendering unavailable comparisons with the shared zero-trend fallback.

- Detail Used space reads the current head's `statistics/1` `saved_bytes`, with zero when there is no head and unknown when its size is unmeasured. It is independent of the date range and has no trend; its selectable hourly chart reads `saved_size_history/3`, never per-copy storage totals; retained-copy totals remain inventory metrics. Detail activity is scoped to both account and volume. Aggregate uses by attachment time (hourly up to two days, daily otherwise), count each mount once, and calculate hit rate from known outcomes only. Empty buckets have zero uses and unknown hit rate. Compare hit rate with the previous period as a relative change, and job runs as a percentage (absolute "+N" from zero). Recent jobs use a bounded five-row query; the Jobs tab retains pagination.

- Job detail references require account, workflow run and job IDs. Return only attached uses, keeping the latest mount per volume; acknowledged deletion does not remove the historical reference before normal history retention.

- Inventory sorting happens in PostgreSQL before the 20-row page limit, with volume ID as a stable tie-breaker and unknown values last in either direction. Size sorts aggregate retained copies with the same empty/unknown semantics as the displayed values; deleted copies do not contribute.

- Job history left-joins existing job and workflow names by account, run and job identity. Missing or pruned metadata must not hide volume history; keep the job ID as the UI fallback.

- Account usage analytics reuse the volume mount aggregation without a volume filter, retaining account and date scoping. Compute hit rate from total hits divided by known outcomes, not averages of volume or time-bucket rates. Unknown outcomes do not count as misses.

- `Query` is the public HTTP/MCP/CLI read and clear boundary. Reuse lifecycle and
  analytics queries, account-scope every lookup, and serialize an explicit allowlist
  without node, pod, host-image or credential details. HTTP/MCP use runners-read for data
  and account-update for clearing. Limit pages to 100 rows and ranges to 90 days;
  never coerce unknown byte counts or hit outcomes to zero.

- Public inventory filters use exact name (key) and repository equality, combined
  with AND before counting and paginating. The dashboard retains its free-text search.

- Custom image publication reuses `VolumeHeads` and `Runners`' immutable master
  URLs, checksum signing, compare-and-swap and delayed object reclamation.
  `base_generation` is the shared HEAD version; `generation` is the independent
  custom-volume clear/expiry epoch. Lock the custom volume through publication
  and clearing so a cleared lineage cannot be resurrected. Publication is
  idempotent by usage ID and both digests. A sealed report alone never publishes.
- `retain` returns the HEAD generation and digests so a host can refresh a
  superseded local master. `download` with a `generation` other than the use's
  base serves only the current HEAD, for a use on the same node in the same
  uncleared lineage, even after that use finished. Never widen it to other
  generations, nodes or lineages.
  A refreshed master keeps authorizing through the use that first installed
  it, so do not add use-age checks to `retain` or this `download`; a use pruned
  from history only costs that host one remote restore.
- `linux-<scope>` and `macos-<scope>` are the only valid storage names
  (`VolumeHeads.valid_storage_volume_name?/1`); attachment and publication go
  through the separately authenticated host agent. Export includes image
  digests/generation fields.
- `Schemas` owns the shared OpenAPI/MCP contracts inside the Tuist boundary.
  Keep `CacheVolumes`, `Query` and `Schemas` exported from `Tuist`; MCP must not
  depend on `TuistWeb`. Validate with the Boundary compiler, which dev skips.

- Public byte sums are integers, never Decimal strings. Serialize timestamps at
  whole-second precision for the generated Swift client's default ISO8601 decoder.
  Test measured PostgreSQL rows through JSON schema validation, not only empty fixtures.

- macOS custom volumes reuse the shared runner-cache lifecycle with an APFS
  backend; rollout and compatibility are documented in `infra/tart-kubelet/custom-cache-volumes.md` at repository root.

- Allocation resolves execution binding and platform in one session query. Apply
  the platform rollout flag to that same result, including pending (425) sessions.

- The writer policy is the job's runner profile, resolved from `requested_dispatch_label` (`runs-on`, the Buildkite queue or the GitLab tag), for every provider. A missing profile or a legacy pool label applies a new `%Profile{}`'s policy. On a profile, `cache_writer_all_branches` (default true) lets every job with a writer branch save (plus legacy `writer_default_branch` uses). When false, `cache_writer_default_branch` (default true) lets `trusted` jobs save, and `cache_writer_branches` (NULL when empty, served as []) adds branches: same-repository push/schedule/dispatch runs, merge_group runs without fork pull requests (under their `gh-readonly-queue/<base>/...` ref, never `trusted`; only a pattern that itself starts with `gh-readonly-queue` matches, `*` alone doesn't) and verified PR heads match exact names or `*` patterns (`Profile.cache_writer_branch?/2`); push/dispatch head_branch may be a tag. Buildkite writer branches are webhook/schedule builds without a tag whose pull request repository, if any, is the pipeline's (`Buildkite.same_repository?/2`), captured with the identity; GitLab writer branches are push/schedule/web branch pipelines of the project (`Identity.gitlab_writer_branch/1`), plus merge request pipelines (`refs/merge-requests/N/{head,merge,train}`, source `merge_request_event`) whose merge request, read with the connection's optional `api_token`, has the project as both target and source, and for a train, every merge request ahead of it too; they write under the source branch. Without a token or on a failed lookup they stay read-only. Forks and pull_request_target never qualify. Lock the profile FOR SHARE before the volume at allocation and record `writer_profile_id`, `writer_branch` and `writer_default_branch`. Profile updates and deletes re-evaluate pending grants against the new policy (deletion falls back to a new profile's policy) and revoke under the volume locks in the profile row's transaction. Commit false always disables publication. Volumes record GitHub's `default_branch`. `runner_cache_volumes.writer_branches` is no longer read.

- There is no per-job save intent. Allocation ignores the `commit` field older agents still send; their explicit modes target the removed `authorize-commit` route and fail as unsupported before allocating. `runner_cache_volume_uses.commit_mode` is no longer read.

- `checkout` is a reserved key: `allocate/1` refuses it, and only
  `allocate_checkout/1` (host agent, `/runners/cache-volumes/checkout`) creates
  it, for GitHub jobs whose runner profile keeps cached checkouts on, on github.com
  installations. No GitHub token is involved: the host builds the master from what
  jobs export after their own checkout. A use never gets `can_publish`, so a job's
  own branch is never sealed or published. Instead the host publishes its master
  under the use through `image/3` (`checkout_publish`): only the generation and the
  use not having published yet are checked, not the job's outcome or the use's
  state, and a published checkout use is released (`delete`) when its job is gone.
  `prefetch_heads` lists checkout HEADs in a list of their own (`@checkout_limit`,
  after the custom volumes' lists, so they never take a custom volume's place), as
  `kind: "checkout"` with the `checkout_generation`, `clone_url`, `default_branch`,
  `uid` and `volume_key` a host restores the master with. A host without the
  master still answers a job cold and restores it in the background.
  `default_branch_job` is the resolved identity's `trusted` (same repository,
  default branch, push/schedule/dispatch), so a fork's branch named like the
  default branch never qualifies. `may_start_master` is `writer_allowed?/3` for the
  job's profile (a new `%Profile{}` without one): a job with a writer branch that
  profile saves from may start the lineage's first master, so forks and
  pull_request_target never do. `checkout_publish` enforces the same: a use
  without `writer_default_branch` publishes only from `base_generation` 0 and
  only with a `writer_branch`. `volume_key` (sha256 of the volume id) lets
  hosts drop a cleared volume's copies, and a checkout `download` only needs the
  current lineage, so a restore outlives the job that asked for it.
  A job also needs its runner profile's `cached_checkouts` (default true; a job on
  a legacy label has it on); the profile modal shows the toggle on macOS and
  Linux profiles. Linux hosts (the
  runners-controller cache agent, `amd64`) allocate through the same endpoint:
  the volume identity carries the session's platform, architecture and UID, so a
  repository has separate macOS and Linux checkout volumes, published and
  restored through the same `image/3` clauses.
- API jobs (`provider: "api"`, not remote builds) get a checkout too, through
  `Identity.resolve_checkout/1`, never `resolve/1`, so their identity reaches no
  custom, Docker or BuildKit volume. It is scoped to the job's normalized
  `repository_url` (provider `api`, instance its host, scope its SHA-256) and the
  volume stores that URL as `clone_url`, which allocation and `prefetch_heads`
  hand hosts. The caller's word decides trust: `trusted` only when `ref` is
  `refs/heads/<default_branch>` as the job names it; a job without one reads the
  volume's recorded default branch and never starts or moves the master. The job's
  `cached_checkout` (default true) and its profile's `cached_checkouts` must both
  allow it.

- `docker` is a reserved key: `allocate/1` refuses it, and only
  `allocate_docker/1` (host agent, `/runners/cache-volumes/docker`) allocates it,
  for GitHub jobs of the same repository (`same_repository`; forks never get one)
  on Linux sessions, when `FeatureFlags.runner_docker_cache_enabled?/1` and the job's
  runner profile `docker_cache` (default true; a legacy label follows the account)
  allow it. The volume holds the repository's Docker data root; the guest mounts
  its image, so the host never mounts it (runner-cache `KindDocker`). Its UID is 0
  (the sidecar's root dockerd) and its capacity is always 100 GB
  (`@managed_volume_bytes`); the agent sends `max_volume_bytes` of 100 GB for it.
  A repository gets one only once a volume row exists: `mark_docker_seen/1`
  (`/runners/cache-volumes/docker-seen`) inserts the row, with no use, when a job
  without a data root reports that it used Docker, and it binds through the open
  runner session whatever the job's status, since the report comes after the job.
  Until then `allocate_docker/1` answers `{:error, :unseen}` (404). Only `trusted`
  (default-branch) jobs publish it, and only when their profile's writer policy
  saves the default branch; every other job reads it. Never widen this to writer
  branches: the job is root over the dockerd that writes the data root (it can
  bind-mount `/var/lib/docker` into a container), so a job that publishes can
  rewrite an image's layers under unchanged IDs and digests. A report for a
  `docker` use may carry `docker` (`images`, `build_cache_bytes`): the guest-written
  inventory is validated and stored on the use as `docker_images`, describes the
  volume page's Images tab on the dashboard (`Tuist.Runners.DockerCache`) and
  decides nothing. `reserved_bytes` for `docker` is the saved head plus 20 GB,
  runner-cache's `DockerGrowthBytes`. Docker and checkout storage is not billed:
  `Tuist.Runners.CacheVolumeBilling` leaves out `unbilled_keys/0`, every reserved key.
- `buildkit` is a reserved key: only `allocate_image_build/1` (host agent,
  `/runners/cache-volumes/image-build`) allocates it, for a Pod of a Dockerfile
  build of `Tuist.Images.Builds` (`source-<build_id>-<suffix>`) while that image
  is `building` with no source yet, on an account with `account_images`. One
  volume per account (provider `tuist`, instance `account-images`, scope the
  account ID, UID 0), which the build's VM mounts as root BuildKit's state
  (runner-cache `MountGuest`). Every build may publish it, with no profile
  policy: a build has no forks or branches, and every one comes from a member or
  an account token, so poisoning it reaches only that account's own builds.
  Publication waits for the build's outcome instead of a `JobCompletion`
  (`build_outcome/2`): it succeeded once the image row with that build ID has a
  `source` (the build pushed), whatever the conversion after it does; a failed,
  deleted or retried build (no row with that build ID) discards the use. It is
  never prefetched and never offered to sandboxes; it is unbilled like the other
  reserved keys.
- `image/3` with the `rebase` operation (Docker volumes only) moves a successful
  job's use that may still publish onto the lineage's current HEAD, named by
  `generation` and its `content_digest`, once its host reports the guest merged
  the job's images with that HEAD; publication then fast-forwards it. Anything
  but the current HEAD is a conflict.

- Saved-size observations (`runner_cache_volume_saved_sizes`) are recorded under the volume lock in the same transaction as publication, clear, expiry, saved-head deletion or a changed head measurement. New volumes start at zero; unmeasured saved heads stay null. Duplicate sizes do not append rows. Migration seeds only the current observation, never fabricated past history. Account/volume-scoped hourly reads carry the latest earlier observation forward and preserve gaps. Retention keeps 90 days plus the last older baseline per volume, independent of usage deletion. They are what storage is billed on: `Tuist.Runners.CacheVolumeBilling` weights each volume's saved head by how long it was held (unmeasured heads count as nothing), so a volume counts once however many copies hosts retain. Changing what is recorded here changes invoices.
