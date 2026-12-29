# Linux Runner Image

One ephemeral GitHub Actions runner per Pod/job. Pod isolation and lifecycle are owned by [runners-controller](../runners-controller/AGENTS.md).

The Dockerfile's `sidecar` target, released as `<version>-sidecar`, is the
Tuist-owned image the `poller`, `metrics` and `shell` sidecars run
(`runnersController.sidecarImage`). They hold the dispatch token, so they
must not depend on the job's image, which a custom image may replace. Keep
it to what those containers execute, and keep `runner` the last stage so
it stays the default target. Ubuntu's `awk` (mawk) is deliberate: the
metrics sampler is written and tested for it.

The `agent` stage builds the runner agent (`tuist-*` binaries,
`run-job.sh`, the Actions runner) under `/opt/tuist-agent` for pools whose
job image Tuist did not build (RunnerPool `spec.agentImage`). The released
`sidecar` image carries it and serves as `agentImage`, so those Pods pull
only the job image: every Linux runner node already holds the sidecar.
Releases before that published it as `<version>-agent`, which the deploy
still prefers when the release has one. `run-job.sh` and `tuist-cache-volume`
read `TUIST_AGENT_ROOT` for its paths and fall back to this image's
`/usr/local/bin` and `/home/runner` layout when it is unset. It covers
GitHub, GitLab and API jobs; Buildkite and Bitrise still need this image,
and `run-job.sh` always starts their agents and hooks from it, since a warm
runner on this image can start from the bundle (`switchWarmRunners`).
The job image must be glibc-based (not Alpine) and carry libssl3 for the
runner's HTTPS (stock `ubuntu` has it, `debian:*-slim` does not). Without
ICU, which stock Ubuntu and Debian lack, `run-job.sh` starts the runner
with .NET invariant globalization, and an image that runs as root (most
do) runs its jobs as root, as GitHub's container jobs do. An image without
a CA bundle gets the agent's, the sidecar's policy-checked bundle, through
`SSL_CERT_FILE`.

## What's in the image

- `/home/runner/actions-runner/` — GitHub Actions runner binary
  (no registration baked in; we register at runtime via the JIT
  config minted by `Tuist.Runners.dispatch_for_sa/3`).
- `/usr/local/bin/dispatch-poll.sh` — the poll loop, run by the
  `poller` container. POSTs to the dispatch endpoint with the
  projected SA token as Bearer; on 204 it sleeps; on a claim it
  writes the minted JIT to the shared `tuist-runner-jit` volume
  (`TUIST_RUNNER_JIT_OUTPUT_PATH`) and exits 0 for the runner
  container to consume. (If that env is unset it `exec`s `./run.sh`
  in place — a rollout bridge for a controller still mid-upgrade;
  see `infra/runners-controller/AGENTS.md`.)
- `/usr/local/bin/run-job.sh` — the `runner` container's
  entrypoint in the split shape. Reads the JIT the poller staged
  (`TUIST_RUNNER_JIT_PATH`) and runs
  `./run.sh --jitconfig <jit> --disableupdate`, or exits 0 if no
  JIT was staged (410 drain / poller abort). Holds no SA token.
  Every provider's executor (GitHub, API, GitLab, Buildkite, Bitrise)
  runs as a child in its own process group, never `exec`ed: `run-job.sh`
  forwards the first SIGTERM to it as its cancel signal (SIGQUIT for
  buildkite-agent, which only finishes the job on SIGTERM; later signals are
  dropped; the idle watchdogs signal PID 1 rather than the executor), waits
  for it, gives every other process left in the container (any group or
  session, through `sudo` for root-owned ones; `runner-shell-agent` and its
  shells included) 3s after a SIGTERM and then SIGKILL, runs the post-job
  cache teardown (`post_job`), then exits with the executor's code. Outside
  PID 1 (tests) the sweep covers only the executor's process group. Keep new
  providers on that path (`start_executor`/`wait_executor`). The trap is
  installed first thing: bash is PID 1 and ignores signals it has no handler
  for, and a signal that arrives during setup is held for the executor.
  GitHub's `run.sh` runs with `RUNNER_MANUALLY_TRAP_SIG=1`, so it turns that
  SIGTERM into the Listener's SIGINT cancel and waits for it. Every provider
  runs the Docker teardown; only GitHub runs `--checkout-export`, since only
  GitHub jobs get checkout grants. On pod deletion, the executor's
  cancel and `post_job` share the pod's termination grace period (default
  30s), so `post_job` only reliably runs after a job ends by itself. A
  teardown that never runs leaves nothing behind on the node: the agent
  withholds and deletes a Docker branch with no report, and discards a
  truncated checkout export.
  The job-start hook publishes the staged `TUIST_CACHE_ENDPOINT`
  through `GITHUB_ENV`: Docker job steps receive GitHub's explicit
  job environment, not the runner process's inherited environment.
  Keep environment-file expansion at hook execution time, since
  GitHub creates that file after `run-job.sh` starts.
  The hook asks the node's cache agent (`tuist-cache-volume --grant`) for
  the cache-signing grant: GitHub may run any queued job its labels match on
  the runner, not the one dispatch claimed, so only the server's executed
  binding decides it (none for a fork). The poller sends `execution_grant`
  so dispatch stages none; a staged grant is used only when the agent cannot
  answer.
