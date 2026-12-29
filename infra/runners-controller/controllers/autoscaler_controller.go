package controllers

import (
	"context"
	"errors"
	"fmt"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/go-logr/logr"
	corev1 "k8s.io/api/core/v1"
	nodev1 "k8s.io/api/node/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/util/workqueue"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/builder"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/controller"
	"sigs.k8s.io/controller-runtime/pkg/controller/priorityqueue"
	"sigs.k8s.io/controller-runtime/pkg/event"
	"sigs.k8s.io/controller-runtime/pkg/handler"
	"sigs.k8s.io/controller-runtime/pkg/log"
	"sigs.k8s.io/controller-runtime/pkg/predicate"
	"sigs.k8s.io/controller-runtime/pkg/reconcile"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/internal/metrics"
	"github.com/tuist/tuist/infra/runners-controller/internal/podtemplate"
	"github.com/tuist/tuist/infra/runners-controller/internal/scaling"
)

// fleetNodePoolLabel is the node label Linux runner Pods select on
// (`node.cluster.x-k8s.io/pool=<FleetSelector>`). Summing allocatable
// memory across nodes carrying this label for a pool's FleetSelector
// gives the memory budget the pool's shapes compete for.
const fleetNodePoolLabel = "node.cluster.x-k8s.io/pool"

// macosFleetLabel + nodeOSLabel identify the Mac mini hosts
// claimed by a macOS RunnerPool's fleetSelector. tuist.dev/fleet is
// stamped by the runners-fleet's MachineDeployment (and matched by
// the macOS runner Pods' nodeSelector); kubernetes.io/os=darwin
// filters out any cross-OS noise. Summing what these nodes can
// actually admit gives the slot budget the macOS Xcode pools compete
// for.
//
// nodeOSLabel is not macOS-only: the reservation path pairs it with
// fleetNodePoolLabel to address the Linux fleet's bare-metal hosts.
//
// One fleet label can span several MachineDeployments — that is how a
// mixed-SKU fleet is expressed (M2-L at one guest per host next to
// M4-XL at two), so the node set behind a fleetSelector is NOT
// homogeneous and its capacity is not its cardinality.
const (
	macosFleetLabel   = "tuist.dev/fleet"
	nodeOSLabel       = "kubernetes.io/os"
	macosNodeOSDarwin = "darwin"
)

// defaultMemReserveFraction is the share of a node pool's allocatable
// memory kept usable for runner Pods. The remainder is slack for
// system DaemonSets (Cilium, kube-proxy replacement, node-exporter)
// and kata per-sandbox overhead that doesn't show up in Pod requests.
const defaultMemReserveFraction = 0.90

var errPodCostUnavailable = errors.New("per-Pod cost unavailable")

// AutoscalerReconciler reconciles autoscaling-enabled RunnerPools.
// On a 5-second cadence (RequeueAfter), it:
//
//  1. fetches load signals from the Tuist server for the pool's
//     fleet name,
//  2. computes the desired replicas using the pool's policy knobs
//     (`spec.autoscaling.minWarmPoolFloor` / `maxReplicas`),
//  3. patches `spec.replicas` to the new value when it changes, and
//  4. stamps `status.lastScaleDownAt` on scale-down so the
//     cooldown gate fires next time.
//
// Pod count convergence is the RunnerPoolReconciler's job — this
// reconciler only adjusts the target. Decoupling lets each handle
// what it's best at: this one polls + does policy math; the other
// one watches the cluster and converges Pods.
//
// Pod-level only. Bare-metal Host count (the CAPI MachineDeployment
// replicas) stays operator-managed via the cluster topology because
// Hetzner Robot hosts are monthly-billed and can't be auto-ordered.
type AutoscalerReconciler struct {
	client.Client
	Scheme *runtime.Scheme

	// SignalsClient fetches load signals from the Tuist server.
	// Injected so tests can stand up an httptest.Server without
	// reaching for in-cluster machinery.
	SignalsClient *scaling.Client

	// PollInterval is the RequeueAfter for autoscaling-enabled
	// pools. Default 5s — fast enough that a queued workflow_job
	// lands on a freshly scaled Pod within one tick, low enough on
	// server load (one signals query per pool per tick) that it
	// disappears under the dispatch-poll traffic. Tests override
	// to milliseconds to keep them fast.
	PollInterval time.Duration

	// Now defaults to time.Now; overridable for deterministic
	// cooldown tests.
	Now func() time.Time

	// MemReserveFraction is the share of a Linux node pool's
	// allocatable memory the compute allocator may hand to runner Pods.
	// Defaults to defaultMemReserveFraction. 0 (unset) uses the
	// default; set explicitly in tests.
	MemReserveFraction float64

	// SandboxesNamespace is where sandbox daemons run, whose memory is
	// kept out of the Linux fleet's budget (see sandboxes.go). Empty
	// when the chart runs no sandboxes.
	SandboxesNamespace string

	// ImageBuildsNamespace lists, comma-separated, the namespaces where
	// the server runs account image builders (conversions and Dockerfile
	// builds), kept out of the Linux fleet's budget (see
	// image_builds.go). Empty when account images are off.
	ImageBuildsNamespace string

	// ExecutionFloorSlots is the remote execution pool's fleet-wide floor
	// in VM slots (see execution_allocation.go). 0 leaves remote execution
	// workers out of the compute allocator.
	ExecutionFloorSlots int32

	// ExecutionMaxLearnedFloorSlots caps the remote execution floor the
	// server learns from the accounts' recent builds
	// (Signals.RemoteExecutionFloorSlots), which raises the floor above
	// ExecutionFloorSlots while a batch of builds runs. 0 ignores it.
	ExecutionMaxLearnedFloorSlots int32

	// ExecutionSlotBytes is one remote execution slot's memory. 0 uses
	// the chart's 4160 MiB.
	ExecutionSlotBytes int64

	// ReservationsNamespace, when set, is where the manager caches macOS
	// sandbox reservation Pods; a new one reconciles the darwin pools at
	// once instead of on the next poll.
	ReservationsNamespace string

	// APIReader is an uncached reader for the sandbox daemons, which live
	// outside the namespace the manager caches. Nil falls back to Client.
	APIReader client.Reader

	// clusterPods shares the uncached reads of every Pod in the cluster
	// among the workers (see cluster_pods.go).
	clusterPods clusterPods

	// sandboxRetired remembers the runners retired for sandbox growths,
	// per node, for preemptionSettle (see sandboxes.go).
	sandboxMu      sync.Mutex
	sandboxRetired map[string]map[types.UID]retiredRunner
	// sandboxGrowthSeen is when each node last had a deferred sandbox
	// growth, which keeps its growth taint through a short lull.
	sandboxGrowthSeen map[string]time.Time
	// sandboxFloorHosts is what steadySandboxFloorHosts remembers about
	// each protected floor's hosts.
	sandboxFloorHosts map[string]*floorHost
}

