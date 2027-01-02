# Runners (server)

Leaf node for `Tuist.Runners` dispatch and claims. Cache volumes have their
own node: [`cache_volumes/AGENTS.md`](cache_volumes/AGENTS.md). GitLab
acquisition: [`gitlab/AGENTS.md`](gitlab/AGENTS.md). Bitrise pools:
[`bitrise/AGENTS.md`](bitrise/AGENTS.md).

- Enable the global `:runner_payload_minimization` flag only after every dispatch and poll replica has the replay guards. Keep the guards when disabling cleanup or rolling back; discarded payloads cannot be restored. See `server/data-export.md` for the retention and rollout contract.

## Webhook account and spend boundaries

- A github.com `workflow_job` delivery resolves its account only through the
  installation row for its `installation.id` (`Dispatch.resolve_account/1`).
  Never fall back to the repository owner's login: the App is public, so an
  organization named like a Tuist handle (handles are citext) could otherwise
  queue work, bind runners and record billable windows for that account.
- A session binds one executed job and one job window. `RunnerSessions`
  ignores a later report naming another job or a second window.
- `Allowance.exhausted?/1` is checked at enqueue and again at claim, and
  `minutes_used/1` counts open sessions whose window is not recorded yet.

## Air fleet share

`AirShare` caps what Air accounts (no live paid or open source subscription, no
runner trial) hold together at `:runner_air_fleet_share_percent` (default 15,
`TUIST_RUNNER_AIR_FLEET_SHARE_PERCENT`) of each platform's Ready, schedulable
RunnerPool Nodes. `Claims.attempt/6` reads the budget before its transaction,
never the cluster under locks, and serialises Air admission per platform with
a non-blocking advisory lock. The scaling signals withhold Air jobs past the
share. An unreadable cluster leaves the share unenforced (fail open).

## Rack sites

The design and the alternatives considered are in [`sites.md`](sites.md).

- A rack job is bound to its Xcode and shape, never to a site. Dispatch queues
  it on the rack pool for its profile (`Catalog.site_pool_name/1`), which spans
  every site whose runners are on. Do not reintroduce a per-job site choice at
  dispatch or a worker that moves queued jobs between sites: a dark site is
  less capacity, which the runners-controller already sees.
- The claim decides the site: `Sites.claim_site/2` reads the claiming Pod's
  Node label `node.cluster.x-k8s.io/rack-site` (cached per Node, errors not
  cached), falling back to the pool's site (`Catalog.fleet_site/1`) for a Node
  without the label or that cannot be read. Never take the site from anything
  the guest reports.
- Everything site-specific follows that claim site: the Kura runner-cache
  endpoint in the claim response, `runner_claims.site`, and
  `runner_workflow_jobs.site` (set by every transition that binds a job to a
  Pod, including jobs GitHub places on the runner; cleared on requeue).
  `Kura.RunnerCache` attributes jobs to a site by that column, falling back to
  the pool's site for rows claimed before it existed.
- No cache-site preference at claim: a runner takes the oldest job it can,
  whichever site holds the account's runner cache. A 60-second preference was
  removed on 2026-11-23: an account with a cache at one site only (`tuist`, at
  larch) had most of its jobs wait out the full grace while idle runners at the
  other site sat by. A job claimed away from its account's cache node reaches
  it through the claim site's gateway entrance (`Kura.runner_cache_endpoint_url/3`).
- There is no fallback off the rack: a macOS job waits for the rack while every
  site is down.
- Xcode bundles: a profile whose Xcode a racked bundle of its macOS release
  holds (`Environment.runner_macos_bundles/0`, `Catalog.macos_bundle/1`)
  queues on that bundle's pool; the chart renders no pool of its own for that
  Xcode. Without a racked bundle pool it keeps its Xcode's pool. The profile's
  Xcode still names the runner and is selected at claim. Golden Gate's bundle
  is keyed `bundle-27-macos-27`, with pools `…-b27-macos-27`.
  A bundle marked `flagged` in `runnersFleet.bundles` is in rollout: only
  accounts on `runner_xcode_bundle_rollout` route to it, and its Xcodes keep
  their own pools (and sandbox images) for everyone else. Dropping `flagged`
  moves every account and retires those pools in the same deploy.
