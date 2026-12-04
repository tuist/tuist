package controllers

import (
	"context"
	"maps"
	"testing"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

	"github.com/tuist/tuist/infra/runners-controller/internal/scaling"
)

func TestExecutionFloorOutranksRunnerWarmStockButNotQueuedJobs(t *testing.T) {
	const slot = int64(defaultExecutionSlotBytes)
	gib := int64(1 << 30)
	// Three workers at their chart floor of one slot (5 GiB carve-outs).
	var workers []executionWorker
	for _, node := range []string{"a", "b", "c"} {
		workers = append(workers, executionWorkersOf([]sandboxDaemon{{
			node: node, execution: true, memory: 5 * gib, floorBytes: 5 * gib, ceilingBytes: 17 * gib,
		}}, map[string]bool{node: false}, slot)...)
	}
	re, held := executionDemand(workers, 8, slot)
	if re.Load != 3 || re.Target != 8 || held != 3*slot {
		t.Fatalf("demand = %+v, held %d", re, held)
	}

	runner := scaling.PoolDemand{Name: "linux-4vcpu", PerPodCost: 8 * gib, MinWarmPoolFloor: 2, Floor: 2, Target: 2, HoursWithJobs: 300}
	// Room for the RE floor's five extra slots or the runners' two warm
	// Pods, not both: the floor wins.
	capacity := held + 5*slot + 8*gib
	got := scaling.AllocateCompute([]scaling.PoolDemand{runner, re}, capacity, nil)
	if want := map[string]int32{"linux-4vcpu": 1, executionPoolName: 8}; !maps.Equal(got, want) {
		t.Fatalf("warm contention: got %v, want %v", got, want)
	}

	// Two queued jobs are real load: the floor gives way, held slots stay.
	runner.Load, runner.Active, runner.InUse = 2, true, true
	got = scaling.AllocateCompute([]scaling.PoolDemand{runner, re}, held+16*gib, nil)
	if want := map[string]int32{"linux-4vcpu": 2, executionPoolName: 3}; !maps.Equal(got, want) {
		t.Fatalf("queued jobs: got %v, want %v", got, want)
	}
}

