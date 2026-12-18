package controllers

import (
	"context"
	"encoding/json"
	"fmt"
	"sort"
	"strings"
	"time"

	"github.com/go-logr/logr"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/util/workqueue"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/controller/priorityqueue"
	"sigs.k8s.io/controller-runtime/pkg/event"
	"sigs.k8s.io/controller-runtime/pkg/handler"
	"sigs.k8s.io/controller-runtime/pkg/reconcile"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/internal/podtemplate"
)

// Cross-pool preemption: when a pool's queued jobs cannot be placed because
// its fleet is full, sibling pools on that fleet give up idle warm runners the
// allocator has already taken from them, without waiting out their scale-down
// cooldown. The autoscaler picks and marks the runners and lowers the
// victim's replicas; the RunnerPool reconciler retires marked runners first.
const (
	preemptedForAnnotation = "tuist.dev/preempted-for"
	preemptedAtAnnotation  = "tuist.dev/preempted-at"

	// preemptionWait is how long the scheduler must have refused one of a
	// pool's Pods for lack of resources before surplus idle runners yield to
	// it. From then on each Pod it adds counts as soon as it is refused: on
	// 2026-12-18 a burst that grew bundle-26 by 18 Pods in four steps over
	// 21 s made every step wait again, and siblings gave up their runners
	// over 30 s. Fresh dispatchable demand and the victim's allocation
	// still bound every cut.
	preemptionWait = 5 * time.Second

	// largeSparePreemptionWait replaces preemptionWait when the runner that
	// would yield belongs to a large-shape Linux pool (spec.largeShapeHosts,
	// the 16 vCPU shapes). Such a runner needs nearly a whole free host to
	// come back, which on a full fleet takes a reservation and minutes,
	// while a smaller runner boots again in about 5 s once a seat frees.
	// Every other Linux runner yields after preemptionWait: the 1 minute
	// wait all Linux pools used from 2026-12-11 left 8×32 jobs waiting for
	// a seat that idle small runners held (55 of 288 customer 8×32 jobs
	// from 2026-12-13 waited over a minute), and preemptionTradeBack, not
	// the wait, is what stops pools trading runners back and forth.
	largeSparePreemptionWait = time.Minute

	// preemptionTradeBack is how long a pool that gave up runners for a
	// sibling cannot take runners from that sibling in return. Without it two
	// pools with alternating bursts retire each other's warm runners in turn,
	// and every runner retired boots cold on the other side.
	preemptionTradeBack = 10 * time.Minute

	// preemptedForPoolsAnnotation on a RunnerPool records, as a JSON map of
	// pool name to RFC 3339 time, the siblings it last gave runners up for
	// within preemptionTradeBack.
	preemptedForPoolsAnnotation = "tuist.dev/preempted-for-pools"

	// preemptionGrace is how long an idle runner must have been warm before
	// it can be preempted.
	preemptionGrace = 2 * time.Minute

	// preemptionSettle is how long a marked or deleting Pod counts as a seat
	// already on its way back to the fleet.
	preemptionSettle = 2 * time.Minute

	// runnerImageCandidateLabel marks the pool that runs a line's candidate
	// image for the accounts trying a release first (the Helm chart's
	// `…-candidate` pools). Such a pool scales like any other but never
	// takes seats from its siblings: it is not starved for preemption and
	// takes no host reservation. On 2026-12-03 one preempted 40 warm runners
	// of its line in an hour and customers' fan-outs booted cold.
	runnerImageCandidateLabel = "tuist.dev/runner-image-candidate"
)

// preemptionPool is one pool's share of the planner's input.
type preemptionPool struct {
	name      string
	cost      int64
	queued    int32
	allocated int32
	// replicas is the size a cut is taken from: the smaller of spec.replicas
	// and the pool's alive Pods.
	replicas int32

	// rejected counts unbound Pods the scheduler refused for capacity, once
	// one of them has been refused for at least preemptionWait.
	rejected int32
	// rejectedLong is rejected once one has been refused for at least
	// largeSparePreemptionWait. Only it makes a largeShape pool yield.
	rejectedLong int32
	// largeShape marks a Linux pool on the large-shape hosts, whose idle
	// runners yield only to Pods refused for largeSparePreemptionWait.
	largeShape bool
	// idleBound counts alive, bound, unclaimed Pods, warm or still booting.
	idleBound int32
	// freeing is how many seats the pool holds above spec.replicas, counting
	// recently deleted Pods still on their node. Those seats return to the
	// fleet; a seat whose Pod the pool is replacing does not.
	freeing int32
	// preemptible are warm idle Pods past preemptionGrace, oldest warm first.
	preemptible []*corev1.Pod
	// unboundIdle are unclaimed Pods with no node yet.
	unboundIdle []*corev1.Pod
	// gaveTo names the pools this pool gave runners up for within
	// preemptionTradeBack. Those pools cannot take its runners back.
	gaveTo map[string]bool
}

