package controllers

import (
	"context"
	"errors"
	"fmt"
	"math"
	"sort"
	"time"

	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/util/retry"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/log"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/internal/podtemplate"
	"github.com/tuist/tuist/infra/runners-controller/internal/scaling"
)

// Node reservation: draining one host to fit a Pod that no host can seat.
//
// Both fleets mix shapes on the same hosts, and the large ones need more
// of a host than any single small Pod does. An M4-XL seats two 6 vCPU
// guests or one 12 vCPU guest, so a 12 vCPU Pod needs BOTH of a host's
// slots free at the same instant. The Linux fleet is the same problem at
// a different granularity: a 64 GiB shape costs 66.5 GiB with the kata
// overhead — a third of an AX162-R, over half of the OVH RISE-L the
// fleet is moving to — so it needs a contiguous block that a steady
// trickle of 8 and 16 GiB Pods keeps carving up. Nothing in Kubernetes
// arranges either on its own:
//
//   - kube-scheduler does not hold a queue on an unschedulable Pod. The
//     large Pod is attempted, fails the CPU filter, and is set aside;
//     the next 6 vCPU Pod is attempted and binds into the slot that just
//     freed. Being queued longer earns a first attempt, not the seat.
//   - The compute allocator's cross-pool reclaim cannot help either. It
//     reclaims speculative warm capacity, and the Pod winning the race
//     here is backed by real queued work, which is the one tier that
//     never yields.
//
// So under a steady trickle of small jobs the large Pod waits for a
// coincidence that may not arrive. The fix is to stop the leak: take one
// eligible host out of circulation for everyone else, let its running
// jobs finish, retire only its idle Pods, and hand the accumulated seats
// to the pool that was starved.
//
// Preemption cannot do this. The scheduler chooses victims by priority,
// `spec.priority` is immutable after admission, and a runner Pod becomes
// job-owning in place — so a priority high enough to evict for the large
// Pod would also evict Pods running customer builds. The signal that
// separates them, `isIdle`, reads init-container status the scheduler
// never sees. The controller is the only component that can tell the
// difference, which is why the reservation lives here.
const (
	// reservationAtAnnotation records when a reservation started, so it
	// can be released on a timeout. Taint objects only carry a timestamp
	// for NoExecute, and this taint is deliberately NoSchedule.
	reservationAtAnnotation = "tuist.dev/reserved-at"

	// reservationGrace is how long a Pod must sit unscheduled before it
	// is treated as starved rather than merely waiting for the scheduler.
	// Draining a host is expensive, and the ordinary case (a seat is free
	// somewhere) resolves in well under a second.
	reservationGrace = 2 * time.Minute

	// idleHostReservationGrace is the shorter wait for a host that clears
	// at once: clearing it retires warm Pods and waits on no job, so it
	// costs those Pods a cold start and nothing else. A guarded fast path
	// uses preemptionWait when fresh queued demand can be served entirely
	// by eligible idle runners. On Linux, allocated warm stock may yield
	// too, provided its own dispatchable demand remains covered elsewhere.
	idleHostReservationGrace = 30 * time.Second

	// reservationTimeout bounds how long one host stays held. The Pods a
	// reservation waits on are customer jobs, which can legitimately run
	// for hours; past this point the seats already cleared are worth more
	// back in general circulation than spent waiting.
	reservationTimeout = 15 * time.Minute

	// sandboxTurnReservationWait is how long a reserved Linux host may wait
	// on agent sandboxes alone. A reserved host's grant has the server pause
	// its idle sandboxes and shrink the daemons at once, so what is still
	// above the floor after this is sandboxes in a turn, which can last far
	// longer than the jobs another host would wait out: on 2026-12-08 jdkg4
	// held the 16vcpu-32gb reservation to its timeout behind 4 CPUs of
	// sandboxes, and on 2026-12-10 lh6sp held a 16 vCPU spare for about 20
	// minutes. Remote execution VMs are waited out: an action lasts at most
	// ten minutes.
	sandboxTurnReservationWait = 3 * time.Minute

	// sandboxTurnReservationRest is how long a host released for its
	// sandbox turns rests before it may be reserved again. A rest as long as
	// a timed-out host's (reservationCooldown) took the hosts most likely to
	// clear next out of the running: on 2026-12-21 from 14:00 to 14:20, 6 of
	// 19 16vcpu-32gb reservations ended this way, by 14:12 six of the
	// fleet's about 16 shared hosts were resting, and the pool's starved Pods
	// waited 38 to 57 minutes. A host whose turns go on ranks below every
	// host without one, so after this rest it is taken again only when
	// every other candidate also waits on a turn.
	sandboxTurnReservationRest = 3 * time.Minute

	// sandboxTurnRepeatWindow: a host its sandbox turns release again within
	// this long of the last time rests reservationCooldown instead. On
	// 2026-12-23 from 16:17 to 16:47 six 8vcpu-32gb reservations ended this
	// way and seated nothing, and srstt and 2j9rr were each taken twice.
	sandboxTurnRepeatWindow = time.Hour

	// sandboxTurnSpareWait replaces sandboxTurnReservationWait for a warm
	// spare (no queued job behind it). Long enough for the reserved host's
	// grant to have the server pause its idle sandboxes, so only a turn
	// still holds it.
	sandboxTurnSpareWait = 45 * time.Second

	// reservationRankingLogged is how many ranked candidates a reservation
	// logs with its choice.
	reservationRankingLogged = 5

	// reservationCooldownAnnotation is when a timed-out host may be
	// reserved again, and reservationCooldown is how long that is.
	//
	// Without it the timeout above does nothing. `starvedPod` measures a
	// Pod's own age, so the Pod that triggered a reservation is still
	// long past the grace period the instant the reservation releases —
	// the next reconcile would re-reserve the same host immediately and
	// the small shapes would never actually get it back. The timeout
	// would read as a safety valve and behave like an indefinite hold.
	//
	// It is stamped on the NODE rather than the pool, because that is
	// the resource being rested: a pool blocked on one host should still
	// be free to reserve a different eligible one. Only a timed-out
	// release sets it. A reservation that ended because the Pod landed
	// achieved what it was for, and a later starved Pod deserves a fresh
	// attempt with no penalty.
	reservationCooldownAnnotation = "tuist.dev/reservation-cooldown-until"

	// sandboxTurnReleasedAtAnnotation records when sandbox turns last
	// released a host's reservation (sandboxTurnRepeatWindow).
	sandboxTurnReleasedAtAnnotation = "tuist.dev/sandbox-turn-released-at"
	reservationCooldown             = 15 * time.Minute

	// seatGrace is how long a Pod is safe from another pool's drain after
	// it binds. A reservation releases as soon as its Pod lands, so
	// without this the seat it produced is retirable before dispatch has
	// reached the Pod and labelled it owned.
	seatGrace = 2 * time.Minute

	// macOSProvisioningGrace is how long a bound macOS Pod still creating
	// its VM counts as busy. A host without the image's golden base pulls
	// it before cloning, which takes 6 to 13 minutes on the rack, and a host
	// may first finish provisioning another Pod. Retiring the Pod part-way
	// throws that pull away while its pool's queued job waits for a
	// replacement to pull again. The bound keeps a Pod whose VM never comes
	// up from being protected forever.
	macOSProvisioningGrace = 20 * time.Minute

	// macOSClaimGrace is how long after its VM starts a macOS Pod counts as
	// busy: the guest boots, gets an IP and claims a queued job on its first
	// dispatch poll, seconds after it starts polling.
	macOSClaimGrace = 3 * time.Minute

	// maxFleetReservations is how many hosts may be held at once. The
	// count is taken over the pool's OWN fleet nodes, so each fleet gets
	// its own budget and a macOS reservation never blocks a Linux one.
	//
	// Every reservation is capacity withdrawn from the small shapes while
	// it converges, so this stays at one. On macOS a second concurrent
	// drain would hold two hosts, up to 4 of the 14-slot production
	// fleet, to serve two large jobs. On Linux the argument is sharper
	// still: that fleet is a handful of bare-metal boxes, so a single
	// reservation is already a large share of it out of circulation.
	// `healthyNodes` puts a floor under that — the last host is never
	// taken.
	//
	// A held Linux host is not idled, only closed to new Pods — running
	// jobs finish and free memory progressively, and the starved Pod
	// lands the moment its shape fits rather than when the host is empty.
	maxFleetReservations = 1

	// maxParallelReservations is how many hosts a fleet may hold when
	// large-shape pools (spec.largeShapeHosts) with queued jobs take the
	// ones past maxFleetReservations, one per Pod they still have to place.
	// Their shape needs a whole host, so one reservation at a time serves a
	// burst one host per drain: 2026-12-11 07:36, Carousell's 15 16vcpu-32gb
	// jobs, the last 5 waited 437 to 1,073 s while cgggm, pml7r and lh6sp
	// were each reserved and rested in turn because sandboxes in a turn held
	// them. Three of the 17-host fleet bounds what the small shapes lose.
	maxParallelReservations = 3
)

