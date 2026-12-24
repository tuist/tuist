// Package metrics holds the runners-controller's custom Prometheus
// collectors. They register against controller-runtime's global
// registry, so they're scraped on the manager's existing
// `--metrics-bind-address` endpoint alongside the controller-runtime
// and Go runtime metrics.
//
// These exist because alive/desired replica counts only show the pool
// converging to its target — they can't reveal that the target itself
// was squeezed below the configured warm floor by the compute allocator.
// That squeeze is the leading indicator for cold boots, so it gets its
// own series.
package metrics

import (
	"time"

	"github.com/prometheus/client_golang/prometheus"
	ctrlmetrics "sigs.k8s.io/controller-runtime/pkg/metrics"
)

const (
	poolLabel            = "pool"
	phaseLabel           = "phase"
	reasonLabel          = "reason"
	fleetSelectorLabel   = "fleet_selector"
	operatingSystemLabel = "operating_system"
	outcomeLabel         = "outcome"
)

var podPhaseLabels = []string{"Pending", "Running", "Unknown"}
var admissionBlockReasons = []string{"fleet_cap", "no_healthy_node", "fleet_view_error"}
var fleetNodeFilterReasons = []string{"unschedulable", "not_ready", "memory_pressure", "disk_pressure", "pid_pressure", "private_network"}
var podStartTimeoutReasons = []string{"poller_not_started", "unschedulable"}

