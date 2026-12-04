package controllers

import (
	"context"
	"errors"
	"fmt"
	"sort"
	"time"

	"github.com/go-logr/logr"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/log"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/internal/metrics"
)

// Sandbox daemons (infra/sandboxd) share the Linux fleet's nodes. Each holds
// a memory carve-out the Tuist server resizes in place: it grows one when
// sandboxes need more than the floor and shrinks it back once they pause.
// The autoscaler keeps that memory out of the fleet's budget, so warm runner
// pools shrink while a carve-out is grown and refill once it shrinks, and it
// retires idle warm runners on a node whose growth the kubelet deferred for
// lack of room. Runners executing a job are never chosen.
//
// While a growth waits, the node carries a PreferNoSchedule growth taint
// (sandboxGrowthTaintKey), so the pools refill the runners they retired on
// other nodes rather than on the one the growth waits on. A runner that lands
// there anyway is retired without the usual grace once it has stayed
// unclaimed for arrivalGrace.
//
// A remote execution worker (infra/helm/remote-execution) on a shared host
// is a second daemon on the node with its own carve-out. It connects to the
// server as `<node>.remote-execution`, so its grants carry that name.
const (
	sandboxdLabel           = "tuist.dev/sandboxd"
	executionDaemonLabel    = "tuist.dev/remote-execution-daemon"
	executionDaemonSuffix   = ".remote-execution"
	sandboxdContainer       = "sandboxd"
	vmmContainer            = "vmm"
	preemptedForSandboxes   = "sandboxes"
	podResizePendingType    = corev1.PodConditionType("PodResizePending")
	podResizeDeferredReason = "Deferred"

	// sandboxGrowthTaintKey marks a node whose sandbox growth the kubelet
	// deferred. PreferNoSchedule: the scheduler places runners elsewhere
	// while another node has room, and still uses the node when none has.
	sandboxGrowthTaintKey = "tuist.dev/sandbox-growth"
	// sandboxGrowthSinceAnnotation is when the node was tainted, the start
	// of its growth episode (see sandboxGrowthSince).
	sandboxGrowthSinceAnnotation = "tuist.dev/sandbox-growth-since"
	// sandboxGrowthTaintLinger keeps the taint after a growth goes through,
	// because the server grows a carve-out in steps and the next one is
	// usually deferred again within seconds.
	sandboxGrowthTaintLinger = 30 * time.Second
	// arrivalGrace replaces preemptionGrace for a runner scheduled onto a
	// node after its growth was deferred. It took memory the growth was
	// already waiting for, so the churn the grace guards against has
	// already happened; it only gets long enough, several 2 s dispatch
	// polls, to claim a job it was created for.
	arrivalGrace = 10 * time.Second
)

// sandboxDaemon is one sandboxd Pod as the autoscaler sees it.
type sandboxDaemon struct {
	name   string
	node   string
	native bool
	// memory is the largest of the request, allocated resources and applied
	// container resources, so an incomplete shrink never frees memory early.
	memory      int64
	cpuMilli    int64
	// floorMemory and floorCPUMilli are what the daemon still holds once
	// the server has paused every sandbox on its host, as it does for a
	// reservation's reclaim: its resized container back at its chart floor
	// (MEMORY_FLOOR_GIB, CPU_FLOOR_MILLI). A daemon whose floor is unknown,
	// or a native macOS execution, holds all of memory and cpuMilli.
	floorMemory   int64
	floorCPUMilli int64
	terminating   bool
	// deferred is how many more bytes a growth the kubelet deferred is
	// waiting for on the node.
	deferred int64
	// deferredCPU is how many more millicores a deferred CPU growth of a
	// Linux daemon waits for: the server grows the request into the CPU
	// idle warm runners hold, which they give up like memory.
	deferredCPU int64
	// execution marks a remote execution worker rather than the node's
	// agent sandbox daemon.
	execution bool
	// floorBytes and ceilingBytes are an execution worker's carve-out
	// bounds (MEMORY_FLOOR_GIB, MEMORY_CEILING_GIB).
	floorBytes, ceilingBytes int64
}

// grantNode is the name the daemon connects to the server as, which its
// grants are published under.
func (d sandboxDaemon) grantNode() string {
	if d.execution {
		return d.node + executionDaemonSuffix
	}
	return d.node
}