// starvedNeed is how many of the pool's queued jobs wait on a Pod the
// scheduler cannot place. Idle bound Pods will claim queued jobs on their own,
// so they are subtracted first.
func (p *preemptionPool) starvedNeed() int32 {
	return p.unservedUpTo(p.rejected)
}

// starvedNeedFrom is the part of starvedNeed that `victim` may serve: a
// largeShape victim serves only Pods refused for largeSparePreemptionWait.
func (p *preemptionPool) starvedNeedFrom(victim *preemptionPool) int32 {
	if victim.largeShape {
		return p.unservedUpTo(p.rejectedLong)
	}
	return p.starvedNeed()
}

func (p *preemptionPool) unservedUpTo(rejected int32) int32 {
	unserved := p.queued - p.idleBound
	if unserved <= 0 {
		return 0
	}
	return min(rejected, unserved)
}

func (p *preemptionPool) surplus() int32 {
	return p.replicas - p.allocated
}

// planPreemption returns the Pods `poolName` gives up this tick and the
// starved pools they are given up for.
//
// The starved demand is measured in the allocator's unit (per-Pod cost) and
// reduced by seats already being released. Victims are pools above their
// allocation that are not starved themselves; they give up warm idle Pods one
// per pool per round, in name order, so every reconcile computes the same
// split. A victim never drops below its allocation. A victim also drops its
// unbound idle Pods within its surplus, since those would otherwise race the
// starved Pods for the seats being freed. A victim only serves the demand of
// starved pools it did not just take runners from (gaveTo).
func planPreemption(poolName string, pools []*preemptionPool) ([]*corev1.Pod, []string) {
	sorted := append([]*preemptionPool(nil), pools...)
	sort.Slice(sorted, func(a, b int) bool { return sorted[a].name < sorted[b].name })

	var demand int64
	var starved []string
	for _, p := range sorted {
		if need := p.starvedNeed(); need > 0 {
			demand += int64(need) * p.cost
			starved = append(starved, p.name)
		}
	}
	if len(starved) == 0 {
		return nil, nil
	}
	for _, p := range sorted {
		demand -= int64(p.freeing) * p.cost
	}

	var victims []*preemptionPool
	limits := map[string]int{}
	eligible := map[string]int64{}
	for _, p := range sorted {
		if p.starvedNeed() > 0 || p.surplus() <= 0 || p.cost <= 0 {
			continue
		}
		for _, s := range sorted {
			if need := s.starvedNeedFrom(p); need > 0 && !s.gaveTo[p.name] {
				eligible[p.name] += int64(need) * s.cost
			}
		}
		if eligible[p.name] <= 0 {
			continue
		}
		limit := int(p.surplus())
		if len(p.preemptible) < limit {
			limit = len(p.preemptible)
		}
		victims = append(victims, p)
		limits[p.name] = limit
	}

	taken := map[string]int{}
	for demand > 0 {
		progressed := false
		for _, v := range victims {
			if demand <= 0 {
				break
			}
			if taken[v.name] < limits[v.name] && int64(taken[v.name])*v.cost < eligible[v.name] {
				taken[v.name]++
				demand -= v.cost
				progressed = true
			}
		}
		if !progressed {
			break
		}
	}

	for _, v := range victims {
		if v.name != poolName {
			continue
		}
		chosen := append([]*corev1.Pod(nil), v.preemptible[:taken[v.name]]...)
		remaining := int(v.surplus()) - len(chosen)
		for i := 0; i < remaining && i < len(v.unboundIdle); i++ {
			chosen = append(chosen, v.unboundIdle[i])
		}
		if len(chosen) == 0 {
			return nil, nil
		}
		return chosen, starved
	}
	return nil, nil
}

// starvedSiblingPriority queues the pools a refused Pod's pool may take
// runners from ahead of the pools waiting for their poll, and behind the
// fleet's sandbox grant reporter (sandboxReporterPriority).
const starvedSiblingPriority = 50

