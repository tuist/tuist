# Runners Controller

Reconciles `RunnerPool` Pods/per-Pod SAs and desired replicas. Run `go test ./...` here; keep API changes aligned with [chart CRDs](../helm/tuist/crds/).

The Linux cache agent gives XFS up to 100 ms after each pressure eviction to
report reclaimed space before admission removes another master. The wait is
cancellable and leaves the reserve intact. See
[`runner-cache/AGENTS.md`](../runner-cache/AGENTS.md).

## Lifecycle and capacity

- **`RunnerPoolReconciler`** — converges Pods + SAs to match
  `spec.replicas`. Idle Pods (those without the
  `tuist.dev/runner-pool-owner` label) are the only ones eligible for
  scale-down deletion; runners mid-job are never killed. Delete an idle
  runner only through `reapRunner`: its resourceVersion precondition refuses
  the delete when the server labelled the Pod for a job first, and the server
  hands the job back when its label lands on a Pod already going
  (`patch_pod_labels/4`). It also owns
  a `tuist.dev/runner-pool-drain` finalizer: deleting or renaming a
  RunnerPool (e.g. a helm pool-topology change) would otherwise let
  GC cascade-delete the owned Pods — busy ones included — so the
  finalizer holds the CR Terminating, reaps only idle Pods, and waits
  for mid-job Pods to finish their single-shot job before releasing.
  When it reaps a terminal Pod it logs the `runner` container's
  `exitCode`/`reason` first — the durable, image-independent post-mortem
  fingerprint for a runner that "lost communication" (0 = clean,
  137+OOMKilled = host OOM, 137+Error = guest OOM / in-VM kill, signal
  15 = SIGTERM, other = crash), captured before the Pod is gone.
  A rack Mac mini whose power chain or site is over budget carries the
  `tuist.dev/power-budget` NoSchedule taint (set by the CAPI provider's
  RackSite controller, "Power-aware admission" in its AGENTS.md). Such a
  Node counts as no capacity (`nodeFilterReason`: `power_budget`), and its
  idle Pods are retired like a cordoned Node's
  (`reapIdlePodsOnCordonedNodes`), so only the jobs already running there
  keep drawing.
  A Node NotReady for two minutes (`nodeUnreachableRetireAfter`), such as
  every mini of a rack site that went dark, has its idle Pods retired the
  same way. It is already no capacity (`not_ready`), but its warm Pods would
  otherwise count toward `spec.replicas` until taint-based eviction about
  five minutes in, and the autoscaler would create no replacements at the
  sites still up. Pods that claimed a job are left alone.

  `spec.site` pins a pool to one rack site within its fleet (nodeSelector
  `node.cluster.x-k8s.io/rack-site`, also applied to the Node set the
  reservation, preemption and shape caps reason about, `fleetNodeSelector`).
  A rack fleet spans every site whose runners are on
  (`infra/rack-nodes/AGENTS.md`, "Several sites"); empty `site` places the
  pool anywhere in it, exactly as before the field existed.

