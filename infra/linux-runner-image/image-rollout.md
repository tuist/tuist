# Linux runner image releases

The production release job in `server-production-deployment.yml` imports and
exports `ghcr.io/tuist/tuist-linux-runner:buildcache-v2` with BuildKit's `mode=max`.
This retains the Android SDK and Go builder stages across ephemeral builders.
Only the serialized main release writes this tag. PR and manual builds can read
it, but export their cache to their existing GHA scope. The first release seeds
the registry cache; it cannot reuse layers that previous releases never saved.

The release job previously had no cache at all. GHA caching was configured only
in the PR/manual workflow. On 2026-10-27 the GitHub cache usage API reported
107,835,444,278 bytes for this repository, and Linux build-cache indexes belonged
to PR and branch refs. This establishes the missing release cache; it does not
establish historical eviction or a 10 GB repository limit.

Ubuntu, Temurin, the golang builders and the `# syntax=` frontend are
digest-pinned. Renovate routes their updates through the
Linux image release component. apt, Docker/CLI tools, and the Android SDK precede
the runner tarball, compiled clients, and scripts. `RUNNER_VERSION` is declared
immediately before its download, so bumping it does not invalidate earlier RUN
instructions. The SDK uses `COPY --link` to preserve its blob when unrelated
tooling changes. Script modes are set by COPY rather than a later chmod that
would copy binaries into a changed layer.

SDK discovery still installs every stable platform/build-tools version above
the configured floor, without NDKs. Discovery happens when its builder stage
is invalidated, including a Temurin digest update; a script-only release now
intentionally reuses the SDK. To force a toolchain refresh without changing
inputs, rebuild with `--no-cache-filter android-sdk,runner`.
Prefer a reviewed base digest update so normal releases also
invalidate the cache consistently.

## Pool promotion

The deploy resolves the selected semver or explicit `linux_runner_image_tag`
through `ghcr-manifest-digest.sh`, and passes the digest reference to
`runnersFleetLinux.shapeRunnerImage`. Explicit pools inherit it unless they have
their own image pin. Re-tagging the identical manifest leaves the pool image
unchanged. Pin explicit pool images by digest as well; readiness checks require
immutable references.

After Helm preflight and KVM preparation, `linux-runner-image-prepare.sh` reads
the same rendered pools that Helm will install. That render is the desired-image
announcement, including explicit pools, fleets, and runtime classes. This avoids
another writer sharing the macOS `tuist-upcoming-runner-images` ConfigMap, and
also covers manual pins and rollback releases without relying on a prior release
announcement. Normal jobs continue using the existing pools during preparation.

Releases run in `linux-runner-image-release.yml`, outside the deploy cascade,
like macOS's `runner-image-release.yml`. After tagging, its `announce` job runs
`linux-runner-image-stage.sh` on canary and production: it retargets the
release's live Linux pools that run a released image by digest (tag-pinned
pools are left alone) and waits up to an hour for the same helpers the deploy's
check creates. Only then does it dispatch Server Production Deployment, which
finds them ready and moves the pools. A deploy that runs first, for another
change, holds and stages as below. The job only warns on failure or timeout and
dispatches the deploy anyway, as macOS does.

