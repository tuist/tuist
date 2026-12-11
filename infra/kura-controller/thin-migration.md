# Thin storage handoff

This protocol complements CSI's conservative `ceiling-backed-v1` storage mode.
It does not enable physical overcommit. See
[storage qualification](../kura-volumes-csi/thin/validation.md) for the current
rollout decision and measured limits.

## Selecting an account in one region

The server renders the thin class for an account's instance in a region only
when both opt-ins hold:

1. The region is listed in the tuist chart's `kuraVolumesCSI.thinRegions`,
   rendered as the server's comma-separated `TUIST_KURA_THIN_REGIONS`. The chart
   refuses the list unless `kuraVolumesCSI.enabled` installs the class. Only
   regions on a node-local class (`scw-local-nvme`, or `kura-lvm-nvme` once
   enrolled in `lvmRegions`) take it; others ignore it. Listing a region changes
   no manifest. List it only once at least one of its nodes is labelled
   `tuist.dev/kura-thin-ready=true`.
2. The account is enabled as an actor on the default-off `kura_thin_volumes`
   flag, through the audited Atlas flag control or `/ops/flags`.

That account's `KuraInstance` in that region then renders
`storageClassName: kura-thin-encrypted-nvme` and
`diskResource: tuist.dev/kura-disk`, and its manifest revision ends in
`+thin-volumes-v1` in place of any `+encrypted-volumes-v1` or `+lvm-volumes-v1`
suffix. Every other account's manifest, revision included, is unchanged, so
nothing else rolls. The controller holds the new class until an operator selects
and cordons one source node with `tuist.dev/kura-lvm-migrate=true`, then moves
it as described below. A site with a single storage node, such as a rack, has
nowhere else for its replica to land: mark that node
`tuist.dev/kura-lvm-migrate=in-place` and leave it schedulable instead. Once it
is thin-ready with room for the instance's reservation, each replica on it is
rebuilt onto its own thin pool while the instance's other replica serves.
Single-replica instances are never rebuilt in place. Capacity admission
charges the enrolled instance what the controller requests: the thin
reservation of its claim (`diskReservation`) on `tuist.dev/kura-disk` for each
replica, so placement only fits it on thin-ready nodes with that much pool
capacity.

Disabling the flag or delisting the region renders the previous class and
revision again, which the controller sees as another storage change. To pause,
stop selecting source nodes instead.

## Why connection retirement is insufficient

A Service update changes new connections. An existing connection can still
successfully write to the departing replica, then reconnect to the replacement
before asynchronous replication has copied that write. Staging observed two
fresh-write GET misses after successful PUTs even though the old connection
cohort had retired cleanly. A replication cursor also cannot prove retention:
ordinary backfill may advance past capacity- or age-rejected records.

The controller now persists the source process incarnation, destination pod UID,
destination process incarnation and peer URL before moving an endpoint. The
source checks the peer is a serving member of the same region. Through the
existing kubelet tunnel and end-to-end peer mTLS, the controller requests
`POST /_internal/migration/prepare`. The public router does not expose it.

Preparation pins the source's sync feed at its head when it starts and proves,
on that exact peer, every write from the pin through the head, using bounded
batches and the existing content verifier. It then confirms the destination
identity and arms a write bridge before reporting ready. Records retained from
before the pin are not checked: ordinary replication copied them and each
replica evicts on its own schedule, so one the destination lacks is an
acceptable cache miss and never fails or blocks preparation. Every HTTP/gRPC
mutation completion while armed must verify the committed records on the named
destination before it can return success, including mutations admitted before
arming. The protocol does not copy through a new admission path or change
eviction policy. A post-pin write the destination lacks, lost feed history, an
unavailable peer or changed identity fails closed.

Only the ready receipt permits `lvm-rebuild`. Primary selection pins the verified
destination; endpoint observation must name its exact pod UID. The existing peer
handoff, original connection-cohort retirement, donor deletion, replacement
catch-up and OnDelete/template safeguards still apply. Retirement closes HTTP/1
connections after their next response and sends HTTP/2 connections, gateway
gRPC included, a GOAWAY, so the cohort empties once in-flight streams finish
rather than at the five-minute connection age (unit-tested, not rehearsed on
staging). This is a planned legacy
cache migration protocol, not a new crash-consistency or global serving grant.

## Bounds, pauses and failures

