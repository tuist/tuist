package controllers

import (
	"context"
	"errors"
	"fmt"
	"sort"
	"time"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/internal/podtemplate"
	corev1 "k8s.io/api/core/v1"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/log"
)

// sandboxAvoidForAnnotation names the pool a host is kept whole for. A
// protected warm floor whose shape needs nearly a whole host (a 15-core
// 16 vCPU runner takes 30.01 of a RISE-L's 31 CPUs) seats only where no
// sandbox holds CPU. The server packs sessions, but a node's disk budget
// holds about five, so the fleet's sessions spread over most hosts
// (2026-12-02: 57 sessions on 13 of 15 hosts) and the floor found nowhere to
// sit. The grants on an avoided host carry `avoid`, so the server places new
// sessions and remote execution VMs there only when no other host can take
// them, and remote execution puts its warm slots there last. Unlike a
// reservation nothing is refused or revoked: a fleet without room elsewhere
// still uses the host, and the sessions already there run on until they end.
const sandboxAvoidForAnnotation = "tuist.dev/sandbox-avoid-for"

// sandboxFloorHosts picks, per pool with autoscaling.protectFloorFromSandboxes,
// a host for each protected floor seat no idle runner holds yet, and returns
// the chosen hosts mapped to their pool. A host qualifies when the shape fits
// it beside its Pods that are neither runners nor sandbox daemons, it is
// healthy, it is not reserved for another pool, and no runner of this size or
// larger holds it. Preference: reserved for the pool, then already avoided
// for it (so the choice does not wander between ticks), then not avoided for
// another pool (so two floors do not trade a host that is half emptied),
// then the least sandbox CPU, since that host empties soonest; ties break on
// name.
//
// `held` maps hosts picked on recent ticks to their pool (see
// steadySandboxFloorHosts). One no pick takes this tick stays avoided while
// it could still seat its floor, so a floor that was seated, or whose
// runner landed elsewhere, finds the host still empty when it needs a seat
// again. `picked` names the hosts picked this tick.
//
// Queued jobs come before the floor: `queued` is each pool's waiting jobs,
// and while the ones no idle runner of their pool takes need more CPU than
// the unchosen hosts have free, hosts yield, held ones first, then the last
// picked. A yielded host keeps its mark, so the next tick picks it again,
// but carries no floor taint; `yielded` names them. A pool's first chosen
// hosts, up to autoscaling.dedicatedHosts less the hosts its runners hold,
// never yield, so at least that many hosts stay its own through a queue of
// small jobs (2026-12-10: during a 2 and 4 vCPU surge the 16vcpu-32gb
// floor hosts went untainted, small runners filled them, and 15 jobs of
// that pool queued with none running).
func sandboxFloorHosts(nodes []corev1.Node, pods []corev1.Pod, daemons []sandboxDaemon, pools map[string]*tuistv1.RunnerPool, queued map[string]int32, held map[string]string) (avoided map[string]string, picked, yielded map[string]bool) {
	protected := sandboxProtectedRunners(pods, pools)
	sandboxCPU := map[string]int64{}
	execution := map[string]bool{}
	for _, d := range daemons {
		sandboxCPU[d.node] += d.cpuMilli
		execution[d.node] = execution[d.node] || d.execution
	}
	others := map[string]corev1.ResourceList{}
	seated := map[string]int{}
	largest := map[string]int64{}
	runnerHosts := map[string]map[string]bool{}
	byPool := map[string][]corev1.Pod{}
	for i := range pods {
		pod := &pods[i]
		if !isAlive(pod) {
			continue
		}
		name := pod.Labels["tuist.dev/runner-pool"]
		if isRunnerPod(pod) {
			byPool[name] = append(byPool[name], *pod)
		}
		if pod.Spec.NodeName == "" {
			continue
		}
		footprint := podFootprint(pod)
		switch {
		case isRunnerPod(pod):
			if protected[pod.UID] {
				seated[name]++
			}
			if runnerHosts[name] == nil {
				runnerHosts[name] = map[string]bool{}
			}
			runnerHosts[name][pod.Spec.NodeName] = true
			largest[pod.Spec.NodeName] = max(largest[pod.Spec.NodeName], footprint.Cpu().MilliValue())
		case !isSandboxDaemon(pod):
			addResources(others, pod.Spec.NodeName, footprint)
		}
	}

	names := make([]string, 0, len(pools))
	for name, pool := range pools {
		if pool.Spec.OS == "linux" && pool.Spec.Autoscaling != nil && pool.Spec.Autoscaling.ProtectFloorFromSandboxes {
			names = append(names, name)
		}
	}
	sort.Strings(names)

	avoided = map[string]string{}
	picked = map[string]bool{}
	yielded = map[string]bool{}
	var chosen []string
	qualifies := map[string]string{}
	group := hasLargeShapeHost(nodes)
	for _, name := range names {
		pool := pools[name]
		missing := int(pool.Spec.Autoscaling.MinWarmPoolFloorOrDefault()) - seated[name]
		need := unplacedFootprint(pool, byPool[name])
		var candidates []*corev1.Node
		for i := range nodes {
			node := &nodes[i]
			if avoided[node.Name] != "" || nodeFilterReason(node) != "" || !warmMayUseNode(pool, node, group) {
				continue
			}
			if isReserved(node) && !reservedFor(node, name) {
				continue
			}
			if largest[node.Name] >= need.Cpu().MilliValue() {
				continue
			}
			if !fitsBeside(node, others[node.Name], need) {
				continue
			}
			if held[node.Name] == name {
				qualifies[node.Name] = name
			}
			candidates = append(candidates, node)
		}
		if missing <= 0 {
			continue
		}
		sort.SliceStable(candidates, func(a, b int) bool {
			x, y := candidates[a], candidates[b]
			if rx, ry := reservedFor(x, name), reservedFor(y, name); rx != ry {
				return rx
			}
			// A large-shape host stays free of small runners and sandboxes,
			// so a floor seated there never has to drain one.
			if lx, ly := isLargeShapeHost(x) && pool.Spec.LargeShapeHosts, isLargeShapeHost(y) && pool.Spec.LargeShapeHosts; lx != ly {
				return lx
			}
			if ax, ay := x.Annotations[sandboxAvoidForAnnotation] == name, y.Annotations[sandboxAvoidForAnnotation] == name; ax != ay {
				return ax
			}
			if ox, oy := x.Annotations[sandboxAvoidForAnnotation] != "", y.Annotations[sandboxAvoidForAnnotation] != ""; ox != oy {
				return oy
			}
			// A remote execution worker can grow back at any time, and its
			// CPU is never reclaimed for a floor.
			if ex, ey := execution[x.Name], execution[y.Name]; ex != ey {
				return ey
			}
			if sandboxCPU[x.Name] != sandboxCPU[y.Name] {
				return sandboxCPU[x.Name] < sandboxCPU[y.Name]
			}
			return x.Name < y.Name
		})
		for _, node := range candidates[:min(missing, len(candidates))] {
			avoided[node.Name] = name
			picked[node.Name] = true
			chosen = append(chosen, node.Name)
		}
	}
	// Held hosts no pick took again stay marked while they could still seat
	// their floor, and yield to queued jobs before any picked host.
	var kept []string
	for node, name := range qualifies {
		if avoided[node] == "" {
			avoided[node] = name
			kept = append(kept, node)
		}
	}
	sort.Strings(kept)
	chosen = append(chosen, kept...)
	if len(chosen) == 0 {
		return avoided, picked, yielded
	}

	// What queued jobs can use: a host's CPU less every Pod on it except
	// the idle runners the floor does not protect, which make way for a
	// queued job (preemptForStarvedSiblings).
	free := map[string]int64{}
	for i := range nodes {
		node := &nodes[i]
		if nodeFilterReason(node) == "" {
			free[node.Name] = node.Status.Allocatable.Cpu().MilliValue()
		}
	}
	idle := map[string]int32{}
	for i := range pods {
		pod := &pods[i]
		if pod.Spec.NodeName == "" || !isAlive(pod) {
			continue
		}
		if isRunnerPod(pod) && isIdle(pod) {
			idle[pod.Labels["tuist.dev/runner-pool"]]++
			if !protected[pod.UID] {
				continue
			}
		}
		if _, ok := free[pod.Spec.NodeName]; ok {
			footprint := podFootprint(pod)
			free[pod.Spec.NodeName] -= footprint.Cpu().MilliValue()
		}
	}
	var demand, room int64
	for name, pool := range pools {
		if pool.Spec.OS == "linux" {
			demand += int64(max(queued[name]-idle[name], 0)) * int64(pool.Spec.PodCPUMilli)
		}
	}
	for node, cpu := range free {
		if avoided[node] == "" {
			room += max(cpu, 0)
		}
	}
	// A pool's dedicated hosts never yield: the first of its chosen hosts,
	// as many as autoscaling.dedicatedHosts less the hosts its runners hold.
	// A host with a remote execution worker is never one, since nothing
	// bounds how long the worker keeps the floor from seating.
	dedicated := map[string]bool{}
	allowance := map[string]int{}
	for _, name := range names {
		allowance[name] = int(pools[name].Spec.Autoscaling.DedicatedHosts) - len(runnerHosts[name])
	}
	for _, node := range chosen {
		if pool := avoided[node]; allowance[pool] > 0 && !execution[node] {
			dedicated[node] = true
			allowance[pool]--
		}
	}
	for i := len(chosen) - 1; i >= 0 && demand > room; i-- {
		if dedicated[chosen[i]] {
			continue
		}
		yielded[chosen[i]] = true
		room += max(free[chosen[i]], 0)
	}
	return avoided, picked, yielded
}