func isSandboxDaemon(pod *corev1.Pod) bool {
	return pod.Labels[sandboxdLabel] == "true" || pod.Labels[executionDaemonLabel] == "true"
}

// sandboxDaemons lists the bound sandbox daemon Pods. The sandboxes namespace
// is outside the manager's cache, so the read is uncached. Unknown capacity
// must not be treated as free capacity, especially before reserving a host.
func (r *AutoscalerReconciler) sandboxDaemons(ctx context.Context) ([]sandboxDaemon, error) {
	var reader client.Reader = r.Client
	if r.APIReader != nil {
		reader = r.APIReader
	}
	return listSandboxDaemons(ctx, reader, r.SandboxesNamespace)
}

func listSandboxDaemons(ctx context.Context, reader client.Reader, namespace string) ([]sandboxDaemon, error) {
	if namespace == "" {
		return nil, nil
	}
	var pods corev1.PodList
	if err := reader.List(ctx, &pods, client.InNamespace(namespace)); err != nil {
		return nil, fmt.Errorf("list sandbox daemons: %w", err)
	}
	daemons := make([]sandboxDaemon, 0, len(pods.Items))
	configs := map[string]map[string]string{}
	for i := range pods.Items {
		pod := &pods.Items[i]
		native := pod.Labels[macosSandboxRole] == "execution"
		if !native && !isSandboxDaemon(pod) {
			continue
		}
		if pod.Spec.NodeName == "" || pod.Status.Phase == corev1.PodSucceeded || pod.Status.Phase == corev1.PodFailed {
			continue
		}
		asked, allocated := daemonMemory(pod)
		if native {
			asked = allocationPodMemory(pod)
			allocated = asked
		}
		daemon := sandboxDaemon{native: native, name: pod.Name, node: pod.Spec.NodeName, memory: max(asked, allocated)}
		daemon.execution = pod.Labels[executionDaemonLabel] == "true"
		var config map[string]string
		if !native {
			config = daemonConfig(ctx, reader, pod, configs)
		}
		if daemon.execution {
			daemon.floorBytes, daemon.ceilingBytes = configGiB(pod, config, "MEMORY_FLOOR_GIB"), configGiB(pod, config, "MEMORY_CEILING_GIB")
		}
		daemon.terminating = !pod.DeletionTimestamp.IsZero()
		footprint := podFootprint(pod)
		daemon.cpuMilli = footprint.Cpu().MilliValue()
		daemon.floorMemory, daemon.floorCPUMilli = daemon.memory, daemon.cpuMilli
		if !native && !daemon.terminating {
			daemon.floorMemory, daemon.floorCPUMilli = daemonFloor(pod, config, daemon.memory, daemon.cpuMilli)
		}
		if native && pod.Status.Phase != corev1.PodRunning {
			daemon.deferred = asked
		}
		// A deleting daemon still holds its allocation while it pauses VMs.
		if pod.DeletionTimestamp.IsZero() && resizeDeferred(pod) && asked > allocated {
			daemon.deferred = asked - allocated
		}
		if cpuAsked, cpuAllocated := daemonCPU(pod); !native && pod.DeletionTimestamp.IsZero() && resizeDeferred(pod) && cpuAsked > cpuAllocated {
			daemon.deferredCPU = cpuAsked - cpuAllocated
		}
		daemons = append(daemons, daemon)
	}
	return daemons, nil
}

// daemonFloor is what a daemon Pod holds once the server has paused every
// sandbox on its host: the container the server resizes (vmm when the Pod has
// one, else sandboxd) back at its chart floor, the other containers at their
// requests. Without a known floor, or above what the Pod holds now, it is
// what the Pod holds now.
func daemonFloor(pod *corev1.Pod, config map[string]string, memory, cpuMilli int64) (int64, int64) {
	floorMemory := configGiB(pod, config, "MEMORY_FLOOR_GIB")
	floorCPU := configInt(pod, config, "CPU_FLOOR_MILLI")
	if floorMemory == 0 || floorCPU == 0 {
		return memory, cpuMilli
	}
	resized := sandboxdContainer
	for _, c := range pod.Spec.Containers {
		if c.Name == vmmContainer {
			resized = vmmContainer
		}
	}
	for _, c := range pod.Spec.Containers {
		if c.Name == resized {
			continue
		}
		floorMemory += c.Resources.Requests.Memory().Value()
		floorCPU += c.Resources.Requests.Cpu().MilliValue()
	}
	return min(floorMemory, memory), min(floorCPU, cpuMilli)
}

