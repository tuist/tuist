package controllers

import (
	"context"
	"errors"
	"fmt"
	"sort"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/internal/podtemplate"
	"github.com/tuist/tuist/infra/runners-controller/internal/scaling"
	corev1 "k8s.io/api/core/v1"
	"sigs.k8s.io/controller-runtime/pkg/log"
)

// sandboxClosedForAnnotation names the pool a host is kept clear of new
// sandbox work for. A protected warm floor whose shape needs nearly a whole
// host (a 15-core 16 vCPU runner takes 30.01 of a RISE-L's 31 CPUs) seats
// only where no sandbox holds CPU, and the server places each new session on
// the host with the most free memory, so sessions spread over every host and
// the floor found nowhere to sit (2026-12-01: 2–4 of 15 hosts were free of
// sandboxes all afternoon, against a floor of 6). The grant on a closed host
// offers no room to grow into, so new sessions and remote execution bursts go
// elsewhere, while the sessions already there run on until they end.
const sandboxClosedForAnnotation = "tuist.dev/sandbox-closed-for"

// sandboxFloorHosts picks, per pool with autoscaling.protectFloorFromSandboxes,
// a host for each protected floor seat no idle runner holds yet, and returns
// the chosen hosts mapped to their pool. A host qualifies when the shape fits
// it beside its Pods that are neither runners nor sandbox daemons, it is
// healthy, it is not reserved for another pool, and no runner of this size or
// larger holds it. Preference: reserved for the pool, then already closed for
// it (so the choice does not wander between ticks), then the least sandbox
// CPU, since that host empties soonest; ties break on name.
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

	closed := map[string]string{}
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
			if closed[node.Name] != "" || nodeFilterReason(node) != "" {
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
			if cx, cy := x.Annotations[sandboxClosedForAnnotation] == name, y.Annotations[sandboxClosedForAnnotation] == name; cx != cy {
				return cx
			}
			if sandboxCPU[x.Name] != sandboxCPU[y.Name] {
				return sandboxCPU[x.Name] < sandboxCPU[y.Name]
			}
			return x.Name < y.Name
		})
		for _, node := range candidates[:min(missing, len(candidates))] {
			closed[node.Name] = name
		}
	}
	return closed
}

func reservedFor(node *corev1.Node, pool string) bool {
	for _, taint := range node.Spec.Taints {
		if taint.Key == podtemplate.ReservationTaintKey && taint.Value == podtemplate.ReservationValue(pool) {
			return true
		}
	}
	return false
}

// closeToNewSandboxes leaves a closed host's agent grant no room to grow
// into: the carve-out keeps what it holds, so running sessions are untouched,
// but the server cannot grow its memory or CPU for a new session or a burst.
// A remote execution worker may grow past its grant's memory (its actions
// serve CI jobs already running) and stops only for a revoked grant, so its
// grant is revoked, as on a host reserved for a runner.
func closeToNewSandboxes(allocation scaling.SandboxAllocation, daemon sandboxDaemon) scaling.SandboxAllocation {
	if daemon.execution {
		return scaling.SandboxAllocation{Node: allocation.Node, Pod: allocation.Pod, Reclaim: true}
	}
	allocation.MemoryBytes = min(allocation.MemoryBytes, daemon.memory)
	allocation.CPUFreeMilli = 0
	allocation.CPUReclaimableMilli = 0
	allocation.WarmBytes = 0
	allocation.WarmCPUMilli = 0
	return allocation
}

// markSandboxFloorHosts writes sandboxClosedForAnnotation to match `closed`,
// so remote execution's warm slots skip those hosts and an operator can see
// which hosts are held for a floor.
func (r *AutoscalerReconciler) markSandboxFloorHosts(ctx context.Context, nodes []corev1.Node, closed map[string]string) error {
	var errs []error
	for i := range nodes {
		node := &nodes[i]
		if node.Annotations[sandboxClosedForAnnotation] == closed[node.Name] {
			continue
		}
		patched := node.DeepCopy()
		if closed[node.Name] == "" {
			delete(patched.Annotations, sandboxClosedForAnnotation)
		} else {
			if patched.Annotations == nil {
				patched.Annotations = map[string]string{}
			}
			patched.Annotations[sandboxClosedForAnnotation] = closed[node.Name]
		}
		if err := r.Patch(ctx, patched, optimisticPatch(node)); err != nil {
			errs = append(errs, fmt.Errorf("sandbox floor host mark on %s: %w", node.Name, err))
			continue
		}
		log.FromContext(ctx).Info("sandbox floor host", "node", node.Name, "closedFor", closed[node.Name])
	}
	return errors.Join(errs...)
}