// reconcileReservation drives the reservation state machine for one
// pool. It is called from the RunnerPool reconciler, which runs with
// MaxConcurrentReconciles 1 — that serialization is what makes the
// fleet-wide reservation count safe to read and act on without a lease.
//
// `pods` are this pool's Pods, already fetched by the caller.
func (r *RunnerPoolReconciler) reconcileReservation(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	pods []corev1.Pod,
) error {
	logger := log.FromContext(ctx)
	now := r.now()

	nodes, err := r.fleetNodes(ctx, pool)
	if err != nil {
		return err
	}

	// Orphan sweep first. A reservation is discoverable only by the pool
	// named in its taint, so once that pool's CR is gone nothing can
	// release it: the host stays tainted out of the fleet forever AND
	// its reservation keeps counting against maxFleetReservations, which
	// blocks every future one. Deleting or renaming a pool in a helm
	// upgrade is enough to reach this, because a deleting pool returns
	// through reconcileDelete before it ever gets here.
	if err := r.releaseOrphanedReservations(ctx, pool, nodes); err != nil {
		return err
	}

	value := podtemplate.ReservationValue(pool.Name)
	unplaced := r.unplacedDemand(ctx, pool, pods)
	starvedFor := trackStarvation(pool, pods, unplaced, now)
	starved := starvedFor >= reservationGrace

	for _, held := range reservedNodes(nodes, value) {
		if err := r.reconcileHeldReservation(ctx, pool, held, pods, starvedFor, now); err != nil {
			return err
		}
	}
	if err := r.releaseSurplusReservations(ctx, pool, nodes, unplaced, now); err != nil {
		return err
	}

	// A macOS candidate takes no host: its customers' jobs also run on the
	// line's warm runners, and on 2026-12-03 its reservations cut the line
	// to one. A Linux candidate's Pods serve only the line probe, which
	// pins the candidate's label and which nothing else can run: the server
	// reports its pinned jobs alone, and none while a customer job waits on
	// the line (`linux_candidate_signals/1`). Without a host the probe waited
	// 45 minutes on a full fleet on 2026-12-16 and failed the rollout's line.
	if starvedFor < preemptionWait || (isRunnerImageCandidate(pool) && pool.Spec.OS != "linux") {
		return nil
	}
	backed := r.reservationBacked(ctx, pool, pods)
	if !reservationRoom(pool, nodes, unplaced, backed) {
		return nil
	}

	// Oldest starvation goes first. Without this the fleet's single
	// reservation is handed out in reconcile order, and the shapes that
	// need it least win: a granular shape is starved often and converges
	// in seconds, so it takes the slot, releases, and takes it again,
	// while the coarse shape — the only one that genuinely cannot be
	// served without a drain — waits behind pools that were merely
	// queued. Production ran exactly that on 2026-09-04: the 16 vCPU
	// pool waited 07:23 to 08:36 while 2, 4 and 8 vCPU pools cycled
	// through the slot.
	//
	// Ordering on starvation age rather than on shape size keeps the
	// rule symmetric. The opposite failure is on record too — a big
	// pool holding the fleet-wide provisioning budget while the default
	// shape was admitted nothing and the deploy cascade queued behind
	// it — and a size-ordered rule would have made that one worse.
	ahead, err := r.longerStarvedPool(ctx, pool, nodes, now, backed)
	if err != nil {
		return err
	}
	if ahead != "" {
		logger.V(1).Info("yielding the fleet reservation to a pool starved longer",
			"pool", pool.Name, "waitingFor", ahead, "starvedFor", starvedFor.String())
		return nil
	}

	// About to take a reservation, so re-read the nodes
	// straight from the apiserver. MaxConcurrentReconciles 1 serializes
	// the workers but not their reads: the List above is served from the
	// informer cache, which can still be missing a taint another pool's
	// reconcile wrote moments ago. Confirming against the cache would
	// hand out a reservation over the cap and drain one host too many.
	fresh, err := r.fleetNodesFrom(ctx, r.apiReader(), pool)
	if err != nil {
		return err
	}
	if !reservationRoom(pool, fresh, unplaced, backed) {
		return nil
	}
	// Never close the fleet. The taint is NoSchedule for every pool but
	// this one, so on a single-host fleet a reservation stops dispatch
	// outright until it clears — up to reservationTimeout, and again
	// after each cooldown.
	//
	// pickReservationTarget's granularity guard does not cover this. It
	// asks whether the shape is coarse relative to its siblings, which
	// on Linux a 64 GiB shape genuinely is even on a lone host, so it
	// passes. The guard only happens to cover the one-host macOS fleets
	// because a single-guest host gives every shape exactly one seat.
	//
	// Waiting is the right behaviour here, and it is the same conclusion
	// the one-guest fleets reach: nothing a drain produces is worth the
	// fleet being shut to everyone else, and the allocator's cross-pool
	// reclaim is the mechanism that frees room on a fleet this small.
	if healthyNodes(fresh) < 2 {
		return nil
	}

	// A borrowing pool may take a large-shape host once its Pods have been
	// refused as long as a large-shape runner waits before it yields
	// (largeSparePreemptionWait): that runner needs a whole host to come back.
	lend := pool.Spec.BorrowLargeShapeHosts && backed && starvedFor >= largeSparePreemptionWait
	decision, err := r.pickReservationTarget(ctx, pool, fresh, pods, now, backed, lend)
	if err != nil {
		return err
	}
	if decision == nil {
		// No host in the fleet could seat this shape even empty. That is
		// a capacity or catalog problem, not something a drain can fix,
		// and the pool's queue-age metric already carries the signal.
		return nil
	}
	target, clearsAtOnce := decision.node, decision.clearsAtOnce
	// Before reservationGrace, only a host that clears at once is worth
	// taking. A host that would have to wait out a job keeps the full grace.
	if !starved && !clearsAtOnce {
		return nil
	}
	// A Pod no queued job is waiting for (warm spare) may take only a host
	// that clears at once. Waiting out a job holds the fleet's one
	// reservation for up to reservationTimeout, and a job that arrives
	// meanwhile cannot reserve at all: 2026-11-25 12:12, a 16 vCPU warm
	// spare held b05 for 13.5 minutes and the pool's next job waited 472 s.
	if !backed && !clearsAtOnce {
		return nil
	}
	if starvedFor < idleHostReservationGrace {
		fast, err := r.canFastReserve(ctx, pool, target, now)
		if err != nil {
			return err
		}
		if !fast {
			return nil
		}
	}

	logger.Info("reserving node to fit a starved runner", append([]any{
		"node", target.Name, "pool", pool.Name,
		"pod", unplacedPodName(pods), "starvedFor", starvedFor.String(),
		"backed", backed, "clearsAtOnce", clearsAtOnce, "lent", decision.lent,
	}, decision.logFields...)...)
	return r.reserveNode(ctx, target, value, now, decision.lent)
}

// reconcileHeldReservation decides one host the pool holds: release it once
// the pool is served or the host has seated what it can, rest it after a
// timeout or when only sandboxes in a turn hold it, and otherwise retire
// the idle Pods standing in the way.
func (r *RunnerPoolReconciler) reconcileHeldReservation(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	held *corev1.Node,
	pods []corev1.Pod,
	starvedFor time.Duration,
	now time.Time,
) error {
	logger := log.FromContext(ctx)
	if starvedFor == 0 {
		logger.Info("releasing node reservation; pool is served", "node", held.Name, "pool", pool.Name)
		return r.releaseReservation(ctx, held, time.Time{})
	}
	// A shape that seats once per host is served one host at a time, so
	// the host goes back as soon as it has seated all of this pool's
	// Pods it can, and the next reservation is taken in the same pass. No
	// cooldown: the host did what it was reserved for.
	seated, err := r.reservedHostSeated(ctx, pool, held, pods)
	if err != nil {
		return err
	}
	if seated {
		logger.Info("releasing node reservation; host has seated what it can for the pool",
			"node", held.Name, "pool", pool.Name)
		return r.releaseReservation(ctx, held, time.Time{})
	}
	if reservationAge(held, now) > reservationTimeout {
		logger.Info("releasing node reservation; timed out waiting for jobs to finish",
			"node", held.Name, "pool", pool.Name, "timeout", reservationTimeout,
			"cooldown", reservationCooldown)
		return r.releaseReservation(ctx, held, now.Add(reservationCooldown))
	}
	// A warm spare checks for sandbox turns sooner: it waits on no job, and
	// on 2026-12-23 from 18:03 to 18:16 an 8vcpu-32gb spare held the fleet's
	// first reservation 3 minutes at a time on two hosts in a turn.
	wait := sandboxTurnReservationWait
	if age := reservationAge(held, now); age > sandboxTurnSpareWait && age <= wait && !r.reservationBacked(ctx, pool, pods) {
		wait = sandboxTurnSpareWait
	}
	if reservationAge(held, now) > wait {
		turns, err := r.reservedHostWaitsOnSandboxTurns(ctx, pool, held, pods)
		if err != nil {
			return err
		}
		if turns {
			// Rest the host briefly, so the pass that follows reserves
			// another host instead of taking this one again, or for
			// reservationCooldown when its turns already released it
			// within sandboxTurnRepeatWindow.
			rest := sandboxTurnReservationRest
			if at, err := time.Parse(time.RFC3339, held.Annotations[sandboxTurnReleasedAtAnnotation]); err == nil && now.Sub(at) < sandboxTurnRepeatWindow {
				rest = reservationCooldown
			}
			logger.Info("releasing node reservation; sandboxes in a turn hold it",
				"node", held.Name, "pool", pool.Name, "after", wait, "cooldown", rest)
			return r.releaseReservationWith(ctx, held, now.Add(rest), map[string]string{
				sandboxTurnReleasedAtAnnotation: now.UTC().Format(time.RFC3339),
			})
		}
	}
	return r.retireIdlePodsOnReservedNode(ctx, held, pool, now)
}

// releaseSurplusReservations hands back the hosts a pool holds beyond the
// Pods it still has to place, newest first since they have drained least.
// A Pod of a pool holding several hosts can land on an unreserved host, and
// the host reserved for it would otherwise wait out its timeout for nothing.
func (r *RunnerPoolReconciler) releaseSurplusReservations(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	nodes []corev1.Node,
	unplaced int,
	now time.Time,
) error {
	held := reservedNodes(nodes, podtemplate.ReservationValue(pool.Name))
	surplus := len(held) - reservationHostsWanted(pool, unplaced)
	if surplus <= 0 {
		return nil
	}
	sort.SliceStable(held, func(i, j int) bool {
		return reservationAge(held[i], now) < reservationAge(held[j], now)
	})
	for _, node := range held[:surplus] {
		log.FromContext(ctx).Info("releasing node reservation; pool holds more hosts than it has Pods to place",
			"node", node.Name, "pool", pool.Name)
		if err := r.releaseReservation(ctx, node, time.Time{}); err != nil {
			return err
		}
	}
	return nil
}

// reservationHostsWanted is how many hosts a pool's unplaced Pods call for:
// one per Pod, or one per two for a half-host shape (spec.pairOnHost), whose
// reserved host seats two.
func reservationHostsWanted(pool *tuistv1.RunnerPool, unplaced int) int {
	if pool.Spec.PairOnHost {
		return (unplaced + 1) / 2
	}
	return unplaced
}

// reservationRoom reports whether the pool may take one more host. Each
// host it holds stands for the Pods one host seats (reservationHostsWanted).
// The fleet's first reservation is open to any pool; past it, up to
// maxParallelReservations, only a pool with queued jobs whose shape takes a
// whole host, or half of one, may take more.
//
// The half-host shape (8vcpu-32gb) joined the parallel reservations on
// 2026-12-24: at 16:00 the day before, 16vcpu-64gb held all three on shared
// hosts while one account's 13 and then 24 8vcpu-32gb jobs waited for the
// fleet's first, 7.5 minutes for the first host and up to 677 s per job.
// A runner image candidate keeps to the first: it serves only the line probe.
func reservationRoom(pool *tuistv1.RunnerPool, nodes []corev1.Node, unplaced int, backed bool) bool {
	if len(reservedNodes(nodes, podtemplate.ReservationValue(pool.Name))) >= reservationHostsWanted(pool, unplaced) {
		return false
	}
	total := reservationCount(nodes)
	if total < maxFleetReservations {
		return true
	}
	if !backed || total >= maxParallelReservations {
		return false
	}
	if pool.Spec.LargeShapeHosts || (pool.Spec.PairOnHost && !isRunnerImageCandidate(pool)) {
		return true
	}
	return wholeHostMacOSShape(pool, nodes) && (total+1)*4 <= healthyNodes(nodes)
}