- **`AutoscalerReconciler`** — on a 5-second cadence, calls the
  server's `/api/internal/runners/desired_replicas` endpoint and
  patches `RunnerPool.spec.replicas`. The per-pool policy math lives in
  `internal/scaling/desired.go`; tuning knobs (`minWarmPoolFloor`,
  `maxLearnedWarmPoolFloor`, `maxReplicas`, `scaleDownCooldownSeconds`,
  `holdRecentPeak`) live in the `RunnerPool` spec, so a tuning change is
  helm-only.

  A RunnerPool write wakes it between polls only when the spec changes, not
  for status or annotations, so every path for an enabled pool must requeue.

  It runs `autoscalerWorkers` pools at once. Its work is cross-pool reads
  and per-pool writes from deterministic plans, so it does not need the
  RunnerPool reconciler's single worker. Keep each pool's tick near
  5 seconds (average reconcile time times the pool count, divided by the
  workers), and raise the manager's CPU limit with the workers: a throttled
  manager stretches every reconcile instead. Read every Pod in the cluster
  only through `clusterPods`, which runs one uncached read at a time for all
  workers: twelve workers each holding the cluster's Pods OOM-killed the
  manager. Sandbox grants, which expire after 15 seconds, are not renewed
  from the workqueue: `renewSandboxGrants`, a leader-only loop, computes each
  fleet's allocation from fresh signals and reads every poll interval and
  publishes it from the fleet's first pool, so a busy queue cannot age them.
  Linux and macOS publication each have their own lock, shared only with
  host reservations on that OS. The reporting pool's requeues still carry
  `sandboxReporterPriority`, as when its reconcile renewed the grants, so CI
  scaling is unchanged; every requeue sets its priority, because the queue
  keeps an item's last one. A new macOS sandbox reservation queues the
  darwin pools with runners on its host at the same priority
  (`reservationHandler`), since the sandbox waits for one of them to retire
  an idle runner.

  The server also learns a floor per pool (`learned_warm_floor`,
  `Tuist.Runners.LearnedWarmFloors`): the burst its jobs arrive in, while
  the pool has had a job in the last day. While the pool is in use (work now
  or a job in the last hour) it keeps that many runners idle above load,
  capped by `maxLearnedWarmPoolFloor` (0, the default, turns it off); a quiet
  pool keeps one (`LearnedSpare`), so one fan-out does not hold its burst's
  seats for a day. `minLearnedWarmPoolFloor` raises the in-use spare for a
  pool where one account's fan-outs exceed the pool-wide 90th percentile
  burst. The allocator funds it in the floor tier alongside
  `minWarmPoolFloor`. Set the cap to what an idle pool may cost; the
  learned value follows demand, so floors need no hand-tuning when demand
  moves between pools. `tuist_runners_autoscaler_learned_warm_floor_replicas`
  and `..._learned_warm_spare_replicas` show the learned value and what the
  cap leaves of it.

  `holdRecentPeak` (default true) keeps a pool sized to the server's
  hourly p95 of concurrent runners after load falls. A pool whose jobs
  arrive in one-off bursts (the `ber1` smoke pool, dispatched by hand)
  sets it false, so after a burst it sizes to load plus
  `minWarmPoolFloor` instead of holding the burst's runners for an
  hour. Explicit `runnersFleet.pools` / `runnersFleetLinux.pools`
  entries render it when their `autoscaling` block sets it.

  The autoscaler also stamps `status.lastDemandAt` when the pool has real
  work (`Signals.Load() > 0`), at most every ten minutes, with a status merge
  patch. tart-kubelet ranks the images a host keeps within its golden budget by
  it (`infra/tart-kubelet/AGENTS.md`).

  **Fleet-capacity awareness.** Both Linux shape pools and macOS Xcode
  pools share a capacity budget across siblings, so their warm capacity
  competes. The reconciler runs the per-pool target through
  `internal/scaling/allocate.go`'s `AllocateCompute`, a three-tier priority
  allocation over the pools sharing `(OS, FleetSelector)`:
  (1) real load (`occupied + queued`, plus one withheld contender),
  (2) baselines and learned warm spare, then (3) the speculative
  95th-percentile buffer above that. `occupied` is the distinct union of
  live claims and open runner sessions, so post-job cache and teardown
  work keeps its host funded after the GitHub completion webhook releases
  the claim. Only
  tier 1 (real load) is inviolable — granted in full even past capacity,
  with the excess going Pending (the "add a host" signal). Tiers 2+3 are
  idle warm capacity and yield under contention — headroom first, then
  floor — to admit another pool's real queued work. So when a starved
  pool has queued jobs that don't fit, an idle pool's warm Pods are
  reaped (its desired drops *below* its floor) to free capacity, rather
  than leaving the queued jobs Pending while idle Pods hold reservations.
  The tradeoff: under sustained load on one pool, other pools' warm
  fleets shrink toward their real load, so a returning spike pays
  cold-start — a job queued now beats a warm Pod for a job that might
  arrive, and the scale-down cooldown damps the reap.

  - Keep byte allocation and `capByShape` warm priorities aligned: baseline, learned baseline, active burst, recently used quiet burst, then idle burst. A baseline is the explicit `minWarmPoolFloor`, or one above load for pools in use, bounded by target. The learned baseline is one above load for every pool with a learned floor (a job in the last day), so on a full rack each such pool keeps its first warm runner before any pool's further ones; prefer it to a fixed `minWarmPoolFloor` for a pool that runs jobs every few hours. All warm stock yields to real load.
  - Fund each warm tier whole in `cold_jobs` (the pool's jobs of the last two weeks that arrived within 30 s of another, which one warm runner does not cover), `hours_with_jobs`, `status.lastDemandAt`, then name order. Concentrating bursts deliberately favors the pools whose fan-outs a floor serves over equal warm shares. Withheld-only queues retain one tier-1 contender but do not earn active burst priority or recent-use status on that basis alone.
  - Split only speculative p95 headroom proportionally to cost; grant whole Pods left by rounding to the largest targets, then by name (`grantRemainder`). Do not raise learned caps to hide an unfunded warm budget.

  **Borrowing large-shape hosts** (`spec.borrowLargeShapeHosts`). A Linux
  pool without `largeShapeHosts` whose Pods the scheduler has refused for
  `largeSparePreemptionWait` may take the fleet reservation on a large-shape
  host that clears at once, after any of its own hosts that do
  (`pickReservationTarget`). `lendableLargeShapeHosts` allows a host only
  while another idle warm large-shape runner stays on the large-shape hosts
  beyond the large pools' queued jobs; unknown demand lends nothing. The
  reservation retires the idle runner and labels the host
  `tuist.dev/large-shape-lent-to=<pool>`, which the borrower's required node
  affinity accepts; release drops the label. Running large-shape jobs are
  never waited out.

  **Cross-pool preemption** (`controllers/preemption.go`). The cooldown
  damps a pool's own oscillation, but it must not hold idle runners
  while a sibling's queued jobs cannot be placed. When a pool is inside
  its cooldown and the allocator has already lowered it, the autoscaler
  checks its fleet for starved siblings and retires this pool's share of
  idle runners at once instead of deferring:

  - *Starved* means the sibling has Pods the scheduler refused with
    `Insufficient …`, one of them for at least `preemptionWait` (5s),
    backed by dispatchable `queued` jobs its own idle bound Pods cannot
    absorb: `min(rejected, queued - idleBound)`. The wait is the pool's,
    not each Pod's: a Pod added for a growing burst counts as soon as it
    is refused. A refusal queues the pool's fleet siblings for the moment
    the wait ends (`refusedPodHandler`), so they give runners up together
    instead of each on its own poll. `withheld` work (accounts at
    their concurrency limit) never preempts. Entitlement is not checked
    here: a job is only queued on a rack pool when dispatch routed it
    there (`runner_site` accounts, or the pool's own dispatch label), and
    a rack pool spans every site whose runners are on, so its queue is
    served by whichever site has room.
  - Account image builders (`controllers/image_builds.go`, enabled by
    `TUIST_IMAGE_BUILDS_NAMESPACE`, a comma-separated list: conversions and
    Dockerfile builds run in separate namespaces) are Kata Pods the server
    pins to a Linux fleet. Bound ones leave the fleet budget like a sandbox daemon's
    carve-out; one refused for capacity for `preemptionWait` also leaves it
    and joins the planner as a starved pool (`account-image-builds`) with
    no seats to give. Builders never preempt anything themselves, so a
    customer job is never evicted: only idle warm runners yield.
  - Demand is counted in the allocator's per-Pod cost, minus seats
    already on their way back, so consecutive ticks do not over-preempt
    while a Tart VM tears down. A pool returns the seats it holds above
    its `spec.replicas`, counting Pods deleted within `preemptionSettle`
    that are still on their node. A Pod that finished its job is not
    counted: its pool is already replacing it, and the replacement takes
    the seat.
  - Victims are pools above their allocation that are not starved
    themselves. They give up Pods one per pool per round in name order,
    so every pool's reconcile computes the same split. The cut is taken
    from the smaller of `spec.replicas` and the Pods that exist, so a
    pool still recreating Pods retires every runner it marked. A victim
    never drops below its allocation, so `minWarmPoolFloor` yields exactly as
    the allocator already decides: floors are funded only after every
    pool's real load, so a queued job outranks a sibling's warm floor.
  - A Linux pool with `spec.largeShapeHosts` (the 16 vCPU shapes) gives
    runners up only to a pool refused for `largeSparePreemptionWait` (1m),
    counted as `rejectedLong`: its runner needs nearly a whole host to come
    back, which on a full fleet takes a reservation, while a smaller runner
    boots again in seconds. Every other pool yields after `preemptionWait`.
  - No trading back: a pool that gave runners up records the pools it gave
    them for on itself (`tuist.dev/preempted-for-pools`, a JSON map of pool
    to time), and for `preemptionTradeBack` (10m) it serves only the demand
    of other starved pools, never theirs. On 2026-12-11 2×8 and 4×16 took
    each other's runners in alternating bursts, each retired runner booting
    cold on the other side.
  - Only warm idle runners (`isIdle` + `isWarmCapacity`, the same
    signals the node-drain reap uses) that have been warm for at least
    `preemptionGrace` (2m) are eligible, oldest first, except that runners
    on hosts already holding a starved pool's golden image
    (`tuist.dev/golden-<hash>`) go before all others: the starved Pod takes
    whichever seat frees, and on those hosts its job clones the image
    instead of pulling it. A runner still
    booting, just warm and about to claim, running a job, or on a stale
    template is never chosen, nor on Linux one on a host no starved pool
    may use (`poolMayUseNode`, `keepPreemptionOnStarvedPoolsHosts`):
    retiring a 16 vCPU warm runner on a large-shape host frees nothing for
    an 8 vCPU pool, and the runner boots again at once. Unbound idle Pods within the victim's
    surplus go too, since they would race the starved Pods for the
    freed seats.
  - The autoscaler annotates the chosen Pods (`tuist.dev/preempted-for`,
    `tuist.dev/preempted-at`), lowers `spec.replicas`, and stamps
    `lastScaleDownAt`. The RunnerPool reconciler's scale-down retires
    marked Pods first, emits `RunnerPodPreemptedForSiblingDemand` on
    each, and counts them in
    `tuist_runners_pool_preempted_pods_total{fleet_selector,pool}`
    (runners dashboard, "Idle runners preempted for a starved sibling
    pool"). A mark older than `preemptionSettle` is ignored.
  - A marked Linux runner, like one a reservation clears, is deleted with
    grace period 0 (`retireIdleRunnerForSeat`): the scheduler counts a
    deleting Pod until Kata has torn its VM down, about 14 s, and the
    starved Pod binds only after that. macOS runners keep the graceful delete.

  A runner image candidate pool (`tuist.dev/runner-image-candidate=true`, the
  chart's `…-candidate` pools) scales like any pool, but it never counts as
  starved for preemption, and a macOS one takes no host reservation, so it
  never evicts or holds seats its line's runners need. Its customers' jobs
  also run on the line's own warm runners (the server's
  `Catalog.claimable_fleet_names/1`), so a cold candidate never makes them
  wait. On 2026-12-03 its preemption and reservations cut its line from
  about 20 warm runners to 1. A Linux candidate does reserve a host: the
  server asks it only for the line probe's pinned jobs, which no other pool
  can run, and nothing while a customer job waits on the line, so without a
  reservation the probe waits for a free host on a full fleet (45 minutes
  on 2026-12-16, failing the line).

  Bytes are fleet-wide, like the allocator's budget, so on its own the
  plan can free two small seats on different hosts for a guest that needs
  one whole host. On macOS, when every starved pool's shape seats at most
  once per host, preemption empties whole hosts instead
  (`controllers/preemption_whole_host.go`): one host per starved Pod whose
  every occupant is a preemptible idle runner of a pool with surplus (no
  job, sandbox execution, seat in flight or starved pool's Pod), a host a
  sibling already started emptying first, then golden-image hosts, fewest
  runners, name. It also stops half-host retirements from using up the
  surplus the fast reservation needs. When no host qualifies, the node
  reservation (below) waits out the jobs instead.

  The allocator uses memory bytes on both platforms and CPU millicores on Linux:

  - Linux: budget = sum of allocatable memory across nodes labeled
    `node.cluster.x-k8s.io/pool=<FleetSelector>` (scaled by
    `MemReserveFraction`, default 0.9); cost =
    `spec.podMemoryMB` plus the selected RuntimeClass's live
    `overhead.podFixed.memory`. Reading the RuntimeClass keeps the
    allocator aligned with Kubernetes admission and scheduling when
    Kata's virtual-machine overhead changes. If the RuntimeClass
    cannot be read, the autoscaler leaves replicas unchanged rather
    than scaling with an incomplete cost. Pool-list and sibling-signal
    failures still use the independent per-pool target so a transient
    read failure cannot freeze scale-up for queued work. Apply the same priority tiers to allocatable CPU less daemon CPU, including RuntimeClass CPU overhead in each Pod's cost, then bound the memory targets by those CPU grants. Independent shape caps do not account for different shapes sharing the same CPUs. Real load stays funded in both dimensions; warm stock yields when either is full. Count pending daemon shrinks at their larger allocated/applied CPU until the kubelet releases it.

    Queued CI and sandbox work have equal admission priority with zero additional
    warm sandbox memory. The fleet's first enabled pool publishes short-lived
    per-node grants; CI reservations revoke before tainting, and unknown fleet
    demand disables sandbox
    preemption. Queued CI alone does not revoke sandbox grants or block retiring
    idle, unclaimed warm runners for sandbox growth. Keep the server/controller
    protocol and its ordering guarantees aligned with [`fleet-sharing.md`](../sandboxd/fleet-sharing.md).

    Sandbox daemons (`infra/sandboxd`, namespace from
    `TUIST_SANDBOXES_NAMESPACE`, an env var so a controller release that
    predates it ignores the chart setting it) share these nodes. Their
    memory is subtracted from the budget after the reserve fraction: the
    largest of each daemon Pod's request, what the kubelet allocated and
    the container resources it still reports as applied,
    which is what the scheduler counts. The Tuist server resizes those Pods
    in place, growing a node's carve-out when sandboxes need more than the
    floor and shrinking it back once they pause, so warm pools shrink while
    a carve-out is grown and refill when it shrinks. When the kubelet defers
    a growth (`PodResizePending`, reason `Deferred`) for lack of room, the
    autoscaler retires idle warm runners on that node ahead of the cooldown
    (`controllers/sandboxes.go`): the same eligibility as cross-pool
    preemption, oldest warm first until their memory covers what the growth
    waits for less what runners already leaving the node free, planned
    deterministically so each pool's reconcile marks only its own runners
    (`tuist.dev/preempted-for: sandboxes`, event
    `RunnerPodPreemptedForSandboxes`). Runners executing a job are never
    chosen; the growth then waits for them to finish. A Linux pool with
    `autoscaling.protectFloorFromSandboxes` keeps its `minWarmPoolFloor`
    longest-standing idle runners out of both the retirement and the grant's
    reclaimable CPU and memory (`sandboxProtectedRunners`), so a shape that
    fills a host (16 vCPU on 15 dedicated cores) keeps that many hosts whole.
    For each floor seat no idle runner holds yet, the sandbox reporter marks
    a host to avoid (`controllers/sandbox_floor_hosts.go`): the one with the
    least sandbox CPU that could seat the shape, annotated
    `tuist.dev/sandbox-avoid-for=<pool>`. Its grants carry `avoid`, so the
    server places new sessions and remote execution VMs there only when no
    other host can, and remote execution's warm slots go there last. Nothing
    is revoked or refused, so the host empties as its sessions end while the
    rest of the fleet has room. The host is also tainted
    `tuist.dev/floor-for=<pool>:NoSchedule`, which only that pool's runners
    tolerate, and the pool's reconciler retires other pools' idle runners
    there (`retireIdlePodsOnFloorHosts`), so small shapes stop packing onto
    it while its jobs finish. Queued jobs come first: once the jobs no idle
    runner of their pool takes have needed more CPU than the other hosts have
    free (idle unprotected runners count as free) for 30 s, hosts lose the
    taint, held ones first, then the last picked, but keep the mark, so the
    floor returns to the same host; the taint comes back after the queue has
    fit elsewhere for 2 minutes. `autoscaling.dedicatedHosts` exempts a
    pool's first floor hosts from that, as many as it less the hosts the
    pool's runners hold, busy or idle, so the pool keeps that many hosts
    through a surge of small jobs and yields the rest. Hosts with a remote
    execution worker are picked after the others and never exempt. Pools
    with `spec.largeShapeHosts` never use a host labelled
    `tuist.dev/remote-execution-host=true`: their Pods require the label
    absent, and their floors, reservations and shape caps skip it, since a
    30-CPU runner takes the CPU the worker grows its VMs into. A host
    marked for another floor is picked last, so the 16 vCPU floors do not
    trade half-emptied hosts. While the fleet has large-shape hosts, a
    `spec.largeShapeHosts` pool's floor seats and its warm spares'
    reservations stay on them (`warmMayUseNode`); floor seats beyond the
    group go unprotected instead of keeping small runners and sandboxes off
    a shared host. Pools are filled in name order, so with more floor seats
    than labelled hosts the first pool takes them. Queued jobs still reserve
    any host `poolMayUseNode` allows. Hosts an operator labels
    `tuist.dev/large-shape-host=true` are fixed whole hosts for pools with
    `spec.largeShapeHosts` (both 16 vCPU shapes): those pools prefer them,
    every other Linux pool's Pods require the label absent (a label, not a
    taint, so the host DaemonSets stay), shape caps and reservations count
    them only for those pools, each other pool retires its own idle runners
    left there (`retireOwnIdlePodsOnLargeShapeHosts`), the agent sandboxd
    grant is reclaimed there as under maintenance, and a floor picks them
    first. Keep remote execution hosts unlabelled. A pool with
    `spec.pairOnHost` (8vcpu-32gb, half a RISE-L) labels its Pods
    `tuist.dev/pair-shape=<cpu>m-<memory>Mi` and prefers hosts holding a Pod
    with the same value; every other Linux pool prefers hosts without one and
    packs only with unlabelled runners, so the second Pod finds its half free.
    The value names the shape, not the pool, so a rollout's `-candidate` pool
    pairs with its line's. All preferred, never required. The host's
    DaemonSets tolerate the taint. Annotation and taint stay 10 minutes after
    the host was last picked, while it could still seat the floor
    (`steadySandboxFloorHosts`): a floor counts as seated once its runner
    binds, often elsewhere, and needs the host again when that runner claims
    a job. The holds live in the controller's memory, so a restart drops
    them. A node annotated
    `tuist.dev/sandbox-maintenance=true` has its agent sandboxd grant
    reclaimed, never the remote execution worker's, and is not cordoned, so
    CI and remote execution keep it. The sandbox encryption rollout
    (`controllers/sandbox_encryption.go`, chart
    `sandboxes.encryptedData.rollout`, off by default) sets it on one node
    at a time, waits for the server's strict drain check
    (`Sandboxes.encryption_drain/1`: errored rows, snapshots and the node's
    own report all block; the server deletes errored rows without an archive
    after 30 minutes on a reclaimed node), labels the node, restarts only that node's
    sandboxd and template Pods and verifies the node before it moves on. It
    keeps its phase in `tuist.dev/sandbox-encryption-phase`; `failed` stops
    the whole rollout and leaves the node in maintenance for a person.
    With `--sandbox-encryption-rollout-macos-label` it also converts the
    macOS sandbox hosts (`sandboxes.macos.encryptedStore.rollout`): their
    grant denies while in maintenance, and a drained host is labelled, its
    warm sandbox Pods deleted, and it converts in place without a cordon or a
    restart, done once it advertises `tuist.dev/macos-sandbox-store-encrypted`.
    Each platform keeps another healthy sandbox host while one converts.
    While that node's daemon is away (restarted by the rollout, or replaced
    by a DaemonSet rollout during the drain) it is cordoned, marked
    `tuist.dev/sandbox-encryption-cordoned`: in maintenance the daemon holds
    only its floor and an unbound Pod counts for nothing, so on 2026-12-04 a
    queued 16-vCPU runner took rdtw5's last CPU and its replacement sandboxd
    (which never preempts CI) sat Pending. DaemonSet Pods tolerate the
    cordon; it is lifted once the daemon is Ready in the drain, or once the
    node is done or failed, and never when someone else set it.
    Retired runners are
    remembered per node for `preemptionSettle`, because a retired Pod can
    leave the API before the kubelet applies the growth, and the next tick
    would otherwise retire another runner for it. While a growth waits, and
    for 30 s after the last one went through, the fleet's sandbox reporter
    taints the node `tuist.dev/sandbox-growth=true:PreferNoSchedule`, so
    pools refill retired runners on other nodes while any has room. The
    `tuist.dev/sandbox-growth-since` annotation records when the taint went
    on; the PodResizePending condition cannot, since the kubelet resets its
    transition time whenever the deferral's message changes. A runner bound
    to the node after that took the memory the growth waits for, so it is
    retired once unclaimed for 10 s (`arrivalGrace`) instead of after
    `preemptionGrace`, and a remembered runner that already left stops
    counting as freeing once a runner bound after its retirement took its
    memory. Daemon Pods are read
    through the uncached `APIReader`, since the manager caches only the
    runners namespace. A failed read propagates to the existing autoscaler
    fallback and prevents sandbox preemption or new host reservation.
    A Linux daemon's deferred CPU growth (the server grows its request into
    `cpu_reclaimable_milli`, the CPU idle warm runners hold) retires idle
    runners the same way, until their CPU, Pod-level budget and overhead
    included, covers it. The grant counts the daemon at the CPU the kubelet
    allocated, so a deferred growth does not hide `cpu_free_milli`, and keeps a
    terminating runner's CPU in `cpu_reclaimable_milli` until it is gone, or the
    server lowers the growth and a replacement runner takes the CPU.
    Per-node shape caps and reservation calculations subtract the same
    allocation plus the daemon's CPU request, including pending shrinks and
    terminating daemons. Never write the adjusted allocatable back to a Node.
    Queued load, and a pool's protected floor, may exceed those caps, up to
    the seats the hosts would have without sandboxes (`emptyFleetSeats`,
    `PoolDemand.LoadSeats`): a queued job or floor runner then has a Pending
    Pod, which starts a host reservation and shows its wait, instead of no
    Pod at all.
    Remote execution workers on shared hosts (`tuist.dev/remote-execution-daemon`
    Pods in the same namespace) are a second daemon per node: they are
    subtracted the same way, and their grants and revocations are published as
    `<node>.remote-execution`, the name they connect to the server with.
    With `TUIST_REMOTE_EXECUTION_FLOOR_SLOTS` above 0 they are also a pool of
    the compute allocator (`controllers/execution_allocation.go`): their held
    slots are its load and come back into the budget, its fleet-wide floor
    ranks first among warm stock, and each worker's share of the funded floor
    goes out as `warm_bytes` in its grant. The server's learned floor
    (`remote_execution_floor_slots`) raises that floor while accounts run
    builds, up to `TUIST_REMOTE_EXECUTION_MAX_LEARNED_FLOOR_SLOTS`. See
    [remote execution](../sandbox-image/remote-execution.md), shared hosts.
    See [sharing policy](../sandboxd/fleet-sharing.md) for the proposed
    coordination between CI demand and sandbox growth.
  - macOS: budget = sum of allocatable memory across nodes labeled
    `tuist.dev/fleet=<FleetSelector>` + `kubernetes.io/os=darwin`,
    unscaled; cost = `spec.podMemoryMB` (no RuntimeClass — the guest is
    a Tart VM, not a sandboxed container), but at least one VM slot's
    share of a host (allocatable memory over its `tuist.dev/macos-vm`
    slots, the fleet's smallest share). A host seats two VMs whatever
    their size, so an 8 GiB warm sandbox VM costs as much as the 24 GiB
    CI runner whose seat it holds and yields like it. The quotient is the
    fleet's guest-slot budget, which the allocator apportions across
    competing Xcode pools.

    No reserve fraction here, unlike Linux: `hostMemoryMB` is a number
    the operator picks for tart-kubelet to advertise, already net of
    what Apple's Virtualization.framework holds back, and macOS runs no
    memory-requesting DaemonSets on these Nodes. Scaling it again would
    double-count that reserve and strand a whole guest slot.

    **Slots are not hosts.** One `tuist.dev/fleet` value can span
    several MachineDeployments — that is how a mixed-SKU fleet is
    expressed — so an M2-L advertising 14336 MB contributes one slot
    while an M4-XL advertising 28672 MB contributes two. This is the
    same division kube-scheduler performs when it places the Pod, which
    is the point: the allocator agrees with the scheduler by
    construction rather than via a second number kept in sync by hand.
    Apple's SLA caps any single host at 2 guests and Tart enforces it.

    **Shape placement caps.** The byte budget above answers "how much
    fleet is there", which over-counts as soon as a shape does not fit
    every host. A 12 vCPU / 28 GB guest fits only an M4-XL, yet a fleet
    advertising 157696 MB divides to five such slots when two are real,
    because the sum pools memory from M2-L hosts that cannot seat one at
    all. It also cannot see CPU, which binds a guest whose memory-per-
    vCPU is richer than its host's. So the autoscaler additionally
    computes, per shape, the sum over Ready nodes of each node's OWN
    `min(cpu, memory)` quotient, and `AllocateCompute` caps every pool
    sharing that shape at it.

    This has to be a shared cap rather than `maxReplicas`, because a
    macOS shape renders one pool per Xcode version: five pools each
    capped at the two M4-XL hosts compose to ten. Inside the cap, seats
    follow the byte allocator's baseline and burst priorities. Load and
    headroom remain one Pod per pool per round in name order.

    Both platforms. It was darwin-only until 2026-09-02, on the grounds
    that kata pins memory and oversubscribes CPU so the byte budget was
    already exact on a homogeneous Linux fleet. Neither half held.
    `podtemplate` sets the runner container's CPU request equal to its
    limit equal to the shape, so kube-scheduler bin-packs on the full
    vCPU and a 16 vCPU Pod costing 16.25 with kata's overhead seats
    exactly once on a 31-vCPU RISE-L, where the byte budget reads three.
    And a fleet-wide byte sum cannot see per-node packing at all: six
    `4vcpu-16gb` Pods fill 111 of a box's 117 GiB, so the leftovers add
    up to budget that seats nothing. On 2026-09-02 the autoscaler
    targeted 67 of that shape where 24 fit, and the excess held the
    provisioning ceiling against every sibling.

    The seat divisor is the *placement* shape (`placementShapeOf`): the
    Pod's own request plus the RuntimeClass `podFixed` overhead the
    scheduler charges at admission. `perPodCost` reads the same overhead
    through the same helper, so the byte budget and the seat cap can
    never disagree about what one Pod costs. Deriving the cap from live
    node allocatable is also why no per-shape `maxReplicas` belongs in
    values: that would be a second copy of this arithmetic, stale the
    moment a box is added, lost, or re-SKU'd.

    **Node reservation.** Runs on BOTH fleets. A shape needing more of a
    host than any single smaller Pod does cannot accumulate the room on
    its own. kube-scheduler does not hold its queue on an unschedulable
    Pod, so each slot that frees is taken by the next smaller Pod that
    fits, and the large Pod waits for a coincidence that a steady
    trickle of small jobs prevents. The cross-pool reclaim does not help
    either: it reclaims speculative warm capacity, and the Pod winning
    the race is backed by real queued work, the one tier that never
    yields.

    On darwin the unit is guest slots: a 12 vCPU Pod needs both of an
    M4-XL's. On linux it is memory: a 64 GiB shape costs 66.5 GiB (the
    shape plus the kata RuntimeClass's 2.5 GiB podFixed), over half of
    a production RISE-L, so it needs a contiguous block that 8 and
    16 GiB Pods keep carving up.
    The linux drain is progressive rather than all-or-nothing — the
    taint stops new Pods landing, running jobs finish and free their
    memory, and the starved Pod is placed the moment its shape fits
    rather than when the host is empty.

    A reservation is never taken on a fleet with fewer than two healthy
    hosts (`healthyNodes`). The taint is NoSchedule for every pool but
    the reserving one, so on a single-host fleet it would stop dispatch
    outright until it cleared. The granularity guard below does not
    cover that case on linux — a 64 GiB shape is genuinely coarse even
    on a lone host, so it passes — and the linux fleet is small enough
    for one host to be a real configuration.

    `fleetNodeSelector` addresses each platform's hosts by the labels
    that platform's Pods select on (`tuist.dev/fleet` on darwin,
    `node.cluster.x-k8s.io/pool` on linux, both paired with
    `kubernetes.io/os`), so the reservation and the scheduler always
    agree on which hosts a fleet has.

    A reservation is only taken for a shape that is LARGE relative to
    the fleet: this shape must get fewer seats on the candidate host
    than the fleet's most granular shape does. That is exactly the case
    where the seats it needs are the ones smaller Pods keep taking. On a
    homogeneous fleet whose hosts hold one guest (the macOS side of
    staging, canary) the test never passes, so the mechanism is inert
    there — nothing can accumulate when the shape already fits a single
    seat, and reserving a one-host fleet would take every pool out of
    service until it cleared. Waiting is correct there, and the
    allocator's cross-pool reclaim already arranges it.

    Before the ordinary reservation graces, a five-second sustained `Insufficient` rejection may reserve a host only when fresh dispatchable demand exceeds bound idle runners and its idle victims are warm, nonstale and past their grace. On macOS they must also be surplus to their pools' replica allocations. On Linux, allocated warm runners may yield when fresh victim-pool signals show that warm, unmarked, current-template runners on other hosts cover its queued jobs and withheld contender. Confirm fit with uncached Pods across namespaces, including native sandbox VM slots; never accelerate a reservation that must wait for a running job or count a deleting runner's seat twice. Keep the slower paths and the one-host reservation limit.

    When a qualifying Pod has sat unscheduled past `reservationGrace`
    (2m), or past `idleHostReservationGrace` (30s) when the best
    candidate clears at once (draining it waits on no job): it holds only
    idle runners and no seat in flight, or, on Linux, the starved Pod's
    request plus RuntimeClass overhead fits beside the host's jobs, seats in
    flight and non-runner Pods once its idle runners are retired. Pods
    outside the runners namespace are not counted except sandbox daemons,
    whose allocation is read separately and cannot be drained by retiring
    runners. Choosing and releasing the host counts each daemon at its chart
    floor (`MEMORY_FLOOR_GIB`, `CPU_FLOOR_MILLI`; `nodeAfterSandboxReclaim`),
    because a reserved host's grant has the server pause its idle sandboxes
    and shrink the daemons; ties go to the host whose sandboxes hold the least
    above it. "Clears at once" still counts them as they are, so a warm spare
    never takes such a host and a queued job waits the full grace. Counted as
    they are, no host qualified while every host ran a sandbox (2026-12-03:
    the 16vcpu-64gb pool took no reservation for nearly two hours). The RunnerPool reconciler
    then taints one eligible host
    `tuist.dev/reserved-for=<pool>:NoSchedule`, preferring a host that
    clears at once, then one with no agent sandbox above its floor (those
    are in a turn the reservation does not wait out; 2026-12-10 reserved
    six such hosts in a row and seated nothing), then the fewest running
    jobs and, among those, one
    already holding the pool's golden image, then one the signals'
    `preferred_nodes` name as holding the queued jobs' cache volumes, so
    the job behind the reservation attaches them warm. Every runner Pod
    tolerates that key at its OWN pool's value, so the host stops
    admitting everyone else while its seats accumulate. Running jobs are
    waited out, never evicted; only idle runner Pods of other pools are
    retired (never the cache-volume agent DaemonSet that shares the
    namespace), and only once their seat is no longer in flight
    (`seatInFlight`). A Pod that bound within `seatGrace` (2m) is the
    seat some other reservation just produced, and dispatch has not yet
    reached it. A macOS Pod is in flight while it is bound and Pending,
    up to `macOSProvisioningGrace` (20m), because tart-kubelet may be
    pulling the image for minutes before the VM exists, and for
    `macOSClaimGrace` (3m) after its VM starts, so the guest's first
    dispatch poll can claim the job it was created for. Candidate
    ranking counts those seats as occupants to wait out. The
    taint is removed when the pool has placed all its Pods, when the
    host has no room for another of the pool's Pods even once every
    other pool's Pod is gone (`reservedHostSeated`; the same reconcile
    then reserves the next host, so a pool short several Pods of a
    one-per-host shape gets them one host at a time instead of one per
    timeout), or after
    `reservationTimeout` (15m). A fleet holds one host
    (`maxFleetReservations`; the count is taken over the pool's own
    fleet nodes, so darwin and linux hold separate budgets), since a
    reservation is capacity withdrawn from the small shapes while it
    converges, and `healthyNodes` floors it. Past that one, a pool with
    `spec.largeShapeHosts` and queued jobs (`reservationBacked`) may take
    a host per Pod it still has to place, up to `maxParallelReservations`
    (3) fleet-wide (`reservationRoom`): its shape needs a whole host, and
    one drain at a time left the last 5 of a 15-job 16vcpu-32gb burst
    waiting 437 to 1,073 s on 2026-12-11. A macOS pool whose guest takes a
    whole host on every healthy host (the rack's 16 vCPU shape,
    `wholeHostMacOSShape`) may too, while at least three quarters of the
    fleet's healthy hosts stay unreserved: on 2026-12-17 the rack's two
    16 vCPU pools took its one reservation in turn and their jobs waited up
    to 14 minutes. A Linux pool with `spec.pairOnHost` (8vcpu-32gb, half a
    host) and queued jobs may too, one host per two Pods
    (`reservationHostsWanted`); its candidate pool may not: on 2026-12-23
    the 16 vCPU pool held all three while one account's 13- and 24-job
    8vcpu-32gb bursts waited for the first. Hosts held beyond the Pods
    still to place go back at once, newest first
    (`releaseSurplusReservations`), and a pool yields only to a
    longer-starved sibling that could take the host itself.

    A Pod no queued job waits for (warm spare: the pool's `queued` does not
    exceed its bound idle Pods, `reservationBacked`) reserves only a host
    that clears at once, and never counts a sibling's idle Pod of its own
    size or larger as clearable. Waiting out a job would hold the fleet's
    one reservation while the pool's next real job cannot reserve, and a
    same-size sibling's warm runner also took a whole host, so retiring it
    only moves the cold start (2026-11-25: a 16 vCPU spare held b05 for
    13.5 minutes and the next job waited 472 s; the two rack 16 vCPU pools
    retired each other's warm runner all day). On macOS it also retires only
    runners beyond their own pool's allocation (alive Pods over
    `spec.replicas`), the rule the fast path already applies: one within it
    is recreated at once and takes the next seat a finished job frees, so
    the swap only boots both pools (2026-12-06: on a rack allocated 44 of 44
    slots, the 16 vCPU pool took 43 reservations for 42 jobs in an hour,
    each retiring two allocated 8 vCPU runners). That holds only while the
    spare's own pool has an idle bound runner: with none, no host on a fully
    allocated rack holds only surplus, the spare never lands and every job
    starts cold (2026-12-07: about two 16 vCPU spares unplaced for up to 38
    minutes, queue p90 29 s). Unknown demand (no signals
    client, or a failed fetch) counts as queued.

    A timed-out release rests the host for `reservationCooldown` (15m)
    via a `tuist.dev/reservation-cooldown-until` annotation. Without it
    the timeout does nothing: `starvedPod` measures a Pod's own age, so
    the Pod that triggered the reservation is still far past the grace
    period the moment the taint lifts, and the next reconcile would
    re-reserve the same host immediately. The cooldown is on the NODE
    rather than the pool because the host is what is being rested — a
    pool blocked on one host stays free to reserve a different eligible
    one. A release because the Pod landed sets no cooldown; it achieved
    what it was for. A Linux reservation is also released, with a shorter
    rest (`sandboxTurnReservationRest`, 3m), after
    `sandboxTurnReservationWait` (3m) once only agent
    sandboxes above their floor keep the Pod off the host (no other pool's
    runner left, and the Pod would fit with the agent daemons at their
    floor): the grant has paused the idle ones by then, so the rest are in
    a turn, which on 2026-12-08 held a 16 vCPU reservation to its timeout.
    A host its turns release again within an hour (`sandboxTurnRepeatWindow`,
    annotation `tuist.dev/sandbox-turn-released-at`) rests
    `reservationCooldown` instead, and a warm spare stops waiting after
    `sandboxTurnSpareWait` (45s): on 2026-12-23 six 8vcpu-32gb reservations
    from 16:17 to 16:47 ended this way, two of them on hosts taken twice.
    A remote execution worker's VMs are waited out, since an action lasts
    at most ten minutes.

    A dedicated taint, not a cordon: a cordoned node is indistinguishable
    from one Cluster API is replacing, and `reapIdlePodsOnCordonedNodes`
    would retire the reserved pool's own Pod the moment it landed and was
    still warm-polling.

    Three properties the taint being pool-named forces:

      - **Orphans must be swept.** Only the pool named in a taint can
        find and release its own reservation, so a deleted or renamed
        pool would strand the host out of the fleet forever and keep its
        reservation counting against `maxFleetReservations`. The delete
        path releases explicitly (`reconcileDelete` returns before
        reservation reconciliation), and every reconcile sweeps taints
        naming a pool that no longer exists as a backstop.
      - **The fleet limit is confirmed uncached.** `MaxConcurrentReconciles: 1`
        serializes the workers but not their reads; the informer cache
        can lag a taint another pool wrote moments ago. The one path that
        takes the fleet's reservation re-reads nodes through the
        `APIReader` before committing.
      - **Node writes are optimistically locked.** Taints are a plain
        list, so a merge patch replaces the whole array with the one
        computed from our copy. Without a resourceVersion precondition a
        taint added since the read — a kubelet pressure taint, Cluster
        API's cordon, a sibling reservation — is silently dropped.

    Candidate selection subtracts the pool's OWN Pods from a host's
    usable seats. The reaper never retires own-pool Pods, so a host
    already holding one cannot be cleared for a second; ranking on
    occupancy alone made exactly that host look ideal, since its own idle
    Pod counts as zero occupancy.

    PriorityClass preemption cannot substitute. The scheduler picks
    victims by priority, `spec.priority` is immutable after admission,
    and a runner Pod becomes job-owning in place — so a priority high
    enough to evict for the large Pod would also kill customer builds.
    The signal that separates them (`isIdle`) reads init-container
    status the scheduler never sees, which is why this lives in the
    controller.

  Only nodes that report `Ready=True`, remain schedulable, carry no
  `tuist.dev/prewarming` taint (a joining macOS host still pulling its
  runner images; see tart-kubelet's AGENTS.md), have no memory, disk,
  or process identifier pressure, and are on the private network when they
  have a shard storage site (`awaitsPrivateNetwork`) contribute to either
  budget. A host that is not keeps its sandboxes, takes no runner, and has
  its idle runners retired; one peer whose private link is down keeps every
  new host in that state. A fleet
  filtered to zero capacity still takes the existing per-pool fallback,
  so a transient node roll never triggers a mass scale-down of warm
  Pods. Pod creation has a separate fail-closed healthy-node gate
  described below.

  The reconciler reads nodes via the cluster-scoped `nodes` verb in
  the ClusterRole. Fleet-capacity, pool-list, and sibling-signal
  failures fall back to the per-pool target — a transient read blip
  must never trigger a mass scale-down or block independent scale-up.
  A pool with an unrecognised `OS` (or without autoscaling enabled)
  skips the allocator entirely.

  A macOS Pod is placed before any job is assigned to it, so it also
  prefers a host holding the custom cache volumes of the queued job it is
  created for. The signals carry `preferred_nodes`
  (`VolumeAffinities.preferred_nodes/3`): one Node per oldest queued job,
  in queue order, that holds the job's predicted volumes and whose cache
  disk still has room for them after the jobs already on it. The server
  spends a Node's room as it assigns jobs, so a Node repeats only once per
  job it fits. Idle Pods take the oldest queued jobs, so `createRunner`
  gives the Pod for queue position `len(idleAlive) + i` that position's
  Node as one `metadata.name` term at weight 20 beside the golden
  preference at weight 100 (`podtemplate.PreferCacheVolumeNode`). The
  image still decides and the volume breaks ties. Two Pods created
  together are never both steered to a host whose cache disk holds only
  one job's volumes, which would send the second job's attach cold. The
  term is in no revision, so it never makes a Pod stale, and a Pod past
  the list or created without signals keeps only the golden preference.

  RuntimeClass overhead is copied into `Pod.spec.overhead` only when
  Kubernetes admits a Pod. Helm therefore hashes the Linux RuntimeClass
  name and fixed processor and memory overhead into
  `tuist.dev/runtime-class-revision` on each Linux RunnerPool, and
  `podtemplate.Build` copies that revision to new Pods. A mismatch makes
  an idle Pending Linux Pod stale. The reconciler replaces those Pods
  under `spec.rollout.maxConcurrentPercent`; claimed or Running Pods
  finish naturally. Current-template idle Pods that are not warm consume
  the same availability budget even when ordinary scale-up created them.
  This deliberately follows maximum-unavailable semantics: a scale-up
  can pause a roll rather than letting the controller remove another
  warm Pod while serving capacity is already unavailable.

  An image roll leaves a stale macOS Pod alone while its seat is in
  flight (`macOSSeatInFlight`): reaping it mid-pull, or draining it
  before its first poll, makes the job it was created for wait for a
  replacement to pull the new image. It runs that job on the old image
  and exits like any single-shot runner.

  An image change moves the replaced image to `status.previousImage`.
  tart-kubelet reads it to pull the new image on hosts that hold the old
  one before its GC reaps the old golden, so a release costs those hosts
  the overlay rather than the whole image (see `../tart-kubelet/AGENTS.md`).

  `tuist.dev/runner-operator-drain=true` is an operator-set, one-way
  retirement signal. The controller does not apply or clear it. The
  server returns a drain response before attempting a claim, so an
  idle runner exits through its normal lifecycle and the reconciler
  replaces it. Removing the label before the runner's next dispatch
  poll cancels the retirement; after the runner observes it, the Pod
  is expected to exit and be replaced.

  **Linux Kata provisioning admission.** Capacity and creation velocity
  are separate safety boundaries. A queue spike can fit within the
  fleet's memory budget while still asking kubelet and Kata to start too
  many sandboxes together. Before filling a Linux Kata pool's replica
  gap, `RunnerPoolReconciler` counts every alive, unclaimed Pod whose
  dispatch poller has not started across sibling pools sharing
  the same operating system and `FleetSelector`. It creates only up to
  the fleet ceiling, `spec.provisioning.maxConcurrentPerNode` (default
  6) times the fleet's healthy node count, using the lowest sibling
  per-node value so one mismatched pool cannot weaken the fleet
  boundary. Excess demand remains a replica gap and is retried every
  five seconds. macOS pools skip this gate.

  The budget is per node because what it protects is per node: each host
  runs its own kubelet and its own Kata runtime, and a simultaneous
  sandbox-start burst overwhelms one of them, not the fleet. Expressed
  fleet-wide it did the opposite of its job — adding hardware raised
  capacity without raising start throughput, so the fleet could be
  simultaneously idle and refusing work. Measured on 2026-09-03: 62 jobs
  queued across the Linux pools, one node at 0% CPU and 0% memory and
  two more near half, every pool refused with `reason="fleet_cap"`, and
  raising the ceiling by hand filled the idle machines inside one
  reconcile tick (`linux-4vcpu-16gb` went from 1 Pod to 18).

  The per-node figure is what bounds how fast queued Linux work can
  start: the fleet's fill rate is the ceiling divided by sandbox boot
  time. Three per node was measured saturated on 2026-09-03, refusing
  admission 737 times in ten minutes while the four hosts sat at 0-17%
  CPU and 1-37% memory and boots completed in 82s to 3m37s with no start
  timeouts, so both the hosts and the 300s budget had room. Hence 6.
  `tuist_runners_pool_pod_start_timeouts_total{reason="poller_not_started"}`
  is the signal that says whether there is still room: flat means boots
  sit comfortably inside the timeout, rising means a host is already
  being asked for more microVMs than it can start and a bigger budget
  would only turn refusals into timeouts.

  The node count is `summarizeFleetNodes`, so it already excludes
  cordoned, NotReady and pressured nodes. That is deliberate and it is
  what makes the documented remedy below — cordon a host that accepts
  sandboxes it cannot start — take that host's share of the start budget
  away with it, instead of leaving the ceiling inflated by a node
  contributing nothing.

  The field replaces `maxConcurrentPerFleetSelector`, which was a single
  fleet-wide integer. Nothing reads the old name: structural-schema
  pruning drops it from any CR that still carries it, including the
  value patched onto production by hand during the 2026-09-03 incident.
  No operator step is needed for the schema: `server-deployment.yml`
  runs `kubectl apply -f crds/` before every helm upgrade, precisely
  because helm skips `crds/` on upgrade, so the new schema lands with
  the deploy. The Go default, the CRD default and the chart value are
  still kept equal, so that a cluster whose schema has somehow not
  caught up prunes `maxConcurrentPerNode` on the way in and lands on the
  same figure through the accessor instead of an older one.

  The count deliberately includes Pods with no node. An unbound Pod is
  one the scheduler may bind at any moment, and nothing re-checks
  admission between that bind and the sandbox start, so discounting
  unbound Pods would let a backlog build and then start all at once when
  capacity returns — the very burst the ceiling exists to prevent.
  Scheduling gates do not help here either: a gate can be removed but
  never re-added, so a Pod that turns out to be unschedulable after
  ungating is back to holding a slot with no way to reclaim it.

  A ceiling that scales with the fleet bounds how many sandboxes are
  coming up across it, but not how many land on one host — this
  controller does not place Pods, and steering them was tried and
  dropped (see the per-node circuit breaker below). What it can bound is
  how many are handed to the scheduler at once, and the Pods with no
  node yet that the scheduler has *not* rejected are exactly the set
  that can arrive on one kubelet together: kube-scheduler prefers the
  least-allocated node, which on a fleet with an idle host means all of
  them. So that set is capped at one node's budget, refused with
  `reason="placement_burst"`. It costs nothing in steady state — those
  Pods bind within a second or two, well inside the five-second tick —
  and it makes a batch of creations converge on the ceiling over a few
  ticks rather than landing as one burst.

  So `placement_burst` on `tuist_runners_pool_admission_blocked_total` is
  what a healthy ramp looks like, not a fault: a pool with a gap of 19
  reports it on every tick until the gap closes. A *sustained* one with a
  queue behind it means the Pods are not binding, which is the
  unschedulable reap's territory. The same counter reports whichever term
  actually capped the tick, not only outright refusals — that is what
  `limitedBy` is for. Attributing a ramp to the ceiling would leave
  `fleet_cap` meaning nothing.

  A Pod the scheduler has already refused is excluded from that set,
  though it still holds its slot in the ceiling. It is not about to
  arrive anywhere; it binds one at a time as capacity frees. Counting it
  would rebuild the 2026-09-02 starvation on the new gate, with a shape
  no node can seat parking its Pods for a whole start timeout while
  every sibling is refused behind them.

  The ceiling is shared, so it is also divided. A pool's own share
  (`poolCap`) is the fleet ceiling minus one for every sibling pool that
  has a replica gap and nothing provisioning; it never drops below one.
  A pool at its share is refused with `reason="pool_share"` even when
  the fleet count is under the ceiling. Without this, the first pool to
  fill the budget kept it: on 2026-09-02 `linux-4vcpu-16gb`, targeted
  far above what the fleet seats, held all four slots with Pods
  Pending on `Insufficient memory`, recreated each one the instant the
  unschedulable reap released it, and `linux-2vcpu-8gb` was refused
  creation for over an hour with 143 jobs queued. The fleet count is
  still what bounds the burst; the share only decides who may top it
  back up after a reap, so the reap that already existed becomes the
  moment a starved sibling gets its slot, within one
  `startTimeoutSeconds`.

  The share has to be taken out of the ceiling siblings are measured
  against, not just out of their own Pending counts. Bounding each pool
  individually leaves nothing holding a slot open: several pools each
  comfortably inside their own share still fill the ceiling between them,
  and the fleet check refuses the starved pool before its reserved share
  is ever read. On 2026-09-03 `linux-4vcpu-16gb` sat at zero Pods with
  `pendingForPool: 0, poolCap: 4, gap: 19` — its whole share unused and
  still blocked — while three siblings held 1, 1 and 2 of the four slots.
  So a pool that is itself owed a slot measures against the full ceiling
  (`fleetCap == cap`) and every other pool measures against the ceiling
  minus the slots its starved siblings are owed, floored at one so a fleet
  where everything is starved still makes progress one Pod at a time.

  A Pod deleting for longer than its grace period plus five minutes is
  force-deleted with a warning event. A Kata sandbox whose shim never
  tears the VM down leaves the Pod Terminating with its containers still
  `running`, and nothing else in the controller can see it: `isAlive`
  excludes a deleting Pod, so it is neither a replica nor a provisioning
  Pod, the pool reads as having a gap, the node reads as full, and the
  two facts never meet. On 2026-09-03 two of four Linux runner nodes were
  held this way for four hours, 94% reserved by Pods doing no work. The
  ordinary reap cannot clear it — a plain `Delete` is a no-op on a Pod
  that already carries a deletionTimestamp — so the object is dropped
  outright. The sandbox can outlive the object, leaving the node
  oversubscribed against what the scheduler believes, which is why the
  reap logs the node and raises an Event: a node producing these
  repeatedly wants draining, not another force delete. Watch
  `tuist_runners_pool_stuck_terminations_total`.

  Pod creates are visible to the cached client asynchronously. The
  reconciler therefore keeps a 30-second in-process reservation for each
  successful create and counts it until the cache observes the Pod. This
  prevents an immediate reconcile from admitting a second full batch in
  the cache-lag window. The controller keeps its default single reconcile
  worker; raising that concurrency requires revisiting the admission
  invariant.

  A Linux Pod that is bound to a node but whose poller has not started
  within `spec.provisioning.startTimeoutSeconds` (default 300, 0 disables)
  is reaped with a warning event and node-condition log.

  A Pod the scheduler has been rejecting (`PodScheduled=False`, reason
  `Unschedulable`) for that same duration is reaped too, timed from the
  condition's `LastTransitionTime`. Recreating it cannot conjure
  capacity, and that is not the point: it holds a slot in the fleet-wide
  ceiling that it will never convert into a running sandbox, and nothing
  else releases it, since the bound-Pod timeout above cannot fire on a
  Pod with no node. Left in place, one pool whose shape no node can fit
  holds the whole `FleetSelector`'s budget indefinitely and every
  sibling shape reconciles at `observed: 0` forever, with queued jobs
  and healthy dispatch. Reaping returns the slot; the replica gap is
  untouched, so the pool retries and simply goes unschedulable again
  while the shortfall lasts, at a rate the timeout bounds. The two reaps
  are distinguished on
  `tuist_runners_pool_pod_start_timeouts_total{reason}` as
  `poller_not_started` and `unschedulable`; a rising `unschedulable`
  rate is a capacity shortfall for that shape, not a boot fault.
  `unschedulable` counts only Pods a queued job waits for: up to the
  pool's queued jobs its bound idle Pods cannot take, as reservations
  read it (`unservedQueuedJobs`). A warm spare that found no host is
  reaped and logged (`waitedOn: false`) but not counted; without
  signals every reap counts.

  **Known limitation: reaping does not help when the cause is the node.**
  The replacement Pod is scheduled independently, and a node that cannot
  start sandboxes is also the emptiest node in the fleet, so the
  scheduler prefers it and the replacement lands right back on it. The
  ceiling then stays saturated by Pods that can never run, and every
  sibling shape sharing the `FleetSelector` is refused admission with
  `reason="fleet_cap"` for as long as the node stays broken.

  This is what happened on 2026-08-13: one Linux node hit cgroup
  exhaustion after 85 days of uptime and failed every new sandbox with
  `mkdir /sys/fs/cgroup/kubepods.slice/...: no space left on device`.
  Kubelet reports that per Pod, so the node stayed `Ready` with no
  pressure condition and `nodeFilterReason` saw nothing wrong. Four dead
  Pods held the whole ceiling, the autoscaler asked for 160 replicas
  against 5 running, and ~111 jobs queued over 5.5 hours until an
  operator cordoned the node. The leak itself is fixed (see the cgroup
  section below), but the amplification is a property of the ceiling, not
  of that particular fault — any node that accepts Pods it cannot start
  reproduces it.

  A per-node ceiling softens this without removing it. The dead Pods now
  hold one node's budget rather than the whole fleet's, so siblings keep
  creating on the healthy hosts instead of stopping dead; and cordoning
  the broken node, still the remedy, now also removes its contribution
  to the ceiling rather than leaving phantom budget behind. What has not
  changed is that the replacement Pod keeps landing on the broken node,
  so its share of the budget stays burnt until an operator intervenes.

  A per-node circuit breaker was built and then deliberately dropped:
  counting `poller_not_started` timeouts per node and steering new Pods
  away with a required `kubernetes.io/hostname NotIn` affinity. It works,
  but on a two-node fleet the failure mode is worse than the problem.
  Quarantining both nodes blocks admission on `no_healthy_node` *and*
  leaves every created Pod unschedulable, and false positives are
  plausible because `startTimedOut` measures from bind and so counts
  image-pull time — three slow pulls inside the window are
  indistinguishable from a broken node. Bounding it to a minority of the
  fleet makes it safe but also makes it a no-op on two nodes, which is
  the fleet we have. Detection was kept instead: the queue-age alert in
  `infra/helm/k8s-monitoring/alerts.md` catches this shape within
  ~30 minutes regardless of cause, and the remedy is a manual cordon.
  Revisit the breaker if the fleet grows past a handful of nodes, where
  quarantining one is cheap and the manual cordon does not scale.

  Claimed Pods and Pods whose poller has terminated are protected.
  Terminal cleanup and idle scale-down run before admission and are never
  blocked by the provisioning ceiling.

  **Allocation observability (`internal/metrics`).** Each tick the
  reconciler publishes the squeeze on the controller's existing
  `--metrics-bind-address` endpoint, per `pool`:
  `tuist_runners_autoscaler_target_replicas` (the pool's full ask, pre-
  allocation), `..._allocated_replicas` (what it got = `spec.replicas`),
  `..._min_warm_floor_replicas` (configured `minWarmPoolFloor`), and
  `..._warm_deficit_replicas` — the warm floor the allocator wanted to
  fund but couldn't under contention (`max(0, min(load+floor, target) −
  allocated)`, clamped so load starvation isn't counted). The deficit is
  the leading indicator for cold boots: alive-vs-desired only shows the
  pool converging to the *already-squeezed* target, never the squeeze
  itself. Series are dropped (`metrics.Clear`) when a pool is deleted or
  opts out of autoscaling.

  `RunnerPoolReconciler` also publishes
  `tuist_runners_pool_phase_replicas{pool,phase}` for alive Pods by
  Kubernetes phase (`Pending`, `Running`, `Unknown`). This preserves the
  runner dashboard's macOS ready vs cold-booting split without relying
  on pod-scoped kube-state-metrics series.

  Provisioning safety publishes
  `tuist_runners_pool_pending_provisioning_pods{pool}`,
  `tuist_runners_pool_admission_blocked_total{pool,reason}`,
  `tuist_runners_fleet_ready_nodes{fleet_selector,operating_system}`,
  `tuist_runners_fleet_filtered_nodes{fleet_selector,operating_system,reason}`,
  `tuist_runners_fleet_provisioning_ceiling{fleet_selector,operating_system}`,
  `tuist_runners_pool_pod_start_timeouts_total{pool,reason}`,
  and `tuist_runners_pool_stuck_terminations_total{pool}`. The ceiling is
  the derived budget the admission gate measures against, so it moves
  with the healthy node count on its own: a drop with no chart change
  means nodes left the fleet, and comparing it against the summed
  pending-provisioning gauges says how much of the budget is in use. The
  last one
  counts Pods force-deleted because kubelet never finished terminating
  them; it is distinct from the start-timeout counter because that means
  a sandbox failed to come up, while this means one failed to go down and
  may still be holding its node.

  `tuist_runners_pool_runner_terminations_total{pool,outcome}` counts each
  terminal runner Pod once, when the reap succeeds, by how its runner
  ended (`runnerTerminationOutcome`): `clean` (exit 0), `error`, `signal`,
  `oom_killed`, `tart_failed`, `logd_wedged`, or `unreported` when the
  runtime gave no reason. A job's own failure still exits 0, so a rise in
  the non-clean share on a pool that just moved to a new runner image
  points at the image (Runners dashboard, "Runner image rollout" row).

  Alongside it, `tuist_runners_pool_oldest_pending_pod_age_seconds{pool}`
  is how long the pool's oldest un-`Running` Pod has been waiting (0 when
  none). **darwin pools only.** On a Tart pool a Pod is `Pending` from
  creation until tart-kubelet has its VM up, so this is the boot path's
  queue age. On a Linux pool `Pending` is the *healthy steady state* —
  the dispatch poller is an init container and kubelet holds a Pod in
  `Pending` for as long as any init container runs — so publishing it
  there would peg every idle pool at its warm-pool age. A Linux
  equivalent has to read the poller's own lifecycle, not the Pod phase.

  The phase count above can't stand in: a pool steadily replacing
  single-shot runners and a pool with one Pod wedged for hours both read
  `Pending=1`. Neither can tart-kubelet's
  `tart_kubelet_pod_provision_delay_seconds`, which is observed when a VM
  finally starts and so omits Pods that never boot entirely — the failure
  this gauge exists to catch, and one that leaves the Node `Ready` and
  `kube_pod_status_unschedulable` at 0 throughout.

  **Starvation vs saturation.** `..._autoscaler_claimed_jobs{pool}`,
  `..._autoscaler_occupied_runners{pool}`, and
  `..._autoscaler_queued_jobs{pool}` publish the server's demand signals
  unsummed, and `tuist_runners_pool_idle_replicas{pool}` counts
  alive current-template Pods with no `tuist.dev/runner-pool-owner` that
  can actually accept a job right now. "Can accept" is OS-dependent, for
  the same reason the un-booted age above is darwin-only: only `Running`
  counts on a Tart pool, because a Pod still waiting on a Mac mini has no VM
  and is not capacity however long it has been alive; on Linux `Pending`
  counts, because that is where a warm dispatch poller spends its whole
  idle life. Getting this wrong inverts the reading — a fleet starved of
  hosts would report idle Pods sitting on queued work, which is the
  fingerprint of the opposite failure.

  On darwin `Running` is necessary but not sufficient, so the guest's own
  heartbeat is consulted on top of it. tart-kubelet synthesizes a macOS
  Pod's phase and Ready condition from "the VM process is alive and has an
  IP" and runs no container probes, so a guest whose dispatch poller died
  reads 1/1 Running for the rest of the VM's life — and nothing bounds
  that life, since warm standby is deliberately unbounded and a warm macOS
  runner is in practice recycled only when its SA token expires around the
  8h mark. `dispatch-poll.sh` therefore beats into the per-VM status share
  every poll and tart-kubelet republishes it as
  `tuist.dev/runner-heartbeat-state` (`polling` / `claimed`) plus
  `tuist.dev/runner-heartbeat-at`; a `polling` beat older than
  `guestHeartbeatStaleAfter` stops counting. Linux needs none of it — the
  poller is an init container, so the container runtime already reports
  whether it is running.

  **Absence is not death.** A Pod carrying no heartbeat annotations is one
  the host cannot speak for: pools with the cache-volume feature off have
  no status share to read, and runner images from before the guest wrote a
  beat produce none. Those keep their benefit of the doubt. Reading
  absence as dead would drop every such Pod out of warm capacity at once,
  which besides being wrong also stalls rolls fleet-wide, because
  `isWarmCapacity` decides what counts against the roll's availability
  budget. The image and the controller can therefore ship in either order.

  Together they separate two failures that every other series conflates:

  - **Saturated**: `queued > 0`, `idle == 0`. Real work exceeds hosts.
    The fix is capacity.
  - **Starved**: `queued > 0` *and* `idle > 0`, sustained. Warm Pods are
    polling dispatch and getting nothing while jobs wait. The fix is
    server-side; adding hosts changes nothing.

  The second state should be impossible — an idle Pod polls continuously,
  so queued work reaches it within a poll interval — which is what makes
  the overlap a reliable fingerprint, **provided `queued` counts only
  dispatchable work**. Raw queue depth includes jobs held back because
  their account is at its platform concurrency limit; dispatch will never
  hand those out, so with a raw count the overlap is a valid steady state
  rather than a fault. The server caps each account's contribution at its
  remaining concurrency headroom before exporting the count (tuist/tuist#11981),
  which is what makes `..._queued_jobs` trustworthy here. Nothing else shows it: the phase
  count reads a warm idle Pod and a Pod running a customer job
  identically (both `Running`), `occupied+queued` stays flat while work
  drains normally (`queued` → `claimed` → post-job occupancy), and the
  oldest-un-booted-Pod age above only sees Pods that never booted, not
  booted Pods that never received work. The `Runner queue age` alert
  fires on either state, so it says something is wrong without saying
  which lever to pull.

  Pod-level autoscaling only. The bare-metal box count is operator-
  managed, since the boxes are pre-ordered monthly contracts that
  nothing here orders. To grow capacity, the operator orders and
  preps another box and raises `ovhFleets.runners-linux.replicas`
  (see "Bringing up a new box" below).

## Machine-metrics sampling (in-VM, not in the controller)

Runner-job machine metrics (CPU/memory/network/disk for the Metrics
tab) are sampled **inside the runner VM**, not by this controller. An
earlier design had the controller scrape each node's kubelet
`/stats/summary` through the apiserver node proxy, but that source is
unavailable in this cluster — the macOS Tart fleet's custom kubelet
doesn't serve the cAdvisor Summary API, and the Linux kata nodes reject
the proxied request — so it produced nothing. Sampling now lives in the
runner images (`infra/linux-runner-image`, `infra/runner-image`): a
loop reads the VM's own `/proc`+cgroup (Linux) or `vm_stat`/`netstat`
(macOS) and POSTs to `POST /api/internal/runners/pods/:pod_name/metrics`
with the runner's own per-pod SA token (audience
`tuist-runners-dispatch`). On Linux the token is isolated from the
customer container, so the sampler runs as a dedicated native sidecar
that mounts the token and shares the pod's cgroup/network namespace.

## Linux runner substrate: OVH bare-metal boxes (kata-qemu)

Linux runner Pods run as QEMU microVMs through Kata Containers on
pre-ordered OVH bare-metal boxes in Gravelines (`gra`): RISE-L (Ryzen 9
9950X, 16c/32t, 128 GB) in production, RISE-S (Ryzen 7 9700X, 8c/16t,
64 GB) in staging and canary. Each env declares the fleet as
`ovhFleets.runners-linux` in `infra/helm/tuist/values-managed-<env>.yaml`,
whose `replicas` is the box count. The chart
(`infra/helm/tuist/templates/ovh-fleets.yaml`) renders it as an
`OVHDedicatedMachineTemplate` plus a `strategy: OnDelete` MachineDeployment
named `tuist-tuist-ovh-fleet-runners-linux`, and
[cluster-api-provider-tuist](../cluster-api-provider-tuist/AGENTS.md)
adopts and self-joins the boxes.

The RuntimeClass is `kata-qemu`
(`infra/helm/tuist/templates/kata-qemu.yaml`, rendered when
`kataContainers.enabled`). Kata runs QEMU rather than Firecracker because
Firecracker has no virtio-fs or 9pfs: `kata-fc` would need a block-device
snapshotter (nydus) to hand the container rootfs to the guest, while
`kata-qemu` shares containerd's default overlayfs snapshot over virtio-fs.

```
operator pre-orders a RISE box in gra (OVH console, OVHcloud US entity)
        │
        ▼