// +kubebuilder:rbac:groups=tuist.dev,resources=runnerpools,verbs=get;list;watch;update;patch
// +kubebuilder:rbac:groups=tuist.dev,resources=runnerpools/status,verbs=get;update;patch
// +kubebuilder:rbac:groups="",resources=nodes,verbs=get;list;watch
// +kubebuilder:rbac:groups="",resources=pods,verbs=get;list;watch;patch
// +kubebuilder:rbac:groups=node.k8s.io,resources=runtimeclasses,verbs=get;list;watch

func (r *AutoscalerReconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
	logger := log.FromContext(ctx).WithValues("autoscaler", req.NamespacedName)

	pool := &tuistv1.RunnerPool{}
	if err := r.Get(ctx, req.NamespacedName, pool); err != nil {
		if apierrors.IsNotFound(err) {
			// Pool is gone — drop its allocation series so the
			// dashboard doesn't keep charting a stale warm deficit.
			metrics.ClearAutoscaler(req.Name)
			return ctrl.Result{}, nil
		}
		return ctrl.Result{}, err
	}

	if !pool.DeletionTimestamp.IsZero() {
		// Pool is being drained by the RunnerPoolReconciler's
		// finalizer. Don't patch replicas on a Terminating CR, and
		// don't requeue — the drain owns its lifecycle from here.
		metrics.ClearAutoscaler(pool.Name)
		return ctrl.Result{}, nil
	}

	if pool.Spec.Autoscaling == nil || !pool.Spec.Autoscaling.Enabled {
		// Pool opted out (or never opted in) — don't requeue.
		// A future patch that flips `enabled` true will trigger
		// a fresh reconcile via the For() watch.
		metrics.ClearAutoscaler(pool.Name)
		return ctrl.Result{}, nil
	}

	signals, err := r.SignalsClient.Signals(ctx, pool.Name)
	if err != nil {
		// Server unreachable or returned a non-200. Anti-thrash:
		// do NOT change replicas on a transient error — leave the
		// pool at its current size and retry on the next poll.
		// The controller's primary RunnerPoolReconciler keeps the
		// existing Pod count alive in the meantime.
		logger.Error(err, "fetch scaling signals; leaving replicas unchanged")
		return ctrl.Result{RequeueAfter: r.pollInterval()}, nil
	}

	now := r.now()
	knobs := policyKnobs(pool, now)
	desired, fleet := r.desiredForPool(ctx, pool, *signals, knobs, logger)
	if err := r.publishSandboxAllocations(ctx, pool, fleet); err != nil {
		// CI scaling continues. A failed publication cannot renew the server's
		// short-lived grant, so sandbox admission fails closed independently.
		logger.Error(err, "publish sandbox capacity allocation")
	}
	// Set explicitly on every requeue: the queue keeps an item's last
	// priority, so a pool that stops reporting must give it up.
	requeue := ctrl.Result{RequeueAfter: r.pollInterval(), Priority: new(0)}
	if r.reportsSandboxAllocations(pool, fleet) {
		requeue.Priority = new(sandboxReporterPriority)
	}

	current := pool.Spec.Replicas
	r.stampDemand(ctx, pool, *signals, now, logger)

	// A sandbox carve-out's growth waiting for room on a node outranks the
	// idle warm runners there, whatever the cooldown.
	preempted, err := r.preemptForSandboxGrowth(ctx, pool, fleet, now, logger)
	if err != nil {
		logger.Error(err, "retire idle runners for a sandbox growth; will retry")
	}
	if preempted {
		return requeue, nil
	}

	switch {
	case desired == current:
		// Steady state — no patch needed.
	case desired > current:
		// Scale up. No cooldown — we want fresh capacity as fast
		// as possible.
		if err := r.applyReplicas(ctx, pool, desired); err != nil {
			return ctrl.Result{}, fmt.Errorf("scale up: %w", err)
		}
		logger.Info("scaled up", "from", current, "to", desired,
			"signals", signals, "minWarm", knobs.MinWarmPoolFloor)
	default:
		// desired < current — scale down candidate. Cooldown gate
		// stops us from oscillating: a single brief idle window
		// shouldn't drop warm capacity that's about to be reused.
		cooldown := time.Duration(pool.Spec.Autoscaling.ScaleDownCooldownSecondsOrDefault()) * time.Second
		if cooldown < 0 {
			cooldown = 0
		}
		if pool.Status.LastScaleDownAt != nil {
			elapsed := now.Sub(pool.Status.LastScaleDownAt.Time)
			if elapsed < cooldown {
				preempted, err := r.preemptForStarvedSiblings(ctx, pool, fleet, now, logger)
				if err != nil {
					logger.Error(err, "preempt idle runners for starved siblings; will retry")
				}
				if preempted {
					return requeue, nil
				}
				logger.V(1).Info("scale-down deferred by cooldown",
					"elapsed", elapsed.String(),
					"cooldown", cooldown.String(),
					"from", current, "to", desired)
				return requeue, nil
			}
		}

		if err := r.applyReplicas(ctx, pool, desired); err != nil {
			return ctrl.Result{}, fmt.Errorf("scale down: %w", err)
		}

		// Refresh after the spec patch so the status update has
		// the right resourceVersion.
		if err := r.Get(ctx, req.NamespacedName, pool); err != nil {
			return ctrl.Result{}, fmt.Errorf("get pool after scale-down patch: %w", err)
		}
		ts := metav1.NewTime(now)
		pool.Status.LastScaleDownAt = &ts
		if err := r.Status().Update(ctx, pool); err != nil {
			if !apierrors.IsConflict(err) && !apierrors.IsNotFound(err) {
				return ctrl.Result{}, fmt.Errorf("stamp lastScaleDownAt: %w", err)
			}
		}
		logger.Info("scaled down", "from", current, "to", desired,
			"signals", signals, "minWarm", knobs.MinWarmPoolFloor)
	}

	return requeue, nil
}

// policyKnobs reads a pool's autoscaling knobs from its spec, and from its
// status.lastDemandAt and the time whether it holds its learned spare.
func policyKnobs(pool *tuistv1.RunnerPool, now time.Time) scaling.PolicyKnobs {
	a := pool.Spec.Autoscaling
	hold := false
	if last := pool.Status.LastDemandAt; a.LearnedSpareHoldMinutes > 0 && last != nil {
		hold = now.Sub(last.Time) < time.Duration(a.LearnedSpareHoldMinutes)*time.Minute
	}
	if hour := int32(now.UTC().Hour()); hour >= a.LearnedSpareFromHourUTC && hour < a.LearnedSpareUntilHourUTC {
		hold = true
	}
	return scaling.PolicyKnobs{
		MinWarmPoolFloor:        a.MinWarmPoolFloorOrDefault(),
		MaxLearnedWarmPoolFloor: a.MaxLearnedWarmPoolFloor,
		MinLearnedWarmPoolFloor: a.MinLearnedWarmPoolFloor,
		MaxReplicas:             a.MaxReplicas,
		IgnoreRecentPeak:        !a.HoldRecentPeakOrDefault(),
		HoldLearnedSpare:        hold,
	}
}

