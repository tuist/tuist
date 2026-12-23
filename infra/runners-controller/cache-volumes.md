# Linux cache volumes

Linux custom volumes use the same storage model as the automatic macOS cache:
persistent local masters, private copy-on-write branches, immutable object-storage
images, and generation-checked publication. No Ceph cluster, credentials, RBD
images or network block devices are required.

This runbook covers the Linux backend. macOS custom volumes use the shared
lifecycle with an [APFS backend](../tart-kubelet/custom-cache-volumes.md);
the existing automatic macOS repository cache remains unchanged.

The feature is disabled by default for self-hosted installs. Staging is enabled
for the validation below. The managed production overlay enables it through the
normal merge-and-deploy pipeline, including host filesystem provisioning.

## Workflow

The release interface is the dedicated `tuist/cache-volume@v1` action. Its
[distribution and CI-provider integrations](cache-volume-integrations.md)
covers the release workflow and the implemented Buildkite/GitLab wrappers. Until the first
release passes the live storage gates, test with a reviewed monorepo commit:

```yaml
permissions:
  contents: read
jobs:
  test:
    runs-on: tuist-linux
    container: eclipse-temurin:21-jdk
    env:
      GRADLE_USER_HOME: ${{ github.workspace }}/.gradle
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/tuist/.github/actions/cache-volume@main
        with:
          key: gradle-dependencies-v1
          path: .gradle
      - run: ./gradlew test
```

The standalone action release is part of the launch, with immutable version
tags and an advancing `v1` tag. Pin its release commit for production. Use one
key per action, with one or more paths (one per line), before any tool
populates those directories. Absolute,
relative and `~/` paths work. Existing nonempty directories cause an error.
`cache-hit` is `true` when attached from a published snapshot, otherwise `false`.
Do not restore an archive into the same path. A missing agent or failed attachment
warns and creates ordinary job-local directories. Acquisition waits at most 30 seconds;
the host has a 25-second budget for authorization and local work, and never
downloads inside it. Expired attaches are cancelled and remain ineligible for publication. Errors after attachment may
fail the build. No workflow OIDC permission or privileged container is required.

Keys allow 1–200 ASCII letters, digits, dots, underscores, slashes and hyphens,
starting with a letter or digit. They are metadata, never filesystem paths.
Identity includes account, provider, provider instance, immutable repository/project
or pipeline scope, key, architecture and
execution UID. Native jobs and root containers therefore have separate caches.
Mount path is not part of the identity. At most eight allocations per pod and
100 active local clones per host are admitted by default.

## Shared machinery and Linux substrate

Both platforms use `Tuist.Runners.VolumeHeads` for fast-forward compare-and-swap,
`Tuist.Runners.volume_master_upload_url` for checksum-signed immutable uploads,
`report_volume_head` for publication and supersession, and the existing master
and orphan cleanup workers. Objects use the same account-owned
`runner-volume-masters/<account>/<volume>/<digest>-<sha256>.image` infrastructure.
Linux storage names are `linux-<hash of volume UUID and clear generation>`;
macOS dispatch names still accept only `tuist-cache` and repository names. A Linux
custom volume cannot be selected as a macOS cache by widening storage validation.

The filesystem-specific implementation lives in `../runner-cache/local.go`:

- A dedicated XFS filesystem with reflinks (or another validated reflink-capable
  filesystem) holds immutable masters and sparse, 20 decimal GB ext4 images.
  Host-local branches use `cp --reflink=always`, the Linux equivalent of APFS
  `clonefile`. Unsupported or cross-filesystem clones fail; no full-copy fallback.
- A warm master is cloned locally. A host without the assigned version clones
  the newest older version of the volume it holds, else starts an empty ext4
  image (`cache-hit: false`) that is not saved over the existing version unless
  the server's cold-publish size rule allows it. Either way the agent then
  downloads the assigned version in the background through a presigned URL,
  checks its SHA-256 and restores it sparsely, so the host's next job is warm.
  It never advertises a hit from corrupt data.
- Archives hold only the image's data: the agent walks the extents the host
  filesystem reports with `SEEK_DATA`/`SEEK_HOLE`, drops zero chunks, and stores
  each remaining run with its offset in a zstd stream. Saving and restoring
  therefore scale with the data written, not the 20 GB logical size, and the
  restored image stays sparse. Restoration still accepts the full-image gzip
  archives published before this format. The SHA-1 artifact identifier and
  SHA-256 checksum describe the compressed object; unlike macOS's inventory
  digest, the Linux identifier is not a cache-file inventory. Downloads are
  bounded in compressed and logical size, extents must stay inside the image,
  and the checksum is verified before installation.
- Agents older than this format cannot read its archives and restore such a
  HEAD cold without publishing, so nothing replaces it. Rolling the Linux agent
  or tart-kubelet back past this format requires clearing the volumes whose HEAD
  a newer agent published.
- The host agent owns loop devices and mounts. Only `pods/<pod UID>` is exposed
  to that job's runner and DinD containers. Masters, images, journals, tokens and
  signed URLs stay outside workflow mounts. Mount operations reject symlinks.
The existing privileged DinD sidecar runs a mount broker inside the job's Kata
VM. The unprivileged client passes open target-directory and mount-namespace
file descriptors through a pod-scoped Unix socket. The broker resolves sources
only beneath that pod's cache root and transfers a detached bind mount into the
client namespace. This preserves normal tool paths in both native and ordinary
Docker job containers, without sharing PID namespaces or adding workflow
capabilities. Controller and runner images must be deployed together; the DinD
startup probe waits for the broker socket before a job can be claimed.