`mise run baremetal:prep-ovh` installs Ubuntu 24.04 (mirrored root +
XFS /data) with the fleet SSH key, then sets the box's displayName to
`tuist-runners-ovh-<env>…` as its last step
        │
        ▼
operator raises `ovhFleets.runners-linux.replicas` and deploys; the
MachineDeployment creates an OVHDedicatedMachine
        │
        ▼
cluster-api-provider-tuist claims the named box and runs the Linux
self-join over SSH as `ubuntu`: containerd, kubelet, `kubeadm join`.
`machine.kataRuntime: true` adds kata-go-static 4.5.0 under /opt/kata
(bundles qemu-system-x86_64), the kata-qemu handler in
/etc/containerd/config.toml (`SystemdCgroup = true`), and a /dev/shm
ceiling of MemTotal for virtio-fs guest memory
        │
        ▼
Node registers with `node.cluster.x-k8s.io/pool=runners-linux`,
`katacontainers.io/kata-runtime=true`, `tuist.dev/kata-runtime=true`,
and taint `tuist.dev/runner-tier=bare-metal:NoSchedule`
        │
        ▼
runner Pods schedule: the pool's `spec.runtimeClass: kata-qemu` becomes
`runtimeClassName: kata-qemu`, the RuntimeClass selects on
`katacontainers.io/kata-runtime=true` and charges its `podFixed`
overhead (250m CPU, 2560 MiB) per Pod, and each Pod boots its own
guest kernel
```

The runtime is in place before kubelet first registers the Node, so there
is no runtime DaemonSet and no containerd restart after the join. A node
without `katacontainers.io/kata-runtime=true` never matches the
RuntimeClass, so runner Pods stay Pending rather than fall back to runc.

Kata is a bootstrap-time capability: the self-join renders it once, and
`OnDelete` means a values or provider change never rolls a live box. The
provider's Ready-path repair (`reconcileLinuxKataRuntimeDrift`) installs
kata in place on a box that joined without the label and re-verifies the
shared-memory setup after each boot, reporting both through the
`KataRuntimeReady` condition. It does not rewrite an existing kata-qemu
handler block (the append is skipped when one is present), so a change to
the handler config reaches only boxes bootstrapped after it. See
"Bootstrap-time capabilities, and the once-at-bootstrap trap" and "A
Linux runner box is Ready but takes no jobs" in the provider's AGENTS.md.
The kata release is `kataVersion` in
`infra/cluster-api-provider-tuist/controllers/linux/linux_cloudinit.go`.

Hetzner Robot bare metal (caph plus
[hetzner-robot-controller](../hetzner-robot-controller/AGENTS.md)) backs
no runner pool. The `bare-metal-worker` class in
`infra/k8s/clusters/clusterclass-tuist.yaml` and its templates in
`infra/k8s/clusters/bare-metal.yaml` still exist, but no workload cluster
topology uses that class; Robot hosts back only the `stateful-worker`
ClickHouse pool (`md-clickhouse`). Their mgmt-cluster Secrets and
emergency SSH access are in the hetzner-robot-controller AGENTS.md.

### Fleet credentials

Per env, in the `tuist-k8s-<env>` 1Password vault
(`tuist.1password.com`), one item per title:

- `OVH_API` (`application-key`, `application-secret`, `consumer-key`): the
  OVH API token, minted on OVHcloud US (`endpoint: ovh-us`), which every
  OVH fleet in an env shares.
- `OVH_FLEET_SSH` (`private-key`, `public-key`, `sudo-password`): the
  fleet key. ESO syncs it to the fleet's `<fleet>-ssh` Secret
  (`sshExternalSecret.enabled: true`); the prep task reads it from
  1Password directly.

The token's required scopes and a pre-filled minting link are in "Bring
a pre-ordered bare-metal box into the pool (OVH)" in the provider's
AGENTS.md.

### Bringing up a new box (operator workflow)

1. **Pre-order the box** in the OVH console: RISE-L for production,
   RISE-S for staging and canary, in a `gra*` datacenter. The EU plan
   codes (`25risel01-v1-eu`, `25rises01-v1-eu`) are orderable on OVHcloud
   US. Stock per plan and datacenter needs no token:
   `GET https://api.us.ovhcloud.com/1.0/dedicated/server/datacenter/availabilities`.

