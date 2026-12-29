package controllers

import (
	"strings"
	"time"

	corev1 "k8s.io/api/core/v1"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/internal/podtemplate"
)

const (
	nodeFilteredUnschedulable  = "unschedulable"
	nodeFilteredNotReady       = "not_ready"
	nodeFilteredMemoryPressure = "memory_pressure"
	nodeFilteredDiskPressure   = "disk_pressure"
	nodeFilteredPIDPressure    = "pid_pressure"
	nodeFilteredPrewarming     = "prewarming"
	nodeFilteredPowerBudget    = "power_budget"
	nodeFilteredTainted        = "tainted"
	nodeFilteredDiskGuard      = "disk_guard"
	nodeFilteredPrivateNetwork = "private_network"
)

// diskGuardTaintKey is the taint the runner-cache-volumes agent holds a Linux
// runner host under while its /data runs low, before the kubelet's eviction
// threshold. Runner Pods do not tolerate it, so the host is no capacity, its
// idle runners are retired like a power-held host's, and its sandbox
// allocation asks the server to reclaim it, which archives its paused
// sandboxes while sandboxd still runs.
//
// CONTRACT: must match the cache-volumes agent's `diskGuardTaintKey`.
const diskGuardTaintKey = "tuist.dev/disk-guard"

// hasDiskGuardTaint reports whether the node is held for low disk.
func hasDiskGuardTaint(node *corev1.Node) bool {
	for _, taint := range node.Spec.Taints {
		if taint.Key == diskGuardTaintKey {
			return true
		}
	}
	return false
}

// runnerToleratedTaintKeys are the NoSchedule taints every runner Pod
// tolerates (podtemplate's nodePlacement): the fleets' own marker taints.
// The reservation and floor keys are tolerated only by their own pool and
// are handled by isReserved and sandboxFloorHosts; the kubelet's
// node.kubernetes.io/ taints mirror the conditions and the cordon
// nodeFilterReason already reads.
var runnerToleratedTaintKeys = map[string]bool{
	"tuist.dev/runner-tier":         true,
	"tuist.dev/macos":               true,
	podtemplate.ReservationTaintKey: true,
	podtemplate.FloorTaintKey:       true,
}

// isLargeShapeHost reports whether the node is kept for pools with
// spec.largeShapeHosts (podtemplate.LargeShapeHostLabel).
func isLargeShapeHost(node *corev1.Node) bool {
	return node.Labels[podtemplate.LargeShapeHostLabel] == "true"
}

// isRemoteExecutionHost reports whether the node runs a remote execution
// worker (podtemplate.RemoteExecutionHostLabel).
func isRemoteExecutionHost(node *corev1.Node) bool {
	return node.Labels[podtemplate.RemoteExecutionHostLabel] == "true"
}

// awaitsPrivateNetwork reports whether the node has a shard storage site but
// is not on the private network that reaches it. A job there is sent to the
// public store address, which runner egress blocks: on 2026-12-23 four server
// test shards timed out on one such host. Runner Pods require the label
// (podtemplate's onEnrolledHosts), so the host is no capacity. It keeps its
// sandbox grant, unlike a cordoned host.
func awaitsPrivateNetwork(node *corev1.Node) bool {
	_, site := node.Labels[podtemplate.ShardStorageSiteLabel]
	_, enrolled := node.Labels[podtemplate.PrivateNetworkLabel]
	return site && !enrolled
}

// poolMayUseNode reports whether the pool's Pods can schedule on the node as
// far as the host-group labels go: only pools with spec.largeShapeHosts may
// use a large-shape host, apart from one lent to a borrowing pool
// (lentToPool), and those pools never use a remote execution host.
func poolMayUseNode(pool *tuistv1.RunnerPool, node *corev1.Node) bool {
	if pool.Spec.OS != "linux" {
		return true
	}
	if pool.Spec.LargeShapeHosts {
		return !isRemoteExecutionHost(node)
	}
	return !isLargeShapeHost(node) || lentToPool(pool, node)
}

// lentToPool reports whether a large-shape host is lent to the pool
// (spec.borrowLargeShapeHosts, podtemplate.LargeShapeLentLabel).
func lentToPool(pool *tuistv1.RunnerPool, node *corev1.Node) bool {
	return pool.Spec.BorrowLargeShapeHosts && node.Labels[podtemplate.LargeShapeLentLabel] == podtemplate.ReservationValue(pool.Name)
}

// warmMayUseNode narrows poolMayUseNode for a large-shape pool's warm
// capacity, its protected floor and the warm spares no queued job waits for:
// while the fleet has large-shape hosts, they hold only those. A floor seat
// that spilled onto a shared host kept its small runners and new sandboxes
// off it: from 10:34 to 15:00 on 2026-12-11 the 16 vCPU floors held about
// 2.3 shared hosts on average while their pools ran no jobs, and 4vcpu-16gb
// and 8vcpu-32gb waited 153 and 232 s at p90. Queued jobs still reserve any
// host poolMayUseNode allows.
func warmMayUseNode(pool *tuistv1.RunnerPool, node *corev1.Node, group bool) bool {
	if !poolMayUseNode(pool, node) {
		return false
	}
	return !pool.Spec.LargeShapeHosts || !group || isLargeShapeHost(node)
}

// hasLargeShapeHost reports whether any of the nodes is a large-shape host.
func hasLargeShapeHost(nodes []corev1.Node) bool {
	for i := range nodes {
		if isLargeShapeHost(&nodes[i]) {
			return true
		}
	}
	return false
}