const (
	// floorHostHold keeps a floor host marked after its last pick. A floor
	// counts as seated once its runner binds, often on another host, and
	// needs a seat again when that runner claims a job, so without the hold
	// the mark dropped and returned within minutes and the host filled
	// with sandboxes and small runners in between (2026-12-08).
	floorHostHold = 10 * time.Minute
	// floorYieldAfter is how long queued jobs must need a floor host before
	// its taint lifts, so a queue spike the next tick absorbs does not open
	// it to small runners (2026-12-08: nn6hc opened for 3 s and took four).
	floorYieldAfter = 30 * time.Second
	// floorRetaintAfter is how long the queue must fit elsewhere before a
	// yielded host is tainted again.
	floorRetaintAfter = 2 * time.Minute
)

// floorHost is what steadySandboxFloorHosts remembers about a floor host.
type floorHost struct {
	pool string
	// picked is the last tick sandboxFloorHosts picked the host.
	picked time.Time
	// needed is when queued jobs began to need the host, zero while they
	// fit elsewhere.
	needed time.Time
	// opened is the last tick the host went without its taint.
	opened time.Time
}

// steadySandboxFloorHosts is sandboxFloorHosts held steady across ticks: a
// host stays marked floorHostHold after its last pick, its taint lifts once
// queued jobs have needed it for floorYieldAfter, and comes back once they
// have fit elsewhere for floorRetaintAfter. A controller restart forgets
// the holds, as it forgets sandboxGrowthSeen.
func (r *AutoscalerReconciler) steadySandboxFloorHosts(nodes []corev1.Node, pods []corev1.Pod, daemons []sandboxDaemon, pools map[string]*tuistv1.RunnerPool, queued map[string]int32, now time.Time) (avoided map[string]string, yielded map[string]bool) {
	r.sandboxMu.Lock()
	defer r.sandboxMu.Unlock()
	if r.sandboxFloorHosts == nil {
		r.sandboxFloorHosts = map[string]*floorHost{}
	}
	held := map[string]string{}
	for node, host := range r.sandboxFloorHosts {
		if now.Sub(host.picked) < floorHostHold {
			held[node] = host.pool
		}
	}
	avoided, picked, needed := sandboxFloorHosts(nodes, pods, daemons, pools, queued, held)
	for node := range r.sandboxFloorHosts {
		if avoided[node] == "" {
			delete(r.sandboxFloorHosts, node)
		}
	}
	yielded = map[string]bool{}
	for node, pool := range avoided {
		host := r.sandboxFloorHosts[node]
		if host == nil || host.pool != pool {
			host = &floorHost{pool: pool}
			r.sandboxFloorHosts[node] = host
		}
		if picked[node] {
			host.picked = now
		}
		switch {
		case !needed[node]:
			host.needed = time.Time{}
		case host.needed.IsZero():
			host.needed = now
		}
		if !host.needed.IsZero() && now.Sub(host.needed) >= floorYieldAfter {
			host.opened = now
		}
		yielded[node] = !host.opened.IsZero() && now.Sub(host.opened) < floorRetaintAfter
	}
	return avoided, yielded
}