// desiredForPool computes the target replica count for `pool`.
//
// Pools with autoscaling-disabled `maxReplicas` keep the simple
// per-pool policy. Everything else runs through the compute allocator,
// which apportions a shared capacity budget across sibling pools and
// squeezes idle pools' speculative warm buffers before another pool's
// real queued work. The budgets depend on OS:
//
//   - Linux pools share a bare-metal node pool, contending for
//     CPU and memory. CPU grants bound memory targets; both budgets
//     exclude sandbox daemon allocations. Only memory has an additional
//     reserve fraction. Pod costs include RuntimeClass overhead.
//   - macOS pools share a Mac mini fleet and contend for the same
//     memory; budget = sum of allocatable memory bytes, unscaled. A
//     Pod's cost is its memory request, so the quotient is the guest
//     count each host admits — 1 on an M2-L, 2 on an M4-XL — which is
//     the same division kube-scheduler performs when it places the
//     Pod.
//
// Fleet-capacity, pool-list, and sibling-signal read failures fall
// back to the per-pool target, preserving the existing anti-thrash
// behavior and allowing queued work to scale up. A RuntimeClass cost
// failure leaves replicas unchanged because scaling without that
// scheduling overhead could overcommit the fleet.
func (r *AutoscalerReconciler) desiredForPool(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	signals scaling.Signals,
	knobs scaling.PolicyKnobs,
	logger logr.Logger,
) (int32, *fleetAllocation) {
	perPool := scaling.DesiredReplicas(signals, knobs)
	allocated, fleet := r.allocate(ctx, pool, signals, knobs, perPool, logger)

	// Publish the allocation outcome so the warm-pool squeeze (target
	// reaped down to `allocated` under fleet contention) is observable
	// on its own series, not inferred from alive-vs-desired.
	metrics.RecordAllocation(pool.Name, signals.Load(), knobs.MinWarmPoolFloor, max(knobs.MinWarmPoolFloor, scaling.LearnedSpare(signals, knobs)), perPool, allocated)
	metrics.RecordLearnedWarmFloor(pool.Name, signals.LearnedWarmFloor, scaling.LearnedSpare(signals, knobs))

	// Publish the demand signals unsummed as well. The allocator only
	// needs occupied+queued, but the split shows both dispatch progress
	// (queued -> claimed) and the post-job tail (claimed -> occupied).
	metrics.RecordDemand(pool.Name, signals.Claimed, signals.CurrentOccupancy(), signals.Queued)

	return allocated, fleet
}

// fleetAllocation is one tick's view of the capacity domain a pool was
// allocated in. Nil when the allocator was bypassed or fell back.
type fleetAllocation struct {
	members map[string]fleetMember
	// executionWarm is each remote execution worker's warm target in
	// slots, by grant name. Nil when remote execution is not allocated.
	executionWarm map[string]int32
	slotBytes     int64
}

type fleetMember struct {
	pool      *tuistv1.RunnerPool
	cost      int64
	queued    int32
	allocated int32
}

// allocate runs the shared-capacity compute allocator for `pool`,
// returning the (possibly squeezed) replica target. Fleet-view read
// failures fall back to the per-pool target, while an unavailable
// per-Pod scheduling cost leaves replicas unchanged.
func (r *AutoscalerReconciler) allocate(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	signals scaling.Signals,
	knobs scaling.PolicyKnobs,
	perPool int32,
	logger logr.Logger,
) (int32, *fleetAllocation) {
	if knobs.MaxReplicas <= 0 {
		return perPool, nil
	}

	demands, shapes, members, err := r.gatherFleetDemands(ctx, pool, signals, knobs)
	if err != nil {
		if errors.Is(err, errPodCostUnavailable) {
			logger.Error(err, "per-Pod scheduling cost unknown; leaving replicas unchanged",
				"fleetSelector", pool.Spec.FleetSelector)
			return pool.Spec.Replicas, nil
		}
		logger.Error(err, "gather fleet demands; falling back to per-pool target",
			"fleetSelector", pool.Spec.FleetSelector)
		return perPool, nil
	}

	// capacity <= 0 is treated like an error on purpose. A zero sum is
	// almost always a transient empty node-list read (informer cache
	// blip, or no Ready nodes mid-roll), not a genuine "fleet has no
	// capacity" state. Routing it into AllocateCompute would squeeze every
	// pool's floor to zero and reap their warm Pods fleet-wide, the exact
	// blip-driven mass scale-down this per-pool fallback exists to
	// prevent. AllocateCompute's own zero-capacity contract (see its unit
	// test) is therefore never exercised from here.
	capacity, err := r.fleetCapacity(ctx, pool)
	if err != nil || capacity <= 0 {
		logger.Error(err, "read fleet capacity; falling back to per-pool target",
			"fleetSelector", pool.Spec.FleetSelector, "os", pool.Spec.OS)
		return perPool, nil
	}

	// A cap read failure degrades to the byte budget alone rather than
	// freezing the pool: the budget is never LOWER than the true
	// placeable count, so the worst case is the over-scheduling this cap
	// exists to prevent — which is where the fleet already was.
	shapeCaps, hostGroups, err := r.shapePlacementCaps(ctx, pool, shapes)
	if err != nil {
		logger.Error(err, "read shape placement caps; allocating on the byte budget alone",
			"fleetSelector", pool.Spec.FleetSelector)
	}
	if err == nil && pool.Spec.OS == "linux" {
		loadCaps, loadGroups, err := r.emptyFleetSeats(ctx, pool, shapes)
		if err != nil {
			logger.Error(err, "read empty-fleet seats; capping load at the shape caps",
				"fleetSelector", pool.Spec.FleetSelector)
		}
		for i := range demands {
			key := demands[i].ShapeKey
			if group, ok := loadGroups[key]; ok {
				key = group
			}
			demands[i].LoadSeats = loadCaps[key]
		}
	}
	cpuDemands := append([]scaling.PoolDemand(nil), demands...)
	for i := range demands {
		cpuDemands[i].PerPodCost = int64(shapes[demands[i].ShapeKey].cpuMilli)
		if group, ok := hostGroups[demands[i].ShapeKey]; ok {
			demands[i].ShapeKey = group
			cpuDemands[i].ShapeKey = group
		}
	}

	// Linux runners request CPU as well as memory. Independent shape caps
	// cannot stop different shapes promising the same CPUs: a small shape's
	// warm stock must yield when a whole-host shape has dispatchable work,
	// even if their combined memory fits. Use the same priority tiers in
	// both dimensions, with the CPU grants bounding the byte allocation.
	if pool.Spec.OS == "linux" {
		cpu, err := r.fleetAllocatableResource(ctx, pool.Spec.FleetSelector, corev1.ResourceCPU)
		if err != nil {
			logger.Error(err, "read fleet CPU; leaving replicas unchanged",
				"fleetSelector", pool.Spec.FleetSelector)
			return pool.Spec.Replicas, nil
		}
		cpuAlloc := scaling.AllocateCompute(cpuDemands, cpu, shapeCaps)
		for i := range demands {
			demands[i].Target = min(demands[i].Target, cpuAlloc[demands[i].Name])
		}
	}

	var workers []executionWorker
	floor := r.executionFloor(signals)
	if pool.Spec.OS == "linux" && r.ExecutionFloorSlots > 0 && r.SandboxesNamespace != "" {
		workers, err = r.executionWorkers(ctx, pool)
		if err != nil {
			logger.Error(err, "read remote execution workers; falling back to per-pool target",
				"fleetSelector", pool.Spec.FleetSelector)
			return perPool, nil
		}
		if len(workers) > 0 {
			demand, held := executionDemand(workers, floor, r.executionSlotBytes())
			demands = append(demands, demand)
			capacity += held
		}
	}

	alloc := scaling.AllocateCompute(demands, capacity, shapeCaps)
	v, ok := alloc[pool.Name]
	if !ok {
		return perPool, nil
	}
	fleet := &fleetAllocation{members: members, slotBytes: r.executionSlotBytes()}
	if granted, ok := alloc[executionPoolName]; ok {
		delete(alloc, executionPoolName)
		fleet.executionWarm = executionWarmSlots(workers, min(granted, floor))
		metrics.RecordExecutionAllocation(r.ExecutionFloorSlots, floor, granted)
	}
	for name, granted := range alloc {
		member := members[name]
		member.allocated = granted
		members[name] = member
	}
	return v, fleet
}

