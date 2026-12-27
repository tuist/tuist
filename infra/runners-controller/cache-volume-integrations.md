# Cache volume integrations

GitHub Actions, Buildkite, GitLab CI and Bitrise share entry points for Linux and native
macOS jobs, with server identity adapters. They share private per-job local image clones, per-volume
capacity (see [Size](#size)), seven-day idle expiry, generation fencing, teardown checks and the dashboard.
macOS uses the [APFS backend](../tart-kubelet/custom-cache-volumes.md), including
for the managed `tuist-xcode` and `tuist-module` volumes. Provider and platform namespaces never share data implicitly.

| Provider | Entry point | Publication policy after a successful job |
| --- | --- | --- |
| GitHub Actions | `tuist/cache-volume@v1`, key, one or more paths (one per line) and `cache-hit` output | Same-repository push, schedule, workflow_dispatch or pull request on any branch, or merge_group when no queued pull request it builds comes from a fork; narrowed by the runner profile, where only a pattern naming `gh-readonly-queue/` covers merge_group |
| Buildkite | `tuist/cache-volume#v1` plugin with a list of volumes, each with a key and one or more paths | Webhook or schedule on any branch, no tag; PRs only from the pipeline's repository; narrowed by the runner profile |
| GitLab CI | Installed `tuist-cache-volume` command or reusable before_script include | Push, schedule or web branch pipeline on any branch, no tag; MR pipelines only for same-project MRs with a connection API token, and merge trains only without fork MRs ahead; narrowed by the runner profile |
| Bitrise | `git::https://github.com/tuist/cache-volume-bitrise.git@v1` step with a key, up to 16 paths (one per line) and an optional size | Any branch build, no tag and no pull request; never the default branch, which Bitrise does not report; narrowed by the runner profile. Wired for Linux runners only |

All four entry points are packaged and automatically released from `main`.
The initial distribution-repository setup and local-image/Kata fleet smoke gates remain
rollout work. Publishing a wrapper does not enable storage on the fleet.
Neither packaging nor fake-coordinator tests establish live storage compatibility.

## Workflow interfaces and distribution

The GitHub action source is in
[`.github/actions/cache-volume`](../../.github/actions/cache-volume/README.md).
It uses `github.action_path`, so the standalone package requires no monorepo
checkout. The wrapper uses the installed native or job-container client.

The Buildkite plugin is in
[`ci/cache-volume/buildkite`](../../ci/cache-volume/buildkite/README.md).
Its `pre-command` hook parses `BUILDKITE_PLUGIN_CONFIGURATION` as JSON, validates
all volumes before attaching, and invokes the installed client once per
volume with one `--path` per configured path. It propagates failures and does not run a publication hook. The Linux
image persists pod routing into the staged job environment before Buildkite
sanitizes inherited variables; the global environment hook exports it again.
See [plugin hooks](https://buildkite.com/docs/pipelines/integrations/plugins/writing).

`.github/workflows/cache-volume-action.yml` tests and packages all integrations
on PRs. Relevant pushes to `main` automatically release them together using the
existing `release:check cache-volume` and git-cliff version calculation. A shared
`cache-volume@1.0.0` monorepo release tracks matching `v1.0.0` distribution tags:

- `tuist/cache-volume`: standalone GitHub action.
- `tuist/cache-volume-buildkite-plugin`: Buildkite plugin with executable hook.
- `tuist/cache-volume-gitlab`: reusable `cache-volume.yml` for `include:remote`.
- `tuist/cache-volume-bitrise`: Bitrise step (`step.yml`, executable `step.sh`).

As a one-time bootstrap, create those repositories with a `main` branch and
install the Tuist Automation GitHub App on them with contents write. Each release pushes the generated main
branch, immutable version tag and moving major tag atomically. The monorepo tag
is recorded only after all four pushes succeed. Releases are serialized;
stale runs predating the latest monorepo release are rejected.

If publication is interrupted, rerun the workflow or dispatch it on current main.
`prepare-release.sh` reads the incomplete immutable distribution tags and rebuilds
all packages from their original `SOURCE_COMMIT`, without relying on old workflow
artifacts. Conflicting source commits fail closed. After recovery records that
version, the workflow dispatches a new main run to release any later changes.
Rolling back consumers means pinning an earlier immutable tag or
commit; a code rollback on main produces a new release instead of rewriting tags.

The [Bitrise step](../../ci/cache-volume/bitrise/README.md) passes one `--path` per
nonblank line of its `paths` input in one client call and validates every input
first. The Linux image writes the three pod-local routing variables into the
job env file the build start hook reads (`~/.bitrise/tuist-runner-job.env`),
as a fallback: the Bitrise agent does pass the pod's environment through to the
build (seen on 0.47.2 in production on 2026-12-16), but Bitrise doesn't document
it. The step exports only those three from the file, as data, when the build's
environment lacks them. The Bitrise CLI copies `git::` step references with
`rsync`, which the image carries from 0.48.2. `run-job.sh` runs the volume
teardown after the agent exits, as for every provider.

The [GitLab include and example](../../ci/cache-volume/gitlab/README.md) compose
an attachment snippet into `before_script` without replacing other setup.
The embedded shell executor explicitly forwards only the three pod-local volume
routing variables. Job `image:` does not create a Docker executor.
[`cache:`](https://docs.gitlab.com/ci/caching/) remains archive caching and restores
before attachment, as do artifacts; remove overlapping paths to avoid the
nonempty-directory check. Unrelated archive cache entries keep working.
A vendorable include works on self-managed GitLab too; a GitLab.com-only Catalog
component would not, because [components require the same instance](https://docs.gitlab.com/ci/components/).

Buildkite native commands and GitLab shell jobs work on Linux and macOS.
macOS mounts remain inside the guest and do not automatically enter a separate
Docker VM. On Linux, Docker child containers require explicit mapping of
`/home/runner/work/_tuist_cache` to the same absolute path, alongside the checkout,
because attached directories are symlinks. Automatic Docker-plugin wiring is
not included. Validate those mounts and execution UID separately; GitHub's
container smoke does not prove other container integrations.

## Identity and trust

`CacheVolumes.allocate/1` resolves the running Linux or macOS pod through its live
`RunnerSession.executed_workflow_job_id`. Buildkite/GitLab acquisition already
records that exact assigned job. The new `CacheVolumes.Identity` adapter
retrieves provider metadata; the storage lifecycle never accepts scope or save
permission from the mount request or job environment.

- **GitHub:** retain the existing installation-authenticated run/repository
  lookup, including run attempt and source repository checks. A job whose
  workflow grants `id-token: write` also hands the server a GitHub OIDC token
  from the job-started hook, which binds the session to the job it names without
  waiting for the `in_progress` webhook (`Runners.ExecutionTokens`). Its
  claims then settle the identity of push, schedule, workflow_dispatch and merge_group jobs
  without reading the run; pull request jobs still read it, and attach read-only
  when GitHub cannot answer. A merge_group job also reads its queue's pull
  requests, since its run looks like the repository's own even for a fork's.
- **Buildkite:** before returning the job acquisition token, retrieve the account-owned job UUID through the existing
  [Stacks job API](https://buildkite.com/docs/apis/agent-api/stacks). Check job,
  build, build number, organization slug and pipeline slug against the assignment.
  Scope by the server-returned organization UUID, pipeline UUID and SHA-256 of
  the repository URL. Renames preserve identity; repointing a pipeline changes
  scope. The API's [protected environment fields](https://buildkite.com/docs/pipelines/configure/environment-variables)
  supply branch, default branch, PR, tag and source. Never inspect the plugin's
  environment for this decision. Manual/API builds remain read-only because a
  manually supplied branch is not guaranteed to contain the requested commit.
  Persist only the normalized scope and save decision on the account-owned job
  mapping: Stacks returns 404 for the full payload once its agent has acquired
  the job. Mounts use that snapshot with the live executed-job binding and an
  enabled installation. Failed refreshes clear prior authority. No additional
  API token is needed.
- **GitLab:** when the job is acquired, and again at allocation only if that
  failed, use the encrypted acquired job token for
  [GET /job](https://docs.gitlab.com/api/jobs/#retrieve-a-job-by-job-token), checking
  the assigned job ID, project ID, running status and commit SHA. Scope by the
  canonical instance digest and immutable project ID. Find the exact branch
  with an escaped anchored regex through the
  [branches listing API](https://docs.gitlab.com/api/branches/); its
  `default` flag marks a default-branch writer. Any branch pipeline with an
  allowed job `pipeline.source` and `tag == false` carries its ref as the writer
  branch the runner profile matches. The job token cannot read merge requests,
  so merge request pipelines save only when the connection has an optional
  `api_token`: the ref (`refs/merge-requests/N/...`) names the merge request,
  and its source project must be the project itself. The writer branch is its
  source branch. A merge train pipeline (`refs/merge-requests/N/train`) also
  builds the merge requests ahead of it, so each commit it adds to the target
  branch must have a train pipeline of the project's own merge requests. A missing token or failed lookup leaves the job read-only. Use the top-level `source` only when the nested field is absent;
  an unknown or denied nested source cannot fall back to a permissive value.
  Both endpoints are available to [job tokens](https://docs.gitlab.com/ci/jobs/ci_job_token/).
  `CI_PROJECT_ID`, `CI_DEFAULT_BRANCH` and other overridable variables grant
  no authority. A GitLab instance without the source field cannot grant save
  permission. Missing credentials, identity mismatch or denied API access
  decline attachment instead of guessing. Calls retain SSRF pinning,
  response bounds, no redirects and no automatic acquisition retry.

- **Bitrise:** the session binding comes from the build start hook's report
  (`Bitrise.record_build_started/3`), and a bound session refuses another
  build. At the build's first allocation the server reads that build with the
  connection's API token (`GET /apps/{app}/builds/{build}`), checks its slug,
  app and stack against the account's mapping, and requires it to be running on
  a worker. Scope is the app slug under provider instance `bitrise.io`. The API
  returns `branch`, `tag` (null when none), `pull_request_id` (0 when none) and
  `triggered_by`. A build with a branch, no tag and no pull request carries
  its branch as the writer branch; others read, with reason `tag`,
  `pull_request` or `no_branch`. Bitrise documents `triggered_by` as the
  caller's value for API and scheduled builds, so it grants nothing, and manual
  and API branch builds save like
  webhook ones: anyone who can start a build of the app can save its branch's
  volume. Bitrise reports no default branch, so `trusted` is always false and
  a default-branch-only profile must list the branch. The normalized identity is
  stored on `runner_bitrise_builds.cache_volume_identity`; a failed read stores
  nothing and declines attachment. A disabled connection declines it too. Builds complete on the
  server's poll, which records the outcome publication waits for; Bitrise's
  "aborted with success" (status 4) is cancelled and never saves.

The verified identity and `can_publish` decision are persisted when allocating;
later purging GitLab's temporary assignment does not lose them. PR/MR and other
non-writer jobs can reuse data in their project/pipeline scope without saving.
Forks in a separate GitLab project have a separate scope.

All providers require a successful recorded job outcome and local pod/writer
teardown. The GitLab executor's zero process exit after a reported job failure
does not authorize publication. Failed/cancelled jobs, clear-generation fences,
orphan reconciliation and acknowledged deletion use the common existing logic.

## Size

A volume's capacity is chosen by the server for each use. The guest may send
`requested_volume_bytes` (a whole number of decimal GB, 1 to 100 GB) with its
acquire request; hosts drop any other value and never fail a request because of
it. Hosts forward a valid request and always send `max_volume_bytes`, their
largest accepted volume: 100 GB by default on both platforms, Linux through
`runnersFleetLinux.cacheVolumes.maxVolumeGB` (`--max-volume-gb`, whose own
default is 32 GB) and macOS through `--custom-cache-max-volume-gb`. Linux
admission reserves the expected write, not the capacity, and Docker volumes
already take 100 GB on the same cache filesystem. A server answer of 507 means the
volume exceeds that maximum: the host does not retry and the job continues
cold (macOS mailbox reason `capacity`, Linux status 503). A volume without a server-chosen size is
created at the host default of 20 GB.

A cold branch is created at its capacity. A warm copy smaller than the capacity
is grown before the job sees it and never shrunk: Linux extends the cloned image
and grows ext4 online after mounting it on the host; macOS extends the private
image and its partition table and the guest grows the APFS
container after attaching. A copy that cannot grow attaches warm at its saved size.

The managed `tuist-xcode` (30 GB by default) and `tuist-module` (20 GB) volumes
follow the same rules. Their entry points send the size as `--size` to the
runner image's `tuist-runner-cache`, which attaches the volume and then sets the
cache's own limit (`COMPILATION_CACHE_LIMIT_SIZE`, `TUIST_CACHE_MAX_BYTES`) and
the teardown compilation-cache prune from the capacity the guest measures on the
mounted image, so a copy that could not grow is bounded at its saved size.

Admission scales with the volume. Linux requires the `--min-free-gb` floor
raised by however much the volume exceeds `--volume-gb`: with the defaults, the
larger of 40 GB and the capacity plus 20 GB. macOS reserves the capacity for a
cold branch, the larger of the capacity and twice the head's measured used
bytes (`head_size_bytes`) for a warm one, and twice the head's used bytes for a
prefetch. Without a known head size, warm attaches and prefetches reserve twice
the capacity. Guest usage reports and expanded downloads are bounded by the host
maximum, so a host accepts grown masters.

## Migration and rollback

The migration adds provider, provider instance and immutable scope to volume
identity and its unique index. Existing rows become GitHub/github.com/repository
ID identities while retaining volume UUIDs, generations and physical snapshots.
Account, key, architecture and execution UID remain part of the unique identity.
The numeric repository ID becomes optional for Buildkite; its actual identity is
the organization/pipeline/repository scope, not a fabricated GitHub ID.

Indexes are built concurrently. Downgrade refuses non-GitHub rows: first disable
new provider allocations and clean those volumes through the normal physical
cleanup path. Do not discard metadata while storage journals still reference it.
The data-export inventory documents the extra identity fields.

## Validation and fleet acceptance

Local suites cover provider metadata mismatches, untrusted sources, spoofed CI
variables, cross-account resolution, API rejection, project/instance isolation,
pipeline rename/repointing, per-provider warm reuse, quoted workflow inputs,
Buildkite environment sanitization, and GitLab execution outcomes.
The migration is exercised in an isolated schema with a pre-existing GitHub row,
including its downgrade guard.

Before enabling a fleet, run each actual packaged entry point through cold/warm
reuse across hosts, simultaneous clones, failure/cancellation, PR/MR and other
branches, clear during a job, and delayed cleanup. Validate local filesystem provisioning,
local-image/Kata mount propagation and capacity failure behavior. Keep the feature
disabled until those checks pass; the live fleet must pass the local-image rollout gates.

Bitrise passed production validation on 2026-12-16, using a Tuist-owned
workspace with a 5 GB Android SDK volume: cold and warm builds, failed and
aborted builds, PR and tag builds (read-only), and clearing during a successful
build all behaved as described above. A successful build saved about three
minutes after it ended, once the poll recorded it. A build on a host without a
copy starts empty (`not_on_host`, or `downloading` while a prefetch is in
flight) and doesn't restore from object storage, so the host hit rate decides
whether a build is warm: 1–4 s against 32–46 s to download the same SDK.
Bitrise volumes group by the app title for prefetch placement (`VolumePlacement`,
half again the week's peak concurrency, at least two hosts) and dispatch affinity
(`VolumeAffinities`), but Bitrise hands an agent any build of its pool, so
affinity only helps when the builds of a burst attach the same volumes. Measure
the host hit rate of a burst of concurrent builds against the fleet's host count
before promising a setup time. Bursts of five on 2026-12-16 were warm on 2 of
5 builds before `7108ff0822` deployed and 3 of 5 after it, once the burst had
set the repository's peak concurrency. A burst right after the first save,
when only the saving host held a copy, was warm on 1 of 5.