// nodeAfterSandboxReclaim is nodeWithoutSandboxes with each daemon at its
// floor (daemonFloor): what a reservation can expect of the host, since a
// reserved host's grant asks the server to pause its idle sandboxes, move
// them off and shrink the daemons. Sandboxes in a turn stay until it ends,
// which the reservation waits out like a running job.
func nodeAfterSandboxReclaim(node *corev1.Node, daemons []sandboxDaemon) *corev1.Node {
	reclaimed := make([]sandboxDaemon, len(daemons))
	for i, d := range daemons {
		d.memory, d.cpuMilli = d.floorMemory, d.floorCPUMilli
		reclaimed[i] = d
	}
	return nodeWithoutSandboxes(node, reclaimed)
}

// nodeWithoutSandboxes is a calculation-only copy. Runner occupancy is still
// counted by the allocator/reservation logic, but daemon allocations cannot
// become runner seats. Never patch this adjusted allocatable back to a Node.
func nodeWithoutSandboxes(node *corev1.Node, daemons []sandboxDaemon) *corev1.Node {
	available := node.DeepCopy()
	for _, daemon := range daemons {
		if daemon.node != node.Name {
			continue
		}
		for name, used := range (corev1.ResourceList{
			corev1.ResourceMemory: *resource.NewQuantity(daemon.memory, resource.BinarySI),
			corev1.ResourceCPU:    *resource.NewMilliQuantity(daemon.cpuMilli, resource.DecimalSI),
		}) {
			if quantity, ok := available.Status.Allocatable[name]; ok {
				quantity.Sub(used)
				available.Status.Allocatable[name] = quantity
			}
		}
	}
	return available
}

// daemonMemory returns requested memory and the larger of allocated/applied
// memory, both of which can trail the request while a resize waits.
func daemonMemory(pod *corev1.Pod) (asked, allocated int64) {
	return daemonResource(pod, corev1.ResourceMemory, func(q resource.Quantity) int64 { return q.Value() })
}

// daemonCPU is daemonMemory in millicores.
func daemonCPU(pod *corev1.Pod) (asked, allocated int64) {
	return daemonResource(pod, corev1.ResourceCPU, func(q resource.Quantity) int64 { return q.MilliValue() })
}

// daemonResource sums the Pod's containers: with a vmm container
// (sandboxes.vmm.enabled) the server resizes that one and the daemon's own
// stays fixed, and both hold node memory.
func daemonResource(pod *corev1.Pod, name corev1.ResourceName, value func(resource.Quantity) int64) (asked, allocated int64) {
	for _, c := range pod.Spec.Containers {
		var containerAsked int64
		if q, ok := c.Resources.Requests[name]; ok {
			containerAsked = value(q)
		}
		containerAllocated := containerAsked
		for _, cs := range pod.Status.ContainerStatuses {
			if cs.Name != c.Name {
				continue
			}
			if q, ok := cs.AllocatedResources[name]; ok {
				containerAllocated = value(q)
			} else if cs.Resources != nil {
				if q, ok := cs.Resources.Requests[name]; ok {
					containerAllocated = value(q)
				}
			}
			if cs.Resources != nil {
				if q, ok := cs.Resources.Requests[name]; ok {
					containerAllocated = max(containerAllocated, value(q))
				}
			}
		}
		asked += containerAsked
		allocated += containerAllocated
	}
	return asked, allocated
}

func resizeDeferred(pod *corev1.Pod) bool {
	for _, condition := range pod.Status.Conditions {
		if condition.Type == podResizePendingType && condition.Status == corev1.ConditionTrue && condition.Reason == podResizeDeferredReason {
			return true
		}
	}
	return false
}

// sandboxMemoryOnNodes sums the daemons' memory on the given nodes.
func sandboxMemoryOnNodes(daemons []sandboxDaemon, nodes map[string]bool) int64 {
	var total int64
	for _, d := range daemons {
		if nodes[d.node] {
			total += d.memory
		}
	}
	return total
}

// sandboxCandidate is an idle warm runner that could make room on a node.
type sandboxCandidate struct {
	pod   *corev1.Pod
	pool  string
	since time.Time
}

// sandboxRoom is memory and CPU on a node: what a deferred daemon growth
// waits for, or what runners leaving the node free.
type sandboxRoom struct {
	memory   int64
	cpuMilli int64
}