// refusedPodHandler queues a refused runner Pod's fleet siblings for the
// moment its pool has been refused for preemptionWait, so they give runners
// up together at once instead of each on its own 5 s poll. On 2026-12-18
// from 13:44:55, when bundle-26 had waited out the refusal, its siblings
// marked runners for it in six reconciles over 44 s, one to five at a time.
func (r *AutoscalerReconciler) refusedPodHandler() handler.EventHandler {
	return handler.Funcs{
		UpdateFunc: func(ctx context.Context, e event.UpdateEvent, q workqueue.TypedRateLimitingInterface[reconcile.Request]) {
			pod, ok := e.ObjectNew.(*corev1.Pod)
			if !ok {
				return
			}
			now := r.now()
			if !rejectedForCapacity(pod, now, 0) {
				return
			}
			if old, ok := e.ObjectOld.(*corev1.Pod); ok && rejectedForCapacity(old, now, 0) {
				return
			}
			requests, after := r.starvedPoolSiblings(ctx, pod, now)
			for _, request := range requests {
				if pq, ok := q.(priorityqueue.PriorityQueue[reconcile.Request]); ok {
					pq.AddWithOpts(priorityqueue.AddOpts{Priority: new(starvedSiblingPriority), After: after}, request)
				} else {
					q.AddAfter(request, after)
				}
			}
		},
	}
}

// starvedPoolSiblings returns the autoscaling pools sharing the refused Pod's
// fleet and how long until its pool has been refused for preemptionWait.
func (r *AutoscalerReconciler) starvedPoolSiblings(ctx context.Context, pod *corev1.Pod, now time.Time) ([]reconcile.Request, time.Duration) {
	name := pod.Labels["tuist.dev/runner-pool"]
	starved := &tuistv1.RunnerPool{}
	if err := r.Get(ctx, client.ObjectKey{Namespace: pod.Namespace, Name: name}, starved); err != nil || isRunnerImageCandidate(starved) {
		return nil, 0
	}
	var pods corev1.PodList
	if err := r.List(ctx, &pods, client.InNamespace(pod.Namespace), client.MatchingLabels{"tuist.dev/runner-pool": name}); err != nil {
		return nil, 0
	}
	after := preemptionWait
	for i := range pods.Items {
		if since, ok := unschedulableSince(&pods.Items[i]); ok && rejectedForCapacity(&pods.Items[i], now, 0) {
			after = min(after, max(since.Add(preemptionWait).Sub(now), 0))
		}
	}

	var pools tuistv1.RunnerPoolList
	if err := r.List(ctx, &pools, client.InNamespace(pod.Namespace)); err != nil {
		return nil, 0
	}
	var requests []reconcile.Request
	for i := range pools.Items {
		p := &pools.Items[i]
		if p.Name == name || p.Spec.OS != starved.Spec.OS || p.Spec.FleetSelector != starved.Spec.FleetSelector ||
			p.Spec.Autoscaling == nil || !p.Spec.Autoscaling.Enabled {
			continue
		}
		requests = append(requests, reconcile.Request{NamespacedName: client.ObjectKeyFromObject(p)})
	}
	return requests, after
}

// isRunnerImageCandidate reports whether pool runs a line's candidate image.
func isRunnerImageCandidate(pool *tuistv1.RunnerPool) bool {
	return pool.Labels[runnerImageCandidateLabel] == "true"
}