var (
	// target is the per-pool replica count the autoscaler policy wants
	// BEFORE the compute allocator apportions shared capacity
	// (scaling.DesiredReplicas). Pair with `allocated` to see how much
	// of the ask the shared-capacity allocator could fund this tick.
	target = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_autoscaler_target_replicas",
		Help: "Per-pool replicas the autoscaler policy wants before compute allocation (DesiredReplicas).",
	}, []string{poolLabel})

	// allocated is what the pool got after AllocateCompute split the
	// shared capacity domain across sibling shapes — the value patched
	// to spec.replicas. Equals `target` when the pool isn't contended
	// (or the allocator fell back to the per-pool policy).
	allocated = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_autoscaler_allocated_replicas",
		Help: "Per-pool replicas granted after compute allocation (patched to spec.replicas).",
	}, []string{poolLabel})

	// warmDeficitReplicas is the warm-pool capacity the allocator
	// wanted to fund for this pool but couldn't because the shared
	// domain was contended: the part of (load + minWarmPoolFloor),
	// capped at the pool's target, left unfunded. >0 means the shape's
	// warm buffer is being reaped toward its raw load, so the next
	// demand burst on it pays cold-start. This is the leading indicator
	// for cold boots that alive/desired can't surface.
	warmDeficitReplicas = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_autoscaler_warm_deficit_replicas",
		Help: "Warm-pool replicas the compute allocator could not fund under capacity contention (cold-boot risk).",
	}, []string{poolLabel})

	// minWarmFloor mirrors the configured
	// spec.autoscaling.minWarmPoolFloor so a dashboard can chart
	// configured-vs-funded warm pool from a single source.
	minWarmFloor = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_autoscaler_min_warm_floor_replicas",
		Help: "Configured minWarmPoolFloor per pool (spec.autoscaling.minWarmPoolFloor).",
	}, []string{poolLabel})

	// learnedWarmFloor is the server's learned floor for the pool before
	// the pool's cap; learnedWarmSpare is what the pool keeps from it.
	// The gap between them is the cap binding.
	learnedWarmFloor = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_autoscaler_learned_warm_floor_replicas",
		Help: "Warm floor the server learned from the pool's job bursts, before spec.autoscaling.maxLearnedWarmPoolFloor.",
	}, []string{poolLabel})
	learnedWarmSpare = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_autoscaler_learned_warm_spare_replicas",
		Help: "Idle replicas the pool keeps above load from its learned floor, after spec.autoscaling.maxLearnedWarmPoolFloor.",
	}, []string{poolLabel})

	// rollingPods is how much of a pool's serving capacity is unavailable
	// during a roll: drain-eligible stale-image Pods plus current-template
	// idle Pods that are not warm. The latter deliberately includes
	// ordinary scale-up, matching Deployment-style maxUnavailable
	// semantics. This is the throttled quantity and must stay <= rollCap.
	rollingPods = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_pool_rolling_pods",
		Help: "Unavailable serving capacity during a Pod-template roll per pool.",
	}, []string{poolLabel})

	// stalePods is how many alive Pods still use a superseded image or
	// RuntimeClass revision. It decreases to 0 as the roll completes.
	// Stuck above 0 while rollingPods is pinned means unavailable
	// current-template capacity is intentionally pausing the rollout.
	stalePods = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_pool_stale_pods",
		Help: "Alive Pods still on a superseded image or RuntimeClass revision per pool.",
	}, []string{poolLabel})

	// rollCap is the computed concurrency ceiling:
	// max(1, floor(MaxConcurrentPercent/100 * replicas)). Exported so a
	// dashboard/alert can compare rollingPods against the cap without
	// re-deriving the policy.
	rollCap = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_pool_roll_concurrency_cap",
		Help: "Max Pods allowed mid-roll at once per pool (max(1, floor(pct/100 * replicas))).",
	}, []string{poolLabel})

	phaseReplicas = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_pool_phase_replicas",
		Help: "Alive runner Pods per pool and Kubernetes phase.",
	}, []string{poolLabel, phaseLabel})

	// oldestPendingPodAge is how long the pool's least-recently-created
	// un-Running Pod has been waiting. **darwin pools only** — see the
	// caller in runnerpool_controller.go. On a Tart pool, Pending means
	// the VM isn't up, so this is the boot path's equivalent of queue
	// age: tens of seconds normally, unbounded when a host stalls mid
	// image-pull. On a Linux pool, Pending is the healthy steady state
	// (the dispatch poller is an init container), so the same reading
	// would peg every idle pool at its warm-pool age.
	//
	// The count in phaseReplicas cannot substitute. A pool that keeps
	// one Pod Pending because it is steadily replacing single-shot
	// runners reads the same as a pool with one Pod wedged for hours —
	// only the age separates them. tart-kubelet's provision histogram
	// cannot either: it is observed when a VM finally starts, so a Pod
	// that never boots is absent from it entirely.
	oldestPendingPodAge = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_pool_oldest_pending_pod_age_seconds",
		Help: "Age of a darwin pool's oldest alive Pod that has not reached Running (0 when none).",
	}, []string{poolLabel})

	// Claimed jobs, occupied runners, and queued jobs are the server's
	// demand signals. Occupied remains high through post-job cache and
	// teardown work after the GitHub completion webhook releases the
	// claim.
	claimedJobs = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_autoscaler_claimed_jobs",
		Help: "Jobs currently claimed by a runner Pod in this pool (server signal).",
	}, []string{poolLabel})

	occupiedRunners = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_autoscaler_occupied_runners",
		Help: "Runner Pods currently holding fleet capacity, including post-job cache and teardown work (server signal).",
	}, []string{poolLabel})

	queuedJobs = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_autoscaler_queued_jobs",
		Help: "Jobs waiting for a runner Pod in this pool (server signal).",
	}, []string{poolLabel})

	// idleReplicas is how many current-template Pods are alive, unclaimed,
	// and actually able to take work right now. On darwin that means
	// Running: a Pod still waiting for a Mac mini has no VM and is not
	// capacity, however long it has been alive. On Linux it includes
	// Pending, which is where a warm dispatch poller spends its whole
	// idle life. See isWarmCapacity in the RunnerPool reconciler.
	//
	// Pair with queuedJobs to detect dispatch starvation. `queued > 0 AND
	// idle > 0`, sustained, is a contradiction in a healthy fleet: an idle
	// warm Pod polls dispatch continuously, so queued work should reach it
	// within a poll interval. Sustained overlap means dispatch is not
	// serving this pool despite capacity being available, which is the
	// starvation signature that no other series can express — phaseReplicas
	// counts a warm idle Pod and a Pod running a customer job identically,
	// and oldestPendingPodAge only sees Pods that never booted, not booted
	// Pods that never received work.
	idleReplicas = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_pool_idle_replicas",
		Help: "Alive current-template runner Pods with no claim and able to take work.",
	}, []string{poolLabel})

	pendingProvisioningPods = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_pool_pending_provisioning_pods",
		Help: "Linux Kata runner Pods waiting for their dispatch poller to start, including local create reservations not yet observed by the cache.",
	}, []string{poolLabel})

	admissionBlockedTotal = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "tuist_runners_pool_admission_blocked_total",
		Help: "Runner reconciliations that left a replica gap because Linux Kata provisioning admission was blocked.",
	}, []string{poolLabel, reasonLabel})

	fleetReadyNodes = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_fleet_ready_nodes",
		Help: "Ready, schedulable, pressure-free nodes contributing capacity to a runner fleet.",
	}, []string{fleetSelectorLabel, operatingSystemLabel})

	fleetFilteredNodes = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_fleet_filtered_nodes",
		Help: "Runner-fleet nodes excluded from capacity or provisioning admission, grouped by reason.",
	}, []string{fleetSelectorLabel, operatingSystemLabel, reasonLabel})

	fleetProvisioningCeiling = prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "tuist_runners_fleet_provisioning_ceiling",
		Help: "Concurrent Linux Kata sandbox starts a runner fleet allows: the per-node budget times its healthy node count. Compare with the sum of tuist_runners_pool_pending_provisioning_pods to see how much of the ceiling is in use.",
	}, []string{fleetSelectorLabel, operatingSystemLabel})

	podStartTimeoutsTotal = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "tuist_runners_pool_pod_start_timeouts_total",
		Help: "Linux runner Pods reaped after the start timeout: bound Pods whose dispatch poller did not start (poller_not_started), and unplaced Pods a queued job was waiting for (unschedulable). Warm spares the scheduler could not place are not counted.",
	}, []string{poolLabel, reasonLabel})

	stuckTerminationsTotal = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "tuist_runners_pool_stuck_terminations_total",
		Help: "Runner Pods force-deleted after kubelet did not finish terminating them within the grace period. A non-zero rate means sandboxes are leaking on their nodes.",
	}, []string{poolLabel})

	// runnerTerminationsTotal counts finished runner Pods by how their
	// runner ended, recorded once per Pod when the controller reaps it.
	// `clean` is a runner that exited 0 (a job or an idle recycle alike);
	// everything else is a runner that died, which a job's own failure does
	// not cause. Read the non-clean share per pool after a runner image
	// release: a rise on one pool points at its image.
	runnerTerminationsTotal = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "tuist_runners_pool_runner_terminations_total",
		Help: "Finished runner Pods by how the runner ended: clean, error, oom_killed, signal, logd_wedged, tart_failed or unreported.",
	}, []string{poolLabel, outcomeLabel})

	preemptedPodsTotal = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "tuist_runners_pool_preempted_pods_total",
		Help: "Idle runner Pods retired ahead of the scale-down cooldown because a sibling pool on the same fleet had queued jobs the scheduler could not place.",
	}, []string{fleetSelectorLabel, poolLabel})
)