// wholeHostMacOSShape reports whether a macOS pool's guest takes a whole host
// on every healthy host of its fleet (the rack's 16 vCPU / 48 GB shape). Such a
// pool, like a Linux pool with spec.largeShapeHosts, is served one host per
// drain, so with one reservation a burst waits out the jobs on one host after
// another. On 2026-12-17 from 15:34 to 15:58 bundle-27's 16 vCPU pool held
// the rack's one reservation on b16, b05 and b20 in turn, and
// b27-macos-27-16vcpu-48gb, starved since about 15:42, got its first host at
// 15:58; jobs of both waited up to 14 minutes. The fleet keeps at least three
// quarters of its healthy hosts unreserved, so a small fleet keeps one
// reservation.
func wholeHostMacOSShape(pool *tuistv1.RunnerPool, nodes []corev1.Node) bool {
	if pool.Spec.OS != "darwin" {
		return false
	}
	var healthy []*corev1.Node
	for i := range nodes {
		if nodeFilterReason(&nodes[i]) == "" {
			healthy = append(healthy, &nodes[i])
		}
	}
	return shapeSeatsOncePerHost(healthy, podShapeOf(pool))
}

// reservationBacked reports whether the pool's unplaced Pods are waiting on
// dispatchable queued jobs that its own bound idle Pods cannot absorb, or
// whether they are warm spare. Without signals the answer is unknown, and it
// is read as backed so a reservation behaves as it did before this check.
func (r *RunnerPoolReconciler) reservationBacked(ctx context.Context, pool *tuistv1.RunnerPool, pods []corev1.Pod) bool {
	return r.unservedQueuedJobs(ctx, pool, pods) > 0
}

// unservedQueuedJobs is how many of the pool's dispatchable queued jobs its
// bound idle Pods cannot absorb: the unplaced Pods beyond it are warm spare.
// Without signals the count is unknown and reads as unbounded, so every
// unplaced Pod is treated as waited on.
func (r *RunnerPoolReconciler) unservedQueuedJobs(ctx context.Context, pool *tuistv1.RunnerPool, pods []corev1.Pod) int32 {
	if r.SignalsClient == nil {
		return math.MaxInt32
	}
	signals, err := r.SignalsClient.Signals(ctx, pool.Name)
	if err != nil {
		log.FromContext(ctx).Info("pool demand unknown; treating it as queued", "pool", pool.Name, "error", err.Error())
		return math.MaxInt32
	}
	var idleBound int32
	for i := range pods {
		pod := &pods[i]
		if isAlive(pod) && pod.Spec.NodeName != "" && isIdle(pod) {
			idleBound++
		}
	}
	return signals.Queued - idleBound
}

// canFastReserve only accelerates an otherwise idle-clearing reservation.
// Re-read demand, Pods and replica allocations: the earlier placement snapshot
// alone cannot distinguish burst spare from a currently withheld queue, or
// idle runners already allocated to another pool's arriving work.
func (r *RunnerPoolReconciler) canFastReserve(ctx context.Context, pool *tuistv1.RunnerPool, node *corev1.Node, now time.Time) (bool, error) {
	if r.SignalsClient == nil {
		return false, nil
	}
	signals, err := r.SignalsClient.Signals(ctx, pool.Name)
	if err != nil {
		return false, fmt.Errorf("fetch demand for fast reservation: %w", err)
	}
	var pods corev1.PodList
	if err := r.apiReader().List(ctx, &pods); err != nil {
		return false, err
	}
	alive, retiring := map[string]int32{}, map[string]int32{}
	kept := map[string]corev1.ResourceList{}
	var ownPods []corev1.Pod
	var keptSlots int
	var idleBound int32
	rejected := false
	for i := range pods.Items {
		pod := &pods.Items[i]
		runner := pod.Namespace == pool.Namespace && isRunnerPod(pod)
		name := pod.Labels["tuist.dev/runner-pool"]
		if runner && isAlive(pod) {
			alive[name]++
			if name == pool.Name {
				ownPods = append(ownPods, *pod)
				if pod.Spec.NodeName != "" && isIdle(pod) {
					idleBound++
				}
				rejected = rejected || (pod.Spec.NodeName == "" && rejectedForCapacity(pod, now, preemptionWait))
			}
		}
		if pod.Spec.NodeName != node.Name {
			continue
		}
		// A marked/deleting runner is already freeing this host. Do not reserve
		// it early or count the same surplus again while deletion finishes.
		_, marked := preemptionMark(pod, now)
		if runner && (!pod.DeletionTimestamp.IsZero() || marked) {
			return false, nil
		}
		if runner && name != pool.Name && isAlive(pod) && isIdle(pod) && !seatInFlight(pod, now) {
			retiring[name]++
			continue
		}
		// Revalidate fit against the uncached snapshot, including a runner
		// that claimed since target selection and native sandbox executions
		// outside the runners namespace. Never accelerate a wait on a job.
		if pool.Spec.OS == "darwin" {
			footprint := nativePodFootprint(pod)
			keptSlots += footprint.slots
			addResources(kept, node.Name, corev1.ResourceList{
				corev1.ResourceCPU:    *resource.NewMilliQuantity(footprint.cpu, resource.DecimalSI),
				corev1.ResourceMemory: *resource.NewQuantity(footprint.memory, resource.BinarySI),
			})
		} else if !(pod.Namespace == r.SandboxesNamespace && isSandboxDaemon(pod)) && isAlive(pod) {
			addResources(kept, node.Name, podFootprint(pod))
		}
	}
	if !rejected || signals.Queued <= idleBound || len(retiring) == 0 {
		return false, nil
	}
	daemons, err := r.reservationSandboxDaemons(ctx, pool)
	if err != nil {
		return false, err
	}
	if (pool.Spec.OS == "darwin" && keptSlots >= 2) || !fitsBeside(nodeWithoutSandboxes(node, daemons), kept[node.Name], unplacedFootprint(pool, ownPods)) {
		return false, nil
	}
	for name, count := range retiring {
		sibling := &tuistv1.RunnerPool{}
		if err := r.apiReader().Get(ctx, client.ObjectKey{Namespace: pool.Namespace, Name: name}, sibling); err != nil {
			return false, err
		}
		if sibling.Spec.Autoscaling == nil || !sibling.Spec.Autoscaling.Enabled {
			return false, nil
		}
		if count > alive[name]-sibling.Spec.Replicas {
			if pool.Spec.OS != "linux" {
				return false, nil
			}
			// The memory allocation can still fund this warm stock while
			// CPU or packing prevents the queued runner from landing. Reclaim
			// only stock its own queue does not need; the CPU-aware allocator
			// also lowers its replica target when the shared budget is full.
			demand, err := r.SignalsClient.Signals(ctx, name)
			if err != nil {
				return false, fmt.Errorf("fetch victim demand for fast reservation: %w", err)
			}
			var elsewhere int32
			for i := range pods.Items {
				pod := &pods.Items[i]
				_, marked := preemptionMark(pod, now)
				if pod.Namespace == pool.Namespace && pod.Labels["tuist.dev/runner-pool"] == name &&
					isAlive(pod) && isIdle(pod) && !marked && !isStaleRunner(pod, sibling) && isWarmCapacity(pod, sibling) &&
					pod.Spec.NodeName != "" && pod.Spec.NodeName != node.Name {
					elsewhere++
				}
			}
			if demand.Queued+demand.BlockedDemand() > elsewhere {
				return false, nil
			}
		}
		for i := range pods.Items {
			pod := &pods.Items[i]
			if pod.Namespace != pool.Namespace || pod.Spec.NodeName != node.Name || pod.Labels["tuist.dev/runner-pool"] != name || !isAlive(pod) || !isIdle(pod) || seatInFlight(pod, now) {
				continue
			}
			since, warm := warmSince(pod)
			if !warm || now.Sub(since) < preemptionGrace || isStaleRunner(pod, sibling) || !isWarmCapacity(pod, sibling) {
				return false, nil
			}
		}
	}
	return true, nil
}

// trackStarvation folds the pool's current placement state into
// `status.UnplaceableSince` and returns how long it has been starved.
// Zero means nothing is waiting.
//
// The caller mutates the pool in place; the reconciler's existing
// `Status().Update` at the end of the pass persists it, the same way
// `ObservedImage`/`ImageRolledAt` are handled.
//
// This replaces a per-Pod age test. Measuring starvation on a Pod's own
// `CreationTimestamp` cannot work while the reaper deletes unplaced Pods
// at `startTimeoutSeconds` and the pool recreates them: a Pod only
// counted as starved between the 2-minute grace and the 5-minute reap,
// so the moment a cohort was reaped together the replacements were all
// too young, the pool read as "served", and a reservation part-way
// through draining a host was thrown away. Production, 2026-09-04
// 08:24:24: a reap and a "pool is served" release in the same second,
// with the pool going 3 -> 2 -> 1 -> 0 Running across the window.
func trackStarvation(pool *tuistv1.RunnerPool, pods []corev1.Pod, unplaced int, now time.Time) time.Duration {
	if unplaced <= 0 {
		pool.Status.UnplaceableSince = nil
		return 0
	}
	if pool.Status.UnplaceableSince == nil {
		// Seed from the oldest Pod still waiting rather than from now.
		// The stamp is the only durable record of the wait, so a
		// controller restart — or the first reconcile after this field
		// was introduced — would otherwise forgive every starvation in
		// flight and make a Pod that has waited an hour look brand new.
		start := now
		if oldest := oldestUnplacedCreation(pods); !oldest.IsZero() && oldest.Before(start) {
			start = oldest
		}
		stamp := metav1.NewTime(start)
		pool.Status.UnplaceableSince = &stamp
	}
	if elapsed := now.Sub(pool.Status.UnplaceableSince.Time); elapsed > 0 {
		return elapsed
	}
	// A starvation that starts this instant has lasted no time, but it
	// IS a starvation — a flat zero would read as "served" and release
	// a reservation that is still needed.
	return time.Nanosecond
}