// classifyForPreemption folds one pool's Pods into the planner's input.
func classifyForPreemption(member fleetMember, replicas int32, pods []corev1.Pod, now time.Time) *preemptionPool {
	p := &preemptionPool{
		name:       member.pool.Name,
		cost:       member.cost,
		queued:     member.queued,
		allocated:  member.allocated,
		gaveTo:     recentPreemptions(member.pool, now),
		largeShape: member.pool.Spec.OS == "linux" && member.pool.Spec.LargeShapeHosts,
	}

	var alive, seated, refused int32
	var waited, waitedLong bool
	var marked []*corev1.Pod
	for i := range pods {
		pod := &pods[i]
		bound := pod.Spec.NodeName != ""

		if !isAlive(pod) {
			if bound && !pod.DeletionTimestamp.IsZero() && now.Sub(pod.DeletionTimestamp.Time) < preemptionSettle {
				seated++
			}
			continue
		}
		alive++
		if bound {
			seated++
		}

		if !bound {
			if rejectedForCapacity(pod, now, 0) && !isRunnerImageCandidate(member.pool) {
				refused++
				waited = waited || rejectedForCapacity(pod, now, preemptionWait)
				waitedLong = waitedLong || rejectedForCapacity(pod, now, largeSparePreemptionWait)
			}
			if isIdle(pod) && !isStaleRunner(pod, member.pool) {
				p.unboundIdle = append(p.unboundIdle, pod)
			}
			continue
		}

		if !isIdle(pod) {
			continue
		}
		p.idleBound++
		if isStaleRunner(pod, member.pool) || !isWarmCapacity(pod, member.pool) {
			continue
		}
		since, ok := warmSince(pod)
		if !ok || now.Sub(since) < preemptionGrace {
			continue
		}
		if _, isMarked := preemptionMark(pod, now); isMarked {
			marked = append(marked, pod)
			continue
		}
		p.preemptible = append(p.preemptible, pod)
	}

	// The wait applies to the pool, not to each Pod: once one Pod has been
	// refused for it, every Pod the pool adds for its queued jobs is refused
	// by the same full fleet.
	if waited {
		p.rejected = refused
	}
	if waitedLong {
		p.rejectedLong = refused
	}

	p.replicas = replicas
	if alive < replicas {
		p.replicas = alive
	}
	if released := seated - replicas; released > 0 {
		p.freeing = released
	}
	// A marked runner above spec.replicas is already on its way out. One the
	// pool is keeping (its reap lost a race) can be chosen again.
	if alive <= replicas {
		p.preemptible = append(p.preemptible, marked...)
	}

	sort.SliceStable(p.preemptible, func(a, b int) bool {
		sa, _ := warmSince(p.preemptible[a])
		sb, _ := warmSince(p.preemptible[b])
		if !sa.Equal(sb) {
			return sa.Before(sb)
		}
		return p.preemptible[a].Name < p.preemptible[b].Name
	})
	sort.SliceStable(p.unboundIdle, func(a, b int) bool {
		return p.unboundIdle[a].Name < p.unboundIdle[b].Name
	})
	return p
}

// preemptForStarvedSiblings retires `pool`'s share of idle runners for
// siblings whose queued jobs cannot be placed. It reports whether it lowered
// the pool's replicas.
func (r *AutoscalerReconciler) preemptForStarvedSiblings(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	fleet *fleetAllocation,
	now time.Time,
	logger logr.Logger,
) (bool, error) {
	if fleet == nil {
		return false, nil
	}
	if _, ok := fleet.members[pool.Name]; !ok {
		return false, nil
	}

	var pods corev1.PodList
	if err := r.List(ctx, &pods, client.InNamespace(pool.Namespace), client.HasLabels{"tuist.dev/runner-pool"}); err != nil {
		return false, fmt.Errorf("list runner pods: %w", err)
	}
	byPool := map[string][]corev1.Pod{}
	for i := range pods.Items {
		name := pods.Items[i].Labels["tuist.dev/runner-pool"]
		if _, ok := fleet.members[name]; ok {
			byPool[name] = append(byPool[name], pods.Items[i])
		}
	}

	inputs := make([]*preemptionPool, 0, len(fleet.members))
	var mine *preemptionPool
	for name, member := range fleet.members {
		if name == pool.Name {
			member.pool = pool
		}
		input := classifyForPreemption(member, member.pool.Spec.Replicas, byPool[name], now)
		if name == pool.Name {
			mine = input
		}
		inputs = append(inputs, input)
	}
	if pool.Spec.OS == "linux" && r.ImageBuildsNamespace != "" {
		builders, err := r.imageBuilders(ctx, pool.Spec.FleetSelector, nil, now)
		if err != nil {
			return false, err
		}
		if input := imageBuildsPreemption(builders); input != nil {
			inputs = append(inputs, input)
		}
	}

	if err := r.keepPreemptionOnStarvedPoolsHosts(ctx, pool, fleet, inputs); err != nil {
		return false, err
	}

	warm, err := r.nodesHoldingStarvedImages(ctx, pool, fleet, inputs)
	if err != nil {
		return false, err
	}

	var chosen []*corev1.Pod
	var starved []string
	wholeHost, err := r.wholeHostPreemption(ctx, pool, fleet, inputs, pods.Items, warm, now)
	if err != nil {
		return false, err
	}
	if wholeHost != nil {
		chosen, starved = wholeHost.chosen, wholeHost.starved
	} else {
		mine.preemptible = preferPodsOnNodes(mine.preemptible, warm)
		chosen, starved = planPreemption(pool.Name, inputs)
	}
	if len(chosen) == 0 {
		return false, nil
	}

	forPools := strings.Join(starved, ",")
	stamp := now.UTC().Format(time.RFC3339)
	for _, pod := range chosen {
		patch := client.MergeFrom(pod.DeepCopy())
		if pod.Annotations == nil {
			pod.Annotations = map[string]string{}
		}
		pod.Annotations[preemptedForAnnotation] = forPools
		pod.Annotations[preemptedAtAnnotation] = stamp
		if err := r.Patch(ctx, pod, patch); err != nil && !apierrors.IsNotFound(err) {
			return false, fmt.Errorf("mark pod %s for preemption: %w", pod.Name, err)
		}
	}

	current := pool.Spec.Replicas
	target := mine.replicas - int32(len(chosen))
	original := pool.DeepCopy()
	pool.Spec.Replicas = target
	recordPreemptions(pool, starved, now)
	if err := r.Patch(ctx, pool, client.MergeFrom(original)); err != nil {
		return false, fmt.Errorf("lower replicas for preemption: %w", err)
	}
	if err := r.Get(ctx, client.ObjectKeyFromObject(pool), pool); err != nil {
		return true, fmt.Errorf("get pool after preemption patch: %w", err)
	}
	ts := metav1.NewTime(now)
	pool.Status.LastScaleDownAt = &ts
	if err := r.Status().Update(ctx, pool); err != nil && !apierrors.IsConflict(err) && !apierrors.IsNotFound(err) {
		return true, fmt.Errorf("stamp lastScaleDownAt: %w", err)
	}

	logger.Info("preempting idle runners for starved siblings",
		"from", current, "to", target, "pods", len(chosen), "for", forPools)
	return true, nil
}

