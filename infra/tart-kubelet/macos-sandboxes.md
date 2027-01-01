# macOS sandbox operation

macOS sandboxes use the existing account API and Managed Agents session router.
macOS sandboxes share the `sandboxes` account feature flag with Linux sandboxes;
there is no separate macOS flag. Select `platform: "darwin"` (and optionally an
`xcode_version`, see [Xcode templates](#xcode-templates)) when creating a sandbox
or agent environment, or per Managed Agents session with `platform` on Tuist's
agent-sessions API or the `tuist_platform` session metadata key (`macos` or
`darwin`) on any agent environment. Claude Code (desktop, web, CLI) selects
the OS by environment: connect a `claude_code` environment with
`platform: "darwin"` (`infra/claude-code-runners/README.md`). Defaults are template `macos`, 8 vCPU, 8 GiB RAM and a
10 GB workspace. The other native shapes are 8 vCPU with 16 or 24 GiB RAM.
The workspace is `/Users/runner/work`; Linux requests retain their existing defaults.
The image preinstalls the Tuist CLI and carries a generated guide for agents at
`/opt/tuist/agent-guide.md` ("Tuist CLI and the agent guide" in
`infra/runner-image/AGENTS.md`).

## Deployment and enablement

Deploy all of the following before enabling an account:

1. The additive server migration and server release. Existing rows remain Linux;
   the new columns record platform, Node UID and resident capacity ownership.
2. The updated runners-controller, kubelet and chart. Managed values prepare
   the host service; self-hosted values leave `sandboxes.macos.enabled` off.
   Only kubelets advertising `tuist.dev/macos-sandbox-host=v1` receive control
   Pods, preventing an older kubelet from booting a control Pod as a CI VM.
3. A **new runner image containing the `TUIST_SANDBOX` boot guard** from this
   change. An older image can halt when it finds no CI dispatch token. The chart
   uses the configured, versioned Xcode 26.6 runner image by default, and on a
   rack whose runners run `rackFleet.runners.stackedImages` (also in an env that
   borrows the hosts) the rack hosts boot its stacked build, as their CI pools do. Releases carry an unchanged standalone build
   forward, so it can predate the guard; the stacked build is rebuilt every
   release. Each fleet gets its own control DaemonSet because the image comes
   from the control Pod's config annotation. `sandboxes.macos.image` pins one
   explicit compatible digest for every fleet.
4. Wait for each host to appear in sandbox node presence with the `macos`
   template and a fresh `tuist.dev/macos-sandbox-grant` Node annotation. The
   control Pod turns Ready as soon as tart-kubelet accepts its configuration,
   before preparation, so a chart rollout that waits on the DaemonSet never
   waits on an image pull or for disk room; readiness does not mean the host
   can place sandboxes. Only a host that has prepared its template connects to
   the server, so placement never reaches an unprepared host. When a release
   moves the default to an image the host cannot prepare yet (not in its CI
   store and no room above the cold-pull disk floor, or a failed pull), the
   host connects serving the previous default it still holds
   (`<root>/default-image`), reported as that template's tag, and moves to the
   new image once background preparation has it. On 2026-11-27 16 of 23 rack
   hosts left placement because a deploy moved the default to an image they
   had not staged. Preparation compiles the
   isolated runtime once and downloads the base image at background priority.
   Cold template preparation has a one-hour deadline: staging's first Xcode
   image pull exceeded the normal twenty-minute CI deadline. Removal or
   replacement of the control Pod cancels preparation within one polling
   interval plus the bounded API probe. Transient API failures are retried
   without discarding a healthy download; a fresh control identity check is
   required after the pull before the host connects. Ownership recovery and eviction keep
   running independently. Prewarm the image before enabling an account;
   this one-time transfer is not part of resident resume latency.
5. Run the acceptance checks below on staging, then enable `sandboxes`
   for the intended account through the existing feature-flag administration.
   Create with `{"platform":"darwin"}`, execute a command, pause, resume and delete.

Enabling the feature flag does not provision new hardware. No available grant
means no placement. Disabling it stops new native creation, resumes, commands and
Managed Agents admission. Pause, stop-worker and delete remain available.

## Xcode templates

Each Xcode a macOS sandbox can boot is a template of its own,
`macos-xcode-<xcode-dashes>`, whose image is that Xcode's CI runner image (the
stacked build on a stacked rack). Sandboxes serve the images runners run, with
the runners' defaults: the chart derives every template from `runnersFleet`
(`tuist.macosSandboxDefault` and the helpers after it), and
`infra/helm/tuist/test-macos-sandbox-images.py` fails when the two drift.
`macos` boots the runner catalog's default Xcode on its default macOS release,
and the default's Tahoe image is also served as its `macos-xcode-<version>`
name, so a sandbox that pins the default keeps it when the default moves. Callers pick one with an exact `xcode_version`
(`Tuist.Sandboxes.Xcode` in the server); nothing reads a repository's
`.xcode-version`.

- **Which Xcodes.** Every Tahoe image of the runner catalog
  (`runnersFleet.xcodeVersions`) is a template; only the rack serves them. The
  rented fleet serves the default alone, and only while the default is a Tahoe
  image. The server validates against `TUIST_MACOS_SANDBOX_XCODE_VERSIONS`,
  which the chart renders from the same catalog.
- **Disk.** Their catalog pools carry `tuist.dev/macos-sandbox-template=true`,
  which ranks their images first in the rack's golden budget
  (`internal/podagent/budget.go`), so every rack host keeps them and each
  template is an APFS clone of the CI golden that costs no disk of its own. The
  chart fails to render when the images a deploy resolved exceed
  `rackFleet.runners.goldenBudget`. A template whose golden CI does drop keeps
  its blocks (about 73 GB) until it is collected.
- **Preparation.** The host prepares the default image before it connects and
  the rest after it connects, one at a time, retrying every five minutes
  (`prepareTemplates`). Reports list every configured template, `ready` only
  once its image is in the sandbox store, so a missing template never stops the
  host serving the others, and placement skips a host that has not prepared the
  one asked for.
- **Warm VMs.** A warm VM boots the template its Pod's image names. A create
  claims it when the image and shape match, under either name of the default.
  Only the default keeps warm VMs; another Xcode cold-creates.
- **Selection.** The server sends the template's Xcode as the create's
  `xcode_version` (`Tuist.Sandboxes.Xcode.version/1`, the default's for
  `macos`), and the claim runs `/opt/tuist/select-xcode.sh select` in the guest
  (`TartRuntime.selectXcode`), as a CI runner does at its claim
  (`infra/runner-image/AGENTS.md`). The selection lives on the VM's disk. An
  image without the script or the Xcode keeps its own, logged, not failed.
- **Bundles.** The rack serves every rendered `runnersFleet.bundles` entry but
  one behind the `runner_xcode_bundle_rollout` flag: each of a bundle's Xcodes is a
  template, `macos-<bundle>-xcode-<xcode-dashes>`, cloned from the bundle's
  stacked image, whose pools rank with the sandbox Xcodes' in the golden
  budget. The server boots one for every create of a bundled Xcode, once a
  connected host reports it ready, and the claim selects the Xcode as above;
  a bundled Xcode has no template of its own. Every rack host already holds
  bundle-27 for CI, so its templates cost no disk.
- **macOS release.** A bundle's image runs the release the bundle names
  (`osVersion`, Tahoe without one), an Xcode's own image Tahoe, and `macos`
  the runner catalog's default release. A create without `os_version` runs on
  the default release when that serves its Xcode, else on Tahoe. A create or prebuild that names `os_version` (`macos-27`), or whose
  repository pins `os` in its `tuist.toml`, boots the template of a served
  bundle of that release holding its Xcode (`Tuist.Sandboxes.Xcode.template_for/3`)
  and is refused when none does. So sandboxes run a release other than Tahoe
  through its bundle (`runnersFleet.macosVersions[].bundle`, such as
  `bundle-27-macos-27`), and the chart refuses a release with images of its own.
- **Lifetime.** A sandbox keeps its template, and a resume reads only the VM's
  own disks. Dropping an Xcode from the list stops new creates on it; its
  sandboxes keep running and resuming. Every 30 minutes the host deletes the
  cached images in its sandbox store that no configured or prepared template,
  sandbox record, warm VM or disk snapshot names, nor the server's archives
  (`collectImages`); `tart delete` collects their disk files that no
  remaining VM or image uses. Every ten minutes the server sends each host
  (`keep_images`) the images of macOS sandboxes archived in the last 7 days
  and of archived macOS disk snapshots, which the host keeps in
  `archive-images` across restarts. The collector keeps one of those only
  while its base, its largest disk file, is one an image it keeps anyway
  holds (`sharesHeldBase`), so it costs the host only its overlay: on
  2026-12-07 the week's archives named 14 images, about 453 GB per host
  beyond the current ones, all but 19 GB of it on earlier bases. A restore
  of an archive made on a deleted image prepares that image again (see below), and logs how long
  that took as `macOS restore image prepared` (`pull_ms`). Until 2026-11-30
  nothing was collected: rack hosts held 80 images there, every template
  image since 2026-11-06, and about 590 GB of their disk files no longer
  shared blocks with the CI store.

## Capacity and CI sharing

macOS follows the Linux policy in
[`fleet-sharing.md`](../sandboxd/fleet-sharing.md): queued CI jobs and sandbox
work have equal priority for uncommitted host capacity, and each account's
sandbox vCPU, memory and disk limits bound how much of it that account can take.

The server reserves native CPU, RAM and one VM slot in a PostgreSQL transaction
under a per-node advisory lock. It binds ownership to the Kubernetes Node UID;
reusing a node name cannot move a checkpoint to a replacement machine.
The host's execution reservation Pod is named after the sandbox and the Mac
(`macos-sbx-<id>-<node hash>`). When a Mac stops answering mid-create, the
server creates the sandbox on another Mac while the first still holds its
reservation until it deletes the incomplete create; named after the sandbox
alone, every such fallback failed with "execution reservation ownership
changed" (2026-12-01). A reservation from before keeps its old name
(`macos-sbx-<id>`) on its Mac until the sandbox leaves it; releasing one bound
to another Mac is a no-op, since refusing would strand the record, whose every
`Hold` fails the CI launch guard.
A retried restore matches its journal by the archive's checksum and size, not
its presigned URL, which the server signs anew for every attempt.
Account sandbox concurrency quotas also apply to native creation and resume,
including resident resume. Macs have their own per-account budget in macOS
vCPUs (`sandbox_macos_vcpus_limit`), separate from Linux sandboxes; each VM
counts at least 8, half a host. Paid accounts (Pro and Enterprise) grow it
automatically, up to 96 (twelve Macs),
which the fleet bounds. Pausing releases the account's active concurrency
quota; a retained VM still holds its full host reservation against CI capacity.

The CI allocator publishes grants for every healthy, unreserved host while fleet
demand is known. CI queued elsewhere in the fleet does not revoke a grant; a
host reservation for a waiting CI shape does. Grants expire after 15 seconds and
are also bound to the current control Pod UID. Unknown or stale demand denies
new native work.
Each grant specifies CPU, RAM and VM slots remaining after non-reclaimable CI
reservations. Placement subtracts existing native reservations from that allowance,
so a host occupied by CI is not selected just because its queue is empty.
CI can revoke admission between server placement and the host's final check.
Work on a running VM (a command, a worker start, a hold, the server's lease)
needs no grant, since the VM already holds its charge; work that has to resume
a paused VM does. CI and sandboxes are served first come, first served: a grant
gates only new capacity, and CI demand arriving later never takes a running
VM's place.
An explicit host capacity refusal returns HTTP 503 and leaves a saved environment
paused for retry; its server charge stays conservative until the next host report.
A paused VM resumes only on its own host, so the refusal (`{:host_busy, why}`)
says why that host can't take it: CI holds its grant, it has no slot left, its
grant is stale, or it is disconnected or replaced.
A create the host refuses for capacity moves on to the next host.
Uncertain cleanup or fencing errors remain failures, not capacity retries.
The kubelet refreshes host memory and process pressure on each heartbeat. macOS
memory warning/critical levels and a process table at least 90% full report
pressure; failed probes report `Unknown` and deny native admission. This also
recovers conditions left `Unknown` by Kubernetes after a kubelet heartbeat gap.
Pressure probes run before the Node metadata/status writes, and status conflicts
are retried. This lets kubelet restart while the controller refreshes capacity
grants without a concurrent grant update terminating the host service.
Idle warm CI runners can yield to a pending sandbox reservation; active CI jobs
are never selected for this preemption.

A session's saved state is encrypted for the Mac that wrote it, so it resumes
only there. The kubelet labels its Node `tuist.dev/macos-sandbox-sessions=true`
while it holds a running or paused session, and CI keeps off those hosts while
others are free: runner Pods prefer Nodes without the label (weight 50, between
the golden image's 100 and a cache volume's 20), and a host reservation picks a
host without it among hosts that converge equally soon and hold the image. Warm
sandbox Pods do not carry the preference.

An evicted session can still move as its disk alone (`internal/macosandbox/archive.go`).
A clone of a stacked image reads the image's disk from Tart's content store and
writes to its own `overlay.asif`, so that file holds every write of the session,
its workspace volume included. `OpArchive` uploads it with the VM's `config.json`
and `nvram.bin` in sandboxd's archive format (`infra/sandboxd/pkg/archive`, holes
left out) through the server's presigned part URLs, and changes nothing on the
host; the server deletes the sandbox once the upload completes, and a resume or
delete meanwhile interrupts it. A create with `from_archive` clones the same
image on another host (the create's `template_tag`; when the template has moved
to a newer release, the host seeds or pulls that earlier digest of the same
repository, usually only its runner layer since releases share the base chunks,
and keeps it for later restores; a pull runs in the background for up to three
hours, apart from any create and outside tart-kubelet's process group, so a
tart-kubelet restart neither stops nor forgets it (its state is a directory per
image under `archive-pulls` in the service root, and the image collector
deletes nothing while one runs; a pull through a mirror that fails, as when
the rack cache lacks an image older than the VM image registry, starts again
from the next source, ending with ghcr.io unless `--image-mirror-only`), and the host refuses the restore with
`macOS archived image downloading` until it is done, which the server shows as
`archived_image_downloading` and places the next resume of that image on the
same Mac; a pulled image is kept six hours whatever its base), puts the archived files in place (the archived config
keeps the guest install's machine identity), cold boots and remounts the
workspace volume at `/Users/runner/work`. Processes, simulators and memory are
lost. Only a sandbox whose guest flushed its disks (`/bin/sync` through
`tart exec`) right before it last stopped running is archived, since unflushed
writes live only in the checkpoint; standalone images are refused. Hosts
advertise this with `archives` in their hello. After each eviction save the host
logs `macOS sandbox saved disk usage` with the allocated bytes of `overlay.asif`
and of the checkpoint, the size an archive starts from.

Every native VM also owns a resource-requesting execution Pod. The host serializes
final native and CI launches under one gate and rereads bound Pending, Running
and Terminating Pods, enforcing CPU, RAM and Apple's two-VM limit. A resident
pause retains the full Pod charge. The host repairs missing reservation Pods
from its journals before CI launches; uncertain ownership fails closed.
Recovery retries and worker status checks call the guest outside the gate, so a
frozen guest keeps its own charge but does not refuse CI launches that fit
beside it.

The host samples each running guest's CPU, memory pressure, swap and load every
10 seconds. After two failed samples in a row it logs `macOS sandbox guest
stopped answering` with the last two minutes of samples, which reaches Pulse
with the rest of `/var/log/tart-kubelet.log`, and writes
`/var/log/tart-vms/<vm>-frozen-<time>.txt` (`frozen.go`): host memory, when each
VM file was last written, five minutes of kernel and Virtualization messages,
and the VM process's stacks. That file stays on the host after the sandbox is
deleted. A later `guest answers again` means the guest was slow, not frozen.

The background controller checkpoints idle residents after the bounded
30-second idle grace; a revoked grant does not shorten it. Ownership reconciliation and eviction
run independently of image downloads and control connection preparation, so a
failed or slow image update cannot delay returning idle capacity to CI.
It does not interrupt an active managed
worker or exec command, nor a hold (`hold_residency`): an Amp Orb's turn, or
the server's `commands` residency, which on macOS outlives the last command as
a ten-minute session lease so an agent thinking between commands keeps its VM
(`server/lib/tuist/sandboxes/commands.ex`). A hold with `hold_ms` ends that long after
it was last renewed even if the server never releases it; the server sets it
two minutes past the lease, so this only backstops a lost release. A host whose
hello sets `exec_holds` also takes the hold inside an `exec` that carries
`work_id`, which saves the server a separate call before each command, and
orders holds by the server's `issued_at_ms`: a hold decided before the newest
one the sandbox took is dropped, so the server sends the lease after a command
off its request path without it ever putting an expiry on the next command's
hold. CI may therefore wait for active native work to finish
and for the checkpoint to complete. A failed checkpoint or process fence retains
its reservation. No capacity is released merely because a save was requested.
A VM the runtime proves lost (its process gone with no checkpoint, or its VM
missing) holds no CPU or memory and never cold-boots, so it releases its
reservation once and stays in `error`, with its disk, until the server deletes it.
A failed VM that still runs is bounded too (`guestLostAfter`, `stopFailingAfter`
in `internal/macosandbox/manager.go`). Once its operations have failed for 15
minutes, an eviction checkpoints it without asking the guest whether it is busy
or flushing its disks, so a guest whose agent stopped answering keeps its memory
and disk, frees its slot and reports `paused` (unflushed, so it is never
archived). A wake restores it; if its guest still does not answer the
readiness ping, the resume fails and the host stops the VM at once, as below,
rather than run it with a dead guest until the next such checkpoint. One still failing after an hour is stopped like a lost VM: its memory
is gone, its disk stays, and so does its `error` until the server deletes it.
A sandbox running a worker is never evicted or paused, so for it the hour
counts from the first failed worker status check, and an answer restarts it.
A create that failed never ran, so the server deletes it from the host as soon
as the create fails, or when the host next reports it in `error`, and keeps its
row in `error` without a node. The host also deletes a create or claim still
journaled as failed by itself; a report that no longer lists an errored VM
clears the row's `resident`, so it stops holding CPU, memory and a slot
(`server/lib/tuist/sandboxes/AGENTS.md`, Invariants).
Node hello/report frames always include the resident boolean, including false
after eviction, so the server releases its reservation after the host's fence.

The isolated disk budget counts complete writable root disks and two memory
images per environment, including evicted environments, against half the host
filesystem. Save/restore admission also leaves 20 GiB free beyond two memory
images. The host reports half its filesystem as `disk.budget_bytes`, its free
space, and the template's root disk as `rootfs_bytes`, and server placement
applies the same rule to the environments recorded on the host, so it skips a
host whose disk is full instead of sending it a create to refuse. When the
kubelet's CI store has already pulled the template image, as a CI pool on the
same image does, preparation clones its cached record and the
disk files it names into the isolated store (`seed.go`). The APFS clones share
the CI copy's blocks, so the template costs no disk while CI holds the image,
and they keep those blocks after CI collects its copy. Only otherwise does
preparation pull, and a cold template pull requires 100 GiB beyond the CI
preparation floor of 30% free disk, which a rack host filled to its planned
cache and golden budgets never has. A pull of another release of a template
whose image the store holds stacked (a restore of an archive made before a
release, or a template's next release) writes only an overlay over the base
they share, so it needs the 15% floor CI staging keeps for an overlay plus
8 GiB (`pullFloor`). In the 48 hours to 2026-11-30, 4 of 12 archive restores
needed such an earlier image. These are conservative admission checks on a shared filesystem,
not a dedicated host filesystem quota. Guest workspaces have an APFS quota;
root disks retain the image's fixed logical ceiling. Automatic Tart pruning is
turned off in the isolated store so it cannot decide environment retention.

### Warm sandbox VMs

`sandboxes.macos.warm.enabled` renders a darwin RunnerPool labelled
`tuist.dev/macos-sandbox-warm=true` for each image and each size in
`sandboxes.macos.warm.memoryMB` (8192, 16384 or 24576; 8 vCPU each). The
images are the default Xcode's (`runner-pool-macos-sandbox-warm[-<GiB>gb]`)
and those of the bundles in `sandboxes.macos.warm.bundles`
(`runner-pool-macos-sandbox-warm-<bundle>[-<GiB>gb]`), which boot the bundle's
stacked image as its templates do. Their Pods are pre-booted sandbox VMs. The
pools share the CI warm-pool budget: the runners-controller preempts them and
rolls their image like a CI pool's, except that it deletes a stale warm Pod
instead of waiting for a dispatch poll to drain it, since a warm VM never
polls. Their idle Pods give up their slot to CI
and to sandbox growth. Unlike an idle CI runner, a warm VM counts as reclaimable
room in sandbox grants immediately, without the CI preemption grace.

The server never routes a job to the pools. Each keeps
`sandboxes.macos.warm.minWarmPoolFloor` VMs (rendered explicitly, default 0,
since the CRD defaults an absent floor to 1), or the floor it learns from its
use, capped by `maxLearnedWarmPoolFloor`. `Tuist.Runners.MacosSandboxWarmPools`
parses the pool name and reports its use from the `started` events of the
macOS sandboxes that booted its image and shape from a template, cold or warm
(disk snapshot and archive boots never claim a warm VM). The events outlive
the sandboxes a delete removes. Its `learned_warm_floor` is the burst those
boots arrive in, as for CI jobs (`Tuist.Runners.LearnedWarmFloors`), so the
controller keeps that many VMs while the pool had a boot in the last hour, one
while it had one in the last day, and none after a quiet day. `hours_with_jobs`
and `cold_jobs` rank its floor against idle CI pools on a full rack. Queued CI
jobs still take its slot. Production lets each pool learn a floor of up to 8,
so it follows customers' bursts as they grow: a cold create takes 12 to 22 s,
and a claim under 1 s, skipping the CI slot
wait, the clone and the boot (`macOS sandbox boot phases` and `claim phases` in
the kubelet log time each step). On a 16 vCPU / 48 GiB rack host every warm VM
takes one of the host's two 8 vCPU slots whatever its memory, so a larger warm
size costs CI no more, only disk.

tart-kubelet's sandbox service, not the CI launch path, boots a warm Pod, and
only on hosts advertising its size's label: `tuist.dev/macos-sandbox-warm-host=v1`
for 8 GiB, `tuist.dev/macos-sandbox-warm-host-<MB>=v1` for the others. A host
advertises a size only while its sandbox service is ready and its disk has room
for one more VM of that size (checked every node heartbeat; a VM reserves its
root disk and two memory images), so warm Pods are not scheduled onto a host
that would refuse each one, and a warm boot checks the room before it clones.
A warm Pod also requires a host advertising its image,
`tuist.dev/macos-sandbox-image-<first 16 hex of sha256(image ref)>=v1`, which
a host advertises for each prepared template's image, or a host without
`tuist.dev/macos-sandbox-image-labels` (a kubelet that predates them). A pool
on an image no host prepared, such as a release's image of a held line that
hosts below the template disk floor cannot pull, then keeps one Pending Pod
instead of failing one on every host (WarmVMUnsupported, 2026-12-19).
The VM is named `sbw-<pod UID>`, holds no credential and is not journalled; it
fails instead of waiting when the host lacks room, the template or disk. A
create of the same template, image and shape claims a ready VM under the same
grant as a cold create: the host creates the execution Pod, deletes the warm
Pod, and the VM keeps its name for life. A warm VM already has a 10 GB
workspace volume, the size Amp Orbs and agent environments request, so their
claim runs no guest command. APFS cannot change a volume's quota, so a claim
for another size replaces the volume. Other shapes and hosts without a
ready VM cold-boot. Hosts report the shapes of ready VMs, placement tries those
hosts first, and claimed creates record the `warm` boot source. A kubelet
restart deletes unclaimed warm VMs and fails their Pods; the pools refill them.
When the runners-controller retires an idle warm Pod for CI, the host deletes
its VM and completes the Pod's deletion with a zero grace period, as it does
for CI Pods; otherwise the Pod stayed Terminating and held the host for about
six minutes until the controller force-reaped it.

A repository's Macs boot its disk snapshot, which a template's warm VM cannot
serve, so the server also keeps warm pools of repository snapshots
(`MacosSandboxWarmPools.sync/0`, every minute). For each repository whose Macs
booted in the last day, it applies one pool per shape and template on the
repository's newest ready macOS snapshot of that template while a host holds a
copy, since a create only boots a snapshot of the template it asks for, named
`macos-warm-<snapshot id>[-<GiB>gb]`, labelled
`tuist.dev/macos-sandbox-repository-pool=true` and annotated
`tuist.dev/macos-sandbox-snapshot=<id>`. It copies the spec of the chart's warm
pool of the snapshot's image and shape, so a snapshot without one gets no
pool, and leaves out the runner image line labels, so an image rollout never
moves the pool off its snapshot's image. A rebuilt snapshot gets a new pool and
the server deletes the old one, as it does the pools of repositories quiet for
a day. The pool's floor is learned like the others', from the `started` events
of the repository's Macs of its shape, which carry the `repository`; those
Macs count toward no template pool.

The runners-controller copies the annotation onto the warm Pod and adds a node
selector for `tuist.dev/macos-sandbox-snapshot-<id>=v1`, which a host
advertises for each disk snapshot it holds. The host boots the VM from the
snapshot with its template name and workspace, and only a create from that
snapshot claims it, keeping the snapshot's workspace volume. Hosts report each
snapshot's warm shapes beside the snapshot (`warm` in `disk_snapshots`), never
among the template's, and a create from a snapshot tries its holders with a
warm VM of its shape first. Archive restores of a snapshot never claim one.

## Runtime, identity and recovery

The host service lives inside tart-kubelet. The control Pod supplies declarative
configuration and a revocable Pod-bound identity, not a VM. Tokens are minted
for audience `tuist-sandboxes` on each connection. The server verifies the current
Node and control Pod UIDs before accepting native presence. Session commands
carry the stored Node UID. Credentials travel through the authenticated socket
and guest bridge stdin; they are not written into host journals or argv.

The private store is `/var/lib/tart-userdata/.macos-sandboxes/`:

- `records/<id>.json`: fsynced intent, ownership, shape, pinned runtime/tools,
  runtime instance nonce and current/finished worker identity.
- `tart/vms/sbx-<UUID>/`: writable disks, runtime control files and checkpoint.
- `runtimes/` and `guest-tools/`: immutable versions retained for older guests.
- `config.json`: last valid configuration, permitting ownership recovery and
  idle eviction even when the control Pod has been removed.

VM names contain the full UUID and are unique across Tart stores. The service
holds an exclusive host lock and never launches an unjournaled VM. On restart it
reconciles process identity or checkpoint proof before making capacity available.
Native runtime stdout/stderr use regular files, so loss of the kubelet does not
break a live VM’s output pipes. A missing process without a valid checkpoint is
an error; it never silently cold boots a replacement. An interrupted initial creation requires explicit deletion
and retry. Unknown VMs or journals from another Node incarnation require operator
reconciliation and keep CI admission closed on that host; every refused launch
names the sandbox and the Node its journal belongs to. Lending a rack host to
another env, and returning it, wait for its sandboxes to be archived so this
does not happen there.

Resident pause/resume uses Apple Virtualization in a private Tart 2.41.1 build,
pinned to commit `543453404cd1b15c1338b6b70e162d000c8ba5e2`. It does not replace the
fleet's CI Tart binary. Eviction saves a checkpoint, fsyncs it with an instance
marker, then asks that same paused process to exit. The host verifies exit and
suspended state before releasing its Pod. Both resident and evicted resume
invalidate previous checkpoint proof before the guest can modify disk again.
Creation and evicted restore wait for a successful ping through the guest bridge,
including its shared executable. A built-in command can succeed before this
bridge is executable after restoration. Readiness retries remain bounded by the
lifecycle context and process lifetime; failure keeps capacity charged. The
pings overlap (`pingGuest`): one starts every second, at most four at once,
because a `tart exec` started before the guest agent listens waits out its
gRPC client's reconnect backoff instead of connecting as soon as the agent
listens.

Guest execs and managed workers retain completion proof. Process groups are
terminated and reaped at completion or timeout. Uncertain completion remains
busy. A durable finished work ID in reports recovers a missed exit event without
ending a newer turn. Snapshots stay coupled to this host, its Apple runtime,
disks, devices and pinned tool paths; this is not migration or host-loss recovery.

Port forwards reach a TCP port on the guest's own loopback, for example
serve-sim on 3200. With `--sandbox-port-relay-port` set, the host listens on
`--node-ip` at that port. The server authorizes the caller, mints a ticket and
sends its SHA-256 with `open_port {sandbox_id, port, ticket_sha256,
expires_at_ms}`; the host resumes a paused sandbox, keeps only the hash (for at
most five minutes) and answers with the relay address, under `--vnc-relay-host`
when set. The server ignores that address: it dials the node's own egress
Service (`<node>.<TUIST_MACOS_EGRESS_NAMESPACE>.svc.cluster.local`) at 5910, and
for the VNC relay that Service at a port in 5900-5909, so a compromised host
cannot point it anywhere else. A host whose report differs is logged
(`reported port relay`, `reported VNC relay`). Enabling the global
`macos_relay_derived_address_kill_switch` at /ops/flags goes back to dialing
the reported address with no deploy; it reopens that pivot, so only use it
until a broken derivation is fixed. The CAPI operator renders the flag with port 5910
(`SandboxPortRelayPort`) when the chart's `macosFleet.sandboxPortRelay` is on
(`--sandbox-port-relay`); every egress Service declares that port as
`sandbox-ports`, and `infra/tailscale/acls.json` grants `tcp:5910`, which must
be applied to the tailnet by hand before the server can reach it. Turning the
value on changes every host's config hash, so enable it one environment at a
time.
The server bridges the API's WebSocket
(`GET /api/accounts/:h/sandboxes/:id/ports/:port/connect`) to it. The caller dials it and
sends `tuist-port-ticket <ticket>\n`, the VNC relay's preface shape. The host
honours a ticket once, counts the connection as guest work (it holds idle
eviction, up to one hour) and splices it with `sbx-macos`'s `connect` op, which
dials only `127.0.0.1` or `::1` in the guest, so a forward never reaches the
host or another guest. Code: `internal/macosandbox/ports.go`.

A forward (or a claimed reverse connection) admitted with `session: "new"` is
resumable, so a server deploy or a proxy that drops the client's WebSocket
loses nothing: the answer carries a `session` ID, the relay connection carries
framed records with byte offsets and acknowledgements, and the guest connection
outlives it. A ticket naming that session (through `open_port`, whichever op
opened it) attaches a new relay connection within a minute, and each side sends
again what the other did not acknowledge; a session nobody resumes in that
minute ends. Each side holds at most 4 MiB unacknowledged. A host that predates
sessions ignores the field and answers without one, and the client carries raw
bytes. Code: `internal/macosandbox/sessions.go`.

Deletion journals its intent, fences the process, removes the VM, environment
share and log, then removes the reservation and fsyncs journal deletion. Interrupted
deletes retry after restart. The existing server 14-day cleanup applies; orphan
VMs are deleted on reconnect when their server row no longer exists. Runtime/tool
versions and template caches are deliberately retained for compatibility; reclaim
those only after verifying no journal or checkpoint references them.

## Encrypted store

Every APFS volume on an Apple Silicon Mac's internal SSD is already encrypted
by the SSD's AES engine. With FileVault off (auto-login needs it off), its key
is protected only by the Mac's hardware UID: the SSD cannot be read in another
machine, but anyone who boots the Mac reads the store. A host whose Node carries
`sandboxes.tuist.dev/macos-store=encrypted` keeps the store on its own encrypted
APFS volume, `TuistSandboxes` in the boot container, mounted at the store path
(`internal/macosandbox/store.go`). Its passphrase is the hex of the host's
sandbox node key, which only the server holds (`Tuist.Sandboxes.NodeKeys`,
shared with Linux LUKS), so a rebooted host's store stays locked until the
server releases the key, and deleting the key's row erases the store.

- Before taking the store lock, the service reads its Node. Unlabelled and
  without `.macos-sandboxes.encrypted` (a marker beside the store that
  conversion writes before creating the volume), it goes on as before and runs
  no `diskutil`. Otherwise it fetches the key from
  `POST /_internal/sandboxes/node-key` with a token bound to its control Pod
  (`tuist-macos-sandboxd`, audience naming the request key), over the same
  sealed transport as Linux, pinned to the control config's
  `key_service_public_key` (`sandboxes.macos.encryptedStore.enabled`), and
  speaks only the hybrid v3 transport. A host can bind tokens only to Pods on
  its own Node, so the key is the host's.
  Linux and macOS nodes share one key namespace, so the server also requires
  what it requires of the control connection: the token's Node is a `darwin`
  Node with the bound UID, and its Pod is the live
  `tuist.dev/macos-sandbox-role=control` Pod with the bound UID. A Pod running
  as `tuist-macos-sandboxd` on a Linux node gets no key.
- An existing volume is unlocked and mounted. Without one, a store with no
  journal, sandbox VM, warm VM or disk snapshot is converted: its `tart/cache`
  moves to `/var/lib/tart-userdata/.macos-sandbox-images` and its built
  `runtimes` to `/var/lib/tart-userdata/.macos-sandbox-runtimes`, the rest is
  deleted (tools and configuration are rewritten), and the volume is created.
  A store that still holds any of those stays plain until the next start.
- `tart/cache` and `runtimes` on the volume link to those directories on the
  Data volume, so seeding keeps APFS-cloning template images and the host
  serves without rebuilding its runtime. A store converted before `runtimes`
  moved keeps its copy on the volume.
  It holds only Tuist's published images: every write of a stacked sandbox,
  its workspace volume included, is in its VM's `overlay.asif`, and journals,
  logs, checkpoints and disk snapshots are on the volume. A standalone image
  would be copied across volumes on every clone, so only enable it on hosts
  that run stacked images.
- Tart's `tmp` stays on the volume beside `vms`, because a clone is built
  there and moved in. A pull is built there too and moved into `tart/cache`,
  across volumes, which stock Tart's `replaceItemAt` refuses ("couldn't be
  saved in the folder"): from 2026-12-08 to 12-19 every pull of an archived
  image on an encrypted store failed so. The runtime's `tart.patch` copies the
  pulled record (its small files; a stacked image's disks are already in the
  content store) next to the cache first.
- A volume the node key cannot unlock (its key row was deleted, so its data
  is already unreadable) stays locked. To replace it, annotate the Node
  `sandboxes.tuist.dev/macos-store-reset=true`: on the next failed unlock the
  host deletes the volume, creates a new one with the current key and removes
  the annotation. A volume the key unlocks is never deleted.
- While the labelled store is locked, CI is admitted: no VM runs from a locked
  store, and sandbox Pods keep their capacity in the scheduler. A host that
  cannot read its Node stays closed, as recovery does.

- A running plain host checks its Node every 10 s. Once labelled, it takes no
  new warm VMs (it stops advertising `tuist.dev/macos-sandbox-warm-host*`), and
  once no sandbox, warm VM or disk snapshot is left it stops the sandbox
  service alone, converts and starts it again. CI VMs and tart-kubelet keep
  running. A converted host advertises `tuist.dev/macos-sandbox-store-encrypted=true`.

The runners-controller's sandbox encryption rollout converts hosts one at a
time (`sandboxes.macos.encryptedStore.rollout`, with
`sandboxes.encryptedData.rollout`): `tuist.dev/sandbox-maintenance` denies the
host's grant, so the server archives its sandboxes while CI keeps the host;
once the server's encryption drain reports it empty the controller labels it,
deletes its warm sandbox Pods and waits for the advertised label. To enable a
host by hand: archive or delete its sandboxes and disk snapshots and label its
Node. The label only converts: a host with the
volume keeps unlocking it without the label, since starting plain would hide its
sandboxes under an empty store. Going back means draining the host and deleting
the volume (`diskutil apfs deleteVolume TuistSandboxes`).

## Disk snapshots

Amp Orb project snapshots (`ORB_SNAPSHOT_ID`) are saved and booted on the host
(`internal/macosandbox/snapshot.go`). A snapshot is a stopped Tart VM named
`sbs-<snapshot id>` in the sandbox store, so a create clones it like the template.

- Every pause runs `/bin/sync` in the guest first and journals `disks_synced`
  (see archives); a resume clears it. A failed sync still pauses.
- `save_disks {sandbox_id, snapshot_id}` needs a paused sandbox with synced
  disks. It evicts a resident VM first (the checkpoint and fence free its slot),
  then APFS-clones `config.json`, `nvram.bin` and the stacked VM's
  `manifest.json` and private `overlay.asif` (base layers stay shared in the
  content store) into `snapshots.tmp/<id>`, writes `disk-snapshot.json` and
  renames it to `vms/sbs-<id>`. A VM with a standalone `disk.img` is refused:
  that disk is the whole image, which could never be archived or copied, so
  only its host could boot from it. `state.vzvmsave` and
  the runtime's control files stay behind, so a clone cold boots. The workspace
  is an APFS volume inside the root disk, so it comes along with its quota.
  It answers `bytes`, the overlay's allocated size. Saving an existing ID
  answers it unchanged. Startup empties `snapshots.tmp`.
- `save_disks {..., shutdown: true}` stops a resident VM with a clean guest
  shutdown instead of the eviction: it resumes it, runs `sudo -n
  /sbin/shutdown -h now` in the guest and waits up to 75 s for the VM process
  to exit, never forcing it off, so the saved disks hold unmounted file
  systems rather than a running guest's synced ones. The record keeps no
  checkpoint (`shut_down`), so a resume fails and a host restart finds the VM
  lost. Only repository snapshot builders, which are deleted next, ask for it.
- `delete_disks {snapshot_id}` removes it; an absent one succeeds.
- `create {from_disk_snapshot}` clones `sbs-<id>`, runs the snapshot's image tag,
  sets shape and identity, boots, then mounts the existing `TuistSandboxWorkspace`
  volume at `/Users/runner/work` instead of adding one. A host without the
  snapshot answers `disk snapshot not found` before reserving anything. Warm VMs
  are never used for these creates.
- `hello` and `report` list `disk_snapshots` with their `bytes`, and
  `disk.snapshots_bytes` sums them. `diskRoom` and the server's
  `MacosCapacity.disk_room?` count them against half the filesystem; the server
  does not reserve the Linux ceiling for them, because only the host can measure
  what an overlay holds.

Placement (`Sandboxes.place_and_create/4`, darwin clause): a create from a
snapshot goes through `MacosCapacity.place/2` restricted to the hosts holding it.
When none can take it or the clone fails, an archived snapshot is restored on
another host like an archived session (`create {from_archive, template_tag}`,
placed by `place_macos_restore/3`); without an archive, or when no host can restore
it, the template boots on any host at once, since waiting for the snapshot's
host could take as long as a CI job.

Claude Code repository snapshots (`Tuist.Sandboxes.ClaudeCodeSnapshots`) are
built as on Linux: a builder VM with the build's id clones the repository and
runs the environment's setup script as `runner` for up to an hour, then pauses
with synced disks and is saved like an Orb, except that the save shuts its
guest down cleanly (`shutdown`) instead of checkpointing it. A builder serves no session, so
`MacosCapacity` places it only where it leaves a granted slot free: no other VM
on the host and a grant of two slots. While CI or sessions hold a slot it waits
and retries every minute, and once it runs, CI waits for it like any VM.

Replication follows Linux snapshot copies and reuses the session archive above.
While the archive tier is on, a ready snapshot is uploaded (`archive_disks`) as
an evicted session is (`uploadDisk`): `config.json`, `nvram.bin` and
`overlay.asif`, sized by the snapshot's measured `disk_bytes`. A popular
snapshot (`DiskSnapshots.copy/1`) is then copied
(`copy_disks {..., template_tag, bytes}`) onto hosts picked by rendezvous
hashing of its lineage among those serving its template and restoring archives
(`MacosCapacity.snapshot_hosts/1`). A copy is a restore that stays stopped
(`cloneArchived`): the host clones the image the snapshot was saved from into
`vms/sbs-<id>`, pulling that digest first when its template moved on, puts the
archived files over the clone's and writes `disk-snapshot.json` last, so a
partial copy is never reported or cloned; a failed one is removed, and startup
removes `sbs-*` VMs without metadata. The server admits a copy against the
host's budget with the measured bytes and the copies still downloading there
(`MacosCapacity.reserve_snapshot_copy/3`); the host checks again first.
Qualification on a rack host (`TestAppleRuntimeAcceptance`) is still owed:
clone of a saved or copied snapshot, cold boot and the workspace remount have
only been exercised with fakes and, for the remount commands, in a guest.

## Cached checkouts

With the runner cache enabled (`--custom-cache-url`), every sandbox VM, warm
ones included, boots with a `sandbox-checkout` share at
`<runner-cache-root>/custom/sandbox-checkouts/<VM>/`, recorded in the sandbox's
journal and kept for the VM's life, since a restore needs the shares it was
saved with. VMs booted before this keep booting without one and their sessions
clone. A `start_worker` carrying the server's checkout grant
(`protocol.CheckoutGrant`) puts a CoW clone of the CI checkout master in the
share (`podagent.CustomVolumes.SeedSandbox`), or queues a restore of the
volume's HEAD on a cold host, and ends the use; `sbx-worker` copies the tree to
the runner's clone. The guest leaves its export in the share, and the host takes
it only after an eviction's save or a delete has fenced the VM
(`CollectSandbox`), then builds from it like a default-branch CI job's export.
Not yet qualified on a host: attaching the clone from the share in a VM
claimed from the warm pool.

## Acceptance and rollback

Automated coverage lives in `internal/macosandbox`, the guest bridge tests,
CI allocator tests, and server sandbox/API tests. `TestNativeControlPlaneAcceptance`
uses the real WebSocket client, dispatcher, journal and Kubernetes adapter with a
fake Kubernetes client and VM runtime. It covers pause/resume, restart, CI revocation,
worker completion, eviction, restore, reconnect token renewal and deletion.

`TestAppleRuntimeAcceptance` additionally boots a real VM on an **already reserved
Mac**, holds a random nonce only in a guest process's memory, and verifies it after
resident resume, host-service recovery and eviction/restore. It logs time through
the first guest command. Build guest tools with `go generate ./internal/macosandbox`
before building/running the kubelet locally; the release Dockerfile embeds them.
On a dedicated staging Mac, from `infra/tart-kubelet`:

```sh
TUIST_MACOS_E2E_RESERVED_HOST="$(hostname)" \
TUIST_MACOS_E2E_ROOT=/Users/tuist/macos-sandbox-acceptance \
TUIST_MACOS_E2E_IMAGE='<versioned sandbox-capable runner image>' \
go test -v -timeout 35m ./internal/macosandbox -run '^TestAppleRuntimeAcceptance$'
```

Reserve capacity through the normal staging procedure first, let CI drain, and
release that reservation after verifying cleanup. The test never acquires fleet
capacity itself. Also validate the deployed account API and authenticated native
node connection; the in-process protocol test does not replace this live check.

For rollback, disable account admission first and keep the new host service and
controller running while active work finishes and native sandboxes are explicitly
deleted. Verify no native journals, processes or execution Pods remain before
rolling back the kubelet or disabling the chart's host-service Pods. Never remove
execution finalizers to manufacture free capacity. Keep the additive database
columns when rolling back application code; dropping them destroys ownership
metadata needed for cleanup.

## Performance and future work

Staging recorded real API acceptance at 8/16/24 GiB: five resident cycles per shape
had medians of 534/788/520 ms through the first command. Heap preservation passed
after eviction, kubelet restart and CI-priority eviction, followed by cleanup.
One evicted restore per shape took 12.270/6.907/10.400 seconds, separately from
HTTP admission retries. These small samples do not establish tail latency or
performance under an Xcode/simulator workload.

Earlier prototype measurements of resident resume through first command had
medians of 449 ms at 8 GiB and 412 ms at 16 GiB; a 30-second retention experiment
had a 526 ms median. These are not measurements of the integrated production path.
Evicted restore medians were 3.812/6.658/8.790 seconds at 8/16/24 GiB. The larger
memory images and Apple's eager restore dominate that path.

The target remains 1–2 seconds for retained environments. Extend the account API
measurements to sustained CI demand, p95/p99, longer idle periods and checkpoint contention.
Restoration after eviction still has no demonstrated 1–2 second path. In
production on 2026-11-12, resumes after an eviction (30 s idle, or sooner when
CI revoked the grant) restored a checkpoint in 4–8 s at 8 GiB and 10–16 s at 24 GiB. A create or
restore on a host whose freed slot CI had refilled also waited 5–12 s for the
runners-controller to retire that idle runner, which made 22–26 s resumes; the
reservation now reconciles only the pools with runners on its host. Follow-up
work includes a supported demand-driven restore runtime, Anka evaluation when a
Build license is available, snapshot-size reduction, and safer automatic collection
of unreferenced runtime/template artifacts. Competitor latency claims are not
proof that they use resident pause or that their measurements include guest readiness.