// podShape is the placement footprint of one pool's Pod. Two pools with
// the same footprint compete for the same node slots regardless of which
// runner image they carry, which is what makes it the right grouping key
// for a placement cap.
type podShape struct {
	cpuMilli int32
	memoryMB int32
	// largeShapeHosts is the pool's spec.largeShapeHosts: whether the
	// shape may seat on hosts labelled podtemplate.LargeShapeHostLabel.
	largeShapeHosts bool
}

func podShapeOf(pool *tuistv1.RunnerPool) podShape {
	return podShape{cpuMilli: pool.Spec.PodCPUMilli, memoryMB: pool.Spec.PodMemoryMB, largeShapeHosts: pool.Spec.LargeShapeHosts}
}

// placementShapeOf is podShapeOf plus the RuntimeClass overhead the
// scheduler adds at admission, which is the footprint a node is actually
// asked to seat. Under kata a 16 GiB shape costs 18.5 GiB and a 4 vCPU
// shape costs 4.25, so dividing a node's allocatable by the bare shape
// reports seats that do not exist: 117 GiB / 16 GiB is seven where the
// truth is six. Runtimes without overhead (macOS Tart guests) return the
// bare shape unchanged, so both platforms use one definition.
//
// This is also the right grouping key for capByShape: two pools whose
// Pods request the same resources but run under different RuntimeClasses
// do not compete for the same node slots.
func (r *AutoscalerReconciler) placementShapeOf(ctx context.Context, pool *tuistv1.RunnerPool) (podShape, error) {
	shape := podShapeOf(pool)

	overheadCPU, overheadMemory, err := r.runtimeClassOverhead(ctx, pool)
	if err != nil {
		return podShape{}, err
	}
	shape.cpuMilli += int32(overheadCPU)
	shape.memoryMB += int32(overheadMemory / (1024 * 1024))
	return shape, nil
}

// runtimeClassOverhead reads the pool's RuntimeClass podFixed overhead as
// (CPU milli, memory bytes). No RuntimeClass, or one without overhead,
// is zero rather than an error. A RuntimeClass that is named but cannot
// be read IS an error: scaling without known admission overhead
// overcommits the fleet.
func (r *AutoscalerReconciler) runtimeClassOverhead(ctx context.Context, pool *tuistv1.RunnerPool) (int64, int64, error) {
	if pool.Spec.RuntimeClass == "" {
		return 0, 0, nil
	}

	runtimeClass := &nodev1.RuntimeClass{}
	if err := r.Get(ctx, client.ObjectKey{Name: pool.Spec.RuntimeClass}, runtimeClass); err != nil {
		return 0, 0, fmt.Errorf("%w: get RuntimeClass %q: %w", errPodCostUnavailable, pool.Spec.RuntimeClass, err)
	}
	if runtimeClass.Overhead == nil {
		return 0, 0, nil
	}

	var cpuMilli, memoryBytes int64
	if cpu := runtimeClass.Overhead.PodFixed.Cpu(); cpu != nil {
		cpuMilli = cpu.MilliValue()
	}
	if memory := runtimeClass.Overhead.PodFixed.Memory(); memory != nil {
		memoryBytes = memory.Value()
	}
	return cpuMilli, memoryBytes, nil
}

func (s podShape) key() string {
	if s.largeShapeHosts {
		return fmt.Sprintf("%dm-%dMi-large", s.cpuMilli, s.memoryMB)
	}
	return fmt.Sprintf("%dm-%dMi", s.cpuMilli, s.memoryMB)
}

// shapePlacementCaps returns, per shape, how many Pods of that shape the
// fleet's Ready nodes can actually seat — summing each node's own
// `min(cpu, memory)` quotient rather than dividing a fleet-wide total.
//
// The distinction is the whole point. Summing first and dividing after
// answers "how much fleet is there", which over-counts twice over on a
// mixed fleet: it pools memory from hosts too small to seat the shape at
// all, and it ignores CPU, which is what actually binds a guest whose
// memory-per-vCPU is richer than its host's. Per-node `min` answers the
// question kube-scheduler will actually be asked.
//
// Both platforms schedule on CPU and memory requests. Linux sandbox daemon
// allocations come off each node before computing its runner seats.
//
// Shapes that take a whole host each (at most one Pod per node, and no node
// fits two of them side by side, such as 16vcpu-32gb and 16vcpu-64gb on a
// RISE-L) compete for the same seats, so counting each against every node
// promises the fleet twice. Those shapes also get one shared cap, the nodes
// that seat any of them, under a group key; the second map sends each
// member's shape key to it.
func (r *AutoscalerReconciler) shapePlacementCaps(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	shapes map[string]podShape,
) (map[string]int32, map[string]string, error) {
	if len(shapes) == 0 {
		return nil, nil, nil
	}

	// fleetNodeSelector mirrors the nodeSelector podtemplate stamps on
	// these Pods, so the cap counts exactly the nodes the scheduler will
	// consider.
	var nodes corev1.NodeList
	if err := r.List(ctx, &nodes, fleetNodeSelector(pool)); err != nil {
		return nil, nil, fmt.Errorf("list %s fleet nodes for shape caps: %w", pool.Spec.OS, err)
	}
	nativeSlots := map[string]int32{}
	if pool.Spec.OS == "linux" || pool.Spec.OS == "darwin" {
		daemons, err := r.sandboxDaemons(ctx)
		if err != nil {
			return nil, nil, err
		}
		for _, daemon := range daemons {
			if daemon.native {
				nativeSlots[daemon.node]++
			}
		}
		for i := range nodes.Items {
			nodes.Items[i] = *nodeWithoutSandboxes(&nodes.Items[i], daemons)
		}
	}

	var eligible []*corev1.Node
	for i := range nodes.Items {
		if nodeFilterReason(&nodes.Items[i]) == "" {
			eligible = append(eligible, &nodes.Items[i])
		}
	}
	seatsOn := func(node *corev1.Node, shape podShape) int32 {
		available := nodeSeatsForShape(node, shape)
		if nativeSlots[node.Name] > 0 {
			available = min(available, max(2-nativeSlots[node.Name], 0))
		}
		return available
	}

	caps, aliases := placementCaps(eligible, shapes, seatsOn)
	return caps, aliases, nil
}