- `/usr/local/bin/vitals.sh` — periodic resource-vitals emitter.
  `run-job.sh` backgrounds it just before starting the runner (the
  dispatch-poll rollout-bridge path does too), so it samples for the
  job's lifetime and its last line lands in the Pod logs -> Loki even
  after the microVM is reaped. Tag `RUNNER_VITALS`; fields cover
  guest-wide memory (`/proc/meminfo`: total and available, then anon,
  page cache, shmem, dirty/writeback and slab), the dind sidecar's
  cgroup (`dind.*`, job containers included; `tuist-cache-volume`'s
  `dind` and `mount-server` modes write it to the shared
  `/var/run/tuist-dind-memory` every 3s, so pools without cache volumes
  omit it, and `dind.age.s` exposes a stale sample), the guest's
  OOM-kill count (`vm.oom_kill`, `/proc/vmstat`, any container) and,
  once the kernel has killed something, its victim (`oom.victim`,
  `oom.victim.anon.kb`, read by the sidecar from the kernel log, which
  the runner cannot read, plus `oom.victim.container`/`.image`, or
  `docker-build` for a build step), cgroup memory
  (current/peak/max, `oom_kill`), guest CPU-busy% (`/proc/stat`
  deltas), loadavg, and a best-effort `/dev/kmsg` OOM watcher. PSI
  (`/proc/pressure/*`) avg10 fields are appended only when the guest
  exposes them — the runners-controller sets `psi=1` on the kata
  guest cmdline via a pod annotation, since the kata kernel boots
  with PSI off. The forensic trail for a runner that dies mid-job
  (guest OOM vs CPU/memory starvation), which is otherwise invisible
  from outside the guest. Interval via
  `TUIST_RUNNER_VITALS_INTERVAL` (default 3s).
- `/usr/local/bin/memory-report.sh` — the GitHub job-completed hook
  (`ACTIONS_RUNNER_HOOK_JOB_COMPLETED`, exported by `run-job.sh`). It
  annotates a job the guest kernel killed a process in with an
  `::error` naming the victim, and a job whose lowest `MemAvailable`
  (which `vitals.sh` records in `/tmp/tuist-runner-memory-low`) fell
  under 5% of the VM with a `::warning`; both suggest using less memory
  or a larger runner, naming the JVM heap only when the victim was
  `java`. `/proc/vmstat` also counts kills of a container at the
  memory limit the job set (`docker run --memory`, Compose `mem_limit`),
  which the kernel logs as `Memory cgroup out of memory`; the sidecar
  counts those (`oom.limit.kills`, `oom.victim.limit`), so the hook
  blames the container's limit, not the runner, when no other kill
  happened. It always exits 0: a
  failing job-completed hook fails the job. Covered by
  `memory-report_test.sh`.
- The same `tuist-cache-volume` sidecar modes raise every process in
  dockerd's cgroup tree (`0::/docker/...`: job and service containers,
  BuildKit steps) to `oom_score_adj` 1000, sweeping every second. The
  kernel log cannot name a victim's container (a VM-wide OOM names no
  container cgroup, and its PIDs are from a namespace the sidecar
  cannot see), so the sweep remembers each container process's
  name and memory, and the victim is the same-named process that a
  sweep before the kill saw and one after it does not. Never match by
  memory size alone: a runaway process grows by gigabytes per second.
  `metrics-sampler.sh` reads the report through a read-only mount on
  cache-volume pools and sends the victim with the job's metrics.
  Docker starts containers at 0 while the Pod's processes run at the
  kubelet's ~870, so a VM filled by container JVMs used to kill the
  runner ("lost communication") and then dockerd. Now the largest
  container process goes first, its step exits 137 and the runner
  survives to run the hook above. Pools without cache volumes run
  dockerd directly and keep the old order; adding the sweep there
  would change the sidecar command and replace every Pod.
- `/usr/local/bin/metrics-sampler.sh` — machine-metrics sampler for
  the job detail page's Metrics tab. Unlike `vitals.sh` (which logs to
  stdout from the runner container), this POSTs structured
  CPU/memory/network/disk samples to the server, so it runs in the
  dedicated `metrics` native-sidecar container that holds the dispatch
  SA token (the runner container never sees it). It waits for the
  poller to stage the JIT (a claimed job) before sampling — so
  warm-standby Pods don't post — then samples VM-wide `/proc` plus the
  JIT volume's backing filesystem every `TUIST_RUNNER_METRICS_INTERVAL`
  (default 15s) and POSTs to `…/pods/<pod>/metrics`. Best-effort;
  never affects the job. Format byte counters with awk's `%.0f` and
  compute counter deltas in bash: `awk` here is mawk, whose
  `printf "%d"` saturates at INT_MAX and whose bare `print` renders
  integers above 2^31 in `%.6g` scientific notation. Read `MemTotal`
  and `MemAvailable` in the same pass — kata hot-plugs the sandbox up
  to the shape's memory after boot, so a total cached at sidecar
  start goes stale mid-job. `metrics-sampler_test.sh` covers both.