// oldestUnplacedCreation is the creation time of the longest-waiting
// unplaced Pod, or the zero time when nothing is waiting.
func oldestUnplacedCreation(pods []corev1.Pod) time.Time {
	var oldest time.Time
	for i := range pods {
		pod := &pods[i]
		if !isAlive(pod) || pod.Spec.NodeName != "" {
			continue
		}
		created := pod.CreationTimestamp.Time
		if oldest.IsZero() || created.Before(oldest) {
			oldest = created
		}
	}
	return oldest
}

// unplacedDemand is how many Pods the pool has yet to place: its unscheduled
// Pods, or its shortfall of bound Pods against `spec.replicas` when that is
// larger.
//
// The shortfall is what makes the signal survive the reap. Between the reaper
// deleting an unplaced Pod and the converge loop recreating it, the pool can
// momentarily own no unplaced Pod at all while being no better served than it
// was a second earlier. `spec.replicas` is set by the autoscaler from real
// demand and is untouched by the reap, so it still reports the gap.
//
// An image pool creates a Pod only for a queued job, while its replicas stay
// up for as long as an hour after the last one. Its shortfall therefore counts
// only up to its queued jobs: without that, on 2026-12-23 each finished job
// left the pool reserving production hosts, and retiring their warm runners,
// for a Pod it was never going to create.
func (r *RunnerPoolReconciler) unplacedDemand(ctx context.Context, pool *tuistv1.RunnerPool, pods []corev1.Pod) int {
	bound := 0
	unplaced := 0
	for i := range pods {
		pod := &pods[i]
		if !isAlive(pod) {
			continue
		}
		if pod.Spec.NodeName == "" {
			unplaced++
			continue
		}
		bound++
	}
	shortfall := int(pool.Spec.Replicas) - bound
	if pool.Spec.ImagePool && shortfall > unplaced {
		shortfall = min(shortfall, int(r.unservedQueuedJobs(ctx, pool, pods)))
	}
	return max(unplaced, shortfall)
}

// unplacedPodName names an unplaced Pod for the reservation log line.
// Purely for reporting — the decision is the pool-level clock above.
func unplacedPodName(pods []corev1.Pod) string {
	for i := range pods {
		pod := &pods[i]
		if isAlive(pod) && pod.Spec.NodeName == "" {
			return pod.Name
		}
	}
	return ""
}

// longerStarvedPool names a sibling on this fleet that has been unable
// to place for longer than this pool and could still use a reservation.
// Empty when this pool is first in line.
//
// A pool with a queued job (backed) does not yield to a sibling whose
// unplaced Pods are only warm spares: a warm floor that stays short keeps
// its starvation clock running for hours, and would otherwise hold the
// fleet's one reservation ahead of every job on other shapes. On
// 2026-12-02 the 16vcpu-32gb floor had been short since 08:25, so a
// 16vcpu-64gb job queued at 10:17 never reserved, and at 10:31 the freed
// host went to a 16vcpu-32gb warm runner.
func (r *RunnerPoolReconciler) longerStarvedPool(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	nodes []corev1.Node,
	now time.Time,
	backed bool,
) (string, error) {
	mine := pool.Status.UnplaceableSince
	if mine == nil {
		return "", nil
	}
	daemons, err := r.reservationSandboxDaemons(ctx, pool)
	if err != nil {
		return "", err
	}
	available := make([]corev1.Node, len(nodes))
	for i := range nodes {
		available[i] = *nodeAfterSandboxReclaim(&nodes[i], daemons)
	}

	var pools tuistv1.RunnerPoolList
	if err := r.List(ctx, &pools, client.InNamespace(pool.Namespace)); err != nil {
		return "", fmt.Errorf("list runner pools for reservation arbitration: %w", err)
	}

	for i := range pools.Items {
		sibling := &pools.Items[i]
		if sibling.Name == pool.Name || !sibling.DeletionTimestamp.IsZero() {
			continue
		}
		if sibling.Spec.OS != pool.Spec.OS || sibling.Spec.FleetSelector != pool.Spec.FleetSelector {
			continue
		}
		since := sibling.Status.UnplaceableSince
		if since == nil || !since.Time.Before(mine.Time) {
			continue
		}
		if now.Sub(since.Time) < reservationGrace {
			continue
		}
		// Only yield to a sibling a drain could actually serve. A shape
		// no host can seat even empty never stops being starved, so
		// yielding to it would not be waiting for a turn — it would be
		// a permanent block, trading the starvation this fix removes
		// for a worse one it introduced.
		if !shapeSeatableOnFleet(available, podShape{
			cpuMilli: sibling.Spec.PodCPUMilli,
			memoryMB: sibling.Spec.PodMemoryMB,
		}) {
			continue
		}
		var siblingPods corev1.PodList
		if err := r.List(ctx, &siblingPods, client.InNamespace(pool.Namespace), client.MatchingLabels{"tuist.dev/runner-pool": sibling.Name}); err != nil {
			return "", fmt.Errorf("list pods of %s for reservation arbitration: %w", sibling.Name, err)
		}
		siblingBacked := r.reservationBacked(ctx, sibling, siblingPods.Items)
		if backed && !siblingBacked {
			continue
		}
		// Nor to a sibling that could not take the host anyway: one already
		// holding a host per Pod it has to place, or a small shape once the
		// fleet's first reservation is out. Yielding to it would leave the
		// parallel reservation unused.
		if !reservationRoom(sibling, nodes, r.unplacedDemand(ctx, sibling, siblingPods.Items), siblingBacked) {
			continue
		}
		return sibling.Name, nil
	}
	return "", nil
}

// shapeSeatableOnFleet reports whether any healthy host could seat this
// shape if it were empty.
func shapeSeatableOnFleet(nodes []corev1.Node, shape podShape) bool {
	if shape.cpuMilli <= 0 || shape.memoryMB <= 0 {
		return false
	}
	for i := range nodes {
		if nodeFilterReason(&nodes[i]) != "" {
			continue
		}
		if nodeSeatsForShape(&nodes[i], shape) >= 1 {
			return true
		}
	}
	return false
}

type reservationDecision struct {
	node         *corev1.Node
	clearsAtOnce bool
	// lent marks a large-shape host reserved for a borrowing pool
	// (spec.borrowLargeShapeHosts).
	lent      bool
	logFields []any
}