2. **Prep it.** Installs Ubuntu with the fleet key and sudo password
   (async, ~20-40 min), then names the box into the pool:

   ```bash
   PREP_NAMESPACE=tuist-<env> mise run baremetal:prep-ovh <service-name> tuist-tuist-ovh-fleet-runners-linux
   ```

   `PREP_SKIP_MARK=1` stages the box without naming it;
   `baremetal:mark-ovh` names it later. Agents prep through the Atlas MCP instead (infra/AGENTS.md, "From an Amp orb"), never with this task, which reads the `OVH_API` token.

3. **Raise `ovhFleets.runners-linux.replicas`** in
   `values-managed-<env>.yaml` to the new box count and deploy. It must
   equal the number of prepped and named boxes: too high parks the
   MachineDeployment short of its replicas and wedges `helm --wait` into
   an `--atomic` rollback; too low leaves a named box billing with nothing
   adopting it. The provider claims the box and self-joins it in ~2-5 min.

Pod capacity follows on its own: the autoscaler derives what each shape
can seat from live node allocatable (`shapePlacementCaps`).
`runnersFleetLinux.shapeAutoscaling.maxReplicas` is a per-pool safety
ceiling, not a capacity bound; raise it only if the ceiling itself binds.

To **watch** progress (`<namespace>` is `tuist` in production,
`tuist-<env>` elsewhere):