// hasUntoleratedTaint reports a NoSchedule or NoExecute taint no runner Pod
// tolerates, such as an operator's `tuist.dev/disk-hold`. Such a host seats
// no runner, so it is no capacity and no reservation candidate: on
// 2026-11-30 the fleet's one reservation sat on disk-held p9nkr three times
// (12:50-14:00) until each timed out, and 16 vCPU jobs waited up to 984 s
// on a fleet with room for them elsewhere.
func hasUntoleratedTaint(node *corev1.Node) bool {
	for _, taint := range node.Spec.Taints {
		if taint.Effect == corev1.TaintEffectPreferNoSchedule || runnerToleratedTaintKeys[taint.Key] ||
			strings.HasPrefix(taint.Key, "node.kubernetes.io/") {
			continue
		}
		return true
	}
	return false
}

// powerBudgetTaintKey is the taint cluster-api-provider-tuist's RackSite
// controller holds a rack Mac mini under while its power chain, or its whole
// site, is over budget. Runner Pods do not tolerate it, so the host is no
// capacity, and the idle runners already on it are retired
// (`reapIdlePodsOnCordonedNodes`) so that only running jobs keep drawing.
//
// CONTRACT: must match cluster-api-provider-tuist's
// `macos.PowerBudgetTaintKey`.
const powerBudgetTaintKey = "tuist.dev/power-budget"

// hasPowerBudgetTaint reports whether the node is held by its power budget.
func hasPowerBudgetTaint(node *corev1.Node) bool {
	for _, taint := range node.Spec.Taints {
		if taint.Key == powerBudgetTaintKey {
			return true
		}
	}
	return false
}

// prewarmTaintKey is the taint tart-kubelet holds a joining macOS host under
// while it pulls its fleet's runner images. Runner Pods do not tolerate it, so
// the host's memory is no capacity yet.
//
// CONTRACT: must match tart-kubelet's `nodeagent.PrewarmTaintKey`. The two
// live in separate Go modules, coupled by convention.
const prewarmTaintKey = "tuist.dev/prewarming"

var nodeFilterReasons = []string{
	nodeFilteredUnschedulable,
	nodeFilteredNotReady,
	nodeFilteredMemoryPressure,
	nodeFilteredDiskPressure,
	nodeFilteredPIDPressure,
	nodeFilteredPrewarming,
	nodeFilteredPowerBudget,
	nodeFilteredTainted,
	nodeFilteredDiskGuard,
	nodeFilteredPrivateNetwork,
}

// corev1LocalRef is the obvious shorthand. We refer to the pool by
// name from the assignment; same namespace, no kind ambiguity.
func corev1LocalRef(name string) corev1.LocalObjectReference {
	return corev1.LocalObjectReference{Name: name}
}

// nodeFilterReason returns why a node must not contribute runner-fleet
// capacity. An empty result means the node is Ready, schedulable, and free
// from the pressure conditions that make starting another virtual machine
// unsafe. Ready must be explicitly true: an absent or unknown condition is
// not usable capacity.
func nodeFilterReason(node *corev1.Node) string {
	if node.Spec.Unschedulable {
		return nodeFilteredUnschedulable
	}
	for _, taint := range node.Spec.Taints {
		if taint.Key == prewarmTaintKey {
			return nodeFilteredPrewarming
		}
	}
	if hasPowerBudgetTaint(node) {
		return nodeFilteredPowerBudget
	}
	if hasDiskGuardTaint(node) {
		return nodeFilteredDiskGuard
	}
	if hasUntoleratedTaint(node) {
		return nodeFilteredTainted
	}

	ready := false
	for _, condition := range node.Status.Conditions {
		switch condition.Type {
		case corev1.NodeReady:
			ready = condition.Status == corev1.ConditionTrue
		case corev1.NodeMemoryPressure:
			if condition.Status == corev1.ConditionTrue {
				return nodeFilteredMemoryPressure
			}
		case corev1.NodeDiskPressure:
			if condition.Status == corev1.ConditionTrue {
				return nodeFilteredDiskPressure
			}
		case corev1.NodePIDPressure:
			if condition.Status == corev1.ConditionTrue {
				return nodeFilteredPIDPressure
			}
		}
	}
	if !ready {
		return nodeFilteredNotReady
	}
	if awaitsPrivateNetwork(node) {
		return nodeFilteredPrivateNetwork
	}
	return ""
}

func summarizeFleetNodes(nodes []corev1.Node) (int, map[string]int) {
	ready := 0
	filtered := make(map[string]int, len(nodeFilterReasons))
	for i := range nodes {
		reason := nodeFilterReason(&nodes[i])
		if reason == "" {
			ready++
			continue
		}
		filtered[reason]++
	}
	return ready, filtered
}

// nodeUnreachableRetireAfter is how long a Node's Ready condition must have
// been other than True before the idle runners on it are retired. A rack site
// that goes dark takes its Nodes NotReady, and its warm runners would otherwise
// count as capacity until taint-based eviction deletes them about five minutes
// later, so the autoscaler would create no replacements at the sites still up.
// The wait rides out a kubelet restart.
const nodeUnreachableRetireAfter = 2 * time.Minute

// nodeNotReady reports whether the node's Ready condition is present and other
// than True. A node with no Ready condition yet has not joined, and is not.
func nodeNotReady(node *corev1.Node) bool {
	for _, condition := range node.Status.Conditions {
		if condition.Type == corev1.NodeReady {
			return condition.Status != corev1.ConditionTrue
		}
	}
	return false
}

// nodeUnreachable reports whether the node has been NotReady for at least
// nodeUnreachableRetireAfter at now.
func nodeUnreachable(node *corev1.Node, now time.Time) bool {
	for _, condition := range node.Status.Conditions {
		if condition.Type == corev1.NodeReady {
			return condition.Status != corev1.ConditionTrue &&
				now.Sub(condition.LastTransitionTime.Time) >= nodeUnreachableRetireAfter
		}
	}
	return false
}