func init() {
	ctrlmetrics.Registry.MustRegister(target, allocated, warmDeficitReplicas, minWarmFloor, learnedWarmFloor, learnedWarmSpare, rollingPods, stalePods, rollCap, phaseReplicas, oldestPendingPodAge, claimedJobs, occupiedRunners, queuedJobs, idleReplicas, pendingProvisioningPods, admissionBlockedTotal, fleetReadyNodes, fleetFilteredNodes, fleetProvisioningCeiling, podStartTimeoutsTotal, stuckTerminationsTotal, preemptedPodsTotal, runnerTerminationsTotal)
}

// RecordAllocation publishes one pool's allocation outcome for this
// reconcile tick. `load` is occupied+queued, `floor` is
// minWarmPoolFloor, `warmSpare` is the idle runners the pool keeps above
// load (the larger of `floor` and the learned spare), `targetReplicas` is
// the pre-allocation DesiredReplicas, `allocatedReplicas` is the
// post-allocation value patched to spec.replicas.
func RecordAllocation(pool string, load, floor, warmSpare, targetReplicas, allocatedReplicas int32) {
	target.WithLabelValues(pool).Set(float64(targetReplicas))
	allocated.WithLabelValues(pool).Set(float64(allocatedReplicas))
	minWarmFloor.WithLabelValues(pool).Set(float64(floor))
	warmDeficitReplicas.WithLabelValues(pool).Set(float64(warmDeficit(load, warmSpare, targetReplicas, allocatedReplicas)))
}