```bash
kubectl -n <namespace> get ovhdedicatedmachine -w
kubectl get nodes -l node.cluster.x-k8s.io/pool=runners-linux \
  -L katacontainers.io/kata-runtime
```

A Node is ready for runner Pods once it carries
`katacontainers.io/kata-runtime=true` and its OVHDedicatedMachine reports
`KataRuntimeReady=True`.

### cgroup leak on kata nodes

Kata 3.30 only resolves the systemd cgroup path kubelet hands it when
`sandbox_cgroup_only = true`. With the default (`false`) the shim writes
the slice name as a literal directory at the cgroup root
(`/sys/fs/cgroup/kubepods-burstable-pod<uid>.slice:cri-containerd:<id>`)
holding QEMU, and puts virtiofsd and itself in
`/sys/fs/cgroup/kata_overhead/<id>`. Both sit outside `kubepods.slice`, so
the kubelet's Pod limits and cpusets never apply to the VM, and nothing
removes either directory when the sandbox exits. They accumulate one each
per sandbox. At exhaustion every cgroup `mkdir` returns ENOSPC, and the
node keeps reporting `Ready` while failing every new Pod sandbox. A busy
node reached ~65k of each, against ~70 on a freshly booted one.
`SystemdCgroup = true` on the handler does not prevent this (a staging
host with it had 3,351 of each after 8 days).

