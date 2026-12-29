# Linux Bazel remote execution

The first rollout is an account opt-in. The `bazel_remote_execution` flag defaults
off in **every** environment, including development and staging. There is no
automatic account enrollment. Every account has vCPU and memory limits with
defaults, and everything else comes from the deployment, so enabling the flag
for an account after validating the complete deployment is the whole opt-in.

## Architecture

Bazel keeps using Kura for CAS, action caching, dependency downloads and build
events. A separate `reapi-gateway` serves `Execution.Execute`, `WaitExecution` and
execution capabilities. Configure both `--remote_cache` and `--remote_executor`;
the gateway does not duplicate Kura's storage APIs.

The gateway forwards the client's scoped cache bearer credential to the server.
The server verifies it and requires **both read and write grants for the project**
plus the account feature flag for submission. Reading an existing operation does
not require the flag, so active builds drain after it is disabled. The account
metadata header selects a scope; it does not authenticate it.

Before submitting, the gateway reads the action, its command, the input tree and
small files from Kura with the client's credential, within 200 ms and 255 KiB. It
asks for all of them with the action in one `BatchReadBlobs`, through Kura's
`x-tuist-action-inputs` header. A cache that returns the action alone gets the
input tree read with one `GetTree` call beside the command (three round trips),
and one without `GetTree` is walked one level per round trip. The
server passes those blobs to the action's VM, which uses only the ones that match
their digests and reads anything else from Kura itself. A failed or partial read
only means the VM fetches more. Operations queued behind the account's
concurrency drop their prefetched blobs. The gateways run in Hetzner `fsn1` and
the Linux runner cache in OVH, about 18 ms apart, so the deadline leaves room
for Kura's level-by-level walk; `reapi_gateway_prefetches_total` counts a
prefetch that seeded nothing as `timeout`, `missing` or `failed`, and
`reapi_gateway_prefetch_seconds` shows how close prefetches come to the deadline.

The VM reads what is left in as few round trips as it can. It walks the input
tree a level at a time, with each level's directories in parallel batches. Then
it reads the small files of every directory together, packed into batches of up
to 128 files and 1 MiB. Those batches and the streams of larger files run with
at most eight reads in flight. A toolchain tree of a few hundred directories
therefore costs a round trip per tree level, not two per directory, which is
what made input fetch about a second for every Rust action.