func TestExecutionWarmSlotsPacksTheFloorAndSkipsReservedHosts(t *testing.T) {
	gib := int64(1 << 30)
	// Chart floor of no slots (1 GiB, the daemon's) and a ceiling of four.
	daemons := []sandboxDaemon{
		{node: "a", execution: true, memory: 1 * gib, floorBytes: 1 * gib, ceilingBytes: 17 * gib},
		{node: "b", execution: true, memory: 9 * gib, floorBytes: 1 * gib, ceilingBytes: 17 * gib},
		{node: "c", execution: true, memory: 1 * gib, floorBytes: 1 * gib, ceilingBytes: 17 * gib},
		{node: "d", execution: true, memory: 17 * gib, floorBytes: 1 * gib, ceilingBytes: 17 * gib},
		{node: "e", memory: 30 * gib}, // the agent daemon is not a worker
	}
	// d holds the most but its host is reserved for a runner.
	workers := executionWorkersOf(daemons, map[string]bool{"a": false, "b": false, "c": false, "d": true, "e": false}, defaultExecutionSlotBytes)
	// Six slots fill b, which holds a build's VMs, to its ceiling, then a;
	// c keeps no warm slot and so no CPU, and neither does reserved d.
	got := executionWarmSlots(workers, 6)
	want := map[string]int32{"a.remote-execution": 2, "b.remote-execution": 4, "c.remote-execution": 0, "d.remote-execution": 0}
	if !maps.Equal(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
	// Only the floor is placed: b holding two slots above a floor of one
	// keeps one, so it shrinks back once its VMs are gone.
	if got := executionWarmSlots(workers, 1); !maps.Equal(got, map[string]int32{"a.remote-execution": 0, "b.remote-execution": 1, "c.remote-execution": 0, "d.remote-execution": 0}) {
		t.Fatalf("small floor: got %v", got)
	}

	// Chart floors are kept on unreserved hosts even above the fleet floor.
	floored := executionWorkersOf([]sandboxDaemon{
		{node: "a", execution: true, memory: 5 * gib, floorBytes: 5 * gib, ceilingBytes: 17 * gib},
		{node: "b", execution: true, memory: 5 * gib, floorBytes: 5 * gib, ceilingBytes: 17 * gib},
	}, map[string]bool{"a": false, "b": true}, defaultExecutionSlotBytes)
	if got := executionWarmSlots(floored, 0); !maps.Equal(got, map[string]int32{"a.remote-execution": 1, "b.remote-execution": 0}) {
		t.Fatalf("chart floors: got %v", got)
	}
	// b, which holds the most, is kept whole for a protected floor: the
	// floor fills a first and reaches b only once a is full.
	avoided := executionWorkersOf(daemons[:3], map[string]bool{"a": false, "b": false, "c": false}, defaultExecutionSlotBytes)
	for i := range avoided {
		avoided[i].avoided = avoided[i].daemon.node == "b"
	}
	if got := executionWarmSlots(avoided, 3); !maps.Equal(got, map[string]int32{"a.remote-execution": 3, "b.remote-execution": 0, "c.remote-execution": 0}) {
		t.Fatalf("avoided host before others are full: got %v", got)
	}
	if got := executionWarmSlots(avoided, 9); !maps.Equal(got, map[string]int32{"a.remote-execution": 4, "b.remote-execution": 1, "c.remote-execution": 4}) {
		t.Fatalf("avoided host after others are full: got %v", got)
	}
}

// A worker with a vmm container keeps its carve-out bounds in its ConfigMap,
// not its environment.
func TestExecutionWorkerBoundsComeFromItsConfigMap(t *testing.T) {
	gib := int64(1 << 30)
	node := linuxNodeWithResources("node-a", "runners-linux", 32, 64*1024)
	worker := sandboxDaemonPod("worker", node.Name, 1, 1, false)
	worker.Labels = map[string]string{executionDaemonLabel: "true"}
	worker.Spec.Volumes = append(worker.Spec.Volumes, corev1.Volume{Name: "config", VolumeSource: corev1.VolumeSource{
		ConfigMap: &corev1.ConfigMapVolumeSource{LocalObjectReference: corev1.LocalObjectReference{Name: "remote-execution-workers-config"}},
	}})
	config := &corev1.ConfigMap{
		ObjectMeta: metav1.ObjectMeta{Name: "remote-execution-workers-config", Namespace: worker.Namespace},
		Data:       map[string]string{"config.env": "EXECUTION_SLOTS=6\nMEMORY_CEILING_GIB=25\nMEMORY_FLOOR_GIB=1\n"},
	}
	_, c := sandboxFixture(t, node, worker, config)
	daemons, err := listSandboxDaemons(context.Background(), c, worker.Namespace)
	if err != nil {
		t.Fatal(err)
	}
	if len(daemons) != 1 || daemons[0].floorBytes != 1*gib || daemons[0].ceilingBytes != 25*gib {
		t.Fatalf("daemons = %+v, want floor 1 GiB and ceiling 25 GiB", daemons)
	}
	if w := executionWorkersOf(daemons, map[string]bool{node.Name: false}, defaultExecutionSlotBytes); w[0].ceilSlots != 6 {
		t.Fatalf("ceiling = %d slots, want 6", w[0].ceilSlots)
	}
}

func TestExecutionFloorTakesTheLearnedFloorUpToTheCap(t *testing.T) {
	r := &AutoscalerReconciler{ExecutionFloorSlots: 10, ExecutionMaxLearnedFloorSlots: 60}
	for _, c := range []struct {
		name    string
		learned int32
		want    int32
	}{
		{"no build in the last 30 minutes, or an older server", 0, 10},
		{"learned below the fixed floor", 4, 10},
		{"learned above the fixed floor", 44, 44},
		{"learned above the cap", 157, 60},
	} {
		if got := r.executionFloor(scaling.Signals{RemoteExecutionFloorSlots: c.learned}); got != c.want {
			t.Errorf("%s: got %d, want %d", c.name, got, c.want)
		}
	}
	// Without a cap the learned floor is ignored.
	r.ExecutionMaxLearnedFloorSlots = 0
	if got := r.executionFloor(scaling.Signals{RemoteExecutionFloorSlots: 44}); got != 10 {
		t.Errorf("no cap: got %d, want 10", got)
	}
}