Current runner root filesystems are ext4, which cannot provide these reflinks.
`scripts/provision-cache-filesystem.sh` prepares a bounded, **fully preallocated**
XFS backing file and a persistent systemd mount on an existing host. It reserves
all backing bytes before use and leaves 40 GB free for the host, so filling the
inner cache filesystem cannot grow its outer file into kubelet's free space.
The default backing file is 200 GB; an operator can choose a different size.
Formatting disables discard and the persistent mount opts out of periodic
[fstrim](https://www.man7.org/linux/man-pages/man8/fstrim.8.html), preserving the
outer file reservation. Do not manually trim or hole-punch that backing file.
It never reformats or resizes an existing image; growing one is an operator
step ("Changing the cache size"). A dedicated block device with
XFS is also supported with automatic provisioning disabled.

Kata runner hosts collect unused container images at 77% host-filesystem usage,
targeting 74%, before the disk guard stops admission at 80% (cleared at 75%).
The cache image, Kata pool and sandbox data alone keep these hosts at 55-75%.
A lower threshold cannot reach its target, so every pass deletes every idle
runner image, as 70/65 did on every host above 70% after its 2026-12-01 rollout.
Sandbox placement stops near 70% used, so the thresholds rarely run; superseded
runner and sandbox template images leave by age instead, six hours after their
last use (a day on other Linux hosts). With a day, containerd grew from about
30 GB to 78 GB per host over the releases of 2026-12-14 and held every host at
the placement line. Kubelet restarts reset its in-memory last-use times, so an
image goes six hours after the restart at the earliest. Kura cache hosts retain
the default image-GC thresholds. This policy does not shrink the preallocated
cache or delete active containers or sandboxes. Deploying the provider change
uses the existing drained kubelet-config rollout; a live diagnostic session
does not apply it.

Managed production sets `cacheVolumes.provisioning.enabled=true`. A privileged
init container runs this same script in the host mount namespace before the
agent starts, covering both current and replacement hosts. It requires the XFS
tools already installed by fleet bootstrap, checks free space, and installs the
persistent systemd mount without restarting kubelet or repartitioning disks.
Retries retain existing contents and reject foreign mounts, symlinks, and
nonempty unprovisioned paths. An existing image of another size is kept as it
is; a new `sizeGB` reaches only images created after it, until an operator
grows the existing ones. Failure leaves the agent unready;
the host cannot advertise volume readiness. Each reconcile also labels the Node
`tuist.dev/cache-volume-<scope prefix>` for every lineage with an installed
master and removes the labels of evicted ones. Disabling provisioning never deletes
the backing file or unmounts existing storage. Runner scheduling prefers ready
hosts but does not require them. The agent creates `pods/` only after it has
verified the dedicated filesystem, and runner Pods mount it as `Directory`, so on
a host whose agent is not up yet they wait in volume setup instead of starting.
Kubelet used to create `pods/` itself (`DirectoryOrCreate`): on a freshly
installed host the warm runner Pods scheduled before provisioning, created it on
the host disk, and the init container then refused the nonempty root on every
retry. Hosts that accumulated pod directories that way before this change still
need the manual step: drain those pods and remove only their confirmed-unused
directories before retrying setup.

### Changing the cache size

The provisioning script never resizes an existing backing file, so a new
`runnersFleetLinux.cacheVolumes.provisioning.sizeGB` reaches replacement hosts
on its own and existing hosts only when an operator grows their image. Size it
against `/data`, which the cache shares with containerd and kubelet: kubelet
evicts Pods once `imagefs.available` drops below 15%, so the image plus the
host's peak use outside it (`node_filesystem_size_bytes - node_filesystem_avail_bytes`
on `/data`, less the current image) must leave that margin.

#### Growing an existing image

XFS grows while mounted, so a host keeps its masters, checkouts and Docker
caches, and needs no cordon or drain. The agent reads capacity and free space
with `statfs` on every admission, so it uses the new room at once, and the init
container keeps the grown file on its next start because it then matches
`sizeGB`. Writes to canary or production need elevation (infra/AGENTS.md).

Save this as `grow-cache.sh`, with `new` set to the new `sizeGB` in bytes. It
takes the provisioning script's lock, checks that the mount is this backing
file, and refuses a grow that would leave less than `keep` free on `/data`
(the host's peak use outside the cache plus kubelet's 15% margin; 200 GB on the
889 GB production hosts):

```bash
set -euo pipefail
img=/var/lib/kubelet/tuist-runner-cache.img mnt=/var/lib/kubelet/tuist-runner-cache
new=350000000000 keep=200000000000
exec 9>"$img.lock"; flock -x 9
dev=$(losetup --noheadings --output NAME -j "$img")
[[ -n $dev && $(findmnt -n -o SOURCE --mountpoint "$mnt") == "$dev" ]] || { echo "skip: mount does not match $img"; exit 1; }
grow=$(( new - $(stat -c %s "$img") ))
avail=$(df -B1 --output=avail "$(dirname "$img")" | tail -1 | tr -d ' ')
(( grow > 0 && avail - grow >= keep )) || { echo "skip: grow=$grow avail=$avail"; exit 1; }
fallocate -l "$new" "$img"   # preallocate the added bytes on /data
losetup -c "$dev"            # the loop device picks up the new length
xfs_growfs "$mnt" | tail -1  # grow XFS online
df -B1G --output=size,avail "$mnt" | tail -1
df -B1G --output=size,avail "$(dirname "$img")" | tail -1
```

Run it on one host, check it, then do the rest one at a time:

```bash
kubectl -n tuist-runners debug node/<node> --image=ubuntu --profile=sysadmin -i -q -- \
  nsenter -t 1 -m -- bash -s < grow-cache.sh
kubectl -n tuist-runners logs <node-debugger pod>
kubectl -n tuist-runners delete pod <node-debugger pod>
```

The attached session can end before it prints anything, so read the result from
the debugger Pod's log: `data blocks changed from … to …` followed by the cache's
and `/data`'s size and free GiB. The debugger Pod stays behind; delete it. A
rerun on a grown host prints `skip` and changes nothing. Afterwards the agent's
log should show attaches succeeding and prefetch restoring listed masters it
had refused with `no_space`.

#### Shrinking