An input the CAS reports missing is read once more on a new connection to the
same endpoint before the action fails with `FAILED_PRECONDITION`, and the
action's later reads and output uploads use that connection. The Kura Service
routes to one primary pod, but a connection opened before the primary moved
(a warm VM's prepared connection, say) can still reach the old one, which
lacks what the client uploaded since. The executor reconnects at most once per
action; `cas_reads` counts it as `reconnect`. A blob the new primary still
lacks may have been uploaded to the old one just before the move and reaches
the new one when its replica pulls it, normally within a second, so the
executor then reads it again after 250 ms, 500 ms and 1 s (`replica_wait`),
waiting at most two seconds per action before it fails.

### Scheduling

Each account has one `Tuist.RemoteExecution.Scheduler` process in the server
cluster, registered under a `:global` name and started by the account's first
request. Any replica forwards requests to it over Erlang distribution. The
scheduler holds the account's queue, operations and VM assignments in memory.
**No per-action state is persisted.** Submission, dispatch and result delivery
involve no database writes.

Losing the scheduler (replica restart, crash, netsplit) loses its queued and
running operations. The gateway then reports the operation as unavailable or
`NOT_FOUND`, and Bazel executes the action again on a new scheduler. Actions must
therefore be safe to re-run, which hermetic Bazel actions are. Identical in-flight
actions of the same project (same action digest, cache lookup not skipped) share
one operation, so those retries attach to the running execution when they reach
the same scheduler.

A submission waits up to five seconds for its result, so most actions need one
gateway request. Longer actions continue with five-second `WaitExecution`-style
long polls that return as soon as the state changes. Each poll reuses the
client's Execute credential, so when it expires during a long action the
gateway ends the stream with `UNAVAILABLE`, and the client resumes the
operation with `WaitExecution` and a current credential. Completed operations stay
readable for one minute. Queued operations fail after 15 minutes. The queue is
bounded to sixteen times the account concurrency, at most 2048 actions, so
several cold clients at `--jobs` of twice the concurrency fit at once; a full
queue returns `RESOURCE_EXHAUSTED`.

### Leases

While a project is active, each gateway replica holds one **lease** for it: a
prepared VM whose node waits for the gateway to claim it. The gateway runs the
project's next action by claiming that VM directly on its node with the
action request, and receives the result from the node, without a server
request. Queued operations take ready VMs before leases. The scheduler grants a
lease by sending the node an `exec` that waits for a single-use nonce, which
only the gateway receives; the project credential stays on the node. The
pending `exec` ends when the action finishes, which retires the VM, or after
30 seconds unclaimed, which returns the untouched VM to the pool. The gateway
stops using a lease five seconds before that and replaces each lease once
used or expired, until the project has been idle for a minute.

The gateway uses a lease only for a credential the server accepted for the
project in the last ten seconds, and never past the credential's expiry, the
same decision reuse as the server's. Other credentials, projects without a
lease and refused claims go through the server. Identical in-flight actions
do not share an operation on this path, and `WaitExecution` for its operations
returns `NOT_FOUND`, which Bazel answers by executing again. The server
advertises leases in the capabilities response; nodes serve claims on
`DIRECT_EXEC_ADDR`, reachable only from gateway Pods.

### Account concurrency

The account's `remote_execution_vcpus_limit` and
`remote_execution_memory_gb_limit` (16 vCPUs and 32 GB by default, set on the
ops account page) bound its **VMs**, not its actions: a default VM charges 2
vCPUs and 4 GB, so the defaults hold eight, and a larger one charges its size
(see "VM sizes"). Every VM has a
`sandboxes` row (`purpose = remote_execution`) inserted under an account advisory
lock before the VM is created and deleted only after the node acknowledges VM
deletion. Creating, idle, busy and uncertain VMs therefore all occupy a slot
across every scheduler and replica, even when two schedulers briefly coexist.
Lowering the limits drains existing VMs; disabling the flag stops admission.

The scheduler renews its rows' leases in one batched update every 20 seconds
(60-second lease). It assigns a VM only while its last renewal is under 40
seconds old, so a scheduler that cannot reach PostgreSQL stops dispatching
before its lease lapses. The minute `MaintenanceWorker` deletes the VMs of rows
whose lease lapsed and then the rows; failed deletions retry on the next run.
A stopping scheduler expires its leases immediately so the next run reclaims
them. A create carries a node-enforced deadline (120 seconds) shorter than a new
row's first lease (190 seconds), so reaping never races a create still in flight.
An unconfirmed create holds its slot until that deadline has passed.

### VMs and warm pool

Each action gets a fresh Firecracker VM, destroyed after that action and never
reused. The scheduler keeps `busy + queued + warm` VMs (capped at what the
account's limits hold) by reserving and preparing new ones in the background. A
prepared VM holds only the pristine image and workspace. It receives a CAS
credential and action data only when the scheduler assigns it to one action.
Idle VMs beyond the warm target, and VMs whose image is no longer the
deployment's, are retired. Failed preparation backs off for five seconds. When
no node has room, nothing is created: the scheduler retries once one of the
account's placed VMs is deleted, or on its five-second tick.

Preparing a VM connects it to the CAS endpoint and executes one throwaway action
through the guest worker, against a CAS server inside the guest. A VM restored
from the template snapshot faults in each memory page on first touch; this moves
that cost off the admitted action. Nothing leaves the guest and no credential
exists yet.

`warm` follows demand: the number of actions that arrived within the last
preparation time, plus one. That is how many VMs are consumed while a
replacement is prepared, so a burst of short serial actions keeps finding a
ready VM. The scheduler measures preparation time as a moving average of its own
preparations. A build's peak is held for one minute so the pause before the next
build does not drain the pool; after that, `warm` falls to the current demand and
idle VMs are retired. `warm` is capped at four VMs, and at what the account's
limits hold: idle VMs hold memory on hosts that runner jobs share.

A used VM keeps its slot until the node confirms deletion, and its replacement
takes about as long again to create and prepare. A serial chain of short actions
therefore needs several times more slots than it has actions in flight: in the
native benchmark, about ten slots kept every action of an eight-action chain on a
prepared VM.

The scheduler issues one project cache credential (30-minute TTL) and reuses it
for that project's VMs while at least 13 minutes remain. Each VM is single-use
and the credential has the same scope as the client's, so reuse does not widen
what any action can reach.

### VM sizes

An action that needs another size than the default 2 vCPU, 4 GB VM sets the
`tuist-memory-gb` execution property to 2, 8 or 16, which gives it a 1x2048,
4x8192 or 8x16384 VM (one vCPU per 2 GB); 4 is the default. Values are generic
memory sizes, not per-toolchain pools, and the property is part of the action
digest like the image. The gateway always sends the size to the server, so
neither relies on the other's default while one of them is rolled out.

- The gateway reads the size from the action's platform. It uses the action
  its prefetch read, or reads it again, retrying a slow or failed read with
  backoff for up to two minutes: a busy cache otherwise fails the build, since
  Bazel gives up on the call after a few quick retries. It fails the call
  `UNAVAILABLE` when it still cannot, because running the action in a smaller
  VM would only fail it. It asks the server for the project's cache endpoint
  when it no longer remembers one: clients check capabilities once per build.
  Leases hold default VMs, so actions of other sizes always go through the
  server.
- The scheduler prepares a larger VM for each queued action that needs one;
  only default VMs stay warm. Queued actions take ready VMs of their size,
  oldest first, and the others keep their place. A size that does not fit the
  account's limits yet waits for room instead of letting later, smaller VMs
  take it, and ready VMs no queued action needs, warm ones included, are
  retired for it. An action larger than the account's limits can ever hold
  fails with `FAILED_PRECONDITION` without a VM.
- Workers allow the four shapes and build the 1x2048, 2x4096 and 4x8192
  snapshots at startup; 8x16384 builds on its first action. Placement charges each VM its
  own vCPUs and memory. The executor refuses an action whose size exceeds
  its VM's (`memory_gb` in the request; leases send none, the default).

### Action cache

Only successful, cacheable actions (exit code zero, `do_not_cache` unset) are
stored in the action cache, after their outputs are in CAS. The guest reports
whether a result is cacheable. The executor stores the entry itself, from
beside the cache and before it answers, so a client that asks the action cache
as soon as `Execute` returns finds it; the stored copy leaves out the
executor's usage metadata. It then reports the result as not cacheable, and
only when that write failed (or took over five seconds) does the gateway send
the result to the client first and publish the entry with the client's
credential in the background. That fallback is best-effort: a gateway restart
or saturation (256 pending publications) drops it, which only costs a later
cache miss. Bazel does not depend on the entry; dependent actions read outputs
from CAS.

### Action records

After Bazel has an executed action's result (scheduled or leased, not
`WaitExecution` reconnections), the gateway sends the server a record of it for
the dashboard's action inspector and the API: the invocation, target, mnemonic
and configuration from Bazel's `RequestMetadata`, the command's arguments
(64 KiB), environment (32 KiB), working directory, platform, declared output
paths (32 KiB) and how many outputs were declared, the exit code and status,
the executor's phase timestamps, the dispatch path and VM, and the first 16 KiB
of stdout and stderr. Environment values and
flag values whose names contain TOKEN, SECRET, PASSWORD or KEY are masked
before they leave the gateway, and the server masks them again. The command
comes from the prefetch when it read it; otherwise four background readers read
the action, command and logs from Kura with the client's credential, off the
client's path. Records are batched per project and credential (50 records or
1 MiB, at least every second) and posted to
`POST /api/remote-execution/:account/:project/actions`. They are best effort:
a full queue (1,024), a failed read, a refused post or a gateway restart drops
them (`reapi_gateway_action_records_total{result}`), and records without a
Bazel invocation ID are not sent. The server never reads Kura for them.