Each preparation attempt has its own fixed 20-minute deadline; polling a running
attempt never extends it. A feed proof that cannot finish in one attempt
resumes: a later `POST /_internal/migration/prepare` for the same source
process and the same destination `{url, incarnation}` after a failed attempt
that advanced continues from the feed position it confirmed. A failed attempt
that advanced nothing (for example, the destination lacks a post-pin write)
keeps returning its failure instead of looping. The feed pin stays registered
for the retry, bounded by the feed cap and the stale consumer window, without
holding up a drain. If the feed was trimmed below the pin of that unarmed
attempt, the retry pins again at the head: those writes were ordinary
asynchronous writes. Reset, a rebind and a different destination never inherit
proof, and only the feed proof through the head plus the destination identity
reports ready. This is unit-tested and has not been rehearsed on staging.
Verification uses batches of at
most 16 descriptors and existing 64 KiB hashing buffers. Destination verification
is serialized, but write acknowledgments group-commit: concurrent completions
queue on one gate, and a run that took its feed head after a write committed
proves that write, so waiters behind it return without another round trip. The
bridge loop still forces a full run every second to probe an idle destination.
Write acknowledgment waits at most five seconds. An unsuccessful
preparation disarms its bridge and leaves the controller unable to move routing.
Successful preparation cannot expire merely because the controller pauses: its
bridge stays active until the donor drains, retaining its feed pin with one
bounded background verification loop. The loop uses a weak runtime reference
and releases the pin on draining. Ordinary instances do not run this loop.
The source exports the bridge as `kura_migration_bridge_armed`,
`kura_migration_bridge_ready`, `kura_migration_bridge_last_proof_age_seconds`
and the counter `kura_migration_reproof_failures_total` (row "Storage
migration bridge" on `Tuist Kura / Details`). The proposed alert for a bridge
armed but not ready for 15 minutes is described in
`../helm/k8s-monitoring/alerts.md`.

Pausing source-node enrollment stops new storage moves, but cannot cancel a pod
or claim deletion already issued. Clearing the selection while the source has
not been demoted (no `kura.tuist.dev/lvm-rebuild`) aborts its handoff: the
controller calls `POST /_internal/migration/abort` with the source's current
incarnation and recorded target, then removes the write-target annotation, so
the source stops verifying every write on the destination. A demoted source
keeps its bridge. Finish observation of that operation before
making changes to its source. Never remove the write binding or blindly restore
routing after `lvm-rebuild`; an armed bridge may already be protecting a moved
endpoint. A destination failure can refuse writes on the old source. Preserve
both volumes and investigate rather than treating readiness or a timeout as a
handover receipt. A restarted source is prepared again from the beginning under its new
incarnation before anything moves; a restarted destination is re-proved through
the rebind below.

An armed source pays for replication and destination content verification before
acknowledging writes. The staging pause test deliberately kept routing on that
source: eight concurrent 4 MiB writes delivered only 16–21 MiB/s, with 2.10–3.12 s
p95, when every completion made its own destination round trip. Group commit
(2026-10-31) cuts sixteen concurrent completions to at most four round trips in
the unit test; the staging measurement has not been repeated. Ordinary unarmed
serving does not perform these checks. Keep this temporary
cost in the rollout budget, observe write latency during each handoff, and do not
pause a ready bridge indefinitely as a substitute for completing the move. An
unacceptable latency increase should stop selection of further nodes while the
already armed handoff is completed or recovered using its verified identities.

A failed **unarmed preparation** can be retried without restarting the writer:

1. Clear the selected node's `tuist.dev/kura-lvm-migrate` annotation. Retain its
   cordon and verify no deletion has been issued and the source pod has no
   `kura.tuist.dev/lvm-rebuild` annotation.
2. Correct the preparation failure and record the source's current
   `connection_incarnation` and exact target from its
   `kura.tuist.dev/lvm-write-target` annotation.
3. Through the same authenticated peer connection, send
   `POST /_internal/migration/reset` with the same `{incarnation, target}` JSON
   used for preparation. It serializes against acknowledgments and only clears
   a completed failed preparation, including its feed proof progress and feed
   pin. A running preparation, ready/armed bridge, wrong source process or wrong
   destination returns conflict. No keys or data are deleted. An already empty
   state is idempotent.
4. After a successful reset, remove only that source pod's write-target
   annotation using a resource-version-guarded update. Recheck identities,
   destination capacity and catch-up, then reselect the source node. This creates
   a new bounded preparation; polling the old attempt never extends its deadline.

A demoted, armed handoff has no reset or abort shortcut. Preserve the destination
and donor and complete or explicitly recover the handoff; clearing the bridge would reintroduce
the successful-PUT/missing-GET race.

### Accepting cache loss

Full caches no longer need this waiver. The earlier preparation walked every
retained record, and two full replicas that evict independently made it fail
with 409 on every attempt (production, Tuist eu-west, 2026-11-05: 79,648 and
then 104,000 records). The pin-based proof does not depend on retained records,
so those moves now prepare normally. The waiver remains an escape hatch, for
example for a runtime without the bridge. When the account owner accepts cache
misses, an operator can waive the proof for that one instance:

1. Clear the source node's selection and wait for the controller to abort the
   undemoted handoff, which removes the source's
   `kura.tuist.dev/lvm-write-target`. The waiver never applies to a source that
   is still bound to a destination.
2. `kubectl annotate kurainstance <name> kura.tuist.dev/lvm-accept-cache-loss=true`.
   The server's re-apply keeps this annotation.
3. Select the source node again.

The move then runs like a legacy storage move. One replica moves at a time. The
endpoint is handed off and old connections are retired. The moved replica is
rebuilt and backfills from its sibling. There is no write bridge, so a write
acknowledged by the donor during the move can be missing afterwards. Remove the
annotation once the instance has moved.

### Abort before demotion

`POST /_internal/migration/abort` (internal peer mTLS only) takes the same
`{incarnation, target}` body as prepare and reset and answers
`{"incarnation": "<source connection_incarnation>", "aborted": true}`. It
clears the migration for exactly that target whatever its state (running,
failed, ready or armed):

- the bridge is disarmed first, so acknowledgments already waiting on it
  complete as ordinary asynchronous writes instead of failing;
- it then serializes with acknowledgments through the same gate, discards the
  feed proof progress and releases the feed pin;
- a running preparation, the bridge loop and a re-proof notice the migration
  is gone and exit without writing state back; a later prepare pins the feed
  again at its head.

With nothing active it is idempotent (200). A wrong source incarnation or a
different target that owns the migration returns 409.

It is safe only while the source was never demoted (no
`kura.tuist.dev/lvm-rebuild` annotation): routing never moved through the
migration, and disarming returns the source to the ordinary asynchronous
replication it served with before preparation. The runtime cannot check that
precondition; the caller must. Abort is unit-tested and has not been rehearsed
on staging.

### Destination process restart

When the destination reports a new `connection_incarnation` at the same URL,
whether its pod restarted the process or was replaced under the same name, the controller sends
`POST /_internal/migration/rebind` with `{incarnation, target, replacement}`,
where `replacement` is the same URL with the new process incarnation. Only an
armed bridge accepts it; a repeated request for the current replacement is
idempotent. The source then:

- keeps the bridge armed, so writes still return success only after their
  records verify on the destination, now the new process;
- clears its proof and re-proves on the new process the feed range the old
  process confirmed (`(pin, confirmed]`), then the feed through its head,
  retrying until that succeeds or the source drains;
- reports `ready` again only after that re-proof completes.

The controller records the new incarnation and pod UID in the write-target
annotation only after the source accepts the rebind, and does not mark or retire the donor
until preparation reports ready again. A post-pin write the restarted process
lost keeps the bridge unready rather than moving routing past it. A restarted source
or a disarmed preparation is not rebound; a pod UID that changed without a new
process is an inconsistent observation and fails closed.

### Single-copy instances

A single-replica instance has no sibling to take its endpoint, so once its
source node is selected the controller runs a temporary second ordinal. The
declared spec keeps one replica; the pods, roles, disruption budget and storage
lifecycle count two while the migration runs.

1. The StatefulSet scales to two. Ordinal 1 lands on the declared storage on a
   prepared node and is recorded as the standby by
   `kura.tuist.dev/lvm-migration-standby` on its claim.
2. Once the standby has completed initial backfill, ordinal 0 hands its
   endpoint to it through the ordinary handoff above and is rebuilt.
3. Once the rebuilt ordinal 0 has completed initial backfill, the standby hands
   the endpoint back the same way, including the write bridge on thin storage.
4. The standby claim is released and the StatefulSet scales back to one.

A retained claim on other storage at ordinal 1, left by an earlier scale-down,
is never adopted; the migration holds until it is removed. Clearing the source
selection after step 1 pauses the move with the standby still running; it is
released only after ordinal 0 has moved. A single-host region has no landing
node and still needs another host.

## Qualification

Keep equal runtime resources and storage sizes in layout comparisons. A
successful handoff test is not a raw-I/O no-regression result. The staging probe
has no application retry loop; Go's transport may retry an idempotent request on
a stale connection. It journals hashes for every successful write, then verifies
the full journal with its expected count against the Service and each replica.
Also verify the pre-seeded corpus, stable PVC identity during template restart,
physical allocation, reserves and unrelated workload identities. Package/runtime
changes require the Linux test gate and another staging qualification before
production enrollment.