The `50-tuist-sandbox-cgroup.toml` drop-in (`kataSandboxCgroupSetup`)
turns `sandbox_cgroup_only` on, which puts the shim, virtiofsd and QEMU
in a systemd scope under the Pod's slice that systemd removes with the
sandbox. When it lands on an existing host through the Kata host config
repair, it also sweeps both leaked populations. Sandboxes started before
it keep their old cgroups, so a host can leak a handful more until they
exit; sweep those as below. Sweeping only the root population leaves the
node at half its leak and reads as a stuck reclaim.

Check a host without SSH. The count should be in the hundreds, not
thousands:

```bash
kubectl get --raw "/api/v1/nodes/<node>/proxy/metrics" | grep node_cgroups_cgroups
```

`node_cgroups_cgroups{subsys_name="memory"}` is alerted on at 20000; see
"Node leaking cgroups" in `infra/helm/k8s-monitoring/alerts.md`. The
alert counts cgroups, not directory names, so it covers both populations.

**Reclaim the leaked cgroups in place, no reboot, no drain.** The leaked
directories are flat leaves: no child cgroups, no processes, owned by
nothing. `rmdir` removes them and the kernel reclaims the underlying
cgroup objects roughly 1:1, asynchronously. The sweep is safe by
construction. For the root population the path is the guard: a
correctly nested cgroup lives under `kubepods.slice`, so anything
matching `*:cri-containerd:*` at the cgroup *root* is leaked. Under
`kata_overhead` every child is a candidate. In both cases skipping a
non-empty `cgroup.procs` leaves live sandboxes untouched, and an in-use
cgroup would fail `EBUSY` anyway.

**Verify with the directory count, not `/proc/cgroups`.** Directory
counts drop immediately. `/proc/cgroups` lags by tens of seconds and
keeps counting cgroups whose directory is gone but whose charges are not
yet reclaimed, so a clean host can read 1500 there while holding 65
directories.

For a node that can still start Pods, no SSH is needed:

```bash
kubectl debug node/<node> --image=busybox --profile=sysadmin -q -- \
  sh -c 'for p in /host/sys/fs/cgroup /host/sys/fs/cgroup/kata_overhead; do
           cd "$p" || continue
           for d in *; do
             [ -d "$d" ] || continue
             case "$p" in */kata_overhead) ;; *) case "$d" in *:cri-containerd:*) ;; *) continue ;; esac ;; esac
             [ -s "$d/cgroup.procs" ] && continue
             rmdir "$d" 2>/dev/null
           done
         done'
```

**A fully wedged node cannot be swept this way.** Creating the debug Pod
is itself a Pod creation, so it fails with the same error the node is
failing everything else with:

```
FailedCreatePodContainer: unable to ensure pod container exists: failed to
create container for [kubepods besteffort pod<uid>] : mkdir
/sys/fs/cgroup/kubepods.slice/.../kubepods-besteffort-pod<uid>.slice:
no space left on device
```

The Pod sits `Pending` indefinitely. On such a host go in over SSH
("Emergency SSH access" below) and run the sweep directly. Prefer
`python3` over a shell loop there: at 65k entries a `kubepods-*` glob
exceeds `ARG_MAX`, so `ls -d <glob> | wc -l` reports **0** rather than
failing loudly, and a shell loop forks `rmdir` once per directory. Count
with `ls | grep -c ':cri-containerd:'` instead. A swept node keeps
running its Pods and takes new ones within a minute; no reboot is needed.

### Replacing a runner box without killing CI jobs

Replacing a box means deleting its Machine: the fleet MachineDeployment
is `strategy: OnDelete`, so nothing else rolls one, and lowering
`ovhFleets.runners-linux.replicas` deletes a Machine the same way.
Cluster API core never drains a Machine in the workload clusters. Their
CAPI `Cluster` has no control plane Machines, so Machine deletion skips
the drain, and with it every `MachineDrainRule`, and goes straight to
the `OVHDedicatedMachine` (the CAPI controller logs `Skipping deletion
of Kubernetes Node ... cause="no control plane members"`). The
provider's release deletes the Node and reinstalls the box, which kills
whatever still runs there, so it waits for the box's CI jobs first. Two
pieces make that wait, and neither works without the other:

1. **The release wait** (`holdReleaseForRunnerJobs` in
   `infra/cluster-api-provider-tuist/controllers/linux/runner_jobs.go`)
   cordons the Node and holds the release while any Pod labeled
   `tuist.dev/runner=true` in `tuist-runners` on it has not reached a
   terminal phase. It never evicts them. Runner Pods are single-shot
   (`RestartPolicy: Never`, one `workflow_job`, then exit), so a Pod
   running a job completes on its own.
2. **The idle reap** (`controllers/node_drain.go`) retires idle Pods on
   a cordoned node. Without it the wait never converges: an idle Pod
   is a dispatch poller with nothing to finish, so it would hold the
   release forever, and the cordon stops new Pods landing without
   removing the ones already bound. Idle Pods are pure warm capacity,
   so retiring them costs only a cold start and the autoscaler
   replaces them on a node that can still accept Pods.

The reap reads `isIdle`, **not** the `tuist.dev/runner-pool-owner`
label. This is also why a PodDisruptionBudget cannot do this job: a PDB
selects on labels, and that label is best-effort. The server degrades
to running a job without it rather than dropping the job when the
apiserver patch fails. `isIdle` additionally treats a terminated
`poller` init container as proof of a claim, so a Pod running a job
survives even when the label never landed.

The release wait covers CI only. A Linux box also hosts agent sandboxes
(Amp Orbs, Claude Code sessions) in `tuist-sandboxes`, and the release
deletes them with it. Drain them first, the **sandbox drain step**: cordon
the Node (`kubectl cordon <node>`), which makes the runners-controller's
allocation ask the server to reclaim it, so the server pauses idle
sandboxes and archives paused ones, one upload at a time
(`Tuist.Sandboxes.Archives.node_drain/1`). Then run the check until it
prints `DRAINED` and exits 0:

```bash
kubectl -n tuist exec deploy/tuist-tuist-server -- \
  bin/tuist rpc 'Tuist.Release.sandbox_node_drain("<node>")'
```

It lists each sandbox still on the node (state, account, Orb, whether a
turn holds it, upload state) and queues the next archive. A sandbox in a
turn waits for the turn to end; errored rows are listed but do not block,
and the server deletes them once they have been errored for 30 minutes
(`Archives.delete_errored_on_node/1`), since the release loses them anyway.
A failed archive backs its sandbox off for five minutes while the next one
moves; the check counts those rows, and the server logs `sandboxes: could
not move a sandbox off a node CI reclaims` with the reason. A turn that
never ends moves with `sandbox_node_drain("<node>", pause_turns: true)`,
which pauses it with its memory
(`infra/cluster-api-provider-tuist/docs/exclusive-runner-cpus.md`).
Nothing enforces this: deleting the Machine earlier loses the sandboxes
still listed.

To replace a box, drain its sandboxes, then delete its Machine and follow
the release:

```bash
kubectl -n <namespace> delete machine <machine-name>
kubectl -n <namespace> describe ovhdedicatedmachine <machine-name>
```

While the release waits, the `OVHDedicatedMachine` stays `Deleting` and
its `WaitingForRunnerJobs` event names the jobs still running. The wait
lasts as long as the node's longest in-flight job, up to six hours for a
Linux job, and has no deadline; deleting the Pods it names releases the
box sooner and kills those jobs. A terminating Pod on an unreachable Node
does not hold the release, so a dead box is released once its Pods are
evicted, about 5 minutes after the Node goes unreachable. The fleet then
runs one box short for the ~20-40 min reinstall and the self-join.

### Emergency SSH access

Every box carries the fleet key from `OVH_FLEET_SSH`, and the `ubuntu`
login has passwordless sudo after the self-join:

```bash
op read "op://tuist-k8s-<env>/OVH_FLEET_SSH/private-key" \
  --account=tuist.1password.com > /tmp/ovh-fleet
chmod 600 /tmp/ovh-fleet
ssh -i /tmp/ovh-fleet ubuntu@<box-ip>
# remember to: shred -u /tmp/ovh-fleet afterwards
```

Release reinstalls the box with the same key, so it stays valid across
re-adoption; the host key rotates.

## Token isolation (credential split, Linux pools)

Linux runner Pods run untrusted workflow code (incl. fork PRs), so
`podtemplate.Build` splits a Linux Pod into two containers so the
dispatch token never shares a container with customer code. The
token holders (`poller`, `metrics`, `shell`) run `--sidecar-image`
(`TUIST_RUNNER_SIDECAR_IMAGE`, the linux-runner-image `sidecar`
target) rather than the pool's image, which a custom image may
replace; unset falls back to the pool's image. `dind-externals`
holds no token and stays on the pool's image, since it copies that
image's own runner externals.