// planSandboxPreemption chooses, per node with a deferred growth, the idle
// warm runners whose memory and CPU cover what the growth still waits for
// once runners already on their way off the node are counted. It is
// deterministic over its inputs, so every pool's reconcile computes the same
// plan and applies only its own part of it.
func planSandboxPreemption(
	deficits map[string]sandboxRoom,
	freeing map[string]sandboxRoom,
	candidates map[string][]sandboxCandidate,
) []sandboxCandidate {
	nodes := make([]string, 0, len(deficits))
	for node := range deficits {
		nodes = append(nodes, node)
	}
	sort.Strings(nodes)

	var chosen []sandboxCandidate
	for _, node := range nodes {
		memory := deficits[node].memory - freeing[node].memory
		cpu := deficits[node].cpuMilli - freeing[node].cpuMilli
		if memory <= 0 && cpu <= 0 {
			continue
		}
		pool := append([]sandboxCandidate(nil), candidates[node]...)
		sort.SliceStable(pool, func(a, b int) bool {
			if !pool[a].since.Equal(pool[b].since) {
				return pool[a].since.Before(pool[b].since)
			}
			return pool[a].pod.Name < pool[b].pod.Name
		})
		for _, c := range pool {
			if memory <= 0 && cpu <= 0 {
				break
			}
			chosen = append(chosen, c)
			memory -= podMemory(c.pod)
			cpu -= allocationPodRequest(c.pod, corev1.ResourceCPU)
		}
	}
	return chosen
}

// podMemory is what a Pod holds on its node: its containers' memory requests,
// or its Pod-level budget where it sets one, plus the RuntimeClass overhead
// admission added.
func podMemory(pod *corev1.Pod) int64 {
	var total int64
	for _, c := range pod.Spec.Containers {
		if q, ok := c.Resources.Requests[corev1.ResourceMemory]; ok {
			total += q.Value()
		}
	}
	if pod.Spec.Resources != nil {
		if q, ok := pod.Spec.Resources.Requests[corev1.ResourceMemory]; ok {
			total = q.Value()
		}
	}
	if q, ok := pod.Spec.Overhead[corev1.ResourceMemory]; ok {
		total += q.Value()
	}
	return total
}