// emptyFleetSeats is shapePlacementCaps for a Linux fleet whose nodes held
// no sandbox daemons: what queued load may ask for (PoolDemand.LoadSeats).
// Sandbox carve-outs shrink and end, so a shape they crowd out of every
// host is waiting for room, not unplaceable. Capping its queued jobs at the
// sandbox-adjusted seats left them with no Pod at all, and with no Pending
// Pod nothing reserved a host or showed the wait: production 2026-12-01,
// when every RISE-L held more than the one CPU a 15-core runner leaves.
func (r *AutoscalerReconciler) emptyFleetSeats(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	shapes map[string]podShape,
) (map[string]int32, map[string]string, error) {
	if len(shapes) == 0 {
		return nil, nil, nil
	}
	var nodes corev1.NodeList
	if err := r.List(ctx, &nodes, fleetNodeSelector(pool)); err != nil {
		return nil, nil, fmt.Errorf("list %s fleet nodes for empty-fleet seats: %w", pool.Spec.OS, err)
	}
	var eligible []*corev1.Node
	for i := range nodes.Items {
		if nodeFilterReason(&nodes.Items[i]) == "" {
			eligible = append(eligible, &nodes.Items[i])
		}
	}
	caps, aliases := placementCaps(eligible, shapes, nodeSeatsForShape)
	return caps, aliases, nil
}

// placementCaps is shapePlacementCaps's arithmetic over a given node set and
// per-node seat count: per shape, the seats summed over `eligible`, plus one
// shared cap for each group of whole-host shapes.
func placementCaps(eligible []*corev1.Node, shapes map[string]podShape, seatsOn func(*corev1.Node, podShape) int32) (map[string]int32, map[string]string) {
	// A shape without largeShapeHosts has no seat on a large-shape host:
	// its Pods carry required anti-affinity to the label.
	countSeats := seatsOn
	seatsOn = func(node *corev1.Node, shape podShape) int32 {
		if isLargeShapeHost(node) && !shape.largeShapeHosts {
			return 0
		}
		// Nor does a large shape seat on a remote execution host.
		if isRemoteExecutionHost(node) && shape.largeShapeHosts {
			return 0
		}
		return countSeats(node, shape)
	}
	caps := make(map[string]int32, len(shapes))
	var wholeHost []string
	for key, shape := range shapes {
		if shape.cpuMilli <= 0 || shape.memoryMB <= 0 {
			continue
		}
		var seats, most int32
		for _, node := range eligible {
			available := seatsOn(node, shape)
			seats += available
			most = max(most, available)
		}
		caps[key] = seats
		if most == 1 {
			wholeHost = append(wholeHost, key)
		}
	}

	// Group whole-host shapes that exclude every other member on every
	// node, in key order so each reconcile forms the same groups.
	sort.Strings(wholeHost)
	var groups [][]string
	for _, key := range wholeHost {
		placed := false
		for g := range groups {
			excludes := true
			for _, member := range groups[g] {
				if !shapesExcludeOnNodes(eligible, shapes[key], shapes[member]) {
					excludes = false
					break
				}
			}
			if excludes {
				groups[g] = append(groups[g], key)
				placed = true
				break
			}
		}
		if !placed {
			groups = append(groups, []string{key})
		}
	}

	aliases := map[string]string{}
	for _, members := range groups {
		if len(members) < 2 {
			continue
		}
		group := "whole-host:" + strings.Join(members, "+")
		var seats int32
		for _, node := range eligible {
			for _, member := range members {
				if seatsOn(node, shapes[member]) > 0 {
					seats++
					break
				}
			}
		}
		caps[group] = seats
		for _, member := range members {
			aliases[member] = group
		}
	}
	return caps, aliases
}

// shapesExcludeOnNodes reports whether no node can hold a Pod of each shape
// at once.
func shapesExcludeOnNodes(nodes []*corev1.Node, a, b podShape) bool {
	for _, node := range nodes {
		cpu := node.Status.Allocatable.Cpu()
		memory := node.Status.Allocatable.Memory()
		if cpu == nil || memory == nil {
			continue
		}
		if int64(a.cpuMilli+b.cpuMilli) <= cpu.MilliValue() &&
			int64(a.memoryMB+b.memoryMB)*1024*1024 <= memory.Value() {
			return false
		}
	}
	return true
}

// nodeSeatsForShape is how many Pods of `shape` one node could hold if
// it were empty: the smaller of its CPU and memory quotients. Current
// occupancy is deliberately not subtracted — the allocator sizes a
// steady-state target, and the Pods already running are themselves part
// of that target.
func nodeSeatsForShape(node *corev1.Node, shape podShape) int32 {
	cpu := node.Status.Allocatable.Cpu()
	memory := node.Status.Allocatable.Memory()
	if cpu == nil || memory == nil {
		return 0
	}

	byCPU := cpu.MilliValue() / int64(shape.cpuMilli)
	byMemory := memory.Value() / (int64(shape.memoryMB) * 1024 * 1024)
	if byMemory < byCPU {
		byCPU = byMemory
	}
	if byCPU < 0 {
		return 0
	}
	return int32(byCPU)
}

// fleetCapacity returns the shared budget `pool` competes for with
// its siblings, in the same unit AllocateCompute expects PerPodCost to
// be expressed in — allocatable memory bytes, for both OSes. An
// unrecognised OS returns (0, nil), which trips the per-pool fallback
// in desiredForPool without an error log — pools without a known OS
// quietly skip the allocator.
//
// macOS used to have its own unit ("host slots", one per Ready Mac
// mini, PerPodCost fixed at 1). That was exactly right while every
// host ran exactly one guest and exactly wrong the moment one did not:
// a host advertising room for two VMs still contributed 1, so half of
// a dual-guest host's capacity was invisible to the allocator and the
// pools it feeds would never scale into it.
//
// Counting bytes instead of hosts is not a new mechanism, it is the
// removal of a special case. tart-kubelet advertises hostMemoryMB as
// the Node's allocatable memory and the macOS runner Pod requests
// podMemoryMB, so kube-scheduler ALREADY decides how many guests fit
// by exactly this division. Doing the same arithmetic here makes the
// allocator agree with the scheduler by construction, instead of via
// a second number an operator has to remember to keep in sync — which
// is what a per-SKU fleet would otherwise require.
func (r *AutoscalerReconciler) fleetCapacity(ctx context.Context, pool *tuistv1.RunnerPool) (int64, error) {
	switch pool.Spec.OS {
	case "linux":
		return r.fleetAllocatableResource(ctx, pool.Spec.FleetSelector, corev1.ResourceMemory)
	case "darwin":
		return r.macosFleetAllocatableMemory(ctx, pool.Spec.FleetSelector)
	default:
		return 0, nil
	}
}