// keepPreemptionOnStarvedPoolsHosts drops from every pool's preemptible
// runners those on a host no starved pool may use (poolMayUseNode), so
// whole-host and per-Pod plans only free seats a starved Pod can take. On
// 2026-12-11 from 09:44 the 16vcpu-32gb pool retired a warm runner on a
// large-shape host six times in 15 minutes for 8vcpu-32gb, 4vcpu-16gb and
// 1vcpu-2gb, which cannot schedule there, and booted it again each time, so
// its floor of 5 held 1 to 3 runners and three labelled hosts sat empty.
// A starved input that is not a fleet member (image builds) leaves the
// lists alone.
func (r *AutoscalerReconciler) keepPreemptionOnStarvedPoolsHosts(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	fleet *fleetAllocation,
	inputs []*preemptionPool,
) error {
	if pool.Spec.OS != "linux" {
		return nil
	}
	var starved []*tuistv1.RunnerPool
	for _, input := range inputs {
		if input.starvedNeed() <= 0 {
			continue
		}
		member, ok := fleet.members[input.name]
		if !ok {
			return nil
		}
		starved = append(starved, member.pool)
	}
	if len(starved) == 0 {
		return nil
	}

	var nodes corev1.NodeList
	if err := r.List(ctx, &nodes, fleetNodeSelector(pool)); err != nil {
		return fmt.Errorf("list fleet nodes for preemption: %w", err)
	}
	usable := map[string]bool{}
	for i := range nodes.Items {
		for _, p := range starved {
			if poolMayUseNode(p, &nodes.Items[i]) {
				usable[nodes.Items[i].Name] = true
				break
			}
		}
	}
	for _, input := range inputs {
		kept := input.preemptible[:0:0]
		for _, pod := range input.preemptible {
			if usable[pod.Spec.NodeName] {
				kept = append(kept, pod)
			}
		}
		input.preemptible = kept
	}
	return nil
}