XFS cannot shrink, so a smaller size means rebuilding the image, which discards
the host's masters, checkouts and Docker caches; jobs there start cold until
prefetch and jobs refill it. Do one host at a time.

1. `kubectl cordon <node>` and wait until no runner Pod is left on it.
2. Wait until the host's agent has published every job: its log shows no
   `publish`, `upload` or `delete` operation for ten minutes, and
   `kubectl debug node/<node> --image=busybox --profile=sysadmin -q -- ls /host/var/lib/kubelet/tuist-runner-cache/state`
   lists no journals.
3. Move the agent off with a taint it does not tolerate:
   `kubectl taint node <node> tuist.dev/cache-rebuild=true:NoExecute`, and
   wait for its `runner-cache-volumes` Pod to go.
4. In a sysadmin debug shell (`kubectl debug node/<node> --image=ubuntu --profile=sysadmin -it -- chroot /host bash`):
   `systemctl stop "$(systemd-escape --path --suffix=mount /var/lib/kubelet/tuist-runner-cache)"`,
   confirm `findmnt /var/lib/kubelet/tuist-runner-cache` and
   `losetup -j /var/lib/kubelet/tuist-runner-cache.img` print nothing and the
   directory is empty, then `rm /var/lib/kubelet/tuist-runner-cache.img`.
5. `kubectl taint node <node> tuist.dev/cache-rebuild-`. The agent's init
   container provisions the new size (it needs that size plus 40 GB free on
   `/data`), and the agent becomes ready.