// RecordLearnedWarmFloor publishes the server's learned floor for a pool
// and the spare the pool keeps from it after `maxLearnedWarmPoolFloor`.
func RecordLearnedWarmFloor(pool string, learned, spare int32) {
	learnedWarmFloor.WithLabelValues(pool).Set(float64(learned))
	learnedWarmSpare.WithLabelValues(pool).Set(float64(spare))
}

// RecordDemand publishes the server's demand signals for a pool as
// separate series. Called on every autoscaler tick, including when the
// compute allocator falls back to the per-pool target, so the signals stay
// live even while allocation is degraded.
func RecordDemand(pool string, claimed, occupied, queued int32) {
	claimedJobs.WithLabelValues(pool).Set(float64(claimed))
	occupiedRunners.WithLabelValues(pool).Set(float64(occupied))
	queuedJobs.WithLabelValues(pool).Set(float64(queued))
}

// RecordIdleReplicas publishes the pool's unclaimed warm Pod count.
// Callers pass 0 rather than skipping the call so the gauge drains when
// a pool goes fully busy, instead of holding its last sample.
func RecordIdleReplicas(pool string, idle int) {
	if idle < 0 {
		idle = 0
	}
	idleReplicas.WithLabelValues(pool).Set(float64(idle))
}

func RecordPendingProvisioningPods(pool string, pending int) {
	if pending < 0 {
		pending = 0
	}
	pendingProvisioningPods.WithLabelValues(pool).Set(float64(pending))
}

func RecordAdmissionBlocked(pool, reason string) {
	admissionBlockedTotal.WithLabelValues(pool, reason).Inc()
}

func RecordFleetNodes(fleetSelector, operatingSystem string, ready int, filtered map[string]int) {
	if ready < 0 {
		ready = 0
	}
	fleetReadyNodes.WithLabelValues(fleetSelector, operatingSystem).Set(float64(ready))
	for _, reason := range fleetNodeFilterReasons {
		fleetFilteredNodes.WithLabelValues(fleetSelector, operatingSystem, reason).Set(float64(filtered[reason]))
	}
}

// RecordFleetProvisioningCeiling publishes the fleet's derived concurrent-start
// budget. It moves with the healthy node count, so a drop without a
// configuration change means nodes left the fleet.
func RecordFleetProvisioningCeiling(fleetSelector, operatingSystem string, ceiling int) {
	if ceiling < 0 {
		ceiling = 0
	}
	fleetProvisioningCeiling.WithLabelValues(fleetSelector, operatingSystem).Set(float64(ceiling))
}

func RecordPodStartTimeout(pool, reason string) {
	podStartTimeoutsTotal.WithLabelValues(pool, reason).Inc()
}

// RecordRunnerTermination counts one reaped runner Pod by how its runner
// ended (see runnerTerminationsTotal for the outcomes).
func RecordRunnerTermination(pool, outcome string) {
	runnerTerminationsTotal.WithLabelValues(pool, outcome).Inc()
}

// RecordStuckTermination counts a Pod the controller force-deleted because
// kubelet never finished terminating it. Distinct from the start-timeout
// counter on purpose: that one means a sandbox failed to come up, this one
// means one failed to go down and may still be holding its node.
func RecordStuckTermination(pool string) {
	stuckTerminationsTotal.WithLabelValues(pool).Inc()
}

// RecordPreemption counts an idle runner a pool gave up for a starved
// sibling on the same fleet.
func RecordPreemption(fleetSelector, pool string) {
	preemptedPodsTotal.WithLabelValues(fleetSelector, pool).Inc()
}

// RecordRoll publishes a pool's Pod-template rollout progress for this
// reconcile tick: unavailable serving capacity, stale Pods remaining,
// and the concurrency cap. Steady state reports rolling=0, stale=0.
func RecordRoll(pool string, rolling, stale, capacity int) {
	rollingPods.WithLabelValues(pool).Set(float64(rolling))
	stalePods.WithLabelValues(pool).Set(float64(stale))
	rollCap.WithLabelValues(pool).Set(float64(capacity))
}