A pool whose image Tuist did not build sets `spec.agentImage` (the
linux-runner-image `sidecar` image, which carries the agent bundle; Helm sets it on `osVersions`
entries with `externalImage: true`). Build then requires a sidecar
image, an `agent` native sidecar copies `/opt/tuist-agent` into the
`tuist-agent` emptyDir while dockerd starts (the poller waits for its
`.tuist-agent-staged` marker, as for the externals), the runner runs Tuist's binaries from
`/opt/tuist` (`TUIST_AGENT_ROOT`), and `dind-externals` copies the
externals from the agent image instead. The agent copy leaves the
externals out and the runner mounts the `dind-externals` volume
read-only in their place, so they are copied once. Only `runner` runs the job
image. Changing `agentImage` replaces the pool's idle Pods
(`isStaleAgentImage`).

An image pool (`spec.imagePool`, Helm's per-shape `-images` pools behind
`runnersFleetLinux.accountImagePools`) runs account images and needs
`agentImage`. It keeps no warm runners: the reconciler creates one Pod per
queued job in the server's `images` signal (digest-pinned only), running
that job's image, and retires idle Pods of an image no queued job needs after
`imagePoolSurplusGrace`. `spec.image` is only a placeholder there, so its
Pods are never stale on image (`controllers/image_pool.go`). Every Pod pulls
its job image cold unless the node holds it, so the cache-volumes agent keeps
the images its fleet's image pools ran most in the last week (the server's
`masters` listing, `kind: "image"`) pulled through CRI with the `kata-qemu`
handler and pinned with containerd's `io.cri-containerd.pinned` label: the
kubelet's 6h `imageMaximumGCAge` otherwise deletes an image no container has
used on its next pass, even one a Pod has just pulled and is still unpacking
(`error unpacking image: content digest … not found`). The agent releases only
pins it marked (`dev.tuist.runner-image-prefetch`), when the listing drops the
image, /data falls five points under `imagePrefetchMinFreePercent`, or that
value is 0 (`cmd/cache-volumes/image_prefetch.go`). Once an image is pinned, the
agent also unpacks it into the `kata-qemu` handler's snapshotter (devmapper on
block-rootfs hosts), which the image's first Pod on the host otherwise spends
36 to 41 s on, unless the Kata thin pool has under 40% free
(`cmd/cache-volumes/image_unpack.go`).

With `accountImagePools.switchWarmRunners` (off by default), Helm sets
`agentImage` on the shapes' default pools too, and the server switches a warm
Pod's `runner` image to its job's instead of the image pool creating a Pod.
Such Pods carry the account registry's pull Secret from the start, since
`imagePullSecrets` cannot change later, and one annotated
`tuist.dev/switched-image` is never stale on image.

The containers:

- **`poller` init container** — the only container that mounts the
  audience-scoped projected token (`tuist-runner-token`). Runs
  `dispatch-poll.sh` with `TUIST_RUNNER_JIT_OUTPUT_PATH` set: it
  polls the dispatch endpoint, and on a claim writes the minted,
  job-scoped JIT to the shared `tuist-runner-jit` emptyDir, then
  exits 0. Runs as `runAsUser: 0` purely so it can write that
  root-owned emptyDir — it executes only our poll script, never
  customer code. Declared **after** the dind sidecar so it inherits
  the same `docker info` startupProbe gate the runner container had
  before the split.
- **`runner` main container** — holds no token. kubelet starts it
  only after the poller init container exits, so the JIT (if any)
  is already staged. Runs `run-job.sh`, which reads
  `TUIST_RUNNER_JIT_PATH` and execs the runner, or exits 0 when no
  JIT was staged (the 410 stale-image drain, or a poller abort).

Why this is enough: the token is pool-scoped and can claim a
pending `workflow_job` for the pool, so a Pod that leaks it could
race the warm pool for other tenants' jobs. The JIT is job-scoped
— it binds the runner to exactly one workflow run — so the runner
already operating under it loses nothing by holding it.

**Lifecycle consequence:** a warm-standby Linux Pod sits in
`Pending` (poller polling in Init) rather than `Running` until it
claims a job. `RunnerPoolReconciler`'s stale-Pending reap therefore
carries an `isIdle` guard so an image roll that races a claim
doesn't reap a just-claimed Pod that's momentarily Pending. The
`pod-lifecycle` billing reconciler keys on the `runner` container's
`terminated.finishedAt` (the poller/dind are init containers, absent
from `containerStatuses`), so billing still anchors on exactly the
customer job's runtime. macOS keeps the single-container shape (the
Tart VM is the isolation boundary; tart-kubelet projects the token
into it).

**Death-cause backstop:** the same reconciler also re-emits a
runner's final log on an abnormal end — a non-zero/SIGKILLed exit, or
a Pod reaped while still `Running` (the "lost communication" /
torn-down-microVM shape). It reads the `runner` container's tail via
`pods/log` and logs it to the controller's own (durable, long-lived)
stdout before the reap. Without this the trail (the `RUNNER_VITALS`
samples from `vitals.sh` + the streamed `_diag`) lives only in the
kubelet container log, which is GC'd the instant the Pod is deleted —
and `alloy` doesn't reliably win that race on a churning node, so
mid-job deaths otherwise leave nothing in Loki. A clean exit 0 (job
done, or no JIT claimed — and note a workflow that fails its own tests
still exits the runner 0) is skipped, so this fires only for runner
*infrastructure* deaths, not job outcomes.

**Rollout ordering:** ship the runner image carrying `run-job.sh`
+ the poller-mode `dispatch-poll.sh` (and pin
`runnersFleetLinux.pools[].runnerImage` to it) **before** the
controller that creates the split Pod shape. A new controller on an
old image would set `TUIST_RUNNER_JIT_OUTPUT_PATH` against a
dispatch-poll that ignores it and execs the job inside the poller
(token still mounted). The reverse (old controller, new image) is
safe: with the env unset the new script execs the runner in place —
a rollout bridge that can be dropped once every env runs the split
controller.

## dockerd sidecar (Linux pools)

Every Linux runner Pod gets a `dind` native sidecar (k8s ≥ 1.29:
initContainer with `restartPolicy: Always`) running the upstream
`docker:dind` image. The runner container stays unprivileged;
only the sidecar is `privileged: true`, bounded by the Pod's
`kata-qemu` microVM. **Linux pools must set `spec.runtimeClass:
kata-qemu`** — `podtemplate.Build` fails closed (returns an
error, controller logs it and creates no Pod) for a Linux pool
that would get the dind sidecar without it, so the privileged
container can't fall back to the host runc runtime and escape
the microVM boundary. The sidecar image (`runnersController.
dindImage`) is digest-pinned for the same reason: a privileged
container's exact bytes shouldn't move outside review.

Mirrors the ARC `gha-runner-scale-set` sidecar pattern. The
sidecar's `startupProbe` (`exec: docker info`) blocks the runner
container from starting until dockerd is reachable, replacing
what would otherwise be a polling loop on the runner side.
kubelet supervises dockerd — if it crashes, k8s restarts it.

Shape:

- `dind-sock` emptyDir at `/var/run` (both containers) exposes
  `/var/run/docker.sock`.
- `work` emptyDir at `/home/runner/work` (both containers) so
  `docker run -v $PWD:/x` paths resolve the same on either side.
  That path is the `work_folder` the server mints into the JIT
  config, **not** the runner's `<runner root>/_work` default —
  see "Why the work directory is /home/runner/work" below.
- `dind-externals` emptyDir at `/home/runner/actions-runner/externals`
  (sidecar only), filled by the `dind-externals` native sidecar —
  the runner image running `cp -a` out of its own image layer into
  the volume, staged at `/mnt/dind-externals` there so the mount
  doesn't shadow the source. The poller mounts it read-only for the
  copy's marker. See "Why stage externals" below.
- `dind-storage` emptyDir at `/mnt/dind-disk` (sidecar only).
  Plain node-disk emptyDir — holds a sparse `disk.img` the
  sidecar entrypoint loop-mounts as ext4 onto `/var/lib/docker`
  before exec'ing dockerd. See "Why loop-mount" below.
- `DOCKER_HOST=unix:///var/run/docker.sock` injected into the
  runner so the docker CLI hits the sidecar.
- `--group=123` passed to dockerd so the socket GID matches the
  `docker` group baked into the runner image at build time.
- `--default-ulimit nofile=1048576:1048576` passed to dockerd
  so containers it spawns (incl. the buildkit container the
  `docker-container` buildx driver creates) inherit the high
  rlimit. Pair it with `ulimit -n 1048576` in the shell that
  starts dockerd to cover dockerd's own fd budget. Kata's
  microVM kernel defaults nofile=1024; without both, a docker
  build that walks a non-trivial `node_modules` tree EMFILEs.

### Open-file limits for job steps

Job steps get `RLIMIT_NOFILE` soft=hard=1048576, above the 65536
GitHub-hosted runners give. Kata 3.30's guest gave that to every
process; Kata 4.4's gives 2^30, which made each Erlang VM allocate
a 2.1 GB port table at start and OOM 8 GB runners (2026-11-26), so
`run-job.sh` lowers the limit to 1048576 before starting the job.
Docker containers get it from dockerd's `--default-ulimit`.
Runners acceptance fails with `Runner file limits` if job steps
see less than 65536 (`.github/scripts/runners-acceptance/file-limits.sh`).

The limit a file-heavy job actually hits is on the host:
virtiofsd, which serves the Pod's rootfs and volumes to the
guest, holds one host descriptor per inode the guest has cached
and answers EMFILE once its budget is spent, whatever the guest
process's rlimit says. Kata's default budget is about one
million; a server `Seed` job peaked at ~888k cached inodes
(831k of them ClickHouse part files) and intermittently failed
with ClickHouse `Too many open files` (errno 24). Runner hosts
raise the budget through the CAPI provider (`kata_virtiofs.go`,
see `../cluster-api-provider-tuist/AGENTS.md`). The manual
`linux-runners-staging-smoke.yml` `file-budget` job keeps 1.2
million files on the rootfs to prove a host carries it; it is
not in the canary gate because warm Pods started before a host
converged keep the old budget.

### Why stage externals? (job `container:` support)

A workflow that declares `jobs.<id>.container` doesn't run its
steps in the runner container at all: the runner asks dockerd to
create a container and bind-mounts its own directories into it —
the work directory as `/__w`, then `_temp`, `_actions` and `_tool`
under it, `_temp/_github_home` as `/github/home`,
`_temp/_github_workflow` as `/github/workflow`, and `externals` as
`/__e`. Those source paths are resolved by **dockerd**, so they
have to exist in the sidecar's mount namespace, not the runner's,
and docker silently creates an empty directory for any that don't.

Everything but `externals` hangs off the work directory, which the
`work` volume shares with the sidecar. `externals` — the node
runtimes every JS action executes under — ships in the runner
image alone. Without the staged copy every step in the job
container dies on a missing `/__e/node2x/bin/node`.

Same fix ARC ships as `init-dind-externals`, but as a native sidecar
with no startupProbe, so the containers after it start while it
copies. The copy takes 3-6 s on a host booting several sandboxes, and
as a blocking init container it sat in front of every cold boot: a
job that arrives faster than the warm floor waits for the whole boot.
`tuist-cache-volume` is copied first and renamed into place, because
the `dind` sidecar executes it (it waits for that file alone); the
rest follows, then `.tuist-externals-staged`. The poller waits for
that marker before its first claim, so no job starts against a partial
copy, and exits non-zero after 120 s without it, which fails the Pod
early as before when an image stops shipping externals. A restarted
sidecar leaves a finished copy alone, since a job may be running it.

The `dind` startupProbe runs every second (120 s ceiling). dockerd is
up about a second after its container starts, and every container
after it waits for the probe to see that.

### Why the work directory is /home/runner/work

`Tuist.Runners` mints the JIT config with an absolute
`work_folder` — `/home/runner/work` on Linux, `/Users/runner/work`
on macOS — to match GitHub-hosted's layout so on-disk artifacts
that bake absolute paths stay interchangeable between hosted and
self-hosted runs. The runner honors it and **never touches its own
`<runner root>/_work` default**.

So the `work` volume has to be mounted at `/home/runner/work`. Get
this wrong and nothing looks broken from the outside: normal jobs
keep passing, because the runner just writes to a container-local
directory instead of the shared volume. Only `container:` jobs
notice — dockerd bind-mounts a path that doesn't exist on its
side, docker creates it empty, and every step fails. `run:` steps
die first, on a missing `/__w/_temp/<id>.sh`; JS actions die on a
missing `/__w/_actions/<owner>/<repo>/<ref>/dist/index.js`.

Keep the two in sync: the podtemplate constant `workPath` and the
`work_folder` in `Tuist.Runners`. `TestBuild_LinuxDindSharesRunnerWorkDirectory`
pins the constant.

The PTY socket deliberately lives on its own `shell-sock` volume
rather than under the work directory: the runner hands the whole
work tree to a job container as `/__w`, and the runner container's
shell entry point has no business in there.

### Why loop-mount? (the virtio-fs / overlay2 gotcha)

Per upstream kata docs (`docs/how-to/how-to-run-docker-with-
kata.md`), **virtio-fs cannot serve as an overlayfs upper
layer**. overlayfs requires `trusted.overlay.*` xattrs on the
upper, and the host kernel CAP-gates `trusted.*` writes on
virtiofsd's effective uid no matter how virtiofsd is
configured (`--xattr` alone enables the xattr methods but
still hits EPERM on the trusted.* probe; `--xattrmap` is a C-
virtiofsd flag that Rust virtiofsd-rs doesn't accept and
breaks kata sandbox creation if passed). Dockerd silently
detects the failure and falls back to vfs; on vfs, BuildKit's
docker-container driver refuses overlayfs snapshotter and
uses runc-native, which fd-bombs heavy npm trees past any
sane rlimit.

Kata's two recommended workarounds are tmpfs `medium: Memory`
(eats pod RAM proportional to the image cache, and inode-
capped) or a loop-mounted disk image. We pick the loop-mount:
the sidecar entrypoint `truncate`s a sparse 100 GiB file on
the virtio-fs-backed `dind-storage` volume, `mkfs.ext4`s it,
mounts it `-o loop` onto `/var/lib/docker`. Dockerd then sees
a real kernel-native ext4 filesystem inside the kata VM, with
full `trusted.*` xattr support — overlay2 initializes
normally and BuildKit picks the overlayfs snapshotter. The
sparse file only consumes node-disk bytes as written (no pod-
memory tax), and the loop mount is bounded by the
`truncate -s` cap.