// perPodCost is one Pod's claim on the shared fleet budget, in the
// same unit as fleetCapacity returns above. Linux RuntimeClass
// overhead is admission-time scheduling cost, so include the live
// podFixed memory instead of duplicating that value in RunnerPool.
//
// macOS has no RuntimeClass (the guest is a Tart VM, not a sandboxed
// container), so its cost is the Pod's memory request and nothing
// else — the same request kube-scheduler bin-packs against the Node's
// allocatable.
// A zero cost is NOT an error here. It is reported to the caller, which
// drops that one pool from the allocation instead of failing the whole
// call — see gatherFleetDemands. An error from this function freezes
// every pool in the capacity domain, which is the right response to an
// unreadable RuntimeClass (scaling without known admission overhead
// could overcommit the fleet) and much too broad for one pool with a
// bad number in its own spec.
func (r *AutoscalerReconciler) perPodCost(ctx context.Context, pool *tuistv1.RunnerPool) (int64, error) {
	cost := int64(pool.Spec.PodMemoryMB) * 1024 * 1024

	_, overheadMemory, err := r.runtimeClassOverhead(ctx, pool)
	if err != nil {
		return 0, err
	}
	return cost + overheadMemory, nil
}

// gatherFleetDemands builds the allocator input for every
// autoscaling-enabled sibling pool sharing `pool`'s OS and
// FleetSelector (the set contending for the same capacity domain).
// Pools of a different OS are excluded — the unit is bytes on both
// sides now, but the fleets are different physical machines, so
// pooling them would let a Linux pool's demand squeeze a macOS pool's
// warm floor against capacity it could never schedule onto. The
// reconciled pool reuses the signals
// already fetched this tick; siblings get a fresh fetch.
func (r *AutoscalerReconciler) gatherFleetDemands(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	signals scaling.Signals,
	knobs scaling.PolicyKnobs,
) ([]scaling.PoolDemand, map[string]podShape, map[string]fleetMember, error) {
	var pools tuistv1.RunnerPoolList
	if err := r.List(ctx, &pools, client.InNamespace(pool.Namespace)); err != nil {
		return nil, nil, nil, fmt.Errorf("list runner pools: %w", err)
	}

	var slotCost int64
	if pool.Spec.OS == "darwin" {
		var err error
		if slotCost, err = r.macosSlotMemory(ctx, pool.Spec.FleetSelector); err != nil {
			return nil, nil, nil, err
		}
	}

	var demands []scaling.PoolDemand
	shapes := map[string]podShape{}
	members := map[string]fleetMember{}
	for i := range pools.Items {
		p := &pools.Items[i]
		if p.Spec.OS != pool.Spec.OS || p.Spec.FleetSelector != pool.Spec.FleetSelector {
			continue
		}
		if p.Spec.Autoscaling == nil || !p.Spec.Autoscaling.Enabled || p.Spec.Autoscaling.MaxReplicas <= 0 {
			continue
		}

		sig := signals
		k := knobs
		if p.Name != pool.Name {
			fetched, err := r.SignalsClient.Signals(ctx, p.Name)
			if err != nil {
				return nil, nil, nil, fmt.Errorf("signals for sibling %q: %w", p.Name, err)
			}
			sig = *fetched
			k = policyKnobs(p, r.now())
		}

		cost, err := r.perPodCost(ctx, p)
		if err != nil {
			return nil, nil, nil, fmt.Errorf("calculate per-Pod cost for %q: %w", p.Name, err)
		}
		if cost > 0 {
			cost = max(cost, slotCost)
		}

		// A costless Pod would consume none of the shared budget, so
		// the allocator would grant this pool its whole target while
		// still believing the fleet empty, and its siblings would then
		// be squeezed against capacity that is already spoken for.
		//
		// Drop just this pool rather than failing the batch. Returning
		// an error here would take the errPodCostUnavailable path in
		// allocate and freeze EVERY pool sharing the OS + fleetSelector
		// at its current replica count, visible only as a log line — one
		// mis-set pool would quietly stop the whole fleet responding to
		// queue depth. A dropped pool falls back to its own per-pool
		// target (desiredForPool finds no allocation for it), which is
		// the same treatment a pool with autoscaling off already gets.
		//
		// The cost is checked after RuntimeClass overhead is folded in,
		// so a Linux pool that legitimately derives its whole cost from
		// kata's podFixed memory is unaffected. Reaching zero means both
		// are absent, which the CRD's podMemoryMB default makes hard to
		// do by accident.
		if cost <= 0 {
			logger := log.FromContext(ctx)
			logger.Error(errPodCostUnavailable,
				"pool declares no per-Pod cost; excluding it from fleet allocation and leaving it on its per-pool target",
				"pool", p.Name, "podMemoryMB", p.Spec.PodMemoryMB, "runtimeClass", p.Spec.RuntimeClass)
			continue
		}

		shape, err := r.placementShapeOf(ctx, p)
		if err != nil {
			return nil, nil, nil, fmt.Errorf("placement shape for %q: %w", p.Name, err)
		}
		shapes[shape.key()] = shape

		var lastDemandAt time.Time
		if p.Status.LastDemandAt != nil {
			lastDemandAt = p.Status.LastDemandAt.Time
		}
		var protectedFloor int32
		if p.Spec.OS == "linux" && p.Spec.Autoscaling.ProtectFloorFromSandboxes {
			protectedFloor = k.MinWarmPoolFloor
		}
		demands = append(demands, scaling.PoolDemand{
			Name:             p.Name,
			PerPodCost:       cost,
			Floor:            scaling.WarmFloor(sig, k),
			MinWarmPoolFloor: k.MinWarmPoolFloor,
			Active:           sig.CurrentOccupancy()+sig.Queued > 0,
			InUse:            sig.InUse() || k.HoldLearnedSpare,
			ColdJobs:         sig.ColdJobs,
			HoursWithJobs:    sig.HoursWithJobs,
			LastDemandAt:     lastDemandAt,
			Load:             sig.Load(),
			Target:           scaling.DesiredReplicas(sig, k),
			ShapeKey:         shape.key(),
			ProtectedFloor:   protectedFloor,
		})
		members[p.Name] = fleetMember{pool: p, cost: cost, queued: sig.Queued}
	}

	return demands, shapes, members, nil
}

