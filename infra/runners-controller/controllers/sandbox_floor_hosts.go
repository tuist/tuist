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
// for it (so the choice does not wander between ticks), then the least
// sandbox CPU, since that host empties soonest; ties break on name.
func sandboxFloorHosts(nodes []corev1.Node, pods []corev1.Pod, daemons []sandboxDaemon, pools map[string]*tuistv1.RunnerPool) map[string]string {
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

	avoided := map[string]string{}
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
			if sandboxCPU[x.Name] != sandboxCPU[y.Name] {
				return sandboxCPU[x.Name] < sandboxCPU[y.Name]
			}
			return x.Name < y.Name
		})
		for _, node := range candidates[:min(missing, len(candidates))] {
			avoided[node.Name] = name
		}
	}
	return avoided
}

func reservedFor(node *corev1.Node, pool string) bool {
	for _, taint := range node.Spec.Taints {
		if taint.Key == podtemplate.ReservationTaintKey && taint.Value == podtemplate.ReservationValue(pool) {
			return true
		}
	}
	return false
}

// markSandboxFloorHosts writes sandboxAvoidForAnnotation to match `avoided`,
// so remote execution's warm slots go to those hosts last and an operator
// can see which hosts are kept whole for a floor.
func (r *AutoscalerReconciler) markSandboxFloorHosts(ctx context.Context, nodes []corev1.Node, avoided map[string]string) error {
	var errs []error
	for i := range nodes {
		node := &nodes[i]
		if node.Annotations[sandboxAvoidForAnnotation] == avoided[node.Name] {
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
		if err := r.Patch(ctx, patched, optimisticPatch(node)); err != nil {
			errs = append(errs, fmt.Errorf("sandbox floor host mark on %s: %w", node.Name, err))
			continue
		}
		log.FromContext(ctx).Info("sandbox floor host", "node", node.Name, "avoidFor", avoided[node.Name])
	}
	return errors.Join(errs...)
}