func reservedFor(node *corev1.Node, pool string) bool {
	for _, taint := range node.Spec.Taints {
		if taint.Key == podtemplate.ReservationTaintKey && taint.Value == podtemplate.ReservationValue(pool) {
			return true
		}
	}
	return false
}

// markSandboxFloorHosts writes sandboxAvoidForAnnotation to match `avoided`
// and the podtemplate.FloorTaintKey taint to match it less `yielded`, so remote execution's
// warm slots go to those hosts last, other pools' runners stop landing
// there (the pool's reconciler retires their idle ones,
// retireIdlePodsOnFloorHosts), and an operator can see which hosts are kept
// whole for a floor. Since 2026-12-08 every Linux shape pins its cores, and
// small runners packing onto the avoided hosts left 16 vCPU floors unseated.
func (r *AutoscalerReconciler) markSandboxFloorHosts(ctx context.Context, nodes []corev1.Node, avoided map[string]string, yielded map[string]bool) error {
	var errs []error
	for i := range nodes {
		node := &nodes[i]
		taint := floorTaintValue(node)
		want := ""
		if avoided[node.Name] != "" && !yielded[node.Name] {
			want = podtemplate.ReservationValue(avoided[node.Name])
		}
		if node.Annotations[sandboxAvoidForAnnotation] == avoided[node.Name] && taint == want {
			continue
		}
		patched := node.DeepCopy()
		if avoided[node.Name] == "" {
			delete(patched.Annotations, sandboxAvoidForAnnotation)
		} else {
			if patched.Annotations == nil {
				patched.Annotations = map[string]string{}
			}
			patched.Annotations[sandboxAvoidForAnnotation] = avoided[node.Name]
		}
		taints := patched.Spec.Taints[:0]
		for _, t := range patched.Spec.Taints {
			if t.Key != podtemplate.FloorTaintKey {
				taints = append(taints, t)
			}
		}
		if want != "" {
			taints = append(taints, corev1.Taint{Key: podtemplate.FloorTaintKey, Value: want, Effect: corev1.TaintEffectNoSchedule})
		}
		patched.Spec.Taints = taints
		if err := r.Patch(ctx, patched, optimisticPatch(node)); err != nil {
			errs = append(errs, fmt.Errorf("sandbox floor host mark on %s: %w", node.Name, err))
			continue
		}
		log.FromContext(ctx).Info("sandbox floor host", "node", node.Name, "avoidFor", avoided[node.Name], "tainted", want != "")
	}
	return errors.Join(errs...)
}