// pickReservationTarget chooses the host to drain: one that could seat
// this pool's shape if it were empty, is not already reserved, and is
// otherwise healthy.
//
// Preference is the host that will converge soonest — fewest Pods
// running customer jobs or still turning their seat into a runner, since
// those are the ones a reservation can only wait for. Other idle Pods are
// not counted; retiring them is immediate. Among
// hosts that converge equally soon, one already holding the pool's golden
// image wins, so the starved job clones it instead of pulling it. Holding
// the image never outranks convergence, since a customer job can run longer
// than a pull. Then a host holding the cache volumes of the pool's queued
// jobs wins, then a holder predicted from recent demand for warm spares; a pull
// costs more than a cold volume, so it ranks below the image. Then a host
// holding no macOS sandbox session wins, since a
// session resumes only on its own Mac and waits out the reservation. Remaining
// ties break on name so a reservation does not
// wander between reconciles. The decision also records whether the chosen
// host clears at once (or, on Linux, fits beside retained Pods after idle
// runners retire), plus the alternatives for reservation-time logging.
//
// With `lend`, a borrowing pool may also take a large-shape host that clears
// at once and lendableLargeShapeHosts allows, after every host of its own
// that clears at once.
func (r *RunnerPoolReconciler) pickReservationTarget(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	nodes []corev1.Node,
	pods []corev1.Pod,
	now time.Time,
	backed bool,
	lend bool,
) (*reservationDecision, error) {
	shape := podShape{cpuMilli: pool.Spec.PodCPUMilli, memoryMB: pool.Spec.PodMemoryMB}
	if shape.cpuMilli <= 0 || shape.memoryMB <= 0 {
		return nil, nil
	}
	// A warm spare must not take a sibling's warm runner of its own size or
	// larger: that runner also needed a whole host, so retiring it only moves
	// the cold start to the sibling's next job. On 2026-11-25 the two rack
	// 16 vCPU pools retired each other's only warm runner this way all day.
	protected := map[string]bool{}
	// A macOS warm spare also retires only runners beyond their pool's
	// allocation (`surplus`). One within it is recreated at once and takes
	// the next seat a finished job frees, so retiring it only trades one
	// pool's warm runner for another's and boots both. On 2026-12-06 the
	// rack was allocated 44 of 44 slots, and the 16 vCPU pool's replacement
	// spares emptied a host of two such 8 vCPU runners for nearly every job
	// it ran: 43 reservations for 42 jobs from 00:00 to 01:00 UTC.
	//
	// Only while the pool already has an idle runner on a host, though. A pool
	// with none starts its next job cold, and on a fully allocated rack no host
	// holds only surplus runners, so its spare never lands: on 2026-12-07 from
	// 09:00 the 16 vCPU pool kept about two spares unplaced for up to 38
	// minutes, often had no idle runner, and its jobs waited for a queued
	// reservation and a boot (p90 29 s, up to 334 s). At night it kept two to
	// four idle, so the churn above stays fixed.
	var surplus map[string]int32
	idleBound := false
	for i := range pods {
		pod := &pods[i]
		idleBound = idleBound || (isAlive(pod) && pod.Spec.NodeName != "" && isIdle(pod))
	}
	if !backed {
		var pools tuistv1.RunnerPoolList
		if err := r.List(ctx, &pools, client.InNamespace(pool.Namespace)); err != nil {
			return nil, fmt.Errorf("list runner pools for reservation target: %w", err)
		}
		for i := range pools.Items {
			sibling := &pools.Items[i]
			if sibling.Name != pool.Name && sibling.Spec.PodCPUMilli >= shape.cpuMilli {
				protected[sibling.Name] = true
			}
		}
		if pool.Spec.OS == "darwin" && idleBound {
			surplus = map[string]int32{}
			for i := range pools.Items {
				surplus[pools.Items[i].Name] = -pools.Items[i].Spec.Replicas
			}
		}
	}
	daemons, err := r.reservationSandboxDaemons(ctx, pool)
	if err != nil {
		return nil, err
	}

	siblings, err := r.fleetShapes(ctx, pool)
	if err != nil {
		return nil, err
	}

	fleetPods, err := r.reservationPods(ctx, pool)
	if err != nil {
		return nil, fmt.Errorf("list pods for reservation target: %w", err)
	}

	owned := map[string]int{}
	// Why owned Pods are waited out, for the reservation's log line: a
	// claimed job, a seat still in flight, else a protected warm runner.
	claimed := map[string]int{}
	inFlight := map[string]int{}
	retirable := map[string]int{}
	ownPool := map[string]int32{}
	kept := map[string]corev1.ResourceList{}
	for i := range fleetPods {
		if pod := &fleetPods[i]; surplus != nil && isRunnerPod(pod) && isAlive(pod) {
			surplus[pod.Labels["tuist.dev/runner-pool"]]++
		}
	}
	// Only one host is reserved, so each candidate may spend a pool's whole
	// surplus on its own runners.
	spent := map[string]map[string]int32{}
	for i := range fleetPods {
		pod := &fleetPods[i]
		if pod.Namespace == r.SandboxesNamespace && isSandboxDaemon(pod) {
			continue // Already subtracted from the node, even if namespaces coincide.
		}
		if pod.Spec.NodeName == "" || !isAlive(pod) {
			continue
		}
		if !isRunnerPod(pod) {
			addResources(kept, pod.Spec.NodeName, podFootprint(pod))
			continue
		}
		// This pool's own Pods are never retired by the reaper, so for
		// the purposes of this reservation they are permanent occupants
		// and have to come off the candidate's usable seats. Other
		// pools' Pods do not: idle ones are retired immediately, and
		// running ones and seats still in flight are waited out.
		if pod.Labels["tuist.dev/runner-pool"] == pool.Name {
			ownPool[pod.Spec.NodeName]++
			addResources(kept, pod.Spec.NodeName, podFootprint(pod))
			continue
		}
		within := false
		if name := pod.Labels["tuist.dev/runner-pool"]; surplus != nil && isIdle(pod) && !seatInFlight(pod, now) && !protected[name] {
			if spent[pod.Spec.NodeName] == nil {
				spent[pod.Spec.NodeName] = map[string]int32{}
			}
			spent[pod.Spec.NodeName][name]++
			within = spent[pod.Spec.NodeName][name] > surplus[name]
		}
		if !isIdle(pod) || seatInFlight(pod, now) || protected[pod.Labels["tuist.dev/runner-pool"]] || within {
			owned[pod.Spec.NodeName]++
			addResources(kept, pod.Spec.NodeName, podFootprint(pod))
			switch {
			case !isIdle(pod):
				claimed[pod.Spec.NodeName]++
			case seatInFlight(pod, now):
				inFlight[pod.Spec.NodeName]++
			}
			continue
		}
		retirable[pod.Spec.NodeName]++
	}

	permanent := permanentFootprints(fleetPods, pool, r.SandboxesNamespace)
	need := unplacedFootprint(pool, pods)
	sandboxExcessCPU := map[string]int64{}
	// Agent sandboxes still above their floor once the reclaim has paused the
	// idle ones are in a turn, which the reservation does not wait out
	// (sandboxTurnReservationWait), while a CI job ends.
	agentTurns := map[string]bool{}
	for _, d := range daemons {
		sandboxExcessCPU[d.node] += d.cpuMilli - d.floorCPUMilli
		if !d.execution && d.cpuMilli > d.floorCPUMilli {
			agentTurns[d.node] = true
		}
	}
	clearsAtOnce := func(node *corev1.Node) bool {
		available := nodeWithoutSandboxes(node, daemons)
		if pool.Spec.OS == "linux" {
			return (owned[node.Name] == 0 || retirable[node.Name] > 0) && fitsBeside(available, kept[node.Name], need)
		}
		if owned[node.Name] == 0 {
			return true
		}
		return false
	}

	var lendable map[string]bool
	if lend {
		if lendable, err = r.lendableLargeShapeHosts(ctx, pool, nodes, fleetPods, now); err != nil {
			return nil, err
		}
	}
	borrowed := func(node *corev1.Node) bool {
		return !pool.Spec.LargeShapeHosts && isLargeShapeHost(node)
	}

	candidates := make([]*corev1.Node, 0, len(nodes))
	excluded := make(map[string]string, len(nodes))
	// A warm spare of a large-shape pool reserves only within the group.
	group := !backed && hasLargeShapeHost(nodes)
	for i := range nodes {
		node := &nodes[i]
		if reason := nodeFilterReason(node); reason != "" {
			excluded[node.Name] = reason
			continue
		}
		if !warmMayUseNode(pool, node, group) && !(borrowed(node) && lendable[node.Name]) {
			excluded[node.Name] = "host_group"
			continue
		}
		// A lent host retires idle runners only, so a large-shape job
		// running there is never waited out.
		if borrowed(node) && !clearsAtOnce(node) {
			excluded[node.Name] = "large_shape_busy"
			continue
		}
		if isReserved(node) {
			excluded[node.Name] = "reserved"
			continue
		}
		if inReservationCooldown(node, now) {
			excluded[node.Name] = "reservation_cooldown"
			continue
		}
		// Sandbox daemons count at their floor: a reserved host's grant asks
		// the server to pause its idle sandboxes and shrink the daemons, so
		// their CPU and memory clear like idle runners do. Counted at what
		// they hold now, no host qualified while every host ran a sandbox:
		// on 2026-12-03 from 15:18 to 17:07 sandboxes held 2.4 to 8.3 CPUs on
		// all 15 hosts, the 16vcpu-64gb pool (30.01 of 31 CPUs) took no
		// reservation, and its queued jobs waited up to 8,700 s.
		available := nodeAfterSandboxReclaim(node, daemons)
		// The host has to seat the Pod beside what a reservation never
		// clears: this pool's own Pods and the Pods that are not runners.
		// The release below uses the same test, so a host it hands back is
		// never the next one reserved.
		if !fitsBeside(available, permanent[node.Name], need) {
			excluded[node.Name] = "permanent_occupants_or_shape"
			continue
		}
		seats := nodeSeatsForShape(available, shape)
		// Reserve only where a reservation can actually achieve
		// something: this shape must occupy more of the host than the
		// fleet's most granular shape does, which is precisely the case
		// where the seats it needs are the ones smaller Pods keep taking.
		//
		// Without this a homogeneous single-slot fleet would reserve for
		// an ordinary Pod that is merely queued behind one other Pod.
		// Nothing accumulates (the shape already fits one seat), and on a
		// one-host fleet the taint takes every pool out of service until
		// the reservation clears. Waiting for the seat is the correct
		// behaviour there, and it is what the allocator's cross-pool
		// reclaim already arranges.
		//
		// Compared before this pool's own Pods come off: with them taken
		// off first, an ordinary 8 vCPU rack pool holding one guest on a
		// two-guest host read as a one-seat shape and reserved the host,
		// retiring other pools' warm runners for a Pod that any freed seat
		// would have taken (2026-11-24/25: 26.5, 26.0.1 and 26.1.1 lost
		// their only warm runner to 27.1 and 27.2 reservations every hour).
		if seats >= maxSeatsOnNode(available, siblings) {
			excluded[node.Name] = "no_granularity_gain"
			continue
		}
		// Seats this reservation could actually end up with. A host
		// already holding one of this pool's own Pods cannot be cleared
		// for a second one, and ranking on occupancy alone would make it
		// look like the BEST candidate — its own idle Pod counts as zero
		// occupancy — so the reservation would settle on a host it can
		// never clear and burn the fleet's one slot until the timeout.
		seats -= ownPool[node.Name]
		if seats < 1 {
			excluded[node.Name] = "own_pool_seated"
			continue
		}
		candidates = append(candidates, node)
	}
	golden := podtemplate.GoldenNodeAffinityKey(pool.Spec.Image)
	queued, recent, signalStatus := r.reservationVolumeHolders(ctx, pool)
	sort.Slice(candidates, func(a, b int) bool {
		clearsA, clearsB := clearsAtOnce(candidates[a]), clearsAtOnce(candidates[b])
		if clearsA != clearsB {
			return clearsA
		}
		// Borrow a large-shape host only when none of the pool's own clears
		// at once: lending costs a large shape a warm runner.
		if borrowedA, borrowedB := borrowed(candidates[a]), borrowed(candidates[b]); borrowedA != borrowedB {
			return borrowedB
		}
		// A host whose agent sandboxes may be in a turn ranks below one that
		// only has jobs to wait out: on 2026-12-10 from 11:42 to 12:00 the
		// 16vcpu-32gb pool reserved six sandbox-held hosts in a row, each
		// with no job on it, released each after the turn wait and seated
		// nothing.
		if turnsA, turnsB := agentTurns[candidates[a].Name], agentTurns[candidates[b].Name]; turnsA != turnsB {
			return turnsB
		}
		if owned[candidates[a].Name] != owned[candidates[b].Name] {
			return owned[candidates[a].Name] < owned[candidates[b].Name]
		}
		// Then the host whose sandboxes hold the least above their floor,
		// since a sandbox in a turn is waited out like a job.
		if excessA, excessB := sandboxExcessCPU[candidates[a].Name], sandboxExcessCPU[candidates[b].Name]; excessA != excessB {
			return excessA < excessB
		}
		_, warmA := candidates[a].Labels[golden]
		_, warmB := candidates[b].Labels[golden]
		if warmA != warmB {
			return warmA
		}
		if holdsA, holdsB := queued[candidates[a].Name], queued[candidates[b].Name]; holdsA != holdsB {
			return holdsA
		}
		if holdsA, holdsB := recent[candidates[a].Name], recent[candidates[b].Name]; holdsA != holdsB {
			return holdsA
		}
		_, sessionsA := candidates[a].Labels[podtemplate.MacosSandboxSessionsLabel]
		_, sessionsB := candidates[b].Labels[podtemplate.MacosSandboxSessionsLabel]
		if sessionsA != sessionsB {
			return sessionsB
		}
		return candidates[a].Name < candidates[b].Name
	})
	// The ranking behind the choice, logged with the reservation: the pod
	// logs rotate within minutes, and on 2026-12-04 a 16vcpu-64gb
	// reservation waited 15 minutes on a host with two claimed jobs while
	// other hosts had none, and nothing left showed why it ranked first.
	ranking := make([]string, 0, min(len(candidates), reservationRankingLogged)+1)
	for _, node := range candidates[:min(len(candidates), reservationRankingLogged)] {
		name := node.Name
		ranking = append(ranking, fmt.Sprintf("%s clears=%t claimed=%d inFlight=%d protected=%d retirable=%d sandboxExcessCPU=%dm",
			name, clearsAtOnce(node), claimed[name], inFlight[name], owned[name]-claimed[name]-inFlight[name], retirable[name], sandboxExcessCPU[name]))
	}
	if len(excluded) > 0 {
		ranking = append(ranking, fmt.Sprintf("excluded %v", excluded))
	}
	// Keep this snapshot with the decision, not in per-reconcile log lines:
	// production needs the alternatives at the instant a reservation is taken.
	details := make([]map[string]any, 0, len(nodes))
	for i := range nodes {
		node := &nodes[i]
		_, image := node.Labels[golden]
		_, sessions := node.Labels[podtemplate.MacosSandboxSessionsLabel]
		details = append(details, map[string]any{
			"node": node.Name, "excluded": excluded[node.Name],
			"clearsAtOnce": clearsAtOnce(node), "occupantsToWait": owned[node.Name],
			"claimed": claimed[node.Name], "inFlight": inFlight[node.Name],
			"protected": owned[node.Name] - claimed[node.Name] - inFlight[node.Name], "retirable": retirable[node.Name],
			"sandboxExcessCPUMilli": sandboxExcessCPU[node.Name], "golden": image,
			"queuedVolumeHolder": queued[node.Name], "recentVolumeHolder": recent[node.Name],
			"sandboxSessions": sessions,
		})
	}
	fields := []any{
		"cacheSignals", signalStatus, "queuedVolumeHolders", queued,
		"recentVolumeHolders", recent, "candidates", details, "ranking", ranking,
	}
	if len(candidates) == 0 {
		log.FromContext(ctx).V(1).Info("no eligible reservation target", append([]any{"pool", pool.Name}, fields...)...)
		return nil, nil
	}
	return &reservationDecision{node: candidates[0], clearsAtOnce: clearsAtOnce(candidates[0]), lent: borrowed(candidates[0]), logFields: fields}, nil
}