- `externals/node24{,_alpine}/bin/node` — the node shim
  (`cmd/tuist-node-shim`), with the runner's node renamed to `node.real` beside
  it. The runner sets `ACTIONS_RESULTS_URL` immediately before it starts each
  JavaScript action, so only the shim can point it at the cache agent
  (`TUIST_CACHE_VOLUME_URL`). It does so only for GitHub's own results URL,
  after `/actions-cache/healthz` answered within 150 ms, and not when the job
  sets `TUIST_ACTIONS_CACHE` to `0` or `false`. A runner release that changes
  its node externals fails the image build until the shim covers them.
- `/usr/local/bin/runner-shell-agent` — interactive shell bridge.
  Built from the Go source in `cmd/runner-shell-agent/`. The trusted
  `shell` native sidecar waits for the poller to stage a JIT (claimed
  job), polls the server for authorized shell sessions, and owns the
  server WebSocket tunnel with the dispatch token mounted only there.
  The runner container starts the same binary in PTY-server mode on a
  shared Unix socket under the work volume, so the user-facing shell is
  spawned inside the runner container and sees the job filesystem,
  environment, and Docker socket rather than the sidecar environment.
- `docker-ce-cli`, `docker-buildx-plugin`, `docker-compose-plugin`
  from the official Docker apt repo — client side only. The
  daemon runs in the `dind` native sidecar (`docker:dind`)
  attached to the same Pod by the runners-controller. The
  runner's `docker` group is pinned to GID 123 to match the
  socket GID dockerd creates in the sidecar.
- One image per Ubuntu release a Runner Profile can pick:
  `OS_VERSION` (`ubuntu-24.04` default, `ubuntu-22.04`) selects the
  Dockerfile's base stage, published as `<semver>` and
  `<semver>-ubuntu-22-04`. See `image-rollout.md` "Ubuntu releases".
- `ImageOS=ubuntu24` / `ubuntu22`, as GitHub-hosted runners set it, from
  each base stage. Setup actions such as `erlef/setup-beam` read it to
  pick a prebuilt binary and fail without it.
  The default base matches the Amp orb template's Ubuntu release, so
  native builds share Mix dependency cache keys with orbs; Tuist's own CI
  stays on it. `runner` is UID 1000 on every base (24.04's `ubuntu` user
  is removed): cached checkouts and Docker data roots from earlier jobs,
  possibly on another release, are owned by it.
- `/usr/local/lib/android/sdk` — Android SDK, with `ANDROID_HOME`
  and `ANDROID_SDK_ROOT` exported. Same path and same
  bake-it-into-the-image posture as GitHub's hosted Ubuntu image,
  because Gradle cannot even configure an Android project without
  a platform + build-tools ("SDK location not found"). Platforms
  and build-tools are selected by a version FLOOR
  (`ANDROID_PLATFORM_MIN_VERSION` / `ANDROID_BUILD_TOOLS_MIN_VERSION`
  build-args), not pinned: this image runs customer workflows, so
  it cannot assume anyone's `compileSdk`. Everything Google
  publishes at or above the floor is installed, which means new
  platforms roll in on the next SDK-stage rebuild with no platform version bump
  anywhere — the same approach the hosted image takes with
  `platform_min_version` / `build_tools_min_version`. Do NOT
  re-pin these to whatever `android/` happens to target; that
  breaks any customer on a newer platform.
  No NDK is installed, and that is a standing decision rather than
  a gap to close. It is the bulk of the hosted image's Android
  footprint (three majors, roughly 10GB expanded) and only
  native-code builds need it — a pure Kotlin/Java app never
  touches it. Heavy toolchains that serve a minority of jobs
  belong in per-account cache volumes, not in an image every job
  on the fleet pulls. The automatic `runnerCacheVolume` APFS mechanism is macOS-only.
  Linux workflows can use the opt-in generic directory volumes described below
  when their fleet enables them; otherwise a workflow that needs the NDK installs it per job with
  `$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager ndk;<version>`,
  which works because cmdline-tools ships here and the licenses are
  already accepted.
  `ANDROID_NDK_HOME` and its siblings are deliberately left unset.
  The hosted image sets them, and customer builds do read them, but
  a variable pointing at an NDK that is not installed fails deep
  inside CMake instead of failing fast.
  Resolved in the `android-sdk` builder stage (sdkmanager needs a
  JVM); the final image's JDK comes from apt instead (below).
- JDK 21 (`openjdk-21-jdk-headless`, `JAVA_HOME` and
  `JAVA_HOME_21_X64`) and, on 24.04, `/etc/pip.conf` with
  `break-system-packages = true`, both as GitHub's hosted Ubuntu image
  ships them. Only the default JDK major: other majors come from mise or
  `actions/setup-java` in the job. The Java trust store is built from the
  filtered system bundle and checked by `java-store.sh` at build.