- Runner image candidates: a line (an Xcode or bundle) with an entry in
  `runnersFleet.runnerImageCandidateDigests` (or the stacked map) renders a
  second rack pool on that image, `<pool>-candidate`, on the default shape
  only. Accounts on `runner_image_candidate_rollout` queue on it; everyone
  else, and every other shape, keeps the line's pool. The line's own pool
  also claims the candidate's queued jobs (`Catalog.claimable_fleet_names/1`),
  so they run on whichever image has a runner free first; the candidate claims
  only its own. Explicit `shape-macos-…` labels stay on their requested pool, so image probes cannot fall back to the line's old image.
  Claims record the claiming pool, so attribute a job's outcome
  to an image by its claim, not its `fleet_name`
  (`ImageCandidates.outcomes/2`, the deploy's promotion gate). The candidate
  learns no warm floor and keeps no warm runner: its jobs count
  toward the line's learned floor (`LearnedWarmFloors`), so warm seats stay
  on the image every account of the line can use. Removing the entry
  retires the pool and strands the jobs still queued on it, so turn the flag
  off and let them drain first, whether promoting or rolling back.
  Nothing sets those maps anymore; the rollouts below create candidate pools
  themselves.
- `ImageRollouts` rolls each release out the way Kura rolls a tag: one active rollout per platform (`platform`
  `:macos` for `runner-image`, `:linux` for `linux-runner-image`), account waves frozen at
  creation (wave 0 from the flag's actors, then 5% / 25% / rest by recent
  macOS jobs), 15/5-minute soaks, a 2-hour wave deadline that pauses, and
  a `judge()` per line against its control: the routed accounts' jobs on
  the line's own runners over the week before staging, since a rollout
  routes too few jobs to compare against the line's share alone. A
  candidate's few jobs are tested exactly (binomial, 1%) against the
  control's rate, with a floor of three failures. A line without 3
  candidate and 30 control jobs passes on its soak, and its
  `line_promoted` event records `gate: soak_only`. Expedited rollouts
  (`skip_staging`, an operator's `expedite/4`) skip the waves but, in
  production, still open the candidates and promote only once every line's
  probe passed; a failed probe or none within two hours pauses them, and
  only `expedite/4` with `waive_probes: true` passes a line without one.
  Every promoted line is then watched for a day: sessions record the image
  their Pod ran (`runner_sessions.image`, read from the Pod at dispatch), and
  every 15 minutes the line's jobs on the target image since promotion are
  tested against the rate the same accounts failed at on the line the week
  before staging, account by account and weighted by their jobs since
  promotion (`ImageCandidates.promoted_outcomes/6`), with the same binomial
  test at 0.1% and 20 jobs, since it looks 96 times. A Linux line counts only
  its own pool's runners, since every shape runs the same image. Never pool
  the control by baseline volume: on 2026-12-31 that reverted all nine Linux
  shapes, because one high-volume account with few jobs since promotion set
  the rate. A regressed line is
  re-pinned to its baseline when three quarters of its hosts still hold it
  (`ImageStaging.baseline_cached?/2`), and dispatch then 410s idle Pods still
  on the withdrawn image at their next poll instead of at the controller's
  5% roll pace (`withdrawn_image?/1`); otherwise it stays and
  `tuist_runners_image_rollout_attention` alerts. A regressed Linux line
  takes back every other shape of its rollout still on the image, including
  ones whose watch already cleared, unless a hold covers them or their pin
  moved. `revert_line/5` does the same by hand, Linux siblings included
  (`force: true` re-pins without the baseline cached, so jobs wait on a
  pull); one shape alone moves through `LineHolds.rollback_line/5`. Fast
  draining is only for a withdrawn image: draining every promotion at once
  would boot the warm pools cold. A newer rollout
  of the platform ends the watch. Dispatch routes a candidate pool
  by the newest rollout that owns it (`candidate_routing/2`: started waves
  only, nobody once it ended) and by the flag only before any rollout owns
  it. `ImageReleases` (`POST /api/internal/runners/image-releases`) starts
  one for `runner-image-release.yml` on main, proven by its GitHub OIDC
  token from the server's own `server-k8s-<env>` environment; a re-run with
  the same images returns the existing rollout. `ImageStaging` marks a line
  staged from the Nodes' golden labels, leaving out hosts whose
  `tuist.dev/budget-golden-*` labels (tart-kubelet) do not keep the target;
  the line probes report to `.../image-releases/probes`.
- Linux rollouts move one line per shape, the default Ubuntu release's pool
  (`linux.<vcpus>vcpu-<gb>gb`); other releases and `-images` pools still move
  with the deploy. `linux-runner-image-release.yml` reports them after its
  stage job, so a Linux line counts as staged at once; its `probe` job then
  dispatches `runner-image-line-probes.yml` with `platform=linux`, whose report
  carries `"platform": "linux"`, and the gate is the macOS one. Linux hosts
  have no spare seat at peak, so a Linux candidate keeps no runner warm
  (`minWarmPoolFloor` 0, created with 0 replicas). Its scaling signals
  (`Runners.scaling_signals_for_fleet/1`) report only pinned jobs (explicit
  labels, such as the probe's), those past the account's headroom as
  `withheld` so the candidate keeps the runner that will take them, and
  nothing while a customer job waits on the line, its own or routed to the
  candidate (the peak guard). The routed
  customer jobs count in the line pool's queue instead, since its runners take
  them, so the line's scale-up, preemption and reservations serve them. The controller sets
  no Pod priority, so a Pod already asked for can still take a seat. Dispatch
  routes a Linux profile to `<pool>-candidate` only while a rollout has it
  open.
- A rollout owns its pools through `LineImages`, not Helm. Reporting a
  release pins each line to its baseline in the `tuist-runner-line-images`
  ConfigMap, which the chart renders the line's pools on, so the deploy that
  resolves the release's tags moves nothing. Wave 0 opens only once the
  server created every line's `<pool>-candidate` (a copy of the line's pool,
  `tuist.dev/managed-by: server`, no Helm ownership); completing the rollout
  records the target there first, then patches `spec.image` on every shape
  of the line. A candidate pool closes after its rollout ends and no job is
  queued, claimed or running on it, unless a newer active rollout holds the
  same pool, even before opening it: a deleted pool waits on its drain
  finalizer, and an open that lands on it then disappears with it. Opening
  refuses a pool still terminating and retries on the next tick.
  `Catalog.candidate_pool_name/1` knows these pools from the database, not
  `TUIST_RUNNERS_SITE_POOLS`; `Catalog.fleet_site/1` gives one its line's site.
- Roll a line back with `LineHolds.rollback_line/5` (Atlas
  `rollback_tuist_runner_image_line`), never by patching pools: the image
  must be one rollout history shows the line ran, it is staged as the line's
  upcoming image and the line switches once three quarters of its hosts hold
  it (`now: true` switches at once and accepts the pull). The line then stays
  held until `lift/3`: `ImageReleases` drops it, its active rollout skips it,
  its watch ends, and `tuist.dev/runner-image-held-lines` on
  `tuist-upcoming-runner-images` tells the release workflow, next to
  `.github/runner-image-held-lines.json`; tart-kubelet stages a held line
  from that annotation over its data key. The data key is written once per
  rollback, for hosts that read only data keys; when a release run overwrites
  it the hold records `upcoming_lost_at`, shows as `blocked` and raises the
  attention alert instead of writing it back each minute, since a key that
  flips makes hosts drop and pull the image again. `LineImages.promote/2` never moves a
  sandbox warm pool (`tuist.dev/macos-sandbox-warm`): its VMs boot only the
  hosts' prepared templates, which follow the chart's values. The deploy's
  staging gate keeps a held line's values on the image its pools run, so its
  templates and warm pools stay on an image the hosts hold.
- Rack pool names keep the home site (`<prefix>-ber1-<xcode>`). Rename them only
  together with turning a second site's runners on, and move queued rows in the
  same deploy.
- Tests: every routing rule above has ExUnit coverage in `sites_test.exs`,
  `claims_test.exs`, `runners_test.exs` and `kura/runner_cache_test.exs`. The
  Node-site cache is global and keyed by Node name, so tests use unique Node
  names.

## Linux cache paths

Linux profiles share one runner pool per shape and Ubuntu release
(`Catalog.pool_name/1`); accounts never get pools of their own. Every account uses
the existing regional Kura Service directly; vRack enrollment changes transport
at the host level. Keep profile sizing, fleet accounting and macOS site selection
independent. Old internal cohort labels remain hidden during rolling upgrades.

## GitHub Actions cache

`ActionsCache` is the index of the GitHub Actions cache Linux hosts and rack
Macs serve (see `infra/runner-cache/AGENTS.md`); only the Linux storage agent
and tart-kubelet call it.

- Scope comes from `Identity.github_run/1` for the Pod's executed job, cached
  per workflow run attempt. It reads the run the App's `workflow_run`
  `requested` webhook stored (`WorkflowRuns`, kept three days) and asks
  GitHub's API (two requests, about 750 ms) only for runs it lacks; both are
  GitHub's word, never the job's. A same-repository pull request saves under
  `refs/pull/<n>/merge` and reads its base branch; other runs of the repository
  save under `refs/heads/<head_branch>`; a run from a fork saves under
  `fork/<head repository ID>/<branch>`. Every job also reads the default branch.
  Never take a ref from the job.
- Matching follows GitHub per ref in read order: exact key, key prefix, then
  each restore key as a prefix, newest first. Escape LIKE wildcards.
- A save of an existing key and version in the job's ref is refused (409),
  except a reservation abandoned for an hour. Reservations are idempotent by
  the agent's entry ID, and commits by ID and node.
- A reservation is placed in the account's own storage, otherwise in a shard
  store (`actions_cache_bucket`) the node reaches (`Sites.actions_cache_location/1`):
  for a Linux node, its own site's store on the private network; for a rack Mac,
  a store whose `runner_endpoints` name its site, its own site's first, with
  the Mac's upload and download URLs signed for that entrance. Without one the save is refused and the job uses GitHub's
  cache. Lookups only match entries the node's site can read. An entry commits
  only once its store holds the object.
- Production serves an account only with `:runner_actions_cache`
  (`FeatureFlags.runner_actions_cache_enabled?/1`), and its macOS jobs only with
  `:runner_macos_actions_cache` too, until the Macs' VM network guard enforces
  (`infra/tart-kubelet/AGENTS.md`). `enabled/1` answers the
  host's health check per job, so a job without it keeps GitHub's cache; lookup
  and reserve refuse it too. Gate there, never in lookup alone: a job sent to
  the mirror and refused would miss instead of restoring from GitHub.
- `sweep/1` (hourly) deletes abandoned reservations, entries unused for seven
  days, a repository's least recently used entries beyond 200 GB, and a store's
  beyond 90% of its `actions_cache_bytes`, so the Garage quota stays a backstop.
  An entry's row goes only after its object was deleted, except in a store that
  is no longer configured.

## Linux OS versions

- A Linux profile's `os_version` selects its pool the way a macOS profile's
  Xcode does. The catalog default's pools keep the shape-only names; every
  other release appends its tag (`-ubuntu-22-04`), and
  `infra/helm/tuist/templates/runner-pool.yaml` applies the same rule. Never
  rename the default's pools: queued rows name them.
- Existing profiles are pinned to the release they ran (`ubuntu-24.04`);
  only new profiles take the default. Moving the default therefore moves no
  one, and the pinned release's pools gain a suffix in the same deploy, so
  rewrite unclaimed queued `fleet_name`s with it, as the Xcode retirements do.
- Helm tells the server only the releases it rendered pools for
  (`TUIST_RUNNER_LINUX_OS_VERSIONS`). Retiring a release needs a migration
  moving its profiles and unclaimed queued jobs first; see
  `infra/linux-runner-image/image-rollout.md`.
- OS does not change billing: metering is per shape (`billing_multiplier/3`).

## Account images on runners

- A Linux profile with `account_image_id` (one of the account's own
  `converted` or `expired` `Tuist.Images`) queues on its shape's shared
  `-images` pool (`Catalog.pool_name/1`), and the job row records the image's
  digest-pinned source in `runner_image`. Profiles may select one only while
  Helm renders those pools (`TUIST_RUNNER_LINUX_IMAGE_POOLS`) and, on canary
  and production, the account has the `:account_images` flag
  (`FeatureFlags.account_images_enabled?/1`), which also gates the image API
  and MCP tools. Clearing an image is always allowed.
- An `-images` Pod runs one job's image, so it claims only jobs whose
  `runner_image` equals its runner container's image, read from the Pod the
  controller created, never from the guest; an unreadable Pod takes nothing.
  Its Pods are never stale against the pool's `spec.image`.
- The scaling signals add `images` for those pools: queued jobs per image,
  oldest first, within each account's headroom and the pool's dispatchable
  count. The controller creates one Pod per job from it.
- An image a profile references cannot be deleted (409).
- With `runnersFleetLinux.accountImagePools.switchWarmRunners` (off by default,
  `TUIST_RUNNER_LINUX_IMAGE_SWITCH`), a warm Pod of the shape's default pool
  that carries the agent bundle (`tuist.dev/agent-image`) also claims
  `-images` jobs. `switch_image/4` patches its `runner` container's image after
  minting and before the credential reaches the Pod: kubelet restarts a
  runner container that already started, and the one-time credential is then
  spent. A Pod with `tuist.dev/switched-image` never takes another job. The
  jobs count as the shape pool's demand, and `-images` pools report none.

## API jobs

`Tuist.Runners.APIJobs` serves forges and orchestrators without a runner
protocol (`POST /api/accounts/:handle/runners/jobs`, `provider = "api"`). Tuist
is the coordinator: the job is queued in the shared lifecycle, the claiming VM
runs it with `tuist-job-runner` (`infra/linux-runner-image/job-runner/`) and
reports through the job-scoped report endpoints, and outcomes reach the caller
as `runner_job.started` / `runner_job.completed` webhooks.

- Jobs are untrusted: no cache signing grant, no shared cache volumes.
- With early cleanup enabled, the encrypted payload (script, env, secrets, clone token) is cleared once
  dispatch commits the job to a VM, which is never minted again, or when a job
  that never started is cancelled or expires a day after creation.
  `ExpireAPIJobWorker` also runs hourly as a backstop. Never log or return it.
- `idempotency_key` is unique per account; a reused key returns the existing
  job. Cancellation of a running job travels back on the executor's log-post
  response (`cancel_requested`), so the executor polls with empty batches.
- The VM reports its own outcome; the orphan sweep fails a job only once its
  Pod is gone.
- An account's secrets (`Tuist.Secrets`) reach a job only through
  `Secrets.deliver/2`, last in `put_acquisition`, which logs the delivery before
  it returns a value. A new feature that uses secrets adds a connection
  `feature` and its own rule for the runs it trusts. A new way into a job's VM calls `InteractiveSessions.authorize_secrets/3`.

## Workflows

The product is called Workflows; the code, its tables and its Oban queue keep
its first name, Checks, as `Tuist.Runners` already has workflows: those of
GitHub and other CI providers.

`Tuist.Checks` runs the `trigger(...)` declarations of a repository's root
`struo.star` as API jobs.

- `Checks.advance/1` is the only code that moves a run forward. A new fact
  commits an `AdvanceRunWorker` in its own transaction; don't call `advance/1`
  inline or add an Oban `unique` option.
- Checks workers use the `checks` Oban queue, which replicas from before checks
  never claim. Those complete jobs without telling the run, so
  `SettleRunsWorker` catches runs up every five minutes.
- Before rolling the server back past checks, turn `:ci` off for every account
  and cancel its unfinished runs: older replicas run check jobs without their
  token and secrets. Never roll back migration `20261231277000`, which deletes
  the vaults' connections to checks.
- Reaching into any job of a trusted run, its planning job included, takes
  `:secrets_update` even without secrets, as GitLab guards protected branches:
  the plan chooses what the jobs do with the secrets, and the jobs write the
  default branch's cache. Other check and remote build jobs open without it
  only to the user who started them (`InteractiveSessions.authorize_secrets/3`);
  GitHub Actions jobs have no known starter and keep the runners rule.
- A failed test quotes its output, and any user can open a public project's test
  cases, so `RunEventService` drops the message for check jobs.
- The GitHub webhook asks `StartRunWorker.wanted?/1` before it enqueues: every
  push of every installed repository reaches it.
- The root `struo.star` alone decides what runs; there is no switch. Runs
  belong to the account and a repository, never to a project.
  `StartRunWorker` looks the file up before it uses a runner.
- Pull requests read triggers from the base commit, forks start nothing, and
  only `trusted` runs (webhook pushes to the default branch) get
  `project:cache:write`, and never `account:cache:write`: repositories share the
  account's cache. Reruns copy `trusted`, and rerunning a trusted run needs
  `account:secrets:write`; requested runs never have it.
- A public account's visitors see only runs with `public_repository`, and an
  account token limited to some projects sees private runs only of the
  repositories connected to them, which are also the only ones it can start,
  cancel or rerun. Pass `Checks.private_repositories/2` as
  `private_repositories:` to every new way to read runs.
- `Checks.Struo` pins one Struo release for planning and jobs. When bumping
  it, update both digests and check `@no_tests` against the new release: it is
  how an `affected` job with nothing to run passes.
- `Checks.Targets` fills `check_targets` from the `once.events.v1` streams a
  job's Struo commands open. The job comes from the stream's token, never from
  anything the client sends. A target keeps the highest status it was given
  (`Checks.Target`), so replays, reordering and several commands of one job
  need no coordination; a new status needs a place in that order.
- Dependencies arrive as `GraphPlanned`, which Struo sends only after
  `GetServerCapabilities` lists `graph_plan.v1`, for a check job only. Older releases report targets
  without them.
- A target runs from its first `ActionAttemptStarted`. `TargetStarted` comes
  while it still waits for a CPU, so it must not start the clock.
- `Checks.Logs` stores what targets print, from the same streams, for check
  jobs only. Struo redacts the secrets a target declares; anything else the
  runner gets (`TUIST_TOKEN` and what `Secrets.deliver/2` returned) must be
  masked there, as the runner's own masking doesn't cover this path.
- Only a `trusted` run's jobs receive vault secrets. Never give one to a
  planning job, or make a run trusted because of who asked for it: its code is
  whatever the commit has.
- Only an account's members read what checks print, also when the account is
  public. Gate a new way to read a runner job's log with
  `RemoteBuilds.job_readable?/3`, and one to read a target's with
  `Checks.logs_readable?/2` (false for a token limited to some projects).
- `check_jobs.token_id` identifies a claim of the job and outlives the token.
  Logs are read by it, so a job claimed again doesn't show the lost runner's.
- `clone/2` and `setup/3` tell a GitHub outage (`:github_unavailable`, which the
  workers retry) from a refusal, which fails the run.
- Struo before 4.11.0 names the requested target on all output and doesn't
  report what an uncacheable action prints, so don't pin `Checks.Struo` to one.