// nodesHoldingStarvedImages returns the fleet's hosts that already hold the
// golden image of a starved pool. A starved Pod takes whichever seat frees,
// so freeing one of these lets its job clone the image instead of pulling it.
func (r *AutoscalerReconciler) nodesHoldingStarvedImages(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	fleet *fleetAllocation,
	inputs []*preemptionPool,
) (map[string]bool, error) {
	var keys []string
	for _, input := range inputs {
		member, ok := fleet.members[input.name]
		if input.starvedNeed() <= 0 || !ok {
			continue
		}
		if image := member.pool.Spec.Image; image != "" {
			keys = append(keys, podtemplate.GoldenNodeAffinityKey(image))
		}
	}
	if len(keys) == 0 {
		return nil, nil
	}

	var nodes corev1.NodeList
	if err := r.List(ctx, &nodes, fleetNodeSelector(pool)); err != nil {
		return nil, fmt.Errorf("list fleet nodes: %w", err)
	}
	warm := map[string]bool{}
	for i := range nodes.Items {
		for _, key := range keys {
			if _, ok := nodes.Items[i].Labels[key]; ok {
				warm[nodes.Items[i].Name] = true
				break
			}
		}
	}
	return warm, nil
}

// preferPodsOnNodes moves the Pods bound to `nodes` ahead of the rest,
// keeping the order within each group.
func preferPodsOnNodes(pods []*corev1.Pod, nodes map[string]bool) []*corev1.Pod {
	if len(nodes) == 0 {
		return pods
	}
	sorted := append([]*corev1.Pod(nil), pods...)
	sort.SliceStable(sorted, func(a, b int) bool {
		return nodes[sorted[a].Spec.NodeName] && !nodes[sorted[b].Spec.NodeName]
	})
	return sorted
}

// rejectedForCapacity reports whether the scheduler has refused a Pod for
// insufficient resources for at least `wait`. Refusals for any other reason
// (taints, selectors) cannot be fixed by freeing a seat.
func rejectedForCapacity(pod *corev1.Pod, now time.Time, wait time.Duration) bool {
	since, ok := unschedulableSince(pod)
	if !ok || now.Sub(since) < wait {
		return false
	}
	for _, condition := range pod.Status.Conditions {
		if condition.Type == corev1.PodScheduled {
			return strings.Contains(condition.Message, "Insufficient")
		}
	}
	return false
}

// warmSince is when an idle runner started polling for work: the Linux
// poller init container's start, or the macOS guest VM's start.
func warmSince(pod *corev1.Pod) (time.Time, bool) {
	for _, cs := range pod.Status.InitContainerStatuses {
		if cs.Name == "poller" {
			if cs.State.Running == nil {
				return time.Time{}, false
			}
			return cs.State.Running.StartedAt.Time, true
		}
	}
	for _, cs := range pod.Status.ContainerStatuses {
		if cs.State.Running != nil && !cs.State.Running.StartedAt.IsZero() {
			return cs.State.Running.StartedAt.Time, true
		}
	}
	return time.Time{}, false
}

// preemptionMark returns the pools a Pod was preempted for, if it was marked
// within preemptionSettle.
func preemptionMark(pod *corev1.Pod, now time.Time) (string, bool) {
	at, err := time.Parse(time.RFC3339, pod.Annotations[preemptedAtAnnotation])
	if err != nil {
		return "", false
	}
	if now.Sub(at) >= preemptionSettle {
		return "", false
	}
	return pod.Annotations[preemptedForAnnotation], true
}

// recentPreemptions returns the pools `pool` gave runners up for within
// preemptionTradeBack, read from preemptedForPoolsAnnotation.
func recentPreemptions(pool *tuistv1.RunnerPool, now time.Time) map[string]bool {
	var stamps map[string]string
	if err := json.Unmarshal([]byte(pool.Annotations[preemptedForPoolsAnnotation]), &stamps); err != nil {
		return nil
	}
	recent := map[string]bool{}
	for name, stamp := range stamps {
		if at, err := time.Parse(time.RFC3339, stamp); err == nil && now.Sub(at) < preemptionTradeBack {
			recent[name] = true
		}
	}
	return recent
}

// recordPreemptions stamps `starved` into pool's preemptedForPoolsAnnotation
// and drops entries older than preemptionTradeBack.
func recordPreemptions(pool *tuistv1.RunnerPool, starved []string, now time.Time) {
	var stamps map[string]string
	_ = json.Unmarshal([]byte(pool.Annotations[preemptedForPoolsAnnotation]), &stamps)
	kept := map[string]string{}
	for name := range recentPreemptions(pool, now) {
		kept[name] = stamps[name]
	}
	for _, name := range starved {
		kept[name] = now.UTC().Format(time.RFC3339)
	}
	encoded, _ := json.Marshal(kept)
	if pool.Annotations == nil {
		pool.Annotations = map[string]string{}
	}
	pool.Annotations[preemptedForPoolsAnnotation] = string(encoded)
}