No `inject-env.sh`, no launchd plist, no VM-halt trap — kubelet
projects env + SA token natively, container exit IS the
substrate's terminal signal.

## Credential split (token isolation)

A Linux runner Pod runs untrusted workflow code (incl. fork PRs),
so the container that runs it must never see the dispatch SA
token — that token is pool-scoped and could claim other tenants'
queued jobs. The controller's `podtemplate.Build` splits the Pod:

- **`poller` init container** — the only container that mounts the
  token. Runs `dispatch-poll.sh` in poller mode; on a claim it
  writes the minted, job-scoped JIT to a shared `tuist-runner-jit`
  emptyDir and exits 0. Runs as root so it can write that
  root-owned emptyDir (it executes only our poll script, never
  customer code).
- **`runner` main container** — no token. kubelet starts it only
  after the poller init container exits, so by then the JIT (if
  any) is already staged. Runs `run-job.sh`, which reads the JIT
  and runs the runner. A leaked JIT post-claim grants nothing
  the runner isn't already running under.

A Buildkite job goes through the same split. The poller stages a
`<jit>.buildkite-env` file instead of a JIT, holding the single-job
acquisition token plus a **report token**, and `run-job.sh` runs
`buildkite-agent` rather than `./run.sh`. The report token is what
makes this work under token isolation: a Buildkite job reports its own
log and outcome from a `pre-exit` hook, which needs a credential, and
the SA token is exactly the credential this split exists to keep out of
that container. A report token names one job and authorizes only what
that job could already do — write its own log, declare its own exit
status — so staging it changes nothing about what the container can
reach. See `Tuist.Runners.Buildkite.ReportToken`.

A warm-standby Pod therefore sits in `Pending` (poller polling in
Init) until a job is claimed, not `Running`. macOS keeps the
single-container shape — the Tart VM is the isolation boundary and
tart-kubelet projects the token into it. See
`infra/runners-controller/AGENTS.md` for the full Pod shape.

## docker

dockerd does NOT run in this image. It runs in a sidecar; the
runner reaches it via `DOCKER_HOST=unix:///var/run/docker.sock`
injected by the controller, with the socket mounted from a
shared emptyDir. See `infra/runners-controller/AGENTS.md` for
the sidecar Pod shape + lifecycle.

`/home/runner/actions-runner/externals/` (the node runtimes the
actions-runner tarball ships) is copied out of this image into a
volume the sidecar mounts at the same path, because the runner
bind-mounts it into `container:` job containers as `/__e` and
dockerd resolves that path on its own side. Moving the runner
root, or trimming externals from the image, breaks job containers
— see "Why stage externals" in the controller doc.

## Build

From this directory:

```bash
docker build --pull --build-context certificate-trust=../certificate-trust -t ghcr.io/tuist/tuist-linux-runner:dev .
```

`RUNNER_VERSION` is a `--build-arg` (default lives in the
Dockerfile). Renovate keeps it bumped to the latest
`actions/runner` release; the value flows into `helm` via the
release-pipeline digest rewrite, same shape as the macOS image.

Every release asset the image fetches directly is checked against a
SHA-256 pinned in the Dockerfile before it is unpacked or run
(actions/runner, kubectl, helm, gh, the Android command-line tools, the
Docker apt key, and the Buildkite and Bitrise agents); apt packages and
the SDK packages sdkmanager installs are checked by apt's signatures and
sdkmanager's repository manifest. Renovate updates `RUNNER_SHA256` with
`RUNNER_VERSION`, in the same pull request as the macOS pins; compare it with
the release notes before merging. It does not update the other pins, so for
those update each `*_SHA256*` ARG next to the bumped version from the
release's published checksums. No bump is automerged. A missing update fails
the build at `sha256sum -c`. Base and builder images and the `# syntax=`
frontend are pinned by digest.
Land a change to these checks as `fix(linux-runner-image)`: a `chore`
commit cuts no release, so the fleet keeps running the previous image.

## CI

