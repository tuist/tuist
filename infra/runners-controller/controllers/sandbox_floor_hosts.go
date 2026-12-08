package controllers

import (
	"context"
	"errors"
	"fmt"
	"sort"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/internal/podtemplate"
	corev1 "k8s.io/api/core/v1"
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
// Queued jobs come before the floor: `queued` is each pool's waiting jobs,
// and while the ones no idle runner of their pool takes need more CPU than
// the unchosen hosts have free, hosts yield, the last chosen first. A
// yielded host keeps its mark, so the next tick picks it again, but carries
// no floor taint; `yielded` names them.
func sandboxFloorHosts(nodes []corev1.Node, pods []corev1.Pod, daemons []sandboxDaemon, pools map[string]*tuistv1.RunnerPool, queued map[string]int32) (avoided map[string]string, yielded map[string]bool) {
	protected := sandboxProtectedRunners(pods, pools)
	sandboxCPU := map[string]int64{}
	for _, d := range daemons {
		sandboxCPU[d.node] += d.cpuMilli
	}
	others := map[string]corev1.ResourceList{}
	seated := map[string]int{}
	largest := map[string]int64{}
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
	yielded = map[string]bool{}
	var chosen []string
	for _, name := range names {
		pool := pools[name]
		missing := int(pool.Spec.Autoscaling.MinWarmPoolFloorOrDefault()) - seated[name]
		if missing <= 0 {
			continue
		}
		need := unplacedFootprint(pool, byPool[name])
		var candidates []*corev1.Node
		for i := range nodes {
			node := &nodes[i]
			if avoided[node.Name] != "" || nodeFilterReason(node) != "" {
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
			candidates = append(candidates, node)
		}
		sort.SliceStable(candidates, func(a, b int) bool {
			x, y := candidates[a], candidates[b]
			if rx, ry := reservedFor(x, name), reservedFor(y, name); rx != ry {
				return rx
			}
			if ax, ay := x.Annotations[sandboxAvoidForAnnotation] == name, y.Annotations[sandboxAvoidForAnnotation] == name; ax != ay {
				return ax
			}
			if ox, oy := x.Annotations[sandboxAvoidForAnnotation] != "", y.Annotations[sandboxAvoidForAnnotation] != ""; ox != oy {
				return oy
			}
			if sandboxCPU[x.Name] != sandboxCPU[y.Name] {
				return sandboxCPU[x.Name] < sandboxCPU[y.Name]
			}
			return x.Name < y.Name
		})
		for _, node := range candidates[:min(missing, len(candidates))] {
			avoided[node.Name] = name
			chosen = append(chosen, node.Name)
		}
	}
	if len(chosen) == 0 {
		return avoided, yielded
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
	for i := len(chosen) - 1; i >= 0 && demand > room; i-- {
		yielded[chosen[i]] = true
		room += max(free[chosen[i]], 0)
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
	for i := range nodes {
		if floorTaintValue(&nodes[i]) == value {
			errs = append(errs, r.retireIdlePodsOnReservedNode(ctx, &nodes[i], pool, r.now()))
		}
	}
	return errors.Join(errs...)
}