6. Check the new size with
   `kubectl debug node/<node> --image=busybox --profile=sysadmin -q -- df -B1G /host/var/lib/kubelet/tuist-runner-cache`
   (the agents' capacity metric does not keep a node label), then
   `kubectl uncordon <node>`.

## Trust, publication and recovery

The agent binds source IP, pod UID and node before allocation. The server resolves
the actual executed job through its runner session and verified GitHub,
Buildkite or GitLab metadata. Workflow-supplied branch names never grant writes.
GitHub default-branch push/schedule/workflow_dispatch jobs may publish after
success; PRs and forks read private branches but cannot update the master.
See [provider policies](cache-volume-integrations.md).

Publication remains synchronous in the existing node-agent reconciliation path;
there is no background-upload service or detached publication queue. Linux must
first prove the pod is absent and the host CRI reports no ready sandbox or
non-exited container for that pod UID, then unmount and detach
its private image. Before unmounting, it checks `syncfs` and ext4 error counters
for delayed write-back failures (including host ENOSPC). A durable `.checking`
guard precedes that check; a failed or interrupted check disqualifies the branch
and deletion is acknowledged normally. A `.verified` marker permits upload
retries only after clean write-back and full loop detachment. It compresses the settled image, preflights the base generation,
uploads it and asks the shared macOS HEAD code to fast-forward. Only an accepted
image becomes a local master. A slow job cannot overwrite a newer generation;
concurrent changes are not merged. A lost publication response is idempotent.

The OS lifecycle boundary differs: the macOS guest uploads before halting its VM;
Linux's host agent publishes after teardown to prove that all writers are gone.
Consequently this implementation does **not** promise that the runner slot stays
reserved during upload. The upload-before-publication protocol and shared storage
machinery are the same; moving the Linux writer fence or slot-release boundary
requires validation against Kata, rather than trusting a job's completion signal.

The privileged agent alone receives the host containerd socket and uses CRI list
operations for that writer fence. Runtime errors fail closed. containerd replaces
its socket when it restarts and the file mount keeps the deleted one, so a
liveness probe restarts the agent once the mounted socket has no links.
Mounting `/run/containerd` instead would copy every container's mounts into
the agent and pin runner cache volumes. Waiting for the
whole kubelet directory before unmounting deadlocks: propagated child mounts
keep kubelet's SubPath mounts busy. After the runtime fence, unmounting releases
those children so kubelet can complete cleanup. Directory removal still waits
for kubelet's directory to disappear. No runtime socket enters a workflow pod.

GitHub's execution webhook can arrive after the first workflow step. An open
Linux session without that verified binding returns an explicit pending response;
the agent retries once per second. A Pod waits for the binding once: its first
pending response starts one 25-second wait that its checkout (still capped at
15 seconds) and every later volume share, and a request after that wait asks the
server once. During GitHub incidents the binding can arrive minutes after the job
started, so a wait per request only delays a job that runs cold anyway. A denied
identity is not retried, and no volume is allocated before verified attribution
arrives.
Every agent request to the server is idempotent and is sent again, within the
same budget, when a server rollout closes its connection or the server answers
502, 503 or 504 (`DoServer` in `../runner-cache`).

The journal is persisted and fsynced before creating a branch. Cold images are
formatted in a private temporary file and atomically renamed before exposure;
a restart never reformats an image a job could have written. Attachment checks
a per-use marker. Teardown errors retain the image for retry. Private branches
are released after durable sealing and publication acknowledgement. Local master
replicas are validated against the central HEAD every 30 seconds and evicted when
superseded, cleared, or idle for seven days. A superseded replica used in the
last 24 hours is first refreshed to the new HEAD in the background (see below).
Physical free-space watermarks drive admission and LRU eviction because reflinks
share blocks; summed logical sizes cannot measure host disk consumption.
An attach needs the free-space reserve plus what its copy is expected to
allocate beyond the default capacity: its expected size less the blocks its
local master already allocates. Defaults are eight allocations per pod, 100 active branches per host, 20 GB
logical volume capacity, and a 40 GB free-space reserve.

A cold machine can restore accepted images from the existing object storage.
Losing a host loses unpublished changes, not the last accepted remote master.
This version restores after a miss; it does not yet prewarm arbitrary custom keys
or steer by a particular cached key, because keys are first declared inside jobs.
Host/journal loss still requires operator reconciliation of usage records. Never
infer successful erasure from Node NotReady or a timeout. Clearing increments a
separate invalidation generation, removes the shared HEAD and schedules remote
object cleanup through the existing URL-TTL grace. Running branches cannot
resurrect it. Account deletion uses the existing master-prefix cleanup.

Allocation applies the same clear when the saved head's last measurement uses
80% or more of its capacity and a use cloned from that head, or from the head's
own parent, measured at 99% or more of its own. The parent counts because
concurrent jobs start from one snapshot: a sibling that saved replaces the head
the others filled, and each such save would otherwise restart the wait. A large cold fill alone never clears, so keys that are merely
big keep chaining warm. The new use starts cold and begins a fresh lineage;
running clones of the old lineage cannot publish. Unknown measurements never
trigger it. Without this, a nearly full head fails every job that mounts it and
failed jobs never publish a smaller image.

## User-visible management

Account **Runners → Volumes** shows volume count, retained logical used space
and cache hit rate with date ranges and period comparisons. Its searchable,
sortable, paginated table lists keys, repositories, platforms, used space,
capacity and last use. Volume details sit above the Overview and Jobs tabs;
the overview adds storage, hit-rate and job-run widgets compared with the previous period, their charts, and recent jobs.
Job history includes job and workflow names, cache lifecycle status ("Saved"
for published changes), hit/miss, sizes and a single mount timestamp.
Job details link back to their volumes. Unknown capacity is "Not reported".
Volume details warn when the saved snapshot uses 80% or more of its capacity;
job details warn when a failed job's copy reached 99% of its volume.
Readers need `runners_read`; clearing requires `account_update`
and a confirmation. Every browser query and mutation is account-scoped.

Operators clear a volume from a server Pod with the same semantics:

```bash
kubectl exec deploy/tuist-tuist-server -- bin/tuist eval 'Tuist.Release.clear_runner_cache_volume(<account id>, "<volume id>")'
```

It starts the repository and an insert-only Oban instance, so the prune of the
saved master is still scheduled, and raises when the account has no such volume.

Clearing invalidates immediately. Physical removal waits for running jobs,
responding storage agents and eviction of local master replicas. History remains available.
Account deletion cascades metadata; agents receive a delete decision for their
orphaned images and still enforce teardown fences. See
[export and erasure](../../server/data-export.md#linux-runner-cache-volumes-opt-in).

## Rollout and validation

1. Apply the additive publication-metadata migration and deploy the server.
   Build the controller, node-agent and Linux runner images. Upgrade the RunnerPool
   CRD explicitly when needed; Helm does not update CRDs automatically.
2. Managed production provisions the bounded filesystem through the opt-in init
   container. For manual/self-hosted setup, install XFS/e2fsprogs/util-linux and
   run `sudo scripts/provision-cache-filesystem.sh`. The agent probes reflinks and
   refuses the host root or kubelet filesystem. A failed host stays unready.
3. Enable `runnersFleetLinux.cacheVolumes` with an explicit agent image tag,
   `hostPath`, `maxSlots`, `volumeGB`, and `minFreeGB`. There is no storage secret.
   Existing object-storage configuration is reused through server-issued URLs.
4. Run `.github/workflows/linux-cache-volumes-smoke.yml` cold and warm on native
   and ordinary Docker jobs, including jobs on different nodes. Verify that host
   mounts propagate through Kata/virtiofs/DinD. Exercise all three CI providers,
   concurrent writes, untrusted and failed jobs, clearing during a job, agent
   restart, host loss, upload outage and filesystem exhaustion.
5. Track representative cold/warm workload duration and attach/upload cost.
   Local filesystem tests establish semantics, not deployed fleet performance.

The normal controller release publishes its cache-volume agent with the same
semantic version and checks both registry images before creating the release tag.
Managed staging and production inherit that version from `runnersController.image.tag`; an explicit
`cacheVolumes.image.tag` remains available for staging and self-hosted deployments.
No separate production kubectl elevation is part of the merge/deploy path.

`scripts/test-cache-filesystem.sh` runs the real Linux storage test in an isolated
privileged Docker container with its own disposable XFS image. It covers creating
and mounting ext4, local reflinks, private-write isolation, synchronous publication,
and verified restore on a second host directory. The controller image workflow
runs it alongside the Go suites. It does not substitute for the deployed Kata,
provider authorization and actual object-store gates above.

Rollback: disable new volume-using jobs, allow teardown/publication to settle,
then remove the agents and readiness labels. Never unmount the backing filesystem
under live jobs. Do not roll back to the RBD agent against local-image journals.
The new schema columns are additive; rollback after cleanup can drop them, but
would lose publication metadata.

### Staging evidence (September 23, 2026)

The [staging deployment](https://github.com/tuist/tuist/actions/runs/35888943138)
uses a separately provisioned 200 GB preallocated XFS filesystem on the staging
OVH Linux host. Its systemd mount and provisioning idempotency were checked; a host
reboot has not been tested. Production is unchanged.

The automated provisioning path was subsequently exercised in the same host
mount namespace used by the chart's init container, with a separate disposable
64 GB backing file. Cold creation, XFS reflink copies, the persistent systemd
mount, and an idempotent rerun preserving sentinel contents all passed. The
temporary mount, backing file, unit, and helper resources were removed; the
existing runner cache remained mounted. The
[filesystem CI run](https://github.com/tuist/tuist/actions/runs/35895316941)
also passed provisioning refusal/retry regressions and the real image lifecycle
suite. This tests setup and repeat execution, not a physical reboot.

Real GitHub native and ordinary Docker jobs passed
[cold attachment](https://github.com/tuist/runners-benchmark/actions/runs/35882826464),
[warm restoration](https://github.com/tuist/runners-benchmark/actions/runs/35883138500),
and [remote restoration after agent restart](https://github.com/tuist/runners-benchmark/actions/runs/35884140819).
The last test moved aside only the two disposable local smoke masters after all
active uses settled, forcing downloads from the real object store. It does not
simulate losing a physical host.

[Failed jobs](https://github.com/tuist/runners-benchmark/actions/runs/35883293984)
wrote different contents and intentionally failed; their uses were discarded.
[Active jobs](https://github.com/tuist/runners-benchmark/actions/runs/35883427020)
retained private contents after clearing, while
[new jobs](https://github.com/tuist/runners-benchmark/actions/runs/35883588085)
started empty. Old-generation writes were discarded. The clear test invoked the
shared account-scoped service for two allowlisted smoke volumes, not the public
authenticated HTTP endpoint.

[Cancellation](https://github.com/tuist/runners-benchmark/actions/runs/35884472438)
discarded both jobs' private writes, and
[subsequent jobs](https://github.com/tuist/runners-benchmark/actions/runs/35884844710)
verified the last successful contents were unchanged.

GitLab’s actual remote template passed
[cold attachment and save](https://gitlab.com/tuist2/gitlab-runner-staging-e2e/-/jobs/16687684514),
[warm restoration](https://gitlab.com/tuist2/gitlab-runner-staging-e2e/-/pipelines/2875884783),
and [post-failure content verification](https://gitlab.com/tuist2/gitlab-runner-staging-e2e/-/pipelines/2875891183).
The [intentional failure](https://gitlab.com/tuist2/gitlab-runner-staging-e2e/-/pipelines/2875887310)
wrote a different sentinel; its eligible-but-failed use was discarded. The original
pipeline configuration was restored exactly after these tests. The live job-token
API exposed `pipeline.source`, which required correcting the top-level-only lookup.

Buildkite’s [scheduled seed](https://buildkite.com/tuist/tuist-staging-smoke/builds/9)
passed with a real cold mount and accepted generation-1 publication. The
[API-triggered warm run](https://buildkite.com/tuist/tuist-staging-smoke/builds/13)
restored its contents and changed a private sentinel; its successful use was
discarded with save permission disabled. The self-contained warm smoke skipped
the unrelated example-repository checkout and used Git protocol v1 for the actual
plugin clone after anonymous GitHub v2 checkout failures.
The [fresh verification run](https://buildkite.com/tuist/tuist-staging-smoke/builds/14)
then recovered the original sentinel, nested file, and symlink, confirming that
the read-only run's private writes did not replace the saved contents. The original
Buildkite pipeline command and queue were restored, and all temporary schedules
were removed.

Buildkite’s first real plugin invocation exposed a missing explicit plugin
checkout directory in the standalone agent. The corrected image reached the hook,
then exposed a second issue: Stacks reports a running job’s state but returns 404
for its full scheduling payload after acquisition. The server now captures only
verified scope and save permission before returning the acquisition token. Missing
identity snapshots decline attachment, and a failed refresh clears earlier authority.

The first live run exposed the verified-job webhook race and the Kata SubPath
teardown deadlock described above. Both were fixed and rerun. Public distribution releases, host reboot/loss,
capacity exhaustion, upload outage injection, and representative workload
benchmarks remain outstanding operational validation. Production enablement was
explicitly requested after these provider smokes; it does not imply those
additional checks have passed.

Review regression validation: a privileged Linux container with a 4 GB XFS
filesystem successfully reproduced buffered writes succeeding after backing
storage was exhausted. Sealing rejected that branch, freeing space and restarting
the backend could not publish it, and an independent restore retained the previous
good contents. This covers isolated filesystem exhaustion, not fleet-wide capacity
planning, physical host loss or reboot.

## Restoration and locality telemetry

The agent exports `/metrics` on port 9091, separate from runner acquisition on
8090. Alloy discovers the annotated pods; only the observability namespace is
allowed to scrape. Series have bounded operation, source and result labels, with
no repository keys, lease IDs, paths or signed URLs. Structured logs provide the
same phase, source, result and duration in milliseconds. Successful periodic
maintenance is counted without producing a log line every 30 seconds.

- `tuist_runner_cache_volume_operations_total`: successes, timeouts, cancellations,
  conflicts, invalid images and capacity rejection, split by phase and source.
- `tuist_runner_cache_volume_operation_duration_seconds`: phase timing, including
  unsuccessful attempts. Attach sources distinguish `empty`, `local`, `remote`
  and `unknown` (a failure before the source was determined).
- `tuist_runner_cache_volume_filesystem_{available,capacity,reserve}_bytes`: actual
  dedicated-filesystem headroom rather than summed logical image sizes.
- `tuist_runner_cache_volume_maintenance_last_success_timestamp_seconds`: detects
  stalled cleanup/publication even when the process remains ready.

For p95 attachment time in production (non-production retains counts and sums,
but the existing fleet policy drops histogram buckets):

```promql
histogram_quantile(0.95, sum by (le, source) (
  rate(tuist_runner_cache_volume_operation_duration_seconds_bucket{operation="attach"}[30m])
))
```

For acquisition failures and cold fallback, compare non-success results against
all `operation="acquire"` attempts. An acquisition timeout does not mean a failed
job. A warm snapshot also does not mean its image was already on this host.

An attach never downloads. When a warm acquisition mounted an older version,
started empty or timed out, one background prefetch per node restores the
assigned immutable master for later jobs. It has a two-minute deadline, no queue,
and the same filesystem reserve; an interrupted download resumes on the next
attempt. It never creates a private image, mounts into a job, or publishes the
cold job's changes. Foreground acquisition remains bounded to 25 seconds on the
host and 30 seconds on the client. A newer
HEAD or a clear can make the prefetched generation obsolete; normal generation
selection and maintenance prevent it from being served as the new HEAD.

This warms hosts after an observed miss. Separately, every 10 minutes the agent
asks the server which HEADs its node should hold (`GET
/api/internal/runners/cache-volumes/masters?node_name=<node>`, with the same
agent token): first volumes at least two workflow runs used this week and left
idle for four hours, so an account's first jobs of the day start warm, then
volumes used in the last day, for the repositories the server places on this
node (a few nodes per repository; dispatch leaves its young jobs to them). The
agent restores the ones it lacks one at a time, separately from the job
prefetch, with a ten-minute deadline each, through `LocalImages.PrefetchSpare`:
only into free space above the reserve and a checkout volume's 60 GB capacity
(a checkout evicts only idle masters for its room), never evicting, and as a speculative
master that pressure eviction takes first until a job clones it.
`tuist_runner_cache_volume_prefetched_bytes_total{reason}` counts the saved
heads' used bytes it installed (`job`, `prewarm`, `recent`). Checkout HEADs in the list (`kind: "checkout"`)
go to the checkout populator as a `Spare` restore: free space only, never
evicting, never replacing a job's request; they are not counted there. Dispatch separately prefers handing a polling host a queued job whose
predicted custom volumes the host's Node labels advertise (see
`Tuist.Runners.VolumeAffinities`), within the same 30-second starvation bound as
the built-in volume. Both that preference and the macOS Pod placement preference
apply only while the job's volumes fit the host's cache room: tart-kubelet
labels each macOS Node `tuist.dev/cache-volume-capacity-gib`, and the server
subtracts the allocated and predicted volumes of every job whose runner session
is still open there. A job that does not fit loses the preference and is still
dispatched as usual. The `prefetch` results and subsequent `attach{source="local"}` observations
should determine whether its bounded extra bandwidth earns enough later hits.

**macOS warm-spare placement.**

Queued jobs supply `preferred_nodes` in scaling signals. When no queued
candidates exist, `recent_preferred_nodes` predicts the next job instead:
up to five distinct `(account, repository, workflow, job)` identities among the
fleet's newest 100 claimed, running or completed jobs enqueued in the last
24 hours. Skipped and cancelled jobs are excluded. Each server replica caches
those identities for one minute; current holder labels, volume predictions and
cache-room accounting still go through `VolumeAffinities.preferred_nodes/3`.
The recent list is never computed alongside queued placement, so the two lists
cannot independently spend the same host's remaining cache room.

New warm runner Pods use this list as a soft preference, with no preference
beyond the entries that fit. Host reservations use it only after the existing
eligibility, convergence, sandbox reclaim and golden-image priorities. A warm
spare still cannot wait out a running job or retire a same-size sibling's
warm runner. Neither runner counts nor dispatch wait times change. Missing
signals or an older server preserve the previous placement behavior.

The controller's `reserving node to fit a starved runner` log records whether
the reservation is queued-job-backed, signal availability, queued/recent holder
sets, and every considered host's exclusion reason, immediate-clearance status,
occupants to wait for, sandbox excess CPU, golden image, holder membership and
sandbox-session status. These are the selection-time alternatives, emitted on
the reservation attempt rather than on every polling tick. A no-eligible-host
snapshot is available at verbosity 1.

This improves the chance that a spare is already on a holder before demand
arrives; it does not promise that every future job starts warm. Other accounts
can use the pool, caches can be evicted, and a recent job need not predict the
next one. After rollout, correlate reservation logs with the resulting Pod's
node and cache-volume uses; compare build and shard jobs separately, alongside
queue latency. A build-only cohort cannot establish a shard hit-rate improvement.

Publishing a generation supersedes every other host's replica of that volume.
When maintenance finds a superseded replica last used (cloned, restored or
published) within the last 24 hours, it restores the new HEAD in the background
before removing the old replica, so the next job on that host attaches locally
instead of downloading.
The HEAD check returns the new image and content digests, and the host downloads
that generation through the use that installed its replica. The server accepts
this only for the current HEAD of the same, uncleared lineage; like `retain`, it
is read-only and does not require the use to have been allocated on that node.
One refresh runs at a time per host, through the same admission as a prefetch,
with a five-minute deadline and a bounded queue. While it downloads, maintenance
and admission skip that volume instead of waiting for it. A failed, rejected or
queued-out refresh, or a HEAD that is already local, falls back to removing the
replica. A refreshed replica keeps its previous last-use time so unused volumes
stop being refreshed after a day. Watch `operation="refresh"` results against
`attach{source="local"}`.

## Cached checkouts

Linux jobs get a per-repository `checkout` volume, as macOS jobs do, unless their
runner profile turns cached checkouts off. It is built by the same shared
populator as on macOS
(`../runner-cache/checkout.go`, `Ext4CheckoutImages`). The agent:

- answers `POST /checkout` (15 s) for the live runner pod at the caller's
  address: it allocates through the server's `/checkout`, then, when it holds a
  master for the volume's clear generation, admits and mounts a reflink clone at
  `pods/<uid>/<scope>` like a custom volume, with the tree in `checkout/` owned
  by the job's UID. Without a master it answers `cold`, ends the use, and
  restores the volume's HEAD in the background when there is one. It has four
  request slots of its own and answers `busy` past them.
- takes `POST /checkout-export` once per granted pod: a tar the runner streams
  after its job, unpacked by `cachevolumes.ReceiveCheckoutExport` into
  `checkouts/.incoming/<uid>` and verified again by the build (`git index-pack
  --strict`, LFS SHA-256, the host writes the tree and index). A master only
  starts from, and only advances to, a default-branch commit; other exports
  only add objects. It leaves out of its tree the LFS files whose objects no
  export carried, and a master with every LFS object only advances to a commit
  with all of its own. A master that advanced is published as the volume's
  HEAD.
- bounds what exports hold: each entry is admitted above the job reserve,
  exports waiting for a build hold at most one maximal export (30 GB) per host,
  a newer export displaces builds still waiting for room, sparse entries are
  refused, and nothing is written that the stream did not
  carry. It checks the pod before taking one of two intake slots, so a busy
  host keeps the pod's grant.
- keeps masters under `<root>/checkouts`, on the dedicated filesystem. Builds
  reserve room above the job reserve and that room is held back from what job
  admission sees as free. Jobs that need room evict custom-volume masters, then
  checkout masters, before they are refused. Masters are evicted after seven
  days without a clone, on clear, or under pressure; pressure never takes a
  master a job holds or is cloning (`Store.InUse`), since its blocks are shared.
- needs git and the git-lfs the agent image pins (v3.8.0, checksum-verified at
  build, version-checked at start, run from `/usr/local/bin`). Without them it logs
  "cached checkouts unavailable on this host" every 10 minutes, reports
  `tuist_runner_cached_checkouts_ready 0`, and answers `denied`, so runners
  export nothing.

Everything a job writes under its workspace lands in its clone, on the cache
filesystem rather than the pod's work volume. A clone is therefore admitted only
while free space covers the whole checkout image (60 GB), as the reserve covers
one custom volume. Attach eviction keeps only the reserve free, so a clone evicts
idle custom masters for the rest of its room, but never one a job holds or is
attaching, and never other checkout masters: without the room the job checks
out as usual.

### Sandbox sessions

Claude Code sessions in sandboxd's Firecracker guests on the same nodes start
from the same masters and feed them back, under the CI rules. The server grants
a checkout in `start_worker` with the fields of a CI allocation (a default-branch
job that may not start a master, so only an export of the granted `commit`
moves one); sandboxd relays it, and only it, to the agent (see
[sandboxd](../sandboxd/AGENTS.md), "Guest to host: checkout"). Guests never
reach the agent: sandboxd drops their traffic to port 8090, since they share its
Pod's address and NetworkPolicy identity.

- The caller must be the live, non-terminating sandboxd Pod (label
  `tuist.dev/sandboxd: "true"`) it names in `--sandboxes-namespace`, on this
  node, at the caller's address. sandboxd is not on the host network. The chart
  sets the flag, a `get pods` Role there and both NetworkPolicy rules when
  sandboxes are enabled; without the flag both endpoints answer 403.
- `POST /sandbox-checkout/seed` with `{"pod_name": ..., "grant": {...}}` tracks
  the volume and, with a master for its clear generation, clones it under the
  scope lock into `checkouts/.sandbox-seeds/<use>/`, attaches the clone
  read-only and answers 200 with a tar of its `checkout/` tree (directories,
  regular files and symlinks with their permission bits, no owners; links are
  never followed). The clone is detached and deleted afterwards. A stream that
  fails midway is cut without its end-of-archive blocks. Without a master it
  answers 404 `{"error":"cold"}` and restores the HEAD in the background when
  there is one. Either way the use ends at once (`report` with state `deleted`,
  `warm` when it seeded): the session holds a copy, not a branch. Four seeds
  run at a time (`busy` past them); a stream gets 10 minutes. Clones left by a
  restarted agent are abandoned at start.
- `POST /sandbox-checkout/export` takes the same request line, then the export
  tar in the CI format, into `checkouts/.incoming/sandbox-<use>` with the CI
  export's intake slots, admission and 5-minute bound, and queues the build. It
  answers 202 `{"ok":true}` once queued, 507 without room, 400 for an invalid
  export, 409 while the same use's export is still being received.
- `POST /sandbox-cache/image` with `{"pod_name": ..., "grant": {"id",
  "scope", "base_generation", "image_digest", "content_digest"}, "held":
  [generations], "uncompressed": bool}` copies a volume's saved master for a
  sandbox's cache drive: the head's, or the newest older master of the lineage when the node keeps
  only that (prefetch holds refreshed masters instead of downloading every
  head). It reflinks the master under the scope lock into
  `.sandbox-cache/<id>/master.img`, marks it used, names its generation in
  `Tuist-Cache-Generation`, and answers 200 with the clone in the sparse zstd
  format the host publishes masters in, or the same archive without zstd when
  `uncompressed` is set, deleting the clone afterwards, or 204
  without a clone when that generation is in `held`. It never fetches a
  master: without one of the lineage it answers 404 `{"error":"cold"}`, and 400
  for an invalid grant. It shares the seeds' four slots; clones left by a
  restarted agent are abandoned at start. No use is recorded and nothing comes
  back.

## Docker cache volumes

Each repository whose Linux jobs use Docker gets a volume with the reserved key
`docker` holding its jobs' Docker data root, on pools whose RunnerPool sets
`dockerCache`. Overlay2 cannot use virtio-fs as an upper layer, so the guest
loop-mounts the branch image itself, exactly as the sidecar loop-mounts its
ephemeral `disk.img`; the host never mounts it (`../runner-cache`, `KindDocker`).
The agent:

- answers `POST /docker` (15 s, its own four request slots) for the live runner
  pod at the caller's address: it allocates through the server's `/docker` with UID
  0 and a 100 GB capacity, then clones the master, or formats an empty image, and
  links it into `pods/<uid>/<scope>/docker.img`. It answers `unseen` when the
  server has no Docker volume for the repository yet (404), so the runner reports
  later whether the job used Docker, and `timeout`, `capacity`, `denied` or
  `error` otherwise. A host without the master prefetches it after the job, like a
  custom volume.
- forwards `POST /docker-seen` from the live runner pod to the server.
- reports a finished Docker use with the inventory from the guest's `docker.json`,
  including whether the guest formatted it empty because the saved data root
  would not mount; the server counts such a use as a miss.
  Only default-branch jobs publish it (the server grants no other job, whatever
  the runner profile's branches); before it the host requires the
  guest's clean-unmount report, the same inode at the pod's link and an ext4
  superblock with no journal to recover and no errors, and withholds an unchanged
  data root or one above 30 GB.
- answers `POST /docker-merge` from the live runner pod after its job: when the
  lineage's HEAD is newer than the copy actually mounted (including an older
  local clone of the head assigned at allocation), it offers that HEAD's clone as
  `<scope>/head.img` (`ExposeDockerHead`, up to five minutes with a download, two
  at a time), so the guest merges the job's images with it before publishing;
  otherwise it answers no merge. The guest merges three ways against the data
  root the job mounted: each side's additions and changes are kept, an image or
  builder one side removed is not brought back from the other, and a builder one
  side removed is also removed from the merged root unless the other side changed
  it. Merging does not copy a builder both sides hold in the same state. While another job of the lineage on this host
  has finished with a changed, clean data root that is not yet published, it
  first waits up to two minutes for that publication, since HEAD moves only once
  the upload completes. Jobs on other hosts, or ones still tearing down, can
  still supersede it.

An older local clone cannot publish without merging its assigned head: comparing
only the allocation's base would allow a successful CAS to erase content absent
from that clone. The host checks its durable mounted-generation marker before
publication. Background prefetch uses one worker and a 64-lineage FIFO, keeping
the newest queued generation per scope. Downloads still do not delay attach;
an immediate job on another host may use an older copy until refresh completes.

Guest teardown enforces a 26 decimal GB aggregate filesystem-use target before
publication and again after merging. It evicts least-recently-used registry
images and whole opted-in BuildKit volumes, preserving database consistency;
embedded build cache remains subject to Docker's 10 GB GC target. Builder use
timestamps live in `tuist/builders.json` inside the image and travel with copied
builder state. Missing history is treated as oldest. A single oversized builder
can be evicted in full. These are disposable caches, not durable job output.

After stopping dockerd, the guest calls `syncfs` and the Linux `FITRIM` ioctl
before unmounting so deleted ext4 blocks release the sparse image's backing
extents. It deliberately keeps BusyBox mount: installing `util-linux` replaced
that utility and prevented loop-device setup in Kata, before jobs could start. Usage, eviction, GC or trim errors withhold the
snapshot. The host still enforces the 30 GB allocated-byte limit, leaving 4 GB
above the guest target for metadata/shutdown writes; it never mounts or parses
the guest filesystem. Roll out the controller/agent and runner images together.

Staging enables it on every Linux pool (`values-managed-staging.yaml`). The
server gates it per account with `:runner_docker_cache` in production. Non-production
environments enable the server rollout policy by default. Each runner profile
can still turn it off.

### Canary qualification before production enablement

Managed production enables Docker caching on its Linux pools through the normal
canary-gated deployment cascade. Canary enables cache volumes and Docker caching
only for its default `2vcpu-8gb` pool, using a bounded 200 GB host store with the
40 GB admission reserve. Runner-profile opt-outs still apply; the acceptance
probe fails if authorization or a profile opt-out prevents mounting. Do not
bypass that failure.

The normal production cascade runs native and actual job-container Linux probes
and, beside them (they only read the Docker cache), three separate jobs on that
canary pool: cold (which also builds the changed
source within the job), same-size write, and final reuse. Each job checks both the embedded Docker driver
and a stable-key docker-container builder, sequentially in one snapshot to avoid
their seed jobs overwriting each other's state. An experiment key is unique to
the workflow run and attempt. The compile vertex must be cached for unchanged
source; changed-source jobs must read the previous job's mutable-cache marker
and produce the expected executable. The final job proves the last mutation
survived teardown too. No assertion is retried or treated as inconclusive.

The 120-second pause between jobs is a publication allowance, not proof that the
host published. Successful reuse by the following job supplies that proof; a
slow publication fails the gate rather than silently passing. Artifacts retain
build logs, assertions and build durations. This single-host check does not
establish immediate cross-host freshness, merge of BuildKit database records,
or the production allocated-byte publication cap under realistic pressure.

The cascade passes the intended runner-image digest before staging holds to the
probe, which compares it with the Pod's declared image. Running on a held older
image cannot qualify a candidate. Hotfix deployment still bypasses acceptance;
use the normal cascade for enablement. After production deploys, verify actual
new Pod images, DinD readiness/restarts, ordinary native/container jobs, cache
attachment, host publication and subsequent reuse. Canary's single-host results
do not replace production publication/allocation and cross-host observations.

### Production off switches

The server `runner_docker_cache` flag controls new allocations. Disabling it
does not remove the DinD supervisor or undo a cache already attached to a job.
For a supervisor/startup regression, set the affected Linux RunnerPools'
`spec.dockerCache` to false through human-authorized production JIT access. The
controller replaces idle Pods with ordinary DinD; running jobs finish on their
existing configuration. This is a quick mitigation, not an instantaneous change
to every Pod.

Persist that rollback by setting
`runnersFleetLinux.cacheVolumes.dockerCache.enabled: false` in the production
overlay and deploying it; a live-only patch can be overwritten by a subsequent
deployment. Verify new Pods have the flag off, DinD is Ready, and native and
container jobs complete. Clearing saved volumes is not required for rollback.

## Account image BuildKit state

Dockerfile builds of account images (`Tuist.Images.Builds`, Jobs in
`tuist-image-sourcebuilds`) keep each account's BuildKit state in a
`buildkit` cache volume, so a rebuild reuses the layers and build cache of
the account's previous builds. The build runs root BuildKit in a privileged
container of its Kata VM, as a runner's dockerd, and before building asks the
node's agent at `/image-build` with its Pod name and UID. The agent checks the
caller is that live Pod on its node (`--image-builds-namespace`, label
`app.kubernetes.io/component=account-image-builder`, Pod IP, UID and phase),
then asks the server (`/runners/cache-volumes/image-build`), which binds the
volume to the account of the image the Pod builds. The volume is a
`MountGuest` custom volume: the agent exposes the unmounted `volume.img` in the
Pod's directory, the VM loop-mounts it onto `/var/lib/buildkit`, and after a
successful build writes `volume.json` (the same `VolumeReport` the runner
image's broker writes). The agent's writer fence for the Pod is the CRI check,
by UID, as for runner Pods. The server publishes only once the build pushed its
image; any refusal or failure leaves BuildKit on the Pod's `emptyDir`, and a
failed build writes no report, so the host withholds its copy.