// RecordPodPhases publishes the pool's alive Pod count by Kubernetes
// phase. Missing phase buckets are explicitly set to 0 so the dashboard
// does not keep stale last_value samples after a pool drains.
func RecordPodPhases(pool string, pending, running, unknown int) {
	phaseReplicas.WithLabelValues(pool, "Pending").Set(float64(pending))
	phaseReplicas.WithLabelValues(pool, "Running").Set(float64(running))
	phaseReplicas.WithLabelValues(pool, "Unknown").Set(float64(unknown))
}

// RecordOldestPendingPodAge publishes how long the pool's oldest
// un-Running Pod has been waiting. Callers pass 0 when the pool has
// none, rather than skipping the call, so the gauge drains instead of
// holding its last non-zero sample forever.
func RecordOldestPendingPodAge(pool string, age time.Duration) {
	seconds := age.Seconds()
	if seconds < 0 {
		seconds = 0
	}
	oldestPendingPodAge.WithLabelValues(pool).Set(seconds)
}

// ClearAutoscaler drops the autoscaler-owned series for a pool. Safe
// to call for an unknown pool.
func ClearAutoscaler(pool string) {
	target.DeleteLabelValues(pool)
	allocated.DeleteLabelValues(pool)
	warmDeficitReplicas.DeleteLabelValues(pool)
	minWarmFloor.DeleteLabelValues(pool)
	learnedWarmFloor.DeleteLabelValues(pool)
	learnedWarmSpare.DeleteLabelValues(pool)
	claimedJobs.DeleteLabelValues(pool)
	occupiedRunners.DeleteLabelValues(pool)
	queuedJobs.DeleteLabelValues(pool)
}

// ClearRunnerPool drops the primary RunnerPool reconciler's series for
// a pool. Safe to call for an unknown pool.
func ClearRunnerPool(pool string) {
	rollingPods.DeleteLabelValues(pool)
	stalePods.DeleteLabelValues(pool)
	rollCap.DeleteLabelValues(pool)
	oldestPendingPodAge.DeleteLabelValues(pool)
	idleReplicas.DeleteLabelValues(pool)
	pendingProvisioningPods.DeleteLabelValues(pool)
	for _, reason := range admissionBlockReasons {
		admissionBlockedTotal.DeleteLabelValues(pool, reason)
	}
	for _, reason := range podStartTimeoutReasons {
		podStartTimeoutsTotal.DeleteLabelValues(pool, reason)
	}
	for _, phase := range podPhaseLabels {
		phaseReplicas.DeleteLabelValues(pool, phase)
	}
	preemptedPodsTotal.DeletePartialMatch(prometheus.Labels{poolLabel: pool})
}

// Clear drops all pool series when the RunnerPool object is gone. Safe
// to call for an unknown pool.
func Clear(pool string) {
	ClearAutoscaler(pool)
	ClearRunnerPool(pool)
}

// warmDeficit is the warm-pool capacity the compute allocator wanted to
// fund but couldn't under contention. The allocator funds real load
// (occupied+queued) inviolably, then the warm floor above it; the floor
// is what yields first. So the deficit is the floor portion — (load +
// floor), capped at the pool's target — left unfunded by `allocated`.
// Headroom (the speculative p95 buffer above the floor) is excluded:
// only the warm *guarantee* counts toward cold-boot risk.
func warmDeficit(load, floor, target, allocated int32) int32 {
	if load < 0 {
		load = 0
	}
	if floor < 0 {
		floor = 0
	}
	want := load + floor
	if want > target {
		want = target
	}
	// Measure only the warm-floor shortfall. The allocator funds load
	// inviolably, so clamp `allocated` up to `load` first — a
	// (degenerate) allocated < load is load starvation, a different
	// signal surfaced by Pending/unschedulable Pods, not warm-pool
	// reaping.
	funded := allocated
	if funded < load {
		funded = load
	}
	deficit := want - funded
	if deficit < 0 {
		deficit = 0
	}
	return deficit
}