// floorTaintValue is the pool value of the node's podtemplate.FloorTaintKey
// taint, or "" when it has none.
func floorTaintValue(node *corev1.Node) string {
	for _, taint := range node.Spec.Taints {
		if taint.Key == podtemplate.FloorTaintKey {
			return taint.Value
		}
	}
	return ""
}

// retireIdlePodsOnFloorHosts retires the other pools' idle runners on the
// hosts tainted for `pool`'s floor, so the host empties as its jobs finish.
func (r *RunnerPoolReconciler) retireIdlePodsOnFloorHosts(ctx context.Context, pool *tuistv1.RunnerPool) error {
	if pool.Spec.OS != "linux" {
		return nil
	}
	nodes, err := r.fleetNodes(ctx, pool)
	if err != nil {
		return err
	}
	value := podtemplate.ReservationValue(pool.Name)
	var errs []error
	large := map[string]bool{}
	for i := range nodes {
		if floorTaintValue(&nodes[i]) == value {
			errs = append(errs, r.retireIdlePodsOnReservedNode(ctx, &nodes[i], pool, r.now()))
		}
		if !poolMayUseNode(pool, &nodes[i]) {
			large[nodes[i].Name] = true
		}
	}
	if len(large) > 0 {
		errs = append(errs, r.retireOwnIdlePodsOnLargeShapeHosts(ctx, pool, large))
	}
	return errors.Join(errs...)
}

// retireOwnIdlePodsOnLargeShapeHosts retires the pool's idle runners left on
// hosts poolMayUseNode now rules out: a large-shape host for a small pool, or
// a remote execution host for a large one, after the label went on.
// The pool's new Pods can no longer schedule there, and an idle one left
// behind would claim the next job and keep the host from a whole-host shape.
// Each pool retires only its own, so the large shapes never retire each
// other's warm runners.
func (r *RunnerPoolReconciler) retireOwnIdlePodsOnLargeShapeHosts(ctx context.Context, pool *tuistv1.RunnerPool, nodes map[string]bool) error {
	var pods corev1.PodList
	if err := r.List(ctx, &pods, client.InNamespace(pool.Namespace), client.MatchingLabels{"tuist.dev/runner-pool": pool.Name}); err != nil {
		return fmt.Errorf("list %s pods on large-shape hosts: %w", pool.Name, err)
	}
	now := r.now()
	for i := range pods.Items {
		pod := &pods.Items[i]
		if !nodes[pod.Spec.NodeName] || !pod.DeletionTimestamp.IsZero() || !isRunnerPod(pod) {
			continue
		}
		if !isIdle(pod) || seatInFlight(pod, now) {
			continue
		}
		if err := r.reapRunner(ctx, pod); errors.Is(err, errRunnerClaimed) {
			continue
		} else if err != nil {
			return fmt.Errorf("retire idle pod %s on large-shape host %s: %w", pod.Name, pod.Spec.NodeName, err)
		}
		log.FromContext(ctx).Info("retired idle pod on a large-shape host", "pod", pod.Name, "node", pod.Spec.NodeName)
	}
	return nil
}