A record also names the digests of streams longer than 16 KiB. The server
answers with a presigned object-storage upload for each whole stream, or its
last 16 MiB when it is longer (the server's choice; the gateway accepts up to
the worker's 64 MiB log bound), and the gateway copies those bytes from Kura
with the client's credential. Copies must never slow execution down, so they
share nothing with the client's path: they start after the record is sent, read
Kura over their own gRPC connections (no shared HTTP/2 flow control with
prefetches), upload with their own HTTP client, run two at a time from a queue
of 256 that drops rather than waits, and stream through a pipe one chunk at a
time at no more than 8 MiB/s per gateway. A short read fails the upload rather
than storing part of the range. `reapi_gateway_action_log_copies_total{result}`
counts copied, dropped, refused (out-of-bounds uploads) and failed copies, and
`reapi_gateway_action_log_copy_bytes_total` the bytes. The server's
`:remote_action_log_copies_disabled` flag stops issuing uploads, which stops
copies without a deploy.

### Guest isolation

A root `sbx-executor` in the guest downloads verified input blobs, drops the
command to `builder` (UID/GID 2000, without sudo) with an explicit
environment, and uploads outputs and logs to the project's CAS. It never looks the action up in the action
cache: Bazel checks it before calling `Execute`. The build does not inherit
the CAS token. Linux `no_new_privs` prevents setuid/file-capability
escalation. It is applied on a locked OS thread through the command's
fork/exec; CAS waits must not move execution to a thread without
`no_new_privs`. The guest agent accepts only
host-CID vsock connections. This is VM isolation for untrusted code, not network
hermeticity: the initial policy permits public HTTPS and the scoped cache and
control services.

The guest's `/tmp` is a tmpfs in VM memory, sized at half the VM. Unless an
action sets `TMPDIR` itself, the executor points it at a private directory
beside the input root on the workspace disk, removed after the action, so
temporary files neither use the action's memory nor see a smaller filesystem
than on a local build.

The trusted Bazel template formats and unmounts an empty workspace once before
snapshotting. Equal-size action workspaces are private reflinks of that image.
The template's optional `sbx-template-prepare` hook warms image-owned executor and
compiler pages before any credentials or inputs arrive. Used VMs, disks and
action caches are never incorporated into the template. Pin a new template tag
when changing the image.

The workers run the executor inside the guest agent's already-started Go
runtime (`workers.embeddedExecutor`, on by default): sandboxd boots their template
snapshots with `sbx.embedded_executor=1`, which only remote-execution daemons add,
so the `default` template's other sandboxes keep an ordinary agent. The action
then uses the CAS connection the VM prepared, which a separately started
`sbx-executor` could not. An image build option, `--build-arg EMBEDDED_EXECUTOR=1`,
bakes the same mode into an image instead. Only the exact host
request for `/usr/local/bin/sbx-executor` uses this path. An exclusive
`/run/tuist-executor.claim` file permits one invocation and survives an agent
restart. Credentials arrive after assignment and stay in root process memory. The
executor uses a dedicated locked OS thread for `no_new_privs` and terminates that
thread afterward. The credential therefore lives in the agent, a root process
the action cannot signal or trace, for the action's duration.

A pristine guest also accepts `/usr/local/bin/sbx-executor --prepare-cas ENDPOINT`,
which establishes only a transport connection, bounded to three seconds, for the
action that later consumes it. It carries no credentials. An endpoint change
closes it before using the new endpoint. Older images or failed handshakes fall
back to dialing at action time.

Outputs include executable files, relative symlinks and directory trees. A
nonzero command exit is an ordinary `ActionResult`; a timeout or infrastructure
failure is an `ExecuteResponse` status. Only the small result protobuf crosses
the control channel; sources, outputs and logs go directly between the guest and
Kura. Empty logs have neither inline bytes nor a CAS digest.

When a failed command ended by a signal or the guest kernel's OOM killer, the
executor appends a `tuist:` line to its stderr saying so. The OOM killer leaves
no message of its own, and wrappers such as rules_rust's `process_wrapper`
exit 1 when their child is killed, so without it such an action fails with
empty output. The executor counts `oom_kill` in `/proc/vmstat` around the
command; the line names the VM size and the next larger `tuist-memory-gb`.

### Node blob cache

An action's inputs repeat across actions: every Rust action of one build reads
the same toolchain libraries, several hundred megabytes, so one Kura replica's
egress limited how many could start. Workers with `workers.blobCacheGiB` (20 GiB
by default) keep a node copy of the inputs the guest streams (anything not read
in a batch). The guest asks sandboxd for each such blob over vsock; sandboxd
downloads it once per node with the action's own scope and credential, verifies
it and serves it, and the guest verifies it again while writing it to the
workspace. A blob is kept per project CAS scope and is never served to another
project. The cache comes out of the workers' disk budget and leaves 16% of
the host's data filesystem free, evicting its own blobs first, so it never
crowds out runner cache volumes or pushes kubelet into evictions. Any failure,
or no room, falls back to reading that blob, and the rest of the action's
inputs, from Kura. A node download that receives nothing for 30 seconds
counts as a failure, and sandboxd's connection to Kura pings while downloads
run, so one stalled stream or dead connection costs the actions waiting on it
seconds rather than minutes.

On a cache miss, sandboxd queries that instance's REAPI capabilities with the
action's credential and requests `compressed-blobs/zstd` when advertised.
Otherwise it uses ordinary `blobs` reads, including for servers without a
capabilities service. Decoding streams to the same digest-checked file, with
one decoder worker, an 8 MiB window limit and a decoded-size bound. A rejected
frame follows the ordinary guest fallback. This reduces cold-fill traffic
without adding connections or changing the account's egress ceiling. Stored
bytes, `sandboxd_blob_cache_fetched_bytes_total` and the action's `host` read
totals still count uncompressed content, not network bytes.

Small inputs (up to 64 KiB) are still read from Kura in batches, which is
faster than a vsock round trip per file. Before sealing, the guest lists them
to sandboxd, which counts them toward the project's inputs image and downloads
the ones it lacks while the action runs. Once two actions on a node have read
an input, the node's next inputs image holds it, so a warm incremental action
hard-links nearly all its inputs and reads only the files that changed.

The guest also lists the Directory digests it walks. sandboxd materializes each
directory two actions walked as `.sbx-dirs/<sha256>-<size>` in the inputs image,
built only from the scope's verified Directory messages and blobs, its files hard
links to the image's blobs and its directories already owned by the action user,
with its entry count in the `user.sbx.entries` attribute. The guest renames an
unchanged subtree into the action root instead of reading and linking it, so a
warm incremental action reads only the directories on the path to what changed.
On a 6,000-file, 1 GB tree on staging (2026-12-15) input fetch took 18 ms,
against 120 ms linking every file. Trees share 400,000 entries per image, spent
on the most requested directories first; directories with symlinks or with one
blob at two modes are left out. An image rebuilds at most every ten times its
last build's duration, and at least a minute apart, because `mkfs` rewrites
every byte of it.

The host serves only while the action exec runs, only VMs of the template the
worker is configured with, and only until the executor seals the channel
before the command starts, so the build cannot read the project's CAS through
the host. The protocol, with ranged reads for a later lazily mounted input
tree, is in `infra/sandboxd/AGENTS.md` ("Guest to host: blob cache").

Supported execution properties are exactly `OSFamily=Linux`, `Arch=amd64`,
`tuist-image=sha-<commit>` and the optional `tuist-memory-gb` (see "VM sizes").
The image property participates in the action digest. A worker accepts its
template tag or, when the control plane sends it (`rootfs_image` in the
executor request and the lease), the template's rootfs identity: the
`rootfs_source` in its `metadata.json` (`.github/scripts/sandbox-rootfs-source.sh`),
which leaves out guest binaries, tests, docs and the benchmarks. With the
`remote_execution_rootfs_pin` account flag, the capabilities endpoint hands
setup that identity instead of the tag, so a template deploy that changes only
guest binaries neither fails the account's builds nor empties its action cache.
Turn the flag on only after every worker runs an executor that accepts the
rootfs pin. An action pinned to anything else fails with `FAILED_PRECONDITION`
and a message naming both images and telling the user to rerun
`tuist bazel setup --remote-execution`.
Use a Linux execution platform and compatible hermetic toolchains.

## Capacity and failure semantics

A CI job holds its runner while its remote actions run. If those actions
compete with queued CI for the same memory, a burst of CI jobs can fill the fleet
and leave every job waiting on actions that have nowhere to run. Workers
therefore always have capacity CI cannot take back, in one of two modes:

- **Dedicated hosts** excluded from every CI RunnerPool, with the
  `tuist.dev/workload=remote-execution` label and matching `NoSchedule` taint.
  Each worker has a fixed CPU/memory reservation of `perNodeConcurrency` slots.
- **Shared runner hosts** (`workers.sharedHosts`), Linux runner hosts that also
  run CI and the agent sandbox daemon, chosen by `nodeSelector` (production
  selects the whole `runners-linux` pool, so a reinstalled or added host gets a
  worker without a values change). Size the fleet's total, hosts times
  `ceilingSlots`, against the memory CI leaves free at its peak. Each worker holds an elastic memory
  carve-out like the agent daemon's, bounded by a floor and a ceiling:
  - The Pod starts at `floorSlots` (request equals limit). Runner Pods never get
    that memory, and execution placement uses it, and anything the Pod has
    grown to, without a runners-controller grant, so a CI burst cannot starve
    the actions its jobs wait on.
  - When no VM fits, the server grows the Pod in place, in whole GiB, toward
    `ceilingSlots`. Unlike agent sandboxes, which only take memory the grant
    offers, the worker asks even when the grant offers nothing beyond what it
    holds (every runner busy): its actions serve jobs that are already running.
    The kubelet defers a growth that does not fit and the scheduler keeps
    counting it, so no new runner Pod lands on the room that finishing jobs
    free until the growth applies. Running jobs are never evicted.
  - A revoked, expired or missing grant still refuses growth. CI host
    reservations, unhealthy nodes and a stopped controller keep their
    protection, and a reservation shrinks the carve-out back to what its VMs
    hold, never below the floor.
  - Grown carve-outs shrink back toward what their VMs hold five minutes after
    the last growth and the last VM placed on the worker, so they last across
    the gap between a CI job's builds. CI pressure shrinks them at once.
  - A fleet-wide floor (`sandboxes.remoteExecutionFloorSlots` in the tuist
    chart, 0 to disable) makes the workers one pool of the runners-controller's
    compute allocator, counted in slots, beside the runner pools. Its load is
    the slots the workers already hold; its floor is funded in the warm tier
    ahead of the runner pools' warm stock, and like any warm tier it yields to
    queued CI jobs. The controller spreads the funded floor over the workers
    (each keeps its chart floor, then one slot at a time to those holding the
    most) and sends each its share as `warm_bytes` in its grant. The server
    grows a carve-out to that share before any action arrives, and never
    shrinks it below while the grant is fresh, so a stopped controller leaves
    only `floorSlots`.
  - While an account runs builds, the floor rises to what its builds ask
    for at once: the server learns, per account, the 90th percentile of the
    slots a build's actions request in its first 2 s over 14 days, while the
    account started a build in the last 30 minutes, capped at its memory
    limit (`Tuist.RemoteExecution.LearnedFloor`, the
    `remote_execution_floor_slots` scaling signal). The controller takes it
    when it is above the fixed floor, up to
    `sandboxes.remoteExecutionMaxLearnedFloorSlots` (0 ignores it). A
    batch's first build still starts on the fixed floor.

  The worker connects to the server as `<node>.remote-execution`, beside the
  node's agent daemon, which connects as the node itself. The runners
  controller recognises `tuist.dev/remote-execution-daemon` Pods, keeps their
  memory out of runner seats and publishes their grants under that name. The
  controller release with that support must run before enabling shared workers.

The [chart](../helm/remote-execution/values.yaml) publishes `EXECUTION_SLOTS`
(the ceiling on shared hosts). Every execution daemon serves every account.
Placement requires the deployment's image ready on the node, memory/disk capacity, and the daemon's
`execution_deadlines` capability; old daemons are rejected. Each slot is 2 vCPUs,
4 GiB guest RAM, 64 MiB VM overhead and a 10 GiB workspace; the daemon reserves
another 512 MiB. On shared hosts the server keeps the VMs' CPU request at the
larger of the warm slots' CPU and the guarantees of the VMs placed on the
worker plus its share of the VMs waiting for room (split evenly across the
workers, a slot at a time), up to the ceiling (`Capacity.sync_cpu/1`). A
growth takes CPU no Pod requests and CPU idle warm runners hold, whom the
runners controller retires; running jobs keep theirs. Placement fits VMs in
the cores the worker may run on, which exclusive-CPU runners take whole, so
without that growth a burst never got those cores back (on 2026-12-22 the
six workers held 36 of 72 vCPU while the hosts were 17-22% busy). Guests
above their guarantee use idle cores. Placement reserves each VM's memory image plus 6 GiB of
writes against the worker's disk budget and the filesystem's free space above
the disk guard's line, not its sparse rootfs and workspace: VMs are single-use
and never paused, and in the week to 2026-12-14 none held more than its memory
image plus 1 GiB, while the full 44 GiB let three hosts hold 0 to 6 VMs. Disk
budgets must cover templates and host headroom, and on shared hosts must leave
room beside the agent daemon's budget and runner caches on the same filesystem.
A no-room placement counts each worker's first failed check in
`tuist_remote_execution_placement_refusals_total` (`reason`). Workers jail guests from UID
30000 so their jails never share a UID with the agent daemon's.

Disconnecting a client does not cancel its operation. The API does not implement
Operations cancellation or priorities. Execution lasts at most ten minutes, with
bounded staging and upload time; an action asking for longer, such as a Bazel
test with a `long` or `eternal` timeout, runs with ten minutes instead of being
refused. Synchronize server and host clocks; lease and
create deadlines include five seconds of skew slack. The daemon overlaps network
removal and VM termination, waits for both, then removes files and releases its
slot. An unreachable node keeps its VMs' slots until it reconnects and deletion
succeeds; node orphan reconciliation removes VMs whose rows are gone.

Per-action bounds: 4 MiB protobuf metadata, 2 GiB individual blob (Kura's own limit), 8 GiB combined
input/output transfer, 50,000 filesystem entries, depth 128, 64 MiB per log and
128 KiB result protobuf. Exceeding a bound fails explicitly. Each gateway replica
serves 512 requests/streams at once; further ones wait for a free slot until
their client cancels or its deadline passes, since a rejected `Execute` fails the
Bazel build.

## Build and rollout

1. Run the PostgreSQL migration and deploy the server with the flag off.
2. Choose hosts as described above: provision dedicated hosts, or select shared
   runner hosts with `workers.sharedHosts.nodeSelector`. Confirm the environment's
   `values-managed-<env>.yaml` in the [chart](../helm/remote-execution/) names
   the right server namespace and gateway host. `enabled` in that file is the
   switch: the deployment workflow neither builds nor installs a release it
   disables.
3. **Remote Execution Deployment** (`.github/workflows/remote-execution-deployment.yml`)
   installs the release. The server deploy cascade calls it after the canary
   leg with `replace_workers`, which deletes canary's workers that are not on
   the new spec and waits until each replacement has built the new `bazel`
   template; production waits on that job, so an RE chart or image that cannot
   start stops on canary. The cascade calls it again after every production or
   hotfix deploy (a hotfix skips canary), so the runners controller that
   recognises remote execution workers is always deployed first. Both reuse the
   template and sandboxd tags that run published. Dispatch it by hand for
   staging or to pin other tags. How it rolls workers is under "Worker
   upgrades" below. It publishes the guest template and the execution gateway
   (`ghcr.io/tuist/tuist-remote-execution`, both under the sandbox image's
   source-derived tag) and sandboxd unless given published tags,
   then installs the release into `tuist-sandboxes`. The gateway's Ingress uses
   the dedicated `nginx-grpc` controller with TLS and a 16-minute proxy timeout.
   In production, `gateway.nodeSelector` places the gateways on the runner hosts
   beside the workers and eu-west Kura. Their Ingress stays on `nginx-grpc`: the
   host-network `execution-eu-west` controller publishes node addresses, which
   the runners' egress policy (world addresses on 443 only) does not reach.
   Tuist runners skip the load balancer: with
   `runnersFleet.remoteExecutionGateway` set in the tuist chart, Linux runner
   containers get `TUIST_EXECUTION_ENDPOINT` naming the gateway Service and may
   reach its Pods on 50051;
   `platform-external-dns` publishes its host to Cloudflare (DNS-only), and the
   workflow fails if the host does not resolve within five minutes. The gateway
   must reach the accounts' Kura endpoints to publish action-cache entries.
   Upgrades replace gateways; workers roll out `OnDelete`. The
   server's network policy admits pods labelled `tuist.dev/remote-execution`
   from the sandbox namespace.
4. Confirm hosts report `execution_deadlines: true`, `execution_slots > 0`, and a
   ready `bazel` template. Confirm fixed CPU/memory requests
   and the dedicated host taint, or on shared hosts the floor-sized workers and
   their grants (`tuist_runners_sandbox_memory_bytes{node="<node>.remote-execution"}`),
   and disk headroom before allowing any account.
5. Enable `:bazel_remote_execution` for the account in Atlas or the flags UI.
   Nothing else is per account:

   - **Limits:** every account has `remote_execution_vcpus_limit` and
     `remote_execution_memory_gb_limit` (16 and 32 by default). Change them in
     the Remote execution concurrency card of the ops account page.
   - **Image:** the `bazel` template tag that the most connected execution
     daemons are configured with (`TEMPLATE_TAG`) and have ready. Daemons keep
     older tags ready so they take work mid-rollout; those count only for a
     daemon whose own tag is not ready yet. Workers roll out `OnDelete`, so it
     changes as the deploy replaces them, and while they are replaced the
     majority wins.
   - **CAS:** the account's Linux runner cache
     (`Tuist.Kura.runner_cache_endpoint_url/2`), the Kura instance a Linux CI
     job of the account uploads into, as `grpc(s)://` on the same port. The
     account must have a managed Kura instance.
   - **Executor endpoint:** the server's `TUIST_REMOTE_EXECUTION_ENDPOINT`
     (`grpcs://execution.tuist.dev` in production).

   An account with the flag on is unavailable while no execution daemon has a
   ready template or it has no cache. A running scheduler re-reads everything
   every 30 seconds, and immediately when the limits change.

6. Configure a Linux Bazel workspace:

   ```sh
   tuist bazel setup --remote-execution
   bazel test //... --spawn_strategy=remote --noremote_local_fallback
   ```

   Setup reads `GET /api/remote-execution/<account>/<project>/capabilities`
   with the project's cache token and writes the advertised endpoint and
   image into `.bazelrc.tuist`. When the server declines (flag off, no
   capacity), setup warns and writes a cache-only configuration, so builds
   run locally. Rerun setup after workers move to a new image; CI does this
   on every job. If a project's execution platform supplies `exec_properties`,
   put all three properties there: Bazel only uses default properties for
   platforms without their own. A target that needs a larger VM adds
   `exec_properties = {"tuist-memory-gb": "8"}`; Bazel 8 and later merge it
   with the default properties when the platform has none. Re-running setup without `--remote-execution`
   opts the workspace out.

### Worker upgrades

With `workers.vmm.enabled` and `workers.vmm.inPlaceUpgrades` in the
environment's values, a worker Pod has the agent daemon's layout
(`infra/sandboxd/AGENTS.md`, "Process model"): Firecracker runs in a `vmm`
container on its own pinned image (`workers.vmm.tag`), and the daemon reads
its deploy-wide settings from the `<release>-workers-config` ConfigMap. The
deploy then rolls workers in every environment, production included, with
`.github/scripts/sandboxd-upgrade.sh`:

- A new sandboxd image or ConfigMap restarts only the daemon container. Its
  VMs stay in `vmm` and the new daemon re-attaches them, so warm VMs survive
  and the account's pool does not refill. An action executing at that moment
  fails (`exec` ends with the daemon's connection), and Bazel retries it. The
  node blob cache stays on the node's disk, and the new daemon restores it.
  Where one
  worker is the environment's only execution daemon (staging, canary), no
  daemon is connected for the second or two of the restart. Queued actions
  wait through it: the scheduler keeps its settings while no daemon reports
  an image, instead of failing them with `FAILED_PRECONDITION`, which Bazel
  does not retry.
- Any other change replaces the worker: a new template tag (the `template`
  init container installs it, and `TEMPLATE_TAG` stays in the Pod's
  environment), the vmm image, `JAIL_UID_BASE`, or the Pod layout. The deploy
  first waits until the worker holds no VM for three reads in a row, at most
  five minutes. A worker still busy after that is replaced anyway, and its
  actions fail and are retried. The deploy then waits for each worker's
  `bazel` shapes to be ready.
- The server resizes `vmm`, which holds the floor-to-ceiling carve-out on
  shared hosts, instead of `sandboxd`, whose resources are fixed
  (`workers.vmm.daemonResources`). `Tuist.Kubernetes.Client.sandbox_vm_container/1`
  picks the container, so the server needs no change.

Without in-place upgrades, `replace_workers` (the canary leg) replaces the
workers not on the new spec, and production workers stay on their old images
until an operator replaces them.

Turning on the layout changes every worker's Pod spec, so it is itself a
replacement: each environment takes one drained roll when its values first
enable it. Enable it one environment at a time (staging, canary,
production), each in its own deploy, preferably when the environment has no
remote execution traffic, and check that every worker reports
`sandboxd_config_info` and has both containers ready before the next
environment. Moving `workers.vmm.tag` (with its digest) later is a replacement
roll too.

## Observability

The **Tuist Remote Execution** dashboard (`infra/grafana-dashboards/remote-execution.json`)
reads three sources, none labelled by account or project:

- Gateways export `reapi_gateway_*` on port 9090: Execute calls by path (`lease`
  or `server`) and final status, Execute latency, how inputs were prefetched,
  action-cache publication outcomes, action-record delivery, admitted
  streams, and `reapi_gateway_action_deadlines_total`: actions that came back
  `DEADLINE_EXCEEDED` with no result because the executor's session ran out
  (the Execute call itself counts as `OK`).
  `reapi_gateway_action_phase_seconds{phase}` splits each executed action into
  `queued` (admission to worker start, including VM creation), `input_fetch`,
  `execution` and `output_upload` from the executor's metadata; gateways also
  log one `action phases:` line per action with the same durations and the
  `account/project` it ran for. When
  `input_fetch` takes 500 ms or more, the line ends with the executor's
  `cas_reads` summary. The executor carries it in the result's
  `auxiliary_metadata`, and the gateway removes it before answering the client
  or publishing to the action cache, so it is never stored. It has input reads
  per RPC (`batch`, `stream`, `host` for the node blob cache, `seeded`) with
  calls, blobs, bytes and summed milliseconds, the five slowest reads with
  size, duration, time to first byte for streams, gRPC code and serving peer
  address, the CAS endpoint and whether the prepared connection was used. It
  never contains digests.
- The server exports `tuist_remote_execution_*` through PromEx: submissions
  (accepted, deduplicated, `queue_full`), operation outcomes, duration and queue
  time, VM preparation time by outcome, and lease outcomes. Leased executions
  bypass the scheduler, so they appear only in the gateway metrics.
- Worker daemons export the existing `sandboxd_*` metrics on port 9090.

Five warning rules cover failing Execute calls, actions stuck until the
executor's deadline, refused submissions, failing VM preparation and
timed-out leases. They are recorded in
[`remote-execution-alert-rules.json`](../helm/k8s-monitoring/remote-execution-alert-rules.json)
and documented in [alerts.md](../helm/k8s-monitoring/alerts.md#remote-execution-rules).
Create them in Grafana before enabling the first account. Merging the file
does not provision them.

## Rollback

Disable the account flag. The scheduler fails queued
actions, retires idle VMs and lets running actions finish. Wait until the
account has no `sandboxes` rows with `purpose = remote_execution`; an unreachable
host is not evidence that its VMs stopped. To roll back worker images,
redeploy the previous tags through the deployment workflow, which rolls the
workers as in "Worker upgrades". To leave the vmm layout, set
`workers.vmm.enabled: false`: that is another drained replacement of every
worker. Keep the additive migration during a code
rollback. Do not drop its table or columns while server replicas or executor VMs
use them.

Server deploys restart schedulers: in-flight actions on a stopping replica fail
and Bazel re-executes them on the next scheduler, and the stopped scheduler's VMs
are reaped within a minute.