The release pipeline mirrors the macOS runner image release
(`runner-image-release.yml`) but runs on a standard cloud Linux runner (no
Tart / GUI session needed). Steady-state: `feat(linux-runner-image)` /
`fix(linux-runner-image)` conventional commits on `main` trigger
`.github/workflows/linux-runner-image-release.yml` (`docs`, `refactor`,
`perf`, `style`, `test` and `revert` release too; `chore` and `ci` never
do, so never use them for a change the fleet needs), which builds and pushes
`ghcr.io/tuist/tuist-linux-runner:<semver>` + `:latest`, tags
`linux-runner-image@<semver>`, stages the image on canary and production hosts
(`linux-runner-image-stage.sh`, up to an hour, like macOS's announce job),
reports the release to production's server, which rolls the default Ubuntu
shapes out in account waves, and then dispatches Server Production Deployment.
It is not part of the deploy cascade. Deploy resolves the latest tag to a digest for
`runnersFleetLinux.shapeRunnerImage` and checks staging before pool promotion.
Canary waits for the candidate and fails closed so acceptance cannot qualify an
old image. Other environments check once and hold unprepared pools, with the
same one-hour/error fallback policy as macOS; later deployments reevaluate those
holds. The release job alone writes
the registry build cache; PR/manual builds may read it. Preserve the
large dependency layers before release-specific inputs and keep the
script-only layer-delta CI check. See [image rollout](image-rollout.md)
for cache refresh, readiness, rollback and validation. Ad-hoc
rebuilds for branch validation go through
`.github/workflows/linux-runner-image.yml`: `pull_request` builds
without pushing, `workflow_dispatch` pushes `:sha-<git-sha>` only
(`:latest` and semver tags belong exclusively to the release
flow).

`pull_request` also syntax-checks every shell script and runs
`metrics-sampler_test.sh` inside `ubuntu:24.04` — the image's own
base, so the sampler's byte formatting is exercised against mawk
rather than whichever awk the CI runner happens to ship.

`run-job_test.sh` exercises the generated job-start hook, including
late environment-file expansion and jobs without a cache endpoint.
`.github/workflows/linux-runners-staging-smoke.yml` with `gradle_cache`
enabled validates a deployed image with a real Docker job container. Select the runner
profile, matching server URL, and an existing Gradle project authorized
for the repository's OIDC token. It requires the injected endpoint to
be reachable, then runs `gradle-cache-smoke.sh`: a unique task input
must upload on the first build and hit remotely after deleting outputs,
with local caching disabled. Run this against the candidate image
before promoting it, then against the production runner profile.

The `compile_project` fixture accepts staging's existing private runner cache
(`kura-tuist-ovh-gra-runners`) as well as EU-West regional cache endpoints.
Keep both paths eligible so public-egress qualification can verify a real
private-cache compile/restore before the regional-cache migration.

With `compare_regional_cache` enabled, the same staging workflow runs
`gradle-regional-benchmark.sh`. It requires dispatch to inject the existing EU-West
Service (including a moved -m instance) and compares it with an explicitly selected remote-region Service.
Five alternating cold/restore pairs at each payload size use unique keys,
disabled local caching and checksum verification. Keep the raw CSV/log artifact;
`summarize-gradle-pn-benchmark.mjs` validates and summarizes it. Record the actual
underlay path separately: a remote region on vRack still crosses the WAN.

`measure_request_latency` runs `kura-request-latency.mjs` independently of the
Gradle timing fixture. It measures health, authenticated HEAD hit/miss and 1 KiB
reads over persistent and fresh HTTP/1.1 connections. Ten warm-ups precede 100
alternating samples per endpoint/case; status, metadata, body and connection
reuse checks are mandatory. Credentials stay in memory and outside artifacts.
Use `summarize-kura-request-latency.mjs` for the raw CSV's median/p95 table.

The pn/wan CSV labels are retained for historical comparisons; they do not prove
private transport. New results must identify the ordinary regional instance.

Staging drills can set `hold_seconds` (0–900) to pause the synthetic smoke after
upload, with a `cold-complete` marker in its temporary fixture, before restoring
through the originally injected endpoint. `compile_project` builds real Gradle
plugin production/test Kotlin sources with fresh task inputs and checks remote
restores against every compiled class checksum. Keep local build caching off.

## How it ends up serving traffic

1. `runnersFleetLinux.pools[].runnerImage` (helm value) is
   digest-pinned to a built image.
2. The runners-controller's `RunnerPoolReconciler` creates a Pod
   with this image; kubelet on the Hetzner Cloud node pulls the
   OCI image (cached on subsequent Pods scheduled to the same
   host) and starts the containers.
3. The `poller` init container runs `dispatch-poll.sh`, exchanging
   the projected SA token for a JIT config (200 with the JIT when
   a queue row is claimed, 204 while idle), then stages the JIT
   (plus `<jit>.setup-info`, the "Set up job" group linking the job
   to its dashboard page, which `run-job.sh` copies to the runner's
   `.setup_info`) and exits. The `runner` main container starts, runs the GitHub
   Actions runner single-shot under that JIT (no token), and
   exits. The runner-container exit is what kubelet observes for
   billing + reaping; the rest is identical to the macOS path
   (which keeps the single-container shape — see "Credential
   split" above).

For the customer-facing dispatch label, autoscaling, and capacity
model see `server/lib/tuist/runners.ex` and
`infra/helm/tuist/values.yaml` (`runnersFleetLinux.pools[]`) —
this doc is only about the container image.

## GitLab CI

The poller stages `<jit>.gitlab.json` with one assigned job and its report token, then writes the JIT marker for sidecars. `run-job.sh` launches `/usr/local/bin/tuist-gitlab-runner`; the reusable GitLab runner token stays on the server. The same executor is built for macOS. See [executor context](gitlab-runner/AGENTS.md); validate it with `GOWORK=off go test ./...` from that directory.

Remove Ubuntu's default `.bash_logout` from the runner home: its console
clearing fails in GitLab's noninteractive login shell before checkout. The
image build runs a login-shell smoke check as the runner user.

- GitLab staging cleans partial credential files on failure and stages the optional cache endpoint before the job-start marker. `run-job.sh` exports that endpoint before choosing the provider. `gitlab-dispatch_test.sh` exercises the actual Linux/macOS staging branches with synthetic assignments and checks failure cleanup and endpoint inheritance.

## Generic Linux cache volumes

`tuist-cache-volume` is wrapped by `.github/actions/cache-volume` with key/path
inputs. It asks the local agent for a private snapshot clone; workflow OIDC is
not needed. The server binds the actual executed job through the runner session.
Acquisition has a 30-second HTTP deadline. On failure it creates ordinary
job-local directories and reports `cache-hit=false`; it must never schedule a
late bind mount after returning cold. The host has a shorter, cancellable restore
budget. Mount errors after acquisition still fail visibly.

`--key` is required; the client accepts `tuist-` keys because Tuist's own steps
use them, and only the wrappers reject them. `--size NGB` (1 to 100,
decimal GB) and at most 16 `--path` values are validated before acquiring; the
size travels as `requested_volume_bytes` in the Linux `/acquire` body and the
macOS mailbox request, and only when given. `.tuist-paths` at the volume root
maps each path spelling to its subdirectory (`manifest.go`): a mapped spelling
keeps its subdirectory, others get `data` (single path) or the spelling's
digest, and `data` never goes to a spelling other than the one the manifest
records for it. Write it only when it changes, so unchanged jobs stay
unchanged; the macOS change check counts it. On macOS the client attaches the
image with
`-nomount`, grows the APFS container with `diskutil apfs resizeContainer
<container> 0` when the host enlarged the image, then mounts the volume with
`diskutil mount nobrowse -mountPoint`. None of this needs root; a failed
growth warns and mounts at the old size. Growing a mounted container makes
Disk Arbitration remount it under `/Volumes`, so never grow after mounting.

The static client is on PATH and copied to `externals/tuist-cache-volume` so
container jobs can use `/__e/tuist-cache-volume`. The job-start hook passes the
endpoint and pod identity through GITHUB_ENV. Runner and DinD share only their
own pod UID subtree. See [behavior and rollout](../runners-controller/cache-volumes.md).

The Linux client asks `/acquire` for `mount: guest`. When the pod's cache
directory holds `volume.img`, it sends the broker a `{"volume": <scope>}`
request with its namespace and `<scope>/volume`: the broker loop-mounts the
image once per pod (`LOOP_CONFIGURE` with autoclear, growing it with resize2fs
when the host enlarged it) at a private `/mnt/tuist-volumes/<scope>`, binds it
at `volume/`, and the client binds `<scope>/volume/<name>` subdirectories as
before (`volume_linux.go`). The job's file metadata then stays on guest ext4
instead of virtio-fs. `post_job` runs `--volume-teardown` for every provider
when volumes are routed, after the Docker teardown: the broker unmounts every
mount of those devices in the runner's namespace (never its own directory),
then per volume walks ctimes against the mount time (`changed`), syncfs, reads
`errors_count`, FITRIM, measures, copies `.tuist-paths` beside the image,
unmounts and writes `volume.json`, `clean` only when the ext4 instance is gone.
Without a report the host withholds the volume.

Buildkite uses the plugin in [ci/cache-volume](../../ci/cache-volume/AGENTS.md).
Persist pod-local volume routing to the staged environment before starting the
agent, then re-export it in the global environment hook after sanitization.
Pass an explicit job-local `--plugins-path` when starting Buildkite: the
standalone binary has no packaged configuration supplying that directory, and
plugin preparation fails before pre-command hooks without it.
GitLab forwards the same three routing variables through RunnerSettings.
Bitrise gets them in the job env file the build start hook reads
(`~/.bitrise/tuist-runner-job.env`), from which the `ci/cache-volume/bitrise`
step takes them, since the agent's passthrough to builds is not documented.
Neither path receives node-agent or object-storage credentials or decides publication.

Cache paths are real bind mounts, including in ordinary Docker job containers.
The existing privileged DinD sidecar runs the mount broker; clients pass mount
namespace and target directory descriptors over a pod-scoped Unix socket. Never
share PID namespaces, grant workflow mount privileges, or expose another pod's
cache subtree. The broker bounds source resolution with os.Root and creates each
mount in a short-lived worker. Validate with the privileged Linux bind-mount suite
in linux-runner-image.yml, including a client without CAP_SYS_ADMIN in separate
PID/mount namespaces. Roll out controller and runner image together on idle pods.

- The shared cache client also supports macOS: use unique mailbox requests per
  attempt, remove completed request/response files, and retry busy clean detaches
  five times. After a busy attempt, log the user's processes holding the mount
  (`lsof` on the mount point) and SIGTERM them, then SIGKILL after the next busy
  attempt; never force-detach. Sample filesystem usage before detach, bind it to the lease, and
  write the detach proof only after both clean detach and the usage report succeed.
  Launch hdiutil without RUNNER_TRACKING_ID so GitHub's orphan cleanup cannot
  kill the image helper before dispatch detaches it. Keep job process tracking
  intact for all other commands and preserve the clean-detach publication gate.
  Unmount every volume before waiting for the host's `.released`, and keep the
  VM running while confirmations arrive: the host drops the writes of a
  hot-plugged volume whose disk Tart had not detached when the VM stopped.
- Attach shared images without `-quiet` so a failure carries hdiutil's reason,
  and retry a failed attach (three attempts, freeing the mountpoint between
  them): it fails transiently with the image intact. A final failure is left in
  the share's `.attach-error` for the host to log. After a clean detach, flush
  the shared image through a read-only descriptor (the guest may not be allowed to
  write a cloned image) before writing `.usage` and `.detached`. Use `F_FULLFSYNC`
  and fall back to `fsync(2)`: the guest's virtio-fs share answers `F_FULLFSYNC`
  with `ENOTTY`, and `os.File.Sync` issues the same fcntl on Darwin. A failed
  flush withholds publication, since the host would otherwise seal an image still
  missing the job's writes.

## Cached checkouts

- The job-start hook runs `tuist-cache-volume --checkout "$GITHUB_WORKSPACE"`
  when cache volumes are routed (15 s on the host, 20 s in the client). When the
  agent answers with a mounted clone, the client checks its `.tuist-volume`
  proof and asks the broker to bind `<scope>/checkout` at the workspace, in the
  runner's namespace and the DinD sidecar's (dockerd resolves `/__w` there for
  container jobs). The broker accepts a workspace only as a clean path relative
  to the work directory whose inode is the client's target, and refuses
  non-empty targets in either namespace. Any miss leaves the workspace empty, so
  actions/checkout clones as before; it never fails the job.
- With a checkout mounted, `tuist-cache-volume --key` leaves out a path in the
  checkout's `.git` that already holds data (such as `.git/lfs`) with a notice
  instead of refusing it as non-empty; with no path left it attaches nothing and
  reports `cache-hit=false`.
- When the host granted a checkout (mounted, `cold`, `capacity`) the hook
  records `/home/runner/.tuist-checkout.json`; the agent takes an export only
  from a pod it remembered a grant for and refuses any other with 409. A
  `timeout` is mostly the server still waiting for GitHub to report the job
  (425), before any grant, so it records nothing, like `busy`, `denied` and
  `error`. After the runner exits,
  outside GitHub's job time, `run-job.sh` runs `--checkout-export`: it packs what
  the job's checkout added in `/home/runner/work/_tuist_checkout_export`
  (hard-linking LFS objects where it can) and streams it as a tar to the agent's
  `/checkout-export` (3 minutes; a cold export carries the whole repository).
  The runner never gets a writable host directory.
- The export runs git as the runner user with `safe.directory=*`: a container
  job's actions/checkout runs as the container's root, so the workspace's
  `.git` belongs to root and git would refuse it as dubious ownership, leaving
  the lineage cold forever (`skipped (no commit checked out)`).
- The export (shared with macOS, `checkout_export.go`) packs the job commit and
  the trees and blobs of its tree that the mounted master's tip tree lacks, and
  names the job commit as its only shallow boundary. It never asks git to walk
  history: a job that fetched full history (`fetch-depth: 0`) would otherwise
  leave out objects only the tip's ancestors had, which the shallow master on
  the host does not hold, and the host's `index-pack --strict` refuses the pack.

## Docker cache

- Pools with `dockerCache` run the dind sidecar's dockerd under
  `tuist-cache-volume dind SOCKET ROOT EPHEMERAL -- dockerd ...` (`dind_linux.go`):
  the supervisor serves the mount socket itself and owns dockerd, restarting it
  only for a switch; an exit nobody asked for ends the supervisor with dockerd's
  code, so the sidecar restarts as before. It also sets `TUIST_DOCKER_CACHE=1`
  on the runner.
- With `TUIST_DOCKER_CACHE=1` the job-start hook runs `tuist-cache-volume
  --docker` concurrently with the checkout and waits for both. The client asks
  the agent's `/docker`, checks the `.tuist-volume` proof and the regular
  `docker.img` file, and sends the supervisor a `switch` (a JSON object without
  descriptors on the mount socket). The supervisor stops the idle dockerd,
  unmounts the ephemeral data root, loop-mounts the image at `/var/lib/docker`
  and starts dockerd again. An image the kernel refuses to mount is formatted
  empty with the host's format arguments and mounted again, the switch answers
  `reset` and the teardown reports it, so that job replaces the saved data root;
  any other failure remounts the ephemeral root. Before dockerd starts on a saved
  data root, or on the head's clone for a merge, `keepDockerCache` deletes
  everything but images, layers, build cache, volumes, the ledger and
  `engine-id` (without it BuildKit drops its cache): a job is
  root over its data root, so it can save a container teardown never lists, which
  dockerd would start in a later job. It switches at most once per pod. The hook records `/home/runner/.tuist-docker.json`.
- After any provider's executor exits, `run-job.sh` runs `--docker-teardown`. With a mounted
  volume the supervisor removes every container, ordinary volume and non-default network,
  keeps each image under an internal `tuist-docker-cache:<id>` reference and
  removes its registry tags and digests, so every later reference resolves and
  is authorized against its registry again; it drops images no job pulled, ran or
  built for 14 days (`tuist/ledger.json` in the data root), trims the build cache
  to 10 GB, stops dockerd, unmounts and writes `docker.json` beside the image
  (`clean`, `changed`, `reset`, the inventory; a reset data root is always
  `changed`). Before that, when the agent's `/docker-merge` offers the saved head
  another job published since the mount, a changed data root is merged with it:
  a second dockerd runs on the head's clone (`/var/lib/docker-merge`, its own
  socket, no networking), the images one side added since the mount and the
  other lacks are copied into the other with `docker save | docker load`
  (`planDockerMerge`: whichever moves fewer bytes; an image of the mount that
  either side removed is never brought back), the ledgers are merged, and the report names `merged_generation`
  and `merged_into` (`branch` or `head`) and describes the merged root. Any
  failure leaves the data root as the job left it. Without a volume, a job the agent answered
  `unseen` reports `/docker-seen` when the daemon holds any image, so the
  repository's next jobs get one. Neither ever affects the exit code.
- `planDockerTeardown` decides what survives: a job used an image when one of its
  containers ran it or it has a registry reference (teardown removed every one
  the last time). `changed` compares image IDs, useful BuildKit records and
  explicitly retained builder-volume metadata with the mount, or a used image
  whose saved last use is a day old. Ignore transient `source.local` records and
  ordinary layer access times; include `exec.cachemount` access times because
  their contents can change without a size change. Never gate new build work on
  a 1 GB size delta. Build-only jobs mark Docker seen even with no loaded images.
- `.github/actions/setup-docker-builder` opts into a stable, keyed Buildx
  `docker-container` volume with `keep-state: true`. Only local volumes with the
  exact hashed name and `dev.tuist.cache=buildkit` label survive cleanup; custom
  volume drivers/options are refused. Snapshot their tree metadata without
  following symlinks, bounded by teardown's context and one million entries.
  Default upstream setup with a random name and `keep-state: false` is ephemeral.
- Merge BuildKit volume keys three ways against the mount (`planBuildkitMerge`):
  this job's complete state for a key it changed or added, otherwise the head's;
  a key one side removed stays removed unless the other side changed it. Never
  bring back a builder a job's prune or retention deleted, and skip copying
  identical states. Never splice BuildKit databases.
  If the daemon's embedded build cache changed, merge images into the branch so
  that new build work survives; concurrent embedded caches use last-writer state.
  Stop/remove BuildKit containers before copying their volume state. A failed
  copy withholds publication. Builder state remains inside the guest's ext4 data
  root; the host never parses it. The action configures BuildKit GC near 10 GB
  per key, within the existing whole-image capacity/publication limits.
- `TUIST_TEST_DOCKER_CACHE=1` enables the real Docker integration suite in a
  disposable privileged Docker 28 DinD container, never on a shared daemon.
  It creates an ext4 image, compiles a Go program, tears down/unmounts, then
  starts fresh daemons and clients for identical and changed-source builds.
  Require layer hits, the prior job's mutable-cache marker, correct new outputs,
  publication eligibility and removal of ordinary service volumes for both
  drivers. CI keeps its timing log; these are controlled integration measurements,
  not production or end-to-end job benchmarks.

## API jobs

Jobs created through the Tuist runners API are staged as `<jit>.api-job.json`
(macOS: `/tmp/tuist-api-job.json`) and run by `tuist-job-runner`
(`job-runner/`, stdlib only, built for both images). It fetches only the job's
commit, scopes the clone token to the repository origin through git's
URL-matched config (never the remote URL, argv or the script's environment),
or, when the job has a `source_url` (a remote build's uploaded Git bundle of
that one commit), fetches the bundle instead of cloning and never logs its URL,
masks secret values, streams logs with Buildkite-style timestamp markers and
stops the process group on cancel or timeout. Job outcomes exit 0. Validate with
`GOWORK=off go test -race ./...` from `job-runner/` and `api-dispatch_test.sh`.
On Linux, with cache volumes routed, `run-job.sh` first mounts the repository's
cached checkout (`tuist-cache-volume --checkout`) at `<builds>/checkout`, which
it names as the job runner's `--checkout-dir`, and runs `--checkout-export`
after the job. The job runner keeps a mounted checkout (a `.git` directory
there), points its origin at the job's URL and fetches into it; without one it
clears the directory and clones as before. The script gets the path as
`TUIST_JOB_CHECKOUT`. The server decides whether the job gets a checkout and
whether its export may move the master (`CacheVolumes.allocate_checkout/1`).
A job whose payload has `"checkout": false` (the API's `checkout` field) runs
no git at all: the job runner creates the empty checkout directory and starts
the script there, for scripts that check out the repository themselves. The
server stores such a job with `cached_checkout` false, so no cached checkout is
mounted or exported. A payload without the field checks out.