// preemptForSandboxGrowth retires `pool`'s share of the idle warm runners on
// nodes where a sandbox daemon's growth waits for room. It reports whether
// it lowered the pool's replicas.
func (r *AutoscalerReconciler) preemptForSandboxGrowth(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	fleet *fleetAllocation,
	now time.Time,
	logger logr.Logger,
) (bool, error) {
	if r.SandboxesNamespace == "" || (pool.Spec.OS != "linux" && pool.Spec.OS != "darwin") || fleet == nil {
		return false, nil
	}

	var nodes corev1.NodeList
	// The same nodes the fleet's budget counts.
	selector := fleetNodeSelector(pool)
	if pool.Spec.OS == "linux" {
		selector = client.MatchingLabels{fleetNodePoolLabel: pool.Spec.FleetSelector}
	}
	if err := r.List(ctx, &nodes, selector); err != nil {
		return false, fmt.Errorf("list fleet nodes: %w", err)
	}
	inFleet := map[string]bool{}
	for i := range nodes.Items {
		inFleet[nodes.Items[i].Name] = !isReserved(&nodes.Items[i]) && !nodes.Items[i].Spec.Unschedulable
	}
	deficits := map[string]sandboxRoom{}
	// When the node's current growth episode began, from its growth taint.
	growthSince := map[string]time.Time{}
	for i := range nodes.Items {
		if since, ok := sandboxGrowthSince(&nodes.Items[i]); ok {
			growthSince[nodes.Items[i].Name] = since
		}
	}
	daemons, err := r.sandboxDaemons(ctx)
	if err != nil {
		return false, err
	}
	for _, d := range daemons {
		if (d.deferred > 0 || d.deferredCPU > 0) && inFleet[d.node] {
			deficit := deficits[d.node]
			deficit.memory += d.deferred
			if pool.Spec.OS == "linux" {
				deficit.cpuMilli += d.deferredCPU
			}
			deficits[d.node] = deficit
		}
	}
	if len(deficits) == 0 {
		return false, nil
	}

	pools := map[string]*tuistv1.RunnerPool{pool.Name: pool}
	if fleet != nil {
		for name, member := range fleet.members {
			if name != pool.Name {
				pools[name] = member.pool
			}
		}
	}

	var pods corev1.PodList
	if err := r.List(ctx, &pods, client.InNamespace(pool.Namespace), client.HasLabels{"tuist.dev/runner-pool"}); err != nil {
		return false, fmt.Errorf("list runner pods: %w", err)
	}
	retired := r.retiredForSandboxes(now)
	freeing := map[string]sandboxRoom{}
	free := func(node string, memory, cpu int64) {
		room := freeing[node]
		room.memory += memory
		room.cpuMilli += cpu
		freeing[node] = room
	}
	present := map[types.UID]bool{}
	for i := range pods.Items {
		present[pods.Items[i].UID] = true
	}
	for node, runners := range retired {
		// A runner retired and already gone gave its memory back to the
		// node, and a runner bound there after it took that memory, not the
		// growth: it no longer counts as on its way back.
		var gone sandboxRoom
		var since time.Time
		for uid, runner := range runners {
			if present[uid] {
				free(node, runner.memory, runner.cpuMilli)
				continue
			}
			gone.memory += runner.memory
			gone.cpuMilli += runner.cpuMilli
			if since.IsZero() || runner.at.Before(since) {
				since = runner.at
			}
		}
		if since.IsZero() {
			continue
		}
		for i := range pods.Items {
			pod := &pods.Items[i]
			if pod.Spec.NodeName == node && isAlive(pod) && podScheduledAt(pod).After(since) {
				gone.memory -= podMemory(pod)
				gone.cpuMilli -= allocationPodRequest(pod, corev1.ResourceCPU)
			}
		}
		free(node, max(gone.memory, 0), max(gone.cpuMilli, 0))
	}
	protected := sandboxProtectedRunners(pods.Items, pools)
	candidates := map[string][]sandboxCandidate{}
	for i := range pods.Items {
		pod := &pods.Items[i]
		node := pod.Spec.NodeName
		if _, ok := deficits[node]; !ok {
			continue
		}
		if _, remembered := retired[node][pod.UID]; remembered {
			continue
		}
		if !isAlive(pod) {
			if !pod.DeletionTimestamp.IsZero() && now.Sub(pod.DeletionTimestamp.Time) < preemptionSettle {
				free(node, podMemory(pod), allocationPodRequest(pod, corev1.ResourceCPU))
			}
			continue
		}
		if markedFor, marked := preemptionMark(pod, now); marked {
			if markedFor == preemptedForSandboxes {
				free(node, podMemory(pod), allocationPodRequest(pod, corev1.ResourceCPU))
			}
			continue
		}
		owner, ok := pools[pod.Labels["tuist.dev/runner-pool"]]
		if !ok || !isIdle(pod) || isStaleRunner(pod, owner) || !isWarmCapacity(pod, owner) || protected[pod.UID] {
			continue
		}
		since, ok := warmSince(pod)
		if !ok || now.Sub(since) < sandboxPreemptionGrace(pod, growthSince[node]) {
			continue
		}
		candidates[node] = append(candidates[node], sandboxCandidate{pod: pod, pool: owner.Name, since: since})
	}

	plan := planSandboxPreemption(deficits, freeing, candidates)
	if pool.Spec.OS == "darwin" {
		var allPods corev1.PodList
		var reader client.Reader = r.Client
		if r.APIReader != nil {
			reader = r.APIReader
		}
		if err := reader.List(ctx, &allPods); err != nil {
			return false, err
		}
		memory := map[string]int64{}
		for node, deficit := range deficits {
			if deficit.memory > 0 {
				memory[node] = deficit.memory
			}
		}
		plan = planNativeSandboxPreemption(nodes.Items, allPods.Items, memory, candidates, now)
		if r.reportsSandboxAllocations(pool, fleet) {
			logWaitingNativeReservations(logger, memory, candidates, plan)
		}
	}
	var mine []*corev1.Pod
	for _, c := range plan {
		if c.pool == pool.Name {
			mine = append(mine, c.pod)
		}
	}
	if len(mine) == 0 {
		return false, nil
	}

	stamp := now.UTC().Format(time.RFC3339)
	for _, pod := range mine {
		patch := client.MergeFrom(pod.DeepCopy())
		if pod.Annotations == nil {
			pod.Annotations = map[string]string{}
		}
		pod.Annotations[preemptedForAnnotation] = preemptedForSandboxes
		pod.Annotations[preemptedAtAnnotation] = stamp
		if err := r.Patch(ctx, pod, patch); err != nil && !apierrors.IsNotFound(err) {
			return false, fmt.Errorf("mark pod %s for a sandbox growth: %w", pod.Name, err)
		}
		r.rememberRetiredForSandboxes(pod, now)
		metrics.RecordSandboxRetirement(pool.Name)
	}

	current := pool.Spec.Replicas
	target := max(current-int32(len(mine)), 0) //nolint:gosec // A pool holds far fewer than 2^31 Pods.
	if err := r.applyReplicas(ctx, pool, target); err != nil {
		return false, fmt.Errorf("lower replicas for a sandbox growth: %w", err)
	}
	if err := r.Get(ctx, client.ObjectKeyFromObject(pool), pool); err != nil {
		return true, fmt.Errorf("get pool after sandbox preemption patch: %w", err)
	}
	ts := metav1.NewTime(now)
	pool.Status.LastScaleDownAt = &ts
	if err := r.Status().Update(ctx, pool); err != nil && !apierrors.IsConflict(err) && !apierrors.IsNotFound(err) {
		return true, fmt.Errorf("stamp lastScaleDownAt: %w", err)
	}

	logger.Info("retiring idle runners for a sandbox carve-out's growth",
		"from", current, "to", target, "pods", len(mine), "nodes", len(deficits))
	return true, nil
}