// lendableLargeShapeHosts returns the large-shape hosts a borrowing pool may
// reserve: those whose lending still leaves one idle warm large-shape runner
// on another large-shape host once the large shapes' own queued jobs take
// theirs. A large-shape runner needs a whole host to come back, so without
// this reserve the next 16 vCPU job boots cold behind the borrower's jobs.
// Replaying 2026-12-11 to 12-16, lending with one warm runner kept cut
// customer 8vcpu-32gb waits over a minute from 179 to 60 and delayed 3 to 5
// 16 vCPU jobs; without the reserve it delayed 9. Unknown demand lends
// nothing.
func (r *RunnerPoolReconciler) lendableLargeShapeHosts(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	nodes []corev1.Node,
	fleetPods []corev1.Pod,
	now time.Time,
) (map[string]bool, error) {
	var pools tuistv1.RunnerPoolList
	if err := r.List(ctx, &pools, client.InNamespace(pool.Namespace)); err != nil {
		return nil, fmt.Errorf("list runner pools for large-shape lending: %w", err)
	}
	large := map[string]*tuistv1.RunnerPool{}
	for i := range pools.Items {
		sibling := &pools.Items[i]
		if sibling.Spec.LargeShapeHosts && sibling.Spec.OS == pool.Spec.OS && sibling.Spec.FleetSelector == pool.Spec.FleetSelector && sibling.DeletionTimestamp.IsZero() {
			large[sibling.Name] = sibling
		}
	}
	hosts := map[string]bool{}
	for i := range nodes {
		if isLargeShapeHost(&nodes[i]) {
			hosts[nodes[i].Name] = true
		}
	}

	warm := map[string]int64{}
	var total int64
	for i := range fleetPods {
		pod := &fleetPods[i]
		owner := large[pod.Labels["tuist.dev/runner-pool"]]
		if owner == nil || pod.Namespace != pool.Namespace {
			continue
		}
		if !hosts[pod.Spec.NodeName] || !isAlive(pod) || !isIdle(pod) || seatInFlight(pod, now) {
			continue
		}
		if _, marked := preemptionMark(pod, now); marked || isStaleRunner(pod, owner) || !isWarmCapacity(pod, owner) {
			continue
		}
		warm[pod.Spec.NodeName]++
		total++
	}
	// Every queued large-shape job takes a warm runner, its own pool's idle
	// ones included, so they come off the reserve whole.
	if r.SignalsClient == nil {
		return nil, nil
	}
	var queued int64
	for name := range large {
		signals, err := r.SignalsClient.Signals(ctx, name)
		if err != nil {
			log.FromContext(ctx).Info("large-shape demand unknown; lending no host", "pool", name, "error", err.Error())
			return nil, nil
		}
		queued += int64(max(signals.Queued, 0))
	}

	lendable := map[string]bool{}
	for host := range hosts {
		if total-warm[host]-queued >= 1 {
			lendable[host] = true
		}
	}
	return lendable, nil
}

// reservationVolumeHolders keeps queued and speculative demand distinct.
// Linux pools and unknown signals rank no host above another.
func (r *RunnerPoolReconciler) reservationVolumeHolders(ctx context.Context, pool *tuistv1.RunnerPool) (map[string]bool, map[string]bool, string) {
	if r.SignalsClient == nil || pool.Spec.OS == "linux" {
		return nil, nil, "unavailable"
	}
	signals, err := r.SignalsClient.Signals(ctx, pool.Name)
	if err != nil {
		return nil, nil, "error"
	}
	holders := make(map[string]bool, len(signals.PreferredNodes))
	for _, node := range signals.PreferredNodes {
		holders[node] = true
	}
	recent := make(map[string]bool)
	if signals.Queued == 0 && len(signals.PreferredNodes) == 0 {
		for _, node := range signals.RecentPreferredNodes {
			recent[node] = true
		}
	}
	return holders, recent, "available"
}

func (r *RunnerPoolReconciler) reservationSandboxDaemons(ctx context.Context, pool *tuistv1.RunnerPool) ([]sandboxDaemon, error) {
	if pool.Spec.OS != "linux" {
		return nil, nil
	}
	return listSandboxDaemons(ctx, r.apiReader(), r.SandboxesNamespace)
}

// reservationPods lists the Pods that decide whether a host can be cleared
// for pool. On Linux that is every Pod in the cluster, read uncached: a Pod
// outside the runners namespace (another namespace's DaemonSet, the
// remote-execution gateway) holds the host's CPU as surely as a runner does,
// and the reservation never removes it. On 2026-12-01 a 16 vCPU pool, whose
// Pod needs 30.01 of a RISE-L's 31 CPUs, reserved a host whose DaemonSets
// and one gateway replica requested 1.04 CPUs, and its Pods stayed Pending
// on "Insufficient cpu" for the whole reservation. On macOS that is the
// runners namespace plus the native sandbox executions, read uncached: an
// execution holds one of the host's two VM slots and its CPU until the
// session ends, which no reservation waits out. On 2026-12-02 the 16 vCPU
// bundle-27 pool reserved ber1-runner-b08, whose 8 CPU sandbox had run for
// 32 hours, held it to the 15-minute timeout with no job running there,
// and three of its Pods stayed Pending meanwhile.
func (r *RunnerPoolReconciler) reservationPods(ctx context.Context, pool *tuistv1.RunnerPool) ([]corev1.Pod, error) {
	var pods corev1.PodList
	if pool.Spec.OS != "linux" {
		if err := r.List(ctx, &pods, client.InNamespace(pool.Namespace)); err != nil {
			return nil, err
		}
		if r.SandboxesNamespace == "" {
			return pods.Items, nil
		}
		var sandboxes corev1.PodList
		if err := r.apiReader().List(ctx, &sandboxes, client.InNamespace(r.SandboxesNamespace), client.MatchingLabels{macosSandboxRole: "execution"}); err != nil {
			return nil, err
		}
		return append(pods.Items, sandboxes.Items...), nil
	}
	if err := r.apiReader().List(ctx, &pods); err != nil {
		return nil, err
	}
	return pods.Items, nil
}

// isRunnerPod reports whether a Pod belongs to a RunnerPool. The runners
// namespace also holds the cache-volume agent DaemonSet.
func isRunnerPod(pod *corev1.Pod) bool {
	return pod.Labels["tuist.dev/runner-pool"] != ""
}

// reservedHostSeated reports whether the held host has no room left for
// another of this pool's Pods, even once every other pool's Pod is gone.
func (r *RunnerPoolReconciler) reservedHostSeated(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	node *corev1.Node,
	pods []corev1.Pod,
) (bool, error) {
	daemons, err := r.reservationSandboxDaemons(ctx, pool)
	if err != nil {
		return false, err
	}
	fleetPods, err := r.reservationPods(ctx, pool)
	if err != nil {
		return false, fmt.Errorf("list pods on reserved node %s: %w", node.Name, err)
	}
	permanent := permanentFootprints(fleetPods, pool, r.SandboxesNamespace)
	// At the daemons' floor, as the target was picked: their sandboxes are
	// still being paused, and counted as they are now the host would read as
	// seated and go back before they were.
	return !fitsBeside(nodeAfterSandboxReclaim(node, daemons), permanent[node.Name], unplacedFootprint(pool, pods)), nil
}

// reservedHostWaitsOnSandboxTurns reports whether a reserved host is held
// only by its agent sandboxes: no other pool's runner is left on it, and the
// starved Pod would fit with the agent daemons at their floor but does not
// with them as they are. Remote execution workers count as they are.
func (r *RunnerPoolReconciler) reservedHostWaitsOnSandboxTurns(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	node *corev1.Node,
	pods []corev1.Pod,
) (bool, error) {
	daemons, err := r.reservationSandboxDaemons(ctx, pool)
	if err != nil {
		return false, err
	}
	fleetPods, err := r.reservationPods(ctx, pool)
	if err != nil {
		return false, fmt.Errorf("list pods on reserved node %s: %w", node.Name, err)
	}
	for i := range fleetPods {
		pod := &fleetPods[i]
		if pod.Spec.NodeName == node.Name && isAlive(pod) && isRunnerPod(pod) && pod.Labels["tuist.dev/runner-pool"] != pool.Name {
			return false, nil
		}
	}
	atFloor := make([]sandboxDaemon, len(daemons))
	for i, d := range daemons {
		if !d.execution {
			d.memory, d.cpuMilli = d.floorMemory, d.floorCPUMilli
		}
		atFloor[i] = d
	}
	permanent := permanentFootprints(fleetPods, pool, r.SandboxesNamespace)[node.Name]
	need := unplacedFootprint(pool, pods)
	return !fitsBeside(nodeWithoutSandboxes(node, daemons), permanent, need) &&
		fitsBeside(nodeWithoutSandboxes(node, atFloor), permanent, need), nil
}