The entrypoint needs `mkfs.ext4`, which `docker:*-dind` doesn't
ship. The linux-runner-image `dind` target bakes it in; on an image
without it the entrypoint installs `e2fsprogs` via apk on each boot.
Docker-cache-enabled pools also need GNU `coreutils`: merging retained
BuildKit volumes requires archive copying with xattrs, hard links and sparse
files preserved. BusyBox `cp -a` is insufficient for overlay snapshots. Deploy
this controller change with the runner's BuildKit retention support; an older
sidecar without GNU cp safely withholds such a merge.
StartupProbe failureThreshold bumped from 30 → 60 to absorb
the ~8 s of pre-dockerd setup time.

The sidecar image is pinned via the chart's
`runnersController.dindImage` value and threaded into the
controller as `--dind-image`. The linux-runner-image release
publishes our image as `<version>-dind`; bump the pin to its digest
after changing that Dockerfile stage.

## Pool variants

Linux per-tenant slot sizes are now shape-keyed via Runner
Profiles. `runnersFleetLinux.shapes` in the chart values lists
the `(vcpus, memoryGb)` tuples the fleet exposes; the server
resolves a customer's `runs-on: tuist-<name>` to the matching
shape-keyed `RunnerPool` CR. Keep that list in sync with
`:runner_linux_shapes` in `server/config/config.exs` — same
catalog from two sides.

## Nested virtualization (Android emulators)

A Linux pool with `spec.nestedVirtualization: true` gives its runner
container a usable `/dev/kvm`, so jobs can run hardware-accelerated
x86_64 Android emulators (Gradle Managed Devices, Macrobenchmark).
The Kata microVM stays the isolation boundary; the emulator is a guest
of the job's microVM, not of the host.

Kata's stock guest kernels have no `CONFIG_KVM` and no module support,
so a stock guest never has `/dev/kvm` even though it already sees the
host's `svm`/`vmx` flags (QEMU runs `-cpu host`, and both OVH CPUs run
KVM with nesting on). Three pieces close that:

- **Kernel**: `infra/kata-kvm-kernel/` builds Kata's own x86_64 guest
  kernel with a KVM fragment and publishes it as the
  `kata-kvm-kernel@<kata>-<revision>` release. The CAPI provider installs
  it on every Kata host beside the stock kernels, adds `kernel` to the
  hypervisor's `enable_annotations` through a Kata `config.d` drop-in,
  verifies the host allows nesting on the current boot, and only then
  labels the node `tuist.dev/kata-kvm=true` (`reconcileLinuxKataKVM`).
- **Pod**: `podtemplate.Build` stamps
  `io.katacontainers.config.hypervisor.kernel` with the stable kernel
  path, requests one `devices.tuist.dev/kvm` on the runner container
  only, and adds the KVM label to the nodeSelector. `fleetNodeSelector`
  adds the same label, so reservations and placement caps reason about
  the KVM hosts only. Build refuses the flag outside `os: linux` +
  `kata-qemu`: under runc, `/dev/kvm` would be the host's device.
- **Device**: `cmd/kvm-device-plugin` (shipped in the controller image,
  DaemonSet `kvm-device-plugin.yaml`, on `tuist.dev/kata-kvm=true` hosts
  only) advertises the resource and answers allocations with the CDI
  device `tuist.dev/kvm=kvm`, which containerd resolves from the spec the
  plugin writes to `/var/run/cdi`. The Kata shim passes the resulting
  `linux.devices` entry to the agent unchanged; the agent creates
  10:232 in the guest, which is the guest kernel's KVM. CDI rather than
  a plain device spec because of the mode: from a device spec, containerd
  copies the host node's 0660 and host kvm gid, which the runner user
  cannot open; the CDI spec sets 0666 on the container's node and leaves
  the host's `/dev/kvm` untouched.

Docker's sidecar has a separate `/dev`. For nested pools its existing
privileged entrypoint creates the guest's 10:232 device with mode 0666
before starting dockerd (including the cache-volume supervisor path).
`docker run --device /dev/kvm` and job-container `options` can then forward
it to unprivileged containers. Do not allocate a second plugin resource to
the sidecar: both containers share the Kata guest kernel and a second
allocation would halve effective Pod capacity. KVM setup failure must
prevent dockerd startup. The nested runtime revision includes this change
so bounded idle rollout replaces old templates without stopping active jobs.

Managed environments enable KVM on every Linux pool through
`runnersFleetLinux.nestedVirtualization.defaultEnabled`; ordinary Runner
Profiles need no special capability or dispatch label. The self-hosted default
stays off. Explicit pool/shape overrides remain available. Turning the default
off keeps the plugin installed and rolls idle Pods back to the stock kernel;
claimed/running jobs finish unchanged. The kernel choice participates in the
existing RuntimeClass revision used by bounded idle rollout.

The device plugin reads only its Node (RBAC permits `get nodes`) and advertises
one shared allocation per allocatable Pod slot, refreshing every 30 seconds.
There is no separate KVM concurrency budget; CPU, memory and kubelet Pod
capacity remain the limits. API refresh errors preserve the last known count;
initial discovery fails closed. Host `/dev/kvm` health still controls device
health independently. Exposing the guest device does not create a nested VM;
only workloads using KVM incur nested execution costs.

The managed deploy runs `.github/scripts/runner-kvm-prepare.sh` before switching
pools. It stages the resolved provider image and Helm-owned plugin resources,
waits for rollout, then requires current-boot KVM proof and sufficient healthy
allocations on every Ready, schedulable host in each affected fleet. Failure
leaves the additive prerequisites in place and existing pools unchanged. A new
cluster without runner hosts uses normal bootstrap plus the Pod node selector.
Turning the default off bypasses preparation, so rollback works during an outage.

The guest KVM interface exercises host nested-virtualization handling; the Kata
VM remains the isolation boundary. Keep host and guest kernels current. The
pool flag is a rollout control, not a complete security boundary: the stock
kernel lacks KVM, but its guest CPU already exposes virtualization extensions.

Verified (2026-10-16): with the stock guest kernel, the injected node
exists and `open` fails `ENODEV` (the guest device cgroup does not
block it); with the KVM kernel, a non-root user opens it and creates a
VM, and the emulator's `-accel-check` passes. Nesting depth matters for
benchmarks: on our bare metal an emulator in Kata is two levels deep, the
same as an emulator on a hosted CI VM.

Measured on the staging OVH host (Ryzen 7 9700X), 4 vCPU, API 34 x86_64
Pixel 6, emulator directly on the host vs in an unprivileged Kata Pod on the
KVM kernel with `/dev/kvm` from the plugin: cold boot 15.1 s vs 28.7 s;
Macrobenchmark `timeToInitialDisplayMs` (15 cold starts, first excluded)
median 504 ms vs 733 ms with CV 4.1% vs 5.0%. Nesting costs roughly 1.5 to
2x in absolute time but barely widens the spread, so baseline comparisons
stay meaningful as long as baseline and candidate run on the same pool. A
runc Pod running the same workload needs more memory than the Kata one,
because the emulator's host-side QEMU memory and page cache count against
the container there.

The normal runner-pool path passed on 2026-10-27 in
[run 40478493276](https://github.com/tuist/tuist/actions/runs/40478493276), after
deploying over staging's live Kura rehearsal. The provider automatically set
`KataKVMReady` and the node label, the device plugin advertised 16 slots, and
the queued workflow ran as UID 1000 with KVM acceleration. The committed
[`android-smoke` fixture](../kata-kvm-kernel/android-smoke/AGENTS.md) passed
both Gradle Managed Device instrumentation and all 15 Macrobenchmark cold starts.

## Exclusive CPUs

A Linux `kata-qemu` pool with `spec.exclusiveCPUs: true` gets whole cores per
Pod: `podtemplate.Build` puts the pool's CPU and memory on the Pod
(`.spec.resources`, requests equal to limits) instead of the runner container,
gives no container CPU or memory of its own, and adds the
`tuist.dev/pod-level-resource-managers=true` node selector, which the CAPI
provider sets on Kata hosts running kubelet v1.36's pod-level resource
managers. `fleetNodeSelector` adds the same label. Build refuses an odd or
fractional CPU count, since the hosts allocate whole two-thread cores.

Keep every container free of its own CPU and memory: a container with its own
Guaranteed CPU takes an exclusive slice out of the budget and leaves the others
on an empty shared pool, which the kubelet rejects. Never give a Pod with a
Pod-level budget a `devices.tuist.dev/kvm` request: kubelet's pod-level
admission skips device allocation and can panic on concurrent starts
(kubernetes/kubernetes#143490). A pool with both `exclusiveCPUs` and
`nestedVirtualization` gets `/dev/kvm` from `cmd/kvm-nri-plugin` instead, a
containerd NRI plugin (`internal/kvmnri`) that adds the device to the
containers a kata-qemu Pod in the runners namespace names in
`tuist.dev/kvm-containers`. Build sets that annotation to `poller,runner`,
requests no device, and has the poller exit before claiming a job when
`/dev/kvm` is missing, since a stopped plugin adds nothing. dind keeps creating
the guest's node with `mknod`. Helm combines the two only with
`runnersFleetLinux.nestedVirtualization.nri.enabled`, which deploys the
DaemonSet. Code that sizes a Pod
(`podFootprint`, `podMemory`, `allocationPodMemory`) must read the Pod-level
budget when it is set, or a running job looks nearly free.
`isStaleExclusiveCPUs` rolls idle Pods when a pool turns the flag on or off.
Never restart the kubelet on a host running these Pods, idle ones included: the
restarted kubelet leaks their cores and fails its next start
(kubernetes/kubernetes#140989). Cordon the host and wait until its runner Pods
are gone first. The CAPI provider holds kubelet config re-pushes on such hosts
for the same reason, and the check counts a runner Pod with a Pod-level CPU
budget, so keep that budget only on exclusive-CPU Pods.
Why and how to roll it out: `infra/cluster-api-provider-tuist/docs/exclusive-runner-cpus.md`.

- `guestVCPUs` (exclusive pools only) appends `maxcpus=` to the Pod's Kata
  `kernel_params` so the guest runs one vCPU per pinned core; set
  `pod.cpuMilli` to twice the vCPUs. `isStaleExclusiveCPUs` compares only the
  `maxcpus=` value, so changing it rolls idle Pods. See
  `../cluster-api-provider-tuist/docs/exclusive-runner-cpus.md`.

## Linux cache volumes

Local reflink image clones are implemented in
[`../runner-cache`](../runner-cache/AGENTS.md) and `cmd/cache-volumes`.
They share journal and object-storage publication with the macOS APFS backend. The agent image includes ext4/loop tooling, with no Ceph dependency.
See [host setup and rollout](cache-volumes.md).
RunnerPool `cacheVolumeRoot`/`cacheVolumeURL` enable UID-scoped host mounts in
runner and DinD, guarded by Kata. Prefer the storage-readiness node label without
requiring it: unavailable cache storage must not block ordinary Linux jobs. Incoming
mount propagation must work through Kata. Staging has verified GitHub native and
ordinary Docker jobs, Buildkite native commands, and GitLab shell jobs. Keep
the remaining operational validation limits explicit in the rollout guide.
Mount revision changes use the existing bounded idle rollout. No account-wide
cache root or infrastructure credential crosses into workflow containers.

RunnerPool `dockerCache` (chart `runnersFleetLinux.cacheVolumes.dockerCache`, with
`pools` limiting it to named pools during a rollout) moves each job's dockerd onto
its repository's Docker cache volume: the dind sidecar runs dockerd under the
`tuist-cache-volume dind` supervisor with `--max-concurrent-downloads=8`, and the
runner gets `TUIST_DOCKER_CACHE=1`. It needs cache volumes. With the field off the
sidecar's command is byte for byte what it was (`TestDockerCacheOffKeepsTheSidecarCommand`):
any change to it replaces every Pod of the pools it covers. Staging and production
enable it on every Linux pool and keep it as the off switch, while the per-account
`:runner_docker_cache` flag decides who gets a cache (canary qualifies its default Linux shape before production enablement).
The agent serves `/docker`, `/docker-seen` and `/docker-merge`; see [Docker cache volumes](cache-volumes.md#docker-cache-volumes).

Managed production enables custom volumes on normal deployment. The agent image
ships the bounded filesystem provisioning script, invoked by an opt-in privileged
init container in the host mount namespace. Existing/replacement nodes converge
before the agent can advertise readiness. Provisioning reserves 200 GB, retains
40 GB host headroom, and refuses nonempty paths, foreign mounts, symlinks, and
size changes. Controller and agent share a release version; the component release
tag is published only after both images exist.

- Cache volume action distribution and implemented Buildkite/GitLab adapters are
  documented in [cache-volume-integrations.md](cache-volume-integrations.md).
  Do not enable provider allocation by removing the GitHub filter alone; require
  verified provider/instance identity and publication policy first.

The real cache-filesystem CI job runs on `ubuntu-latest`, outside Kata's minimal
kernel, because the node agent is a host workload. Keep it a required image-build
dependency. Manual branch image builds publish only commit tags; `latest` is
reserved for main.

- Cache-enabled Linux pods run a descriptor-based mount broker in the existing privileged DinD sidecar. The runner and Docker job containers retain their existing privileges and separate PID namespaces; only their pod-scoped work socket and cache subtree are shared. Update the cache revision when changing this wiring and validate against the matching runner image.

Cache-agent metrics use a separate port 9091, annotated for Alloy discovery and
allowed only from the observability namespace. Keep acquisition on 8090 scoped
to runner pods. Low-cardinality phase/source/result counters and histograms cover
restoration, publication and bounded prefetch; never label metrics with lease IDs,
cache keys, paths or signed URLs. Non-production retains these metrics for recovery
drills. See `cache-volumes.md` for queries and rollout evidence.
The September 28 repeat-CI and recovery drill results are recorded in
`cache-volume-validation.md`; distinguish measured workload gains from prefetch
behavior that still needs production observation.