// logWaitingNativeReservations records which macOS hosts the planner sees a
// sandbox reservation waiting on, and why it retires nothing on a host. On
// 2026-12-02 a create on larch a03 waited two minutes for CI while both of
// the host's runners sat idle and warm, and no log said whether the planner
// saw the host waiting at all. Only the fleet's reporting pool logs it, so a
// waiting reservation is one line per tick, not one per pool.
func logWaitingNativeReservations(logger logr.Logger, waiting map[string]int64, candidates map[string][]sandboxCandidate, plan []sandboxCandidate) {
	planned := map[string]int{}
	for _, c := range plan {
		planned[c.pod.Spec.NodeName]++
	}
	nodes := make([]string, 0, len(waiting))
	for node := range waiting {
		nodes = append(nodes, node)
	}
	sort.Strings(nodes)
	var unplanned []string
	for _, node := range nodes {
		switch {
		case planned[node] > 0:
		case len(candidates[node]) == 0:
			unplanned = append(unplanned, node+"=no_idle_warm_runner")
		default:
			unplanned = append(unplanned, node+"=would_not_fit")
		}
	}
	logger.Info("macOS sandbox reservations waiting for CI", "nodes", nodes, "retiring", len(plan), "unplanned", unplanned)
}

// retiredRunner is a runner retired for a sandbox growth, remembered after
// it is gone: a retired Pod can leave the API before the kubelet has applied
// the growth it made room for, and without the memory the next tick would
// see the same growth waiting and retire another runner for it.
type retiredRunner struct {
	memory   int64
	cpuMilli int64
	at       time.Time
}

// retiredForSandboxes returns the runners retired for sandbox growths within
// preemptionSettle, by node, dropping older ones.
func (r *AutoscalerReconciler) retiredForSandboxes(now time.Time) map[string]map[types.UID]retiredRunner {
	r.sandboxMu.Lock()
	defer r.sandboxMu.Unlock()
	out := map[string]map[types.UID]retiredRunner{}
	for node, runners := range r.sandboxRetired {
		for uid, runner := range runners {
			if now.Sub(runner.at) >= preemptionSettle {
				delete(runners, uid)
				continue
			}
			if out[node] == nil {
				out[node] = map[types.UID]retiredRunner{}
			}
			out[node][uid] = runner
		}
		if len(runners) == 0 {
			delete(r.sandboxRetired, node)
		}
	}
	return out
}

func (r *AutoscalerReconciler) rememberRetiredForSandboxes(pod *corev1.Pod, now time.Time) {
	r.sandboxMu.Lock()
	defer r.sandboxMu.Unlock()
	if r.sandboxRetired == nil {
		r.sandboxRetired = map[string]map[types.UID]retiredRunner{}
	}
	if r.sandboxRetired[pod.Spec.NodeName] == nil {
		r.sandboxRetired[pod.Spec.NodeName] = map[types.UID]retiredRunner{}
	}
	r.sandboxRetired[pod.Spec.NodeName][pod.UID] = retiredRunner{memory: podMemory(pod), cpuMilli: allocationPodRequest(pod, corev1.ResourceCPU), at: now}
}