// permanentFootprints is, per node, what a reservation for `pool` can never
// clear: the pool's own bound Pods and every Pod that is not a runner.
// Sandbox daemons are left out because callers subtract them from the node.
func permanentFootprints(pods []corev1.Pod, pool *tuistv1.RunnerPool, sandboxesNamespace string) map[string]corev1.ResourceList {
	permanent := map[string]corev1.ResourceList{}
	for i := range pods {
		pod := &pods[i]
		if pod.Namespace == sandboxesNamespace && isSandboxDaemon(pod) {
			continue
		}
		if !isAlive(pod) || pod.Spec.NodeName == "" {
			continue
		}
		if isRunnerPod(pod) && pod.Labels["tuist.dev/runner-pool"] != pool.Name {
			continue
		}
		addResources(permanent, pod.Spec.NodeName, podFootprint(pod))
	}
	return permanent
}

// unplacedFootprint is what the starved Pod asks the scheduler for,
// including its RuntimeClass overhead. The pool's shape stands in when no
// Pod is waiting.
func unplacedFootprint(pool *tuistv1.RunnerPool, pods []corev1.Pod) corev1.ResourceList {
	for i := range pods {
		pod := &pods[i]
		if isAlive(pod) && pod.Spec.NodeName == "" {
			return podFootprint(pod)
		}
	}
	return corev1.ResourceList{
		corev1.ResourceCPU:    *resource.NewMilliQuantity(int64(pool.Spec.PodCPUMilli), resource.DecimalSI),
		corev1.ResourceMemory: *resource.NewQuantity(int64(pool.Spec.PodMemoryMB)*1024*1024, resource.BinarySI),
	}
}

// podFootprint is a Pod's scheduling request: the larger of its containers'
// sum and its largest init container, or the Pod-level budget where the Pod
// sets one, plus overhead.
func podFootprint(pod *corev1.Pod) corev1.ResourceList {
	total := corev1.ResourceList{}
	for _, container := range pod.Spec.Containers {
		for name, quantity := range container.Resources.Requests {
			sum := total[name]
			sum.Add(quantity)
			total[name] = sum
		}
	}
	for _, container := range pod.Spec.InitContainers {
		for name, quantity := range container.Resources.Requests {
			if current, ok := total[name]; !ok || quantity.Cmp(current) > 0 {
				total[name] = quantity.DeepCopy()
			}
		}
	}
	if pod.Spec.Resources != nil {
		for name, quantity := range pod.Spec.Resources.Requests {
			total[name] = quantity.DeepCopy()
		}
	}
	for name, quantity := range pod.Spec.Overhead {
		sum := total[name]
		sum.Add(quantity)
		total[name] = sum
	}
	return total
}

func addResources(byNode map[string]corev1.ResourceList, node string, add corev1.ResourceList) {
	list, ok := byNode[node]
	if !ok {
		list = corev1.ResourceList{}
		byNode[node] = list
	}
	for name, quantity := range add {
		sum := list[name]
		sum.Add(quantity)
		list[name] = sum
	}
}

// fitsBeside reports whether `need` fits in the node's allocatable next to
// `kept`. Sandbox allocations have already been subtracted from the node.
func fitsBeside(node *corev1.Node, kept, need corev1.ResourceList) bool {
	for _, name := range []corev1.ResourceName{corev1.ResourceCPU, corev1.ResourceMemory} {
		allocatable, ok := node.Status.Allocatable[name]
		if !ok {
			return false
		}
		free := allocatable.DeepCopy()
		if used, ok := kept[name]; ok {
			free.Sub(used)
		}
		if required, ok := need[name]; ok && free.Cmp(required) < 0 {
			return false
		}
	}
	return true
}

// retireIdlePodsOnReservedNode clears the seats a reservation can clear
// straight away: idle Pods belonging to OTHER pools. Retiring them costs
// a cold start and nothing else.
//
// This pool's own Pods are left alone — an idle one here is the seat the
// reservation was taken to produce. So is any Pod whose seat is still in
// flight (`seatInFlight`): one that bound within `seatGrace`, which is that
// same seat one reservation earlier, or a macOS Pod still creating its VM
// or only just booted. Pods running customer jobs are never touched; the
// reservation waits them out, or times out.
//
// Idleness is read through `isIdle`, matching the node-drain path: the
// owner label alone is best-effort and can be missing on a Pod that is
// running a job.
func (r *RunnerPoolReconciler) retireIdlePodsOnReservedNode(
	ctx context.Context,
	node *corev1.Node,
	pool *tuistv1.RunnerPool,
	now time.Time,
) error {
	logger := log.FromContext(ctx)

	var pods corev1.PodList
	if err := r.List(ctx, &pods, client.InNamespace(pool.Namespace)); err != nil {
		return fmt.Errorf("list pods on reserved node %s: %w", node.Name, err)
	}

	for i := range pods.Items {
		pod := &pods.Items[i]
		if pod.Spec.NodeName != node.Name || !pod.DeletionTimestamp.IsZero() {
			continue
		}
		if !isRunnerPod(pod) || pod.Labels["tuist.dev/runner-pool"] == pool.Name {
			continue
		}
		if !isIdle(pod) || seatInFlight(pod, now) {
			continue
		}
		if err := r.retireIdleRunnerForSeat(ctx, pod); errors.Is(err, errRunnerClaimed) {
			continue
		} else if err != nil {
			return fmt.Errorf("retire idle pod %s on reserved node %s: %w", pod.Name, node.Name, err)
		}
		logger.Info("retired idle pod to clear a reserved node", "pod", pod.Name, "node", node.Name)
	}
	return nil
}

// seatInFlight reports whether an idle Pod is still turning its seat into a
// runner that can take a job, so retiring it would throw that work away while
// its pool's job waits for a replacement to start over.
func seatInFlight(pod *corev1.Pod, now time.Time) bool {
	if isMacOSPod(pod) {
		return macOSSeatInFlight(pod, now)
	}
	boundAt, ok := linuxProvisioningStartedAt(pod)
	return ok && now.Sub(boundAt) < seatGrace
}

// macOSSeatInFlight is true for a bound macOS Pod that is still creating its
// VM, up to `macOSProvisioningGrace`, or whose VM started within
// `macOSClaimGrace`. False for any other Pod.
func macOSSeatInFlight(pod *corev1.Pod, now time.Time) bool {
	if !isMacOSPod(pod) || pod.Spec.NodeName == "" {
		return false
	}
	if pod.Status.Phase == corev1.PodPending {
		return now.Sub(macOSProvisioningStartedAt(pod)) < macOSProvisioningGrace
	}
	if pod.Status.Phase != corev1.PodRunning || pod.Status.StartTime == nil {
		return false
	}
	return now.Sub(pod.Status.StartTime.Time) < macOSClaimGrace
}

// macOSProvisioningStartedAt is when a bound macOS Pod began provisioning.
// tart-kubelet releases before the one that keeps PodScheduled in every
// status it publishes drop it while the golden pulls, so the VM start time,
// then the creation time, stand in.
func macOSProvisioningStartedAt(pod *corev1.Pod) time.Time {
	if boundAt, ok := linuxProvisioningStartedAt(pod); ok {
		return boundAt
	}
	if pod.Status.StartTime != nil {
		return pod.Status.StartTime.Time
	}
	return pod.CreationTimestamp.Time
}

func isMacOSPod(pod *corev1.Pod) bool {
	return pod.Spec.NodeSelector["kubernetes.io/os"] == "darwin"
}

func (r *RunnerPoolReconciler) reserveNode(
	ctx context.Context,
	node *corev1.Node,
	value string,
	now time.Time,
	lent bool,
) error {
	mu := sandboxAllocationMu(node.Labels[nodeOSLabel])
	mu.Lock()
	defer mu.Unlock()
	// Revoke before tainting, using the same serialization as publication.
	// An in-flight growth finishes under the server's capacity lock first;
	// subsequent turns cannot claim this host while CI drains it.
	if r.SandboxesNamespace != "" {
		var reader client.Reader = r.Client
		if r.APIReader != nil {
			reader = r.APIReader
		}
		daemons, err := listSandboxDaemons(ctx, reader, r.SandboxesNamespace)
		if err != nil {
			return err
		}
		for _, daemon := range daemons {
			if daemon.node != node.Name {
				continue
			}
			if r.SignalsClient == nil {
				return fmt.Errorf("cannot revoke sandbox allocation without signals client")
			}
			if err := r.SignalsClient.PublishSandboxAllocation(ctx, scaling.SandboxAllocation{Node: daemon.grantNode(), Pod: daemon.name, ObservedAt: time.Now().UTC(), Reclaim: true}); err != nil {
				return err
			}
		}
	}
	// Taint the Node as it is now, not as `node` was read. A rack Node
	// changes every few seconds (tart-kubelet status, cache-volume labels)
	// and seconds pass between picking the target and this write, so a
	// patch based on the picked copy lost the optimistic lock on most
	// attempts (92% on 2026-12-01). Re-reading keeps the lock's guarantee,
	// that a taint another actor added is never dropped, while leaving only
	// the read-to-write gap for a conflict, which is retried.
	err := retry.RetryOnConflict(retry.DefaultRetry, func() error {
		current := &corev1.Node{}
		if err := r.apiReader().Get(ctx, client.ObjectKeyFromObject(node), current); err != nil {
			return err
		}
		// Another pool took this host since it was picked; one host holds
		// one reservation.
		if isReserved(current) {
			return fmt.Errorf("reserved by another pool since it was picked")
		}
		patched := current.DeepCopy()
		patched.Spec.Taints = append(patched.Spec.Taints, corev1.Taint{
			Key:    podtemplate.ReservationTaintKey,
			Value:  value,
			Effect: corev1.TaintEffectNoSchedule,
		})
		if patched.Annotations == nil {
			patched.Annotations = map[string]string{}
		}
		patched.Annotations[reservationAtAnnotation] = now.UTC().Format(time.RFC3339)
		if lent {
			if patched.Labels == nil {
				patched.Labels = map[string]string{}
			}
			patched.Labels[podtemplate.LargeShapeLentLabel] = value
		}
		return r.Patch(ctx, patched, optimisticPatch(current))
	})
	if err != nil {
		return fmt.Errorf("reserve node %s: %w", node.Name, err)
	}
	return nil
}