// fleetAllocatableResource is the Linux budget in bytes or millicores,
// excluding unhealthy nodes and the daemons' scheduler-visible allocations.
// Only memory has an additional reserve fraction; allocatable CPU already
// excludes the kubelet's system reserve.
func (r *AutoscalerReconciler) fleetAllocatableResource(ctx context.Context, fleetSelector string, name corev1.ResourceName) (int64, error) {
	var nodes corev1.NodeList
	if err := r.List(ctx, &nodes, client.MatchingLabels{fleetNodePoolLabel: fleetSelector}); err != nil {
		return 0, fmt.Errorf("list fleet nodes: %w", err)
	}

	var total int64
	ready, filtered := summarizeFleetNodes(nodes.Items)
	metrics.RecordFleetNodes(fleetSelector, "linux", ready, filtered)
	included := map[string]bool{}
	for i := range nodes.Items {
		reason := nodeFilterReason(&nodes.Items[i])
		// A fleet with no usable host but one awaiting its private network
		// still budgets that host: a zero budget has no allocation, and its
		// sandboxes would lose their grants. The shape caps seat no runner.
		if reason != "" && (ready > 0 || reason != nodeFilteredPrivateNetwork) {
			continue
		}
		included[nodes.Items[i].Name] = true
		quantity := nodes.Items[i].Status.Allocatable[name]
		if name == corev1.ResourceCPU {
			total += quantity.MilliValue()
		} else {
			total += quantity.Value()
		}
	}

	if name == corev1.ResourceMemory {
		reserve := r.MemReserveFraction
		if reserve <= 0 {
			reserve = defaultMemReserveFraction
		}
		total = int64(float64(total) * reserve)
	}
	// Sandbox daemons' carve-outs are Pod requests the reserve fraction does
	// not cover, and they move: counting them here is what hands memory to
	// the warm pools when a carve-out shrinks and takes it back when one
	// grows.
	daemons, err := r.sandboxDaemons(ctx)
	if err != nil {
		return 0, err
	}
	for _, daemon := range daemons {
		if !included[daemon.node] {
			continue
		}
		if name == corev1.ResourceCPU {
			total -= daemon.cpuMilli
		} else {
			total -= daemon.memory
		}
	}
	builders, err := r.imageBuilders(ctx, fleetSelector, included, r.now())
	if err != nil {
		return 0, err
	}
	for _, builder := range builders {
		if name == corev1.ResourceCPU {
			total -= builder.cpuMilli
		} else {
			total -= builder.memory
		}
	}
	return max(total, 0), nil
}

// macosFleetAllocatableMemory sums allocatable memory across the Mac
// mini nodes claimed by `fleetSelector`. Divided by a pool's
// podMemoryMB (perPodCost) this is the fleet's guest-slot budget, and
// it is correct for a mixed-SKU fleet without anything having to know
// which SKU a given host is: a 14336 MB M2-L contributes one 14 GB
// slot, a 28672 MB M4-XL contributes two.
//
// Tracks the actually-Ready hosts — a host being CAPI-rolled drops out
// of the sum, and the per-pool fallback in desiredForPool keeps the
// pool at its current size through the blip.
//
// No reserve fraction, unlike the Linux path. There is nothing here
// for a reserve to cover: hostMemoryMB is a number the operator picks
// for tart-kubelet to advertise, already net of the ~2 GB Apple's
// Virtualization.framework holds back from the host, and macOS runs no
// memory-requesting DaemonSets on these Nodes. Scaling it down again
// would double-count that reserve and strand a whole guest slot on a
// dual-guest host.
func (r *AutoscalerReconciler) macosFleetAllocatableMemory(ctx context.Context, fleetSelector string) (int64, error) {
	var nodes corev1.NodeList
	if err := r.List(ctx, &nodes, client.MatchingLabels{
		macosFleetLabel: fleetSelector,
		nodeOSLabel:     macosNodeOSDarwin,
	}); err != nil {
		return 0, fmt.Errorf("list macOS fleet nodes: %w", err)
	}
	daemons, err := r.sandboxDaemons(ctx)
	if err != nil {
		return 0, err
	}
	for i := range nodes.Items {
		nodes.Items[i] = *nodeWithoutSandboxes(&nodes.Items[i], daemons)
	}
	ready, filtered := summarizeFleetNodes(nodes.Items)
	metrics.RecordFleetNodes(fleetSelector, "darwin", ready, filtered)

	var total int64
	for i := range nodes.Items {
		if nodeFilterReason(&nodes.Items[i]) != "" {
			continue
		}
		if mem := nodes.Items[i].Status.Allocatable.Memory(); mem != nil {
			total += mem.Value()
		}
	}
	return total, nil
}

// macosSlotMemory is the memory one VM slot stands for on the fleet's
// tightest host: allocatable memory over the tuist.dev/macos-vm slots it
// advertises, or 0 when no host advertises slots. A host seats two VMs
// whatever their size, so a VM below that share still takes a whole slot.
// Priced at its memory, an 8 GiB warm sandbox VM on a 48 GiB, two-slot
// rack host cost a third of the 24 GiB CI runner whose seat it held: on
// 2026-12-18 the allocator kept funding six of them while bundle-26's jobs
// were refused for want of a slot, and their pools regrew within seconds of
// yielding.
func (r *AutoscalerReconciler) macosSlotMemory(ctx context.Context, fleetSelector string) (int64, error) {
	var nodes corev1.NodeList
	if err := r.List(ctx, &nodes, client.MatchingLabels{
		macosFleetLabel: fleetSelector,
		nodeOSLabel:     macosNodeOSDarwin,
	}); err != nil {
		return 0, fmt.Errorf("list macOS fleet nodes: %w", err)
	}
	var share int64
	for i := range nodes.Items {
		node := &nodes.Items[i]
		if nodeFilterReason(node) != "" {
			continue
		}
		slots := node.Status.Allocatable[podtemplate.MacosVMResource]
		memory := node.Status.Allocatable.Memory()
		if slots.Value() <= 0 || memory == nil {
			continue
		}
		if s := memory.Value() / slots.Value(); share == 0 || s < share {
			share = s
		}
	}
	return share, nil
}

func (r *AutoscalerReconciler) applyReplicas(ctx context.Context, pool *tuistv1.RunnerPool, desired int32) error {
	original := pool.DeepCopy()
	pool.Spec.Replicas = desired
	return r.Patch(ctx, pool, client.MergeFrom(original))
}

// demandStampInterval bounds how often a pool's status.lastDemandAt is
// written. tart-kubelet ranks images by it over hours and days, so a write
// every five-second tick would only churn the object.
const demandStampInterval = 10 * time.Minute

