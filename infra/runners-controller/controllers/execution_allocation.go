package controllers

import (
	"context"
	"fmt"
	"math"
	"sort"
	"strconv"
	"strings"
	"sync"

	corev1 "k8s.io/api/core/v1"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/log"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/internal/scaling"
)

// Remote execution workers (infra/helm/remote-execution) on shared Linux
// hosts are one more pool of the compute allocator, beside the runner
// pools: `executionPoolName`, counted in VM slots. Its load is the slots its
// workers' carve-outs already hold, so held memory stays in tier 1 and is
// never handed to runners. Its floor is a fleet-wide count of slots,
// `ExecutionFloorSlots`, funded in the warm tier like a pool's
// `minWarmPoolFloor` and ahead of the runner pools' warm stock, because
// remote actions serve CI jobs that already hold runners. Like every warm
// tier it yields to runner pools' real load: queued jobs still outrank it.
//
// While accounts run builds, the server learns a larger floor from their
// first waves (`Signals.RemoteExecutionFloorSlots`, see
// Tuist.RemoteExecution.LearnedFloor), which `executionFloor` takes, capped
// at `ExecutionMaxLearnedFloorSlots`, when it is above the fixed one. A
// build's first actions then find their slots warm instead of waiting for
// carve-outs to grow out of runner memory.
//
// The floor is packed onto as few workers as it fits as per-node warm
// targets (`SandboxAllocation.WarmBytes` and `WarmCPUMilli`), which the
// server grows carve-outs and their CPU requests to and never shrinks them
// below while the grant is fresh. Packing, not spreading, is what keeps the
// floor fleet-wide: the CPU a warm slot reserves is out of exclusive-CPU
// runners, and spread one slot per host it took 2 CPUs off every host, so
// none had the 15 whole cores a 16 vCPU runner needs. A host reserved for a
// runner holds no warm slots.
const (
	executionPoolName = "remote-execution"
	// The worker daemon's own reservation beside its slots (the chart's
	// 512 MiB), which the allocator never hands out as slots.
	executionDaemonReserveBytes = 512 << 20
	defaultExecutionSlotBytes   = 4160 << 20
	// The CPU a warm slot keeps reserved: the two vCPUs of the chart's
	// slot (infra/helm/remote-execution, "vmResources").
	executionSlotCPUMilli = 2000
)

// executionWorker is one remote execution worker on a fleet node.
type executionWorker struct {
	daemon     sandboxDaemon
	floorSlots int32
	ceilSlots  int32
	heldSlots  int32
	// reserved marks a worker on a host reserved for a runner, which
	// holds no warm slots.
	reserved bool
	// avoided marks a worker on a host kept whole for a protected warm
	// floor (sandboxAvoidForAnnotation): it keeps its chart floor, and the
	// rest of the pool's floor goes there only once other workers are full.
	avoided bool
}

func (r *AutoscalerReconciler) executionSlotBytes() int64 {
	if r.ExecutionSlotBytes > 0 {
		return r.ExecutionSlotBytes
	}
	return defaultExecutionSlotBytes
}

// executionFloor is the remote execution pool's floor in slots: the fixed
// floor, or the learned one, capped, when it is larger.
func (r *AutoscalerReconciler) executionFloor(signals scaling.Signals) int32 {
	return max(r.ExecutionFloorSlots, min(signals.RemoteExecutionFloorSlots, r.ExecutionMaxLearnedFloorSlots))
}

// executionWorkers lists the remote execution workers on the fleet's
// schedulable nodes, ordered by held slots then node name.
func (r *AutoscalerReconciler) executionWorkers(ctx context.Context, pool *tuistv1.RunnerPool) ([]executionWorker, error) {
	var reader client.Reader = r.Client
	if r.APIReader != nil {
		reader = r.APIReader
	}
	var nodes corev1.NodeList
	if err := reader.List(ctx, &nodes, client.MatchingLabels{fleetNodePoolLabel: pool.Spec.FleetSelector}); err != nil {
		return nil, fmt.Errorf("list fleet nodes: %w", err)
	}
	included := map[string]bool{}
	avoided := map[string]bool{}
	for i := range nodes.Items {
		// The private network gates runners, not execution workers.
		if reason := nodeFilterReason(&nodes.Items[i]); reason == "" || reason == nodeFilteredPrivateNetwork {
			included[nodes.Items[i].Name] = isReserved(&nodes.Items[i])
			avoided[nodes.Items[i].Name] = nodes.Items[i].Annotations[sandboxAvoidForAnnotation] != ""
		}
	}
	daemons, err := r.sandboxDaemons(ctx)
	if err != nil {
		return nil, err
	}
	workers := executionWorkersOf(daemons, included, r.executionSlotBytes())
	for i := range workers {
		workers[i].avoided = avoided[workers[i].daemon.node]
	}
	return workers, nil
}

// executionWorkersOf takes the fleet's included nodes, each mapped to
// whether it is reserved for a runner.
func executionWorkersOf(daemons []sandboxDaemon, nodes map[string]bool, slot int64) []executionWorker {
	var workers []executionWorker
	for _, d := range daemons {
		reserved, ok := nodes[d.node]
		if !d.execution || !ok {
			continue
		}
		slots := func(bytes int64) int32 { return int32(max(bytes-executionDaemonReserveBytes, 0) / slot) }
		w := executionWorker{daemon: d, floorSlots: slots(d.floorBytes), ceilSlots: slots(d.ceilingBytes), heldSlots: slots(d.memory), reserved: reserved}
		w.ceilSlots = max(w.ceilSlots, w.heldSlots)
		workers = append(workers, w)
	}
	sort.Slice(workers, func(a, b int) bool {
		if workers[a].heldSlots != workers[b].heldSlots {
			return workers[a].heldSlots > workers[b].heldSlots
		}
		return workers[a].daemon.node < workers[b].daemon.node
	})
	return workers
}