// releaseReservation lifts the taint and updates `node` to match. A
// non-zero `cooldownUntil` rests the host until that time, which is what a
// timed-out release wants; the zero value releases it straight back into
// circulation.
func (r *RunnerPoolReconciler) releaseReservation(
	ctx context.Context,
	node *corev1.Node,
	cooldownUntil time.Time,
) error {
	return r.releaseReservationWith(ctx, node, cooldownUntil, nil)
}

// releaseReservationWith releases like releaseReservation and sets
// `annotations` on the node in the same write.
func (r *RunnerPoolReconciler) releaseReservationWith(
	ctx context.Context,
	node *corev1.Node,
	cooldownUntil time.Time,
	annotations map[string]string,
) error {
	patched := node.DeepCopy()
	for key, value := range annotations {
		if patched.Annotations == nil {
			patched.Annotations = map[string]string{}
		}
		patched.Annotations[key] = value
	}
	taints := make([]corev1.Taint, 0, len(patched.Spec.Taints))
	for _, taint := range patched.Spec.Taints {
		if taint.Key == podtemplate.ReservationTaintKey {
			continue
		}
		taints = append(taints, taint)
	}
	patched.Spec.Taints = taints
	delete(patched.Annotations, reservationAtAnnotation)
	delete(patched.Labels, podtemplate.LargeShapeLentLabel)
	if !cooldownUntil.IsZero() {
		if patched.Annotations == nil {
			patched.Annotations = map[string]string{}
		}
		patched.Annotations[reservationCooldownAnnotation] = cooldownUntil.UTC().Format(time.RFC3339)
	}

	if err := r.Patch(ctx, patched, optimisticPatch(node)); err != nil {
		return fmt.Errorf("release reservation on node %s: %w", node.Name, err)
	}
	patched.DeepCopyInto(node)
	return nil
}

// fleetNodes lists the hosts behind a pool's fleet selector, the same
// set the autoscaler sizes its budget from. Cached read: fine for
// deciding whether this pool already holds a reservation, and for
// releasing one.
func (r *RunnerPoolReconciler) fleetNodes(ctx context.Context, pool *tuistv1.RunnerPool) ([]corev1.Node, error) {
	return r.fleetNodesFrom(ctx, r.Client, pool)
}

func (r *RunnerPoolReconciler) fleetNodesFrom(
	ctx context.Context,
	reader client.Reader,
	pool *tuistv1.RunnerPool,
) ([]corev1.Node, error) {
	var nodes corev1.NodeList
	if err := reader.List(ctx, &nodes, fleetNodeSelector(pool)); err != nil {
		return nil, fmt.Errorf("list fleet nodes: %w", err)
	}
	return nodes.Items, nil
}

// fleetNodeSelector addresses the hosts a pool's Pods can actually land
// on. It mirrors the nodeSelector `podtemplate.schedulingFor` stamps on
// those Pods, so the reservation reasons about exactly the node set the
// scheduler considers; the two would otherwise be free to disagree about
// which hosts belong to a fleet.
//
// Anything other than linux falls through to darwin, matching that same
// function's fallback and the CRD's `os` default.
func fleetNodeSelector(pool *tuistv1.RunnerPool) client.MatchingLabels {
	switch pool.Spec.OS {
	case "linux":
		labels := client.MatchingLabels{
			fleetNodePoolLabel: pool.Spec.FleetSelector,
			nodeOSLabel:        "linux",
		}
		if pool.Spec.NestedVirtualization {
			labels[podtemplate.KVMNodeLabel] = "true"
		}
		if pool.Spec.ExclusiveCPUs {
			labels[podtemplate.PodLevelResourceManagersNodeLabel] = "true"
		}
		return labels
	default:
		selector := client.MatchingLabels{
			macosFleetLabel: pool.Spec.FleetSelector,
			nodeOSLabel:     macosNodeOSDarwin,
		}
		if pool.Spec.Site != "" {
			selector[podtemplate.RackSiteNodeLabel] = pool.Spec.Site
		}
		return selector
	}
}

// apiReader is the uncached client, used on the one path where a stale
// read is not survivable. Falls back to the cached client when unset so
// tests (and any caller that has not wired one) still work.
func (r *RunnerPoolReconciler) apiReader() client.Reader {
	if r.APIReader != nil {
		return r.APIReader
	}
	return r.Client
}

// releaseOrphanedReservations lifts reservation taints that name a pool
// which no longer exists, or is on its way out. Both the per-pool
// release in reconcileDelete and this sweep are needed: the release
// handles the ordinary delete promptly, and the sweep is the backstop
// for a controller that died mid-reservation, a pool force-deleted past
// its finalizer, or a taint left by an earlier version.
//
// Deliberately no cooldown on these: an orphan was never a considered
// decision about this host, so there is nothing to back off from.
func (r *RunnerPoolReconciler) releaseOrphanedReservations(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	nodes []corev1.Node,
) error {
	logger := log.FromContext(ctx)

	var pools tuistv1.RunnerPoolList
	if err := r.List(ctx, &pools, client.InNamespace(pool.Namespace)); err != nil {
		return fmt.Errorf("list runner pools for orphan sweep: %w", err)
	}

	live := map[string]bool{}
	for i := range pools.Items {
		if !pools.Items[i].DeletionTimestamp.IsZero() {
			continue
		}
		live[podtemplate.ReservationValue(pools.Items[i].Name)] = true
	}

	for i := range nodes {
		node := &nodes[i]
		for _, taint := range node.Spec.Taints {
			if taint.Key != podtemplate.ReservationTaintKey || live[taint.Value] {
				continue
			}
			logger.Info("releasing orphaned node reservation; owning pool is gone",
				"node", node.Name, "reservedFor", taint.Value)
			if err := r.releaseReservation(ctx, node, time.Time{}); err != nil {
				return err
			}
			break
		}
	}
	return nil
}

// ReleaseReservationsForPool lifts any reservation this pool holds. Called
// from the delete path, which returns before the ordinary reservation
// reconciliation and would otherwise strand the taint.
func (r *RunnerPoolReconciler) ReleaseReservationsForPool(ctx context.Context, pool *tuistv1.RunnerPool) error {
	nodes, err := r.fleetNodes(ctx, pool)
	if err != nil {
		return err
	}
	for _, held := range reservedNodes(nodes, podtemplate.ReservationValue(pool.Name)) {
		log.FromContext(ctx).Info("releasing node reservation; owning pool is being deleted",
			"node", held.Name, "pool", pool.Name)
		if err := r.releaseReservation(ctx, held, time.Time{}); err != nil {
			return err
		}
	}
	return nil
}

// fleetShapes is every Pod footprint in play on this pool's fleet. The
// reservation needs it to know what "large" means here: a shape is only
// large relative to the smallest thing competing for the same hosts.
func (r *RunnerPoolReconciler) fleetShapes(ctx context.Context, pool *tuistv1.RunnerPool) ([]podShape, error) {
	var pools tuistv1.RunnerPoolList
	if err := r.List(ctx, &pools, client.InNamespace(pool.Namespace)); err != nil {
		return nil, fmt.Errorf("list runner pools for fleet shapes: %w", err)
	}

	shapes := make([]podShape, 0, len(pools.Items))
	for i := range pools.Items {
		sibling := &pools.Items[i]
		if sibling.Spec.OS != pool.Spec.OS || sibling.Spec.FleetSelector != pool.Spec.FleetSelector {
			continue
		}
		if sibling.Spec.PodCPUMilli <= 0 || sibling.Spec.PodMemoryMB <= 0 {
			continue
		}
		shapes = append(shapes, podShape{
			cpuMilli: sibling.Spec.PodCPUMilli,
			memoryMB: sibling.Spec.PodMemoryMB,
		})
	}
	return shapes, nil
}

// maxSeatsOnNode is how many Pods the most granular shape on the fleet
// would get from this node — the yardstick a reservation candidate is
// measured against.
func maxSeatsOnNode(node *corev1.Node, shapes []podShape) int32 {
	var most int32
	for _, shape := range shapes {
		if seats := nodeSeatsForShape(node, shape); seats > most {
			most = seats
		}
	}
	return most
}

// inReservationCooldown reports whether a host is resting after a
// timed-out reservation. An unparseable stamp reads as expired: a
// malformed annotation must not take a host out of the pool forever.
func inReservationCooldown(node *corev1.Node, now time.Time) bool {
	stamp, ok := node.Annotations[reservationCooldownAnnotation]
	if !ok {
		return false
	}
	until, err := time.Parse(time.RFC3339, stamp)
	if err != nil {
		return false
	}
	return now.Before(until)
}

func isReserved(node *corev1.Node) bool {
	for _, taint := range node.Spec.Taints {
		if taint.Key == podtemplate.ReservationTaintKey {
			return true
		}
	}
	return false
}

func reservedNodes(nodes []corev1.Node, value string) []*corev1.Node {
	var held []*corev1.Node
	for i := range nodes {
		for _, taint := range nodes[i].Spec.Taints {
			if taint.Key == podtemplate.ReservationTaintKey && taint.Value == value {
				held = append(held, &nodes[i])
				break
			}
		}
	}
	return held
}

func reservationCount(nodes []corev1.Node) int {
	count := 0
	for i := range nodes {
		if isReserved(&nodes[i]) {
			count++
		}
	}
	return count
}

// reservationAge reports how long a node has been held. A missing or
// unparseable stamp reads as freshly reserved rather than expired, so a
// hand-applied taint is not torn down on the next tick.
func reservationAge(node *corev1.Node, now time.Time) time.Duration {
	stamp, ok := node.Annotations[reservationAtAnnotation]
	if !ok {
		return 0
	}
	at, err := time.Parse(time.RFC3339, stamp)
	if err != nil {
		return 0
	}
	return now.Sub(at)
}

// optimisticPatch carries the base object's resourceVersion as a
// precondition. Taints are a plain list, so a merge patch REPLACES the
// whole array with the one computed from our copy of the node. Without
// the precondition a taint another actor added since we read it — a
// kubelet pressure taint, Cluster API's cordon, a sibling reservation —
// would be silently dropped on write. With it the write fails on
// conflict instead, and the next reconcile recomputes from fresh state.
func optimisticPatch(base client.Object) client.Patch {
	return client.MergeFromWithOptions(base, client.MergeFromWithOptimisticLock{})
}

// healthyNodes counts a fleet's hosts that could take work right now.
// Reserving is only safe while at least one other host remains to serve
// every other pool.
func healthyNodes(nodes []corev1.Node) int {
	count := 0
	for i := range nodes {
		if nodeFilterReason(&nodes[i]) == "" {
			count++
		}
	}
	return count
}