// stampDemand records on the pool's status that it has real work now, for
// tart-kubelet's golden budget. A failed write is retried on a later tick.
func (r *AutoscalerReconciler) stampDemand(ctx context.Context, pool *tuistv1.RunnerPool, signals scaling.Signals, now time.Time, logger logr.Logger) {
	if signals.Load() <= 0 {
		return
	}
	if last := pool.Status.LastDemandAt; last != nil && now.Sub(last.Time) < demandStampInterval {
		return
	}
	original := pool.DeepCopy()
	ts := metav1.NewTime(now)
	pool.Status.LastDemandAt = &ts
	if err := r.Status().Patch(ctx, pool, client.MergeFrom(original)); err != nil && !apierrors.IsNotFound(err) {
		logger.Error(err, "stamp lastDemandAt; will retry")
	}
}

func (r *AutoscalerReconciler) pollInterval() time.Duration {
	if r.PollInterval > 0 {
		return r.PollInterval
	}
	return 5 * time.Second
}

func (r *AutoscalerReconciler) now() time.Time {
	if r.Now != nil {
		return r.Now()
	}
	return time.Now()
}

// autoscalerWorkers is how many pools reconcile at once. One worker could not
// keep the 5 s poll: in production 40 pools at ~0.3 s each kept it busy all
// the time with 28 pools queued, so each pool ran about every 12 s. The macOS
// sandbox grants, which the fleet's first pool renews and which expire after
// 15 s, then went stale fleet-wide between renewals, and a sandbox waiting for
// an idle runner's slot outlived its grant before that runner was retired.
// The workqueue never runs one pool twice at once, and each reconcile writes
// only its own pool and Pods, from preemption plans every pool computes the
// same way. Grant publication keeps its own lock, and host reservations stay
// in the RunnerPool reconciler's single worker. Four workers fell behind
// once 20 darwin pools were added on 2026-11-26: 61 pools at a mean 0.9 to
// 1.2 s kept all four busy, a pool waited 28 to 49 s for its turn, and that
// mean was the manager's 500m CPU limit throttling 74 to 88% of periods.
// Twelve keep the tick near 5 s with the limit raised to match.
const autoscalerWorkers = 12

// sandboxReporterPriority puts the pool that renews its fleet's sandbox
// grants ahead of the other pools in the queue, so the renewal waits for a
// free worker, not for every queued pool. Four workers did not stay ahead: on
// 2026-11-24 and 11-25 41 pools at 0.4 to 1.1 s each kept 25 to 41 pools
// queued for an hour at a time, each waited 4 to 10 s, and every macOS host's
// grant went stale together for many creates.
const sandboxReporterPriority = 100

func (r *AutoscalerReconciler) SetupWithManager(mgr ctrl.Manager) error {
	b := ctrl.NewControllerManagedBy(mgr).
		// Different controller name so it doesn't collide with
		// the RunnerPoolReconciler — both watch the same For()
		// type but maintain independent workqueues.
		Named("autoscaler").
		// Only spec changes wake a pool early. The RunnerPool reconciler
		// writes status.lastReconcile on every pass, up to 22 times a
		// second in the 2026-12-23 burst, while all twelve workers were
		// busy. The status this reconciler reads is picked up on the 5 s
		// poll.
		For(&tuistv1.RunnerPool{}, builder.WithPredicates(predicate.GenerationChangedPredicate{})).
		WithOptions(controller.Options{MaxConcurrentReconciles: autoscalerWorkers}).
		// A runner Pod the scheduler refuses for capacity may need its
		// siblings' idle runners (preemption.go).
		Watches(&corev1.Pod{}, r.refusedPodHandler(), builder.WithPredicates(predicate.Funcs{
			CreateFunc: func(event.CreateEvent) bool { return false },
			UpdateFunc: func(e event.UpdateEvent) bool {
				pod, ok := e.ObjectNew.(*corev1.Pod)
				return ok && pod.Spec.NodeName == "" && pod.Labels["tuist.dev/runner-pool"] != ""
			},
			DeleteFunc:  func(event.DeleteEvent) bool { return false },
			GenericFunc: func(event.GenericEvent) bool { return false },
		}))
	if r.ReservationsNamespace != "" {
		// A new macOS sandbox reservation may be waiting for an idle CI
		// runner's slot. Reconcile the darwin pools now rather than on the
		// next poll, so the sandbox's create or restore waits less.
		b = b.Watches(&corev1.Pod{}, r.reservationHandler(), builder.WithPredicates(predicate.Funcs{
			CreateFunc: func(e event.CreateEvent) bool {
				return e.Object.GetNamespace() == r.ReservationsNamespace && e.Object.GetLabels()[macosSandboxRole] == "execution"
			},
			UpdateFunc:  func(event.UpdateEvent) bool { return false },
			DeleteFunc:  func(event.DeleteEvent) bool { return false },
			GenericFunc: func(event.GenericEvent) bool { return false },
		}))
	}
	return b.Complete(r)
}

// reservationHandler queues the pools darwinPools names ahead of the pools
// waiting for their 5 s poll. At default priority they took their turn in
// FIFO order: from 2026-11-26, with 61 pools and 42 of them darwin, the
// queue held about 54 pools, a pool waited 28 to 49 s, and a macOS sandbox
// create waited 17 to 48 s for its host's idle runner to be marked, longer
// than a host waits before refusing the create.
func (r *AutoscalerReconciler) reservationHandler() handler.EventHandler {
	return handler.Funcs{
		CreateFunc: func(ctx context.Context, e event.CreateEvent, q workqueue.TypedRateLimitingInterface[reconcile.Request]) {
			for _, request := range r.darwinPools(ctx, e.Object) {
				if pq, ok := q.(priorityqueue.PriorityQueue[reconcile.Request]); ok {
					pq.AddWithOpts(priorityqueue.AddOpts{Priority: new(sandboxReporterPriority)}, request)
				} else {
					q.Add(request)
				}
			}
		},
	}
}

// darwinPools reconciles the pools with runners on the reservation's host,
// the only ones that can give it room. Enqueueing every darwin pool put the
// pool owning that idle runner behind the others' reconciles, each of which
// lists every Pod in the cluster: in production, with 21 darwin pools, a
// sandbox create or restore waited 5 to 12 s for its runner to be retired.
func (r *AutoscalerReconciler) darwinPools(ctx context.Context, obj client.Object) []reconcile.Request {
	var pools tuistv1.RunnerPoolList
	if err := r.List(ctx, &pools); err != nil {
		return nil
	}
	var runners corev1.PodList
	listErr := r.List(ctx, &runners, client.HasLabels{"tuist.dev/runner-pool"})
	node := obj.(*corev1.Pod).Spec.NodeName
	onNode := map[client.ObjectKey]bool{}
	for i := range runners.Items {
		if pod := &runners.Items[i]; pod.Spec.NodeName == node {
			onNode[client.ObjectKey{Namespace: pod.Namespace, Name: pod.Labels["tuist.dev/runner-pool"]}] = true
		}
	}
	var requests []reconcile.Request
	for _, pool := range pools.Items {
		key := client.ObjectKeyFromObject(&pool)
		// Without the runners, every darwin pool, as before.
		if pool.Spec.OS == "darwin" && (onNode[key] || listErr != nil) {
			requests = append(requests, reconcile.Request{NamespacedName: key})
		}
	}
	return requests
}