// executionDemand is the remote execution pool's input to the compute
// allocator and the memory to give back to the budget, which already left
// the workers' carve-outs out (fleetAllocatableResource): only whole slots
// return, the daemon reserve stays out.
func executionDemand(workers []executionWorker, floor int32, slot int64) (scaling.PoolDemand, int64) {
	var held, ceiling int32
	for _, w := range workers {
		held += w.heldSlots
		ceiling += w.ceilSlots
	}
	target := min(max(held, floor), max(ceiling, held))
	return scaling.PoolDemand{
		Name:             executionPoolName,
		PerPodCost:       slot,
		Load:             held,
		Floor:            min(floor, target),
		MinWarmPoolFloor: min(floor, target),
		Target:           target,
		// Funded first among warm stock: remote actions serve CI jobs
		// that already hold runners.
		ColdJobs:      math.MaxInt32,
		HoursWithJobs: math.MaxInt32,
	}, int64(held) * slot
}

// executionWarmSlots packs the remote execution pool's floor onto its
// workers: each keeps its chart floor, then the rest fills them up to their
// ceilings one at a time, the workers holding the most first, so the floor
// lands where a build's VMs already are and leaves the other hosts' CPU to
// runners, and a host kept whole for a protected floor only after the
// others are full. A worker on a reserved host gets nothing, not even its chart
// floor, so its CPU request can shrink for the runner. Only the floor is
// placed, never the load above it, so a carve-out grown for a build still
// shrinks back once its VMs are gone.
func executionWarmSlots(workers []executionWorker, warm int32) map[string]int32 {
	out := make(map[string]int32, len(workers))
	for _, w := range workers {
		if w.reserved {
			out[w.daemon.grantNode()] = 0
			continue
		}
		out[w.daemon.grantNode()] = w.floorSlots
		warm -= w.floorSlots
	}
	// Hosts kept whole for a protected floor fill last.
	for _, avoided := range []bool{false, true} {
		for _, w := range workers {
			if warm <= 0 {
				break
			}
			if name := w.daemon.grantNode(); w.avoided == avoided && !w.reserved && out[name] < w.ceilSlots {
				add := min(warm, w.ceilSlots-out[name])
				out[name] += add
				warm -= add
			}
		}
	}
	return out
}

// configGiB reads a GiB count from the sandboxd container's environment,
// else from its configuration file (config, from daemonConfig): a worker
// with a vmm container keeps MEMORY_FLOOR_GIB and MEMORY_CEILING_GIB in
// its ConfigMap, not its environment, and read as 0 its ceiling stopped
// the floor from growing any worker past what it already held.
func configGiB(pod *corev1.Pod, config map[string]string, name string) int64 {
	return configInt(pod, config, name) << 30
}

// configInt is configGiB's lookup without the unit: a positive integer, else 0.
func configInt(pod *corev1.Pod, config map[string]string, name string) int64 {
	value, found := config[name]
	for _, c := range pod.Spec.Containers {
		if c.Name != sandboxdContainer {
			continue
		}
		for _, env := range c.Env {
			if env.Name == name {
				value, found = env.Value, true
			}
		}
	}
	if n, err := strconv.ParseInt(value, 10, 64); found && err == nil && n > 0 {
		return n
	}
	return 0
}

// daemonConfigReadFailed holds the ConfigMaps whose failed read was logged.
// Without its floors a reservation counts a daemon at its current size; on
// 2026-12-04 a missing RBAC grant did that silently and ruled out 12 to 14
// of the 15 Linux hosts.
var daemonConfigReadFailed sync.Map

// daemonConfig is the KEY=value configuration file (SANDBOXD_CONFIG) of a
// worker with a vmm container, read from the ConfigMap its config volume
// mounts and cached per ConfigMap for one listing. A worker without one, or
// a read that fails, gives nil, and its bounds read as 0 as before. A failed
// read is logged once per ConfigMap.
func daemonConfig(ctx context.Context, reader client.Reader, pod *corev1.Pod, cache map[string]map[string]string) map[string]string {
	for _, volume := range pod.Spec.Volumes {
		if volume.ConfigMap == nil || volume.Name != "config" {
			continue
		}
		name := volume.ConfigMap.Name
		if config, ok := cache[name]; ok {
			return config
		}
		var cm corev1.ConfigMap
		var config map[string]string
		if err := reader.Get(ctx, client.ObjectKey{Namespace: pod.Namespace, Name: name}, &cm); err == nil {
			config = map[string]string{}
			for _, line := range strings.Split(cm.Data["config.env"], "\n") {
				if key, value, ok := strings.Cut(strings.TrimSpace(line), "="); ok && key != "" && !strings.HasPrefix(key, "#") {
					config[key] = value
				}
			}
		} else if _, logged := daemonConfigReadFailed.LoadOrStore(pod.Namespace+"/"+name, true); !logged {
			log.FromContext(ctx).Error(err, "read sandbox daemon config; its floor counts as the daemon's current size", "configMap", pod.Namespace+"/"+name)
		}
		cache[name] = config
		return config
	}
	return nil
}