// sandboxPreemptionGrace is how long `pod` must have been warm before a
// growth episode on its node that began at `growthSince` can retire it.
func sandboxPreemptionGrace(pod *corev1.Pod, growthSince time.Time) time.Duration {
	if !growthSince.IsZero() && podScheduledAt(pod).After(growthSince) {
		return arrivalGrace
	}
	return preemptionGrace
}

// podScheduledAt is when the Pod was bound to its node, or its creation
// when the scheduler has not reported it.
func podScheduledAt(pod *corev1.Pod) time.Time {
	for _, condition := range pod.Status.Conditions {
		if condition.Type == corev1.PodScheduled && condition.Status == corev1.ConditionTrue {
			return condition.LastTransitionTime.Time
		}
	}
	return pod.CreationTimestamp.Time
}

// sandboxGrowthSince is when the node's current growth episode began: the
// time the reporter tainted it, kept in an annotation beside the taint. The
// PodResizePending condition cannot say it, because the kubelet resets its
// transition time whenever the deferral's message changes, which it does as
// Pods come and go.
func sandboxGrowthSince(node *corev1.Node) (time.Time, bool) {
	if !hasSandboxGrowthTaint(node) {
		return time.Time{}, false
	}
	since, err := time.Parse(time.RFC3339, node.Annotations[sandboxGrowthSinceAnnotation])
	return since, err == nil
}

// markSandboxGrowthNodes taints the nodes whose sandbox growth waits for
// room, and lifts the taint sandboxGrowthTaintLinger after the last one
// went through. Runner Pods do not tolerate it, so replacements for the
// runners retired for a growth prefer other nodes. Nodes are patched with
// an optimistic lock so a taint another writer added since the read is
// never dropped.
func (r *AutoscalerReconciler) markSandboxGrowthNodes(ctx context.Context, nodes []corev1.Node, daemons []sandboxDaemon, now time.Time) error {
	waiting := map[string]bool{}
	for _, d := range daemons {
		if d.deferred > 0 || d.deferredCPU > 0 {
			waiting[d.node] = true
		}
	}
	r.sandboxMu.Lock()
	if r.sandboxGrowthSeen == nil {
		r.sandboxGrowthSeen = map[string]time.Time{}
	}
	want := map[string]bool{}
	for i := range nodes {
		name := nodes[i].Name
		if waiting[name] {
			r.sandboxGrowthSeen[name] = now
		}
		if seen, ok := r.sandboxGrowthSeen[name]; ok {
			if now.Sub(seen) < sandboxGrowthTaintLinger {
				want[name] = true
			} else {
				delete(r.sandboxGrowthSeen, name)
			}
		}
	}
	r.sandboxMu.Unlock()

	var errs []error
	for i := range nodes {
		node := &nodes[i]
		if hasSandboxGrowthTaint(node) == want[node.Name] {
			continue
		}
		patched := node.DeepCopy()
		taints := make([]corev1.Taint, 0, len(patched.Spec.Taints)+1)
		for _, taint := range patched.Spec.Taints {
			if taint.Key != sandboxGrowthTaintKey {
				taints = append(taints, taint)
			}
		}
		if want[node.Name] {
			taints = append(taints, corev1.Taint{Key: sandboxGrowthTaintKey, Value: "true", Effect: corev1.TaintEffectPreferNoSchedule})
			if patched.Annotations == nil {
				patched.Annotations = map[string]string{}
			}
			patched.Annotations[sandboxGrowthSinceAnnotation] = now.UTC().Format(time.RFC3339)
		} else {
			delete(patched.Annotations, sandboxGrowthSinceAnnotation)
		}
		patched.Spec.Taints = taints
		if err := r.Patch(ctx, patched, optimisticPatch(node)); err != nil {
			errs = append(errs, fmt.Errorf("sandbox growth taint on %s: %w", node.Name, err))
			continue
		}
		log.FromContext(ctx).Info("sandbox growth taint", "node", node.Name, "tainted", want[node.Name])
	}
	return errors.Join(errs...)
}

func hasSandboxGrowthTaint(node *corev1.Node) bool {
	for _, taint := range node.Spec.Taints {
		if taint.Key == sandboxGrowthTaintKey {
			return true
		}
	}
	return false
}