In production the default Ubuntu release's shape pools do not move with that
deploy. The `rollout` job lists them (`linux-runner-image-rollout-lines.sh`, one
line `linux.<shape>` per shape) and reports the release to
`POST /api/internal/runners/image-releases`, which pins each line to the image it
runs in the `tuist-runner-line-images` ConfigMap (the chart renders the pin over
the values and any staging hold) and starts a Linux rollout
(`Tuist.Runners.ImageRollouts`): wave 0 (Tuist's own accounts) soaks 15 minutes,
waves 1 to 3 soak 5, each judged by its candidate's job failures against the
line's, and completion patches the pools. If the report fails, the deploy is not
dispatched. As on macOS, the `probe` job then dispatches one line probe per
candidate (`runner-image-line-probes.yml`, `platform=linux`: the expected digest
and `linux-runtime.sh`), and wave 0 does not soak before every line's probe
passed. The candidates keep no warm runner and start no Pod while their line has
a queued job, so a rollout never takes a seat a customer job is waiting for; a
probe that cannot get a seat waits, and the wave deadline pauses the rollout.
See `server/lib/tuist/runners/AGENTS.md`. The
Ubuntu 22.04 pools, account image pools and canary still move with the deploy.

One temporary DaemonSet per unique namespace/fleet/preparation-runtime/image starts only
`/bin/sleep`, with no dispatch token, host mounts, or job registration. Managed
`kata-qemu` pools use a native preparation pod: Kata and the default runtime
share containerd's default overlayfs snapshotter, so the native pull populates
the same image store without reserving the RuntimeClass's 2560 MiB VM overhead.
Unknown runtime classes retain their own handler because their snapshotter may
differ. Keep this mapping in sync if the managed Kata snapshotter changes.
It selects Linux amd64 nodes in that fleet and tolerates the runner-tier and
temporary pool-reservation taints. It uses the default priority, with no priority
elevation over runner jobs. A completely full host can still wait for its small
CPU and memory request to fit.

Outside canary, the gate checks readiness once, without waiting or polling. It requires a
running container for the exact image, runtime and DaemonSet UID on every Ready,
schedulable host. Pools whose target is still preparing retain their own current
image through a deployment-only `runnersFleetLinux.imageHolds` values overlay.
Other pool settings and the rest of the deployment proceed normally. A later
deployment recomputes the holds and promotes ready targets; the background
DaemonSet never patches pools itself. First installations and fleets with no
Ready, schedulable hosts proceed without a hold. Returning or newly added nodes
can still require a pull.

Like macOS, a target staged for an hour proceeds even if preparation is incomplete.
The allowance starts at the helper DaemonSet's creation timestamp; repeated
deployments do not reset it. Kubernetes read/write errors produce a warning and
proceed with the requested images. These fallbacks can cause cold pulls, but
image preparation cannot delay the deployment with its own waiting loop. The
existing 125-minute job and 70-minute Helm-step ceilings remain unchanged.

Canary is different: the cascade must qualify the intended candidate before
production promotion. Its deployment sets `LINUX_IMAGE_STAGING_WAIT_SECONDS=300`
and polls readiness within that shared allowance before the Helm upgrade. It
checks every rendered Linux target, including already-selected images and new
pools. No serving hosts, incomplete preparation, or Kubernetes read/apply errors
fail qualification; neither the one-hour fallback nor old-image holds apply.
This adds up to five minutes of preparation polling under the existing step
ceiling, plus bounded API calls. A fresh canary fleet needs a Ready host before
qualification. Other environments keep the background policy above.

Helpers survive deployment completion and cancellation so pulls continue in
the background. They are scoped by a hash of the Helm release namespace/name
in `tuist.dev/linux-image-staging-owner`. A subsequent deployment removes that
release's obsolete helpers once pools have moved or a target is superseded.
Keeping the active helper through Helm completion also preserves the staging
timestamp and readiness evidence if Helm fails or rolls back. Cleanup failures
warn without discarding the readiness decision. Uninstalling the release does
not delete these out-of-Helm helpers: inspect the owner label and remove only
that release's `tuist-linux-prepull-*` DaemonSets. After cleanup the images remain
in kubelet's ordinary cache and are eligible for normal image garbage collection.

Rollback uses the same digest resolution and readiness policy and generally
reuses the old cached image. To revert the feature, remove the preparation call
and image-hold overlay and clean up its scoped helpers; digest pinning and the
registry cache can remain. No schema or stored-data migration is involved.

## Ubuntu releases

Runner Profiles pick an Ubuntu release (`os_version`), listed in
`runnersFleetLinux.osVersions`. The Dockerfile has one base stage per release
(`base-ubuntu-24.04`, `base-ubuntu-22.04`), selected by `--build-arg
OS_VERSION`; each sets its own `ImageOS`, the runtime package names come from
the base's `/etc/os-release`, and `runner` is UID 1000 on every base. Each
non-default release keeps its own registry build cache
(`buildcache-v2-ubuntu-22.04`), so the two builds do not evict each other.

One release version publishes all of them from the same commit: the default as
`<semver>` (and `latest`), every other release as `<semver>-<os-tag>`
(`1.42.0-ubuntu-22-04`). The deploy resolves `shapeRunnerImage` from `<semver>`
and `osRunnerImages.<os-tag>` from the suffixed tag. When that tag is missing,
as for a version released before the release existed, the chart renders no
pools for it and the server stops offering it; profiles already on it then
have no pool until a version with the tag deploys. `announce` stages each
release's pools on that release's image only (`tuist.dev/os-version`).

Pools of the default release keep the shape-only names; other releases'
pools append the tag and start at a warm floor of 0, so adding a release does
not multiply standby Pods. Raise its floor with the entry's `autoscaling`
block once it carries real demand.

Adding a release (e.g. 26.04): add a base stage and its runtime packages,
build it in `linux-runner-image.yml`'s `build-os-variants` and the release
workflow, add its tag to the deploy's loop, and list it in
`runnersFleetLinux.osVersions` once canary validated it. Changing the default:
existing profiles are pinned, so the old default's pools gain their tag in the
same deploy; rewrite unclaimed queued `fleet_name`s in that deploy, as the
Xcode retirement migrations do. Retiring a release: migrate its profiles and
unclaimed queued jobs to another release first, then remove the entry.

## Validation

The normal production cascade deploys canary, then requires Runners Acceptance
to pass before promotion. Each Linux target runs a native job and an actual
Docker job container. Native coverage includes non-root/KVM access, executable
clients and hooks, Android SDK contents and write access, Docker, Go compilation,
setup-beam, Kura's authenticated round trip, and process file limits.
The container probe checks workspace/actions/externals mounts,
checkout, the forwarded cache endpoint, and environment-file round trips.
The gate rejects missing, skipped, or failed Linux probes, and the dispatch
watchdog bounds pickup for both jobs. The hourly production run uses the same
coverage. The existing hotfix path bypasses this normal acceptance gate.
Canary's Docker probes require the exact intended runner digest and an actually
mounted cache before building. The server enables Docker cache authorization by
default in canary, so qualification does not depend on an out-of-band database
flag. Pool configuration still limits caching to the acceptance pool, and profile
opt-outs, execution binding and repository authorization still apply. Production
retains its `runner_docker_cache` flag and currently has pool caching disabled.

The three sequential Docker phases cover both `docker` and `docker-container`
drivers: cold (with an in-job seed build of the changed source that asserts no cache reuse), same-size write and final verification.
The next job's layer and mutable-cache assertions establish persistence; a sleep
or successful teardown handoff alone does not. An authorization denial or missing
mount fails the gate before building. Do not retry assertions or accept fallback
as a warm pass. Canary's single-host fixture does not establish fleet-wide
freshness or production cache reliability.

`bash .github/scripts/linux-runner-image-prepare.test.sh` exercises readiness,
immediate holds, later promotion, one-hour expiry, failure, release-scoped cleanup,
duplicate pools, runtime selection, first installation, bounded canary waiting,
and refusal of expired/wrong-image readiness evidence using a fake kubectl.
`bash infra/mise/tasks/helm/linux-image-staging.sh` verifies independent image
holds for explicit and shape pools in all managed environments, preserving every
other pool field and macOS images. Helm CI also tests the adjacent KVM gate.

Linux image PR and manual validation builds export a baseline OCI image and `mode=max` cache. Then
`verify-layer-reuse.sh` changes only `dispatch-poll.sh`, creates a fresh BuildKit
builder, imports that exported cache, and builds again. `compare-layers.mjs`
compares compressed layer digests and sizes, requiring a nonempty delta of at
most 10 MiB. This checks reuse across builders, not merely a warm daemon or
unchanged file contents. Its comparator tests include a rebuilt 1.4 GB SDK blob
with unchanged size. Run it locally after equivalent exports:

```sh
bash infra/linux-runner-image/verify-layer-reuse.sh /tmp/baseline.tar /tmp/build-cache
```

Before production promotion, exercise the gate in staging with a real image:
confirm an immediate hold, a retained background helper, promotion on a later
check, and scoped cleanup after pools no longer need that target.
The first release changes layer boundaries
and base pins and can be a large pull. Measure subsequent script-only releases;
the optimization does not promise small pulls for deliberate toolchain updates.

## Release benchmark

The Linux Runner Image workflow's manual `benchmark` mode compares a supplied
`benchmark_base` commit with the dispatched revision. It builds the base twice
using fresh builders without imported caches (the previous production release
configuration), then builds the candidate twice, exporting/importing an isolated
GHCR `mode=max` cache. The second build in each arm appends the same comment to
`dispatch-poll.sh`. Image and cache tags include the workflow run ID and attempt;
the benchmark never writes `latest`, semver tags, or the production build cache.

It records build/export wall time, compressed layer sizes and reuse, then runs
three pull samples per arm. Each sample gets its own disposable Docker daemon
and storage volume, pulls the seed image, and times the update including
unpacking. Arm order alternates between samples. This measures update pulls
with the prior release cached, without pruning or changing the host's image
store. Docker pull timings are an isolated registry/unpack measurement, not a
measurement of production kubelet, Kata boot, or job queue latency.

The artifact retains source revisions, Docker/Buildx versions, manifests,
per-build/pull logs, raw timings, and `results.json`. It uploads partial evidence
on failure too. Build timings include image push and (for the candidate) cache
export; they exclude builder bootstrap. Cold seed costs and update costs are
reported separately. Keep the PR draft while running either manual mode.
