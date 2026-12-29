package controllers

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"

	"github.com/go-logr/logr"
	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/internal/podtemplate"
	"github.com/tuist/tuist/infra/runners-controller/internal/scaling"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"sigs.k8s.io/controller-runtime/pkg/client"
)

func sandboxAllocationClient(t *testing.T) *scaling.Client {
	t.Helper()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.URL.Path == "/" && req.Header.Get("Authorization") == "Bearer test-token" {
			// The pool's demand: a reservation is for a queued job.
			_ = json.NewEncoder(w).Encode(scaling.Signals{Queued: 1})
			return
		}
		if req.URL.Path != "/api/internal/sandboxes/allocation" || req.Header.Get("Authorization") != "Bearer test-token" {
			t.Error("wrong allocation path or authentication")
		}
		w.WriteHeader(http.StatusNoContent)
	}))
	t.Cleanup(server.Close)
	path := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(path, []byte("test-token"), 0600); err != nil {
		t.Fatal(err)
	}
	c := scaling.NewClient(server.URL)
	c.TokenPath = path
	return c
}

func TestSandboxAllocationAccountsForBusyWarmAndOtherPods(t *testing.T) {
	node := linuxNodeWithResources("node-a", "runners-linux", 32, 64*1024)
	pool := linuxFleetPool("small", 1, 8192, 1, 10)
	fleet := &fleetAllocation{members: map[string]fleetMember{pool.Name: {pool: pool}}}
	warm := idleLinuxRunner("warm", pool.Name, node.Name, 8, time.Hour)
	busy := busyLinuxRunner("busy", pool.Name, node.Name, 16)
	other := idleLinuxRunner("other", "unknown", node.Name, 4, time.Hour)
	other.Spec.Overhead = corev1.ResourceList{corev1.ResourceMemory: resource.MustParse("1Gi")}
	daemon := sandboxDaemonPod("daemon", node.Name, 12, 12, false)
	pods := []corev1.Pod{*warm, *busy, *other, *daemon}
	allocation := planSandboxAllocation(node, sandboxDaemon{name: daemon.Name, node: node.Name, memory: 12 * gib}, pods, fleet)
	if allocation.Reclaim || allocation.FreeBytes != 23*gib || allocation.MemoryBytes != 43*gib {
		t.Fatalf("unexpected allocation: %+v", allocation)
	}
	// A second host's capacity is independent, even with the same ceiling.
	otherNode := linuxNodeWithResources("node-b", "runners-linux", 32, 32*1024)
	allocation = planSandboxAllocation(otherNode, sandboxDaemon{name: "daemon-b", node: otherNode.Name, memory: gib}, []corev1.Pod{*sandboxDaemonPod("daemon-b", otherNode.Name, 1, 1, false)}, fleet)
	if allocation.FreeBytes != 31*gib || allocation.MemoryBytes != 32*gib {
		t.Fatalf("unexpected second host: %+v", allocation)
	}
}

func TestSandboxAllocationReportsUnrequestedCPU(t *testing.T) {
	node := linuxNodeWithResources("node-a", "runners-linux", 32, 64*1024)
	pool := linuxFleetPool("small", 1, 8192, 1, 10)
	fleet := &fleetAllocation{members: map[string]fleetMember{pool.Name: {pool: pool}}}
	cpu := func(milli int64) corev1.ResourceList {
		return corev1.ResourceList{corev1.ResourceCPU: *resource.NewMilliQuantity(milli, resource.DecimalSI)}
	}
	// An exclusive-CPU runner budgets at the Pod level, plus its RuntimeClass overhead.
	exclusive := busyLinuxRunner("exclusive", pool.Name, node.Name, 16)
	exclusive.Spec.Resources = &corev1.ResourceRequirements{Requests: cpu(8000)}
	exclusive.Spec.Overhead = cpu(250)
	shared := idleLinuxRunner("shared", pool.Name, node.Name, 2, time.Hour)
	shared.Spec.Containers[0].Resources.Requests[corev1.ResourceCPU] = resource.MustParse("1")
	// The daemon asked to shrink to 500m; until the kubelet applies it,
	// it still holds the 3 cores it had.
	daemon := sandboxDaemonPod("daemon", node.Name, 1, 1, false)
	daemon.Spec.Containers[0].Resources.Requests[corev1.ResourceCPU] = resource.MustParse("500m")
	daemon.Status.ContainerStatuses[0].AllocatedResources[corev1.ResourceCPU] = resource.MustParse("3")
	finished := busyLinuxRunner("finished", pool.Name, node.Name, 4)
	finished.Spec.Containers[0].Resources.Requests[corev1.ResourceCPU] = resource.MustParse("4")
	finished.Status.Phase = corev1.PodSucceeded
	pods := []corev1.Pod{*exclusive, *shared, *daemon, *finished}
	allocation := planSandboxAllocation(node, sandboxDaemon{name: daemon.Name, node: node.Name, memory: gib}, pods, fleet)
	if allocation.CPUFreeMilli != 32000-8250-1000-3000 {
		t.Fatalf("cpu free = %d, want %d", allocation.CPUFreeMilli, 32000-8250-1000-3000)
	}
	// Only the idle warm runner's CPU can be reclaimed.
	if allocation.CPUReclaimableMilli != 1000 {
		t.Fatalf("cpu reclaimable = %d, want the idle runner's 1000m", allocation.CPUReclaimableMilli)
	}

	// A runner retired for the growth keeps counting until it is gone, so
	// the server does not lower the growth and let a replacement take it.
	leaving := idleLinuxRunner("leaving", pool.Name, node.Name, 2, time.Hour)
	leaving.Spec.Containers[0].Resources.Requests[corev1.ResourceCPU] = resource.MustParse("2")
	leaving.DeletionTimestamp = &metav1.Time{Time: preemptionNow}
	leaving.Finalizers = []string{"test"}
	withLeaving := planSandboxAllocation(node, sandboxDaemon{name: daemon.Name, node: node.Name, memory: gib}, []corev1.Pod{*exclusive, *shared, *daemon, *finished, *leaving}, fleet)
	if withLeaving.CPUReclaimableMilli != 3000 || withLeaving.CPUFreeMilli != allocation.CPUFreeMilli-2000 {
		t.Fatalf("with a leaving runner: free %d, reclaimable %d; want %d and 3000", withLeaving.CPUFreeMilli, withLeaving.CPUReclaimableMilli, allocation.CPUFreeMilli-2000)
	}

	// A growth the kubelet deferred counts at what it allocated, so the
	// server can lower a request that stopped fitting.
	daemon.Spec.Containers[0].Resources.Requests[corev1.ResourceCPU] = resource.MustParse("12")
	pods = []corev1.Pod{*exclusive, *shared, *daemon, *finished}
	allocation = planSandboxAllocation(node, sandboxDaemon{name: daemon.Name, node: node.Name, memory: gib}, pods, fleet)
	if allocation.CPUFreeMilli != 32000-8250-1000-3000 {
		t.Fatalf("cpu free with a deferred growth = %d, want %d", allocation.CPUFreeMilli, 32000-8250-1000-3000)
	}
	if got := allocationPodRequest(exclusive, corev1.ResourceMemory); got != 16*gib {
		t.Fatalf("memory of a CPU-only Pod budget = %d, want the containers' 16 GiB", got)
	}
}

// A pool that protects its floor from sandboxes keeps exactly its
// minWarmPoolFloor idle runners out of the grant: the longest-standing ones,
// while warm runners above the floor and other pools' runners stay
// reclaimable. A 16 vCPU runner that holds a whole host keeps it whole.
func TestSandboxAllocationWithholdsProtectedFloor(t *testing.T) {
	node := linuxNodeWithResources("node-a", "runners-linux", 32, 128*1024)
	big := linuxFleetPool("big", 2, 32768, 1, 10)
	big.Spec.Autoscaling.ProtectFloorFromSandboxes = true
	small := linuxFleetPool("small", 1, 8192, 1, 10)
	fleet := &fleetAllocation{members: map[string]fleetMember{big.Name: {pool: big}, small.Name: {pool: small}}}
	cpu := func(r *corev1.Pod, cores string) *corev1.Pod {
		r.Spec.Containers[0].Resources.Requests[corev1.ResourceCPU] = resource.MustParse(cores)
		return r
	}
	older := cpu(idleLinuxRunner("big-older", big.Name, node.Name, 32, time.Hour), "8")
	older.CreationTimestamp = metav1.NewTime(preemptionNow.Add(-2 * time.Hour))
	newer := cpu(idleLinuxRunner("big-newer", big.Name, node.Name, 16, time.Hour), "4")
	newer.CreationTimestamp = metav1.NewTime(preemptionNow.Add(-time.Hour))
	other := cpu(idleLinuxRunner("small-warm", small.Name, node.Name, 8, time.Hour), "2")
	older.UID, newer.UID, other.UID = "older", "newer", "other"
	daemon := sandboxDaemonPod("daemon", node.Name, 1, 1, false)
	pods := []corev1.Pod{*newer, *older, *other, *daemon}

	allocation := planSandboxAllocation(node, sandboxDaemon{name: daemon.Name, node: node.Name, memory: gib}, pods, fleet)
	if allocation.CPUReclaimableMilli != 6000 {
		t.Fatalf("cpu reclaimable = %d, want 6000m: the newer big runner and the small one, not the protected older one", allocation.CPUReclaimableMilli)
	}
	// 128 GiB less 57 GiB of runners and daemon, plus the daemon's own 1 GiB
	// and the 24 GiB the two reclaimable runners hold.
	if want := int64(128-57+1+24) * gib; allocation.MemoryBytes != want {
		t.Fatalf("memory = %d GiB, want %d GiB", allocation.MemoryBytes/gib, want/gib)
	}

	big.Spec.Autoscaling.ProtectFloorFromSandboxes = false
	allocation = planSandboxAllocation(node, sandboxDaemon{name: daemon.Name, node: node.Name, memory: gib}, pods, fleet)
	if allocation.CPUReclaimableMilli != 14000 {
		t.Fatalf("without protection every idle runner is reclaimable, got %dm", allocation.CPUReclaimableMilli)
	}
}

func TestSandboxAllocationAllowsQueuedCIButProtectsReservations(t *testing.T) {
	node := linuxNodeWithResources("node-a", "runners-linux", 32, 64*1024)
	daemon := sandboxDaemon{name: "daemon", node: node.Name, memory: gib}
	pool := linuxFleetPool("small", 1, 8192, 1, 10)
	fleet := &fleetAllocation{members: map[string]fleetMember{pool.Name: {pool: pool, queued: 1}}}
	pods := []corev1.Pod{*sandboxDaemonPod("daemon", node.Name, 1, 1, false), *busyLinuxRunner("busy", pool.Name, node.Name, 16)}
	allocation := planSandboxAllocation(node, daemon, pods, fleet)
	if allocation.Reclaim || allocation.FreeBytes != 47*gib || allocation.MemoryBytes != 48*gib {
		t.Fatalf("queued CI must not revoke free capacity or reclaim a busy runner: %+v", allocation)
	}
	node.Spec.Taints = []corev1.Taint{{Key: "tuist.dev/reserved-for", Value: "ci", Effect: corev1.TaintEffectNoSchedule}}
	allocation = planSandboxAllocation(node, daemon, pods, fleet)
	if !allocation.Reclaim || allocation.MemoryBytes != 0 {
		t.Fatalf("reservation must revoke admission: %+v", allocation)
	}
	node.Spec.Taints = nil
	allocation = planSandboxAllocation(node, daemon, pods, nil)
	if !allocation.Reclaim || allocation.MemoryBytes != 0 {
		t.Fatalf("unknown fleet must fail closed: %+v", allocation)
	}
}

func TestAllocationDoesNotSpendPendingPodShrink(t *testing.T) {
	pod := idleLinuxRunner("shrinking", "ci", "node", 4, time.Hour)
	pod.Status.ContainerStatuses = []corev1.ContainerStatus{{Name: pod.Spec.Containers[0].Name, AllocatedResources: corev1.ResourceList{corev1.ResourceMemory: resource.MustParse("8Gi")}, Resources: &corev1.ResourceRequirements{Requests: corev1.ResourceList{corev1.ResourceMemory: resource.MustParse("12Gi")}}}}
	if got := allocationPodMemory(pod); got != 12*gib {
		t.Fatalf("got %d, want applied 12 GiB", got)
	}
	if pod.Spec.Containers[0].Resources.Requests.Memory().Value() != 4*gib {
		t.Fatal("mutated original Pod")
	}
}

func TestSandboxPreemptionStopsWhenFleetUnknown(t *testing.T) {
	pool := linuxFleetPool("small", 1, 8192, 1, 10)
	r, _ := sandboxFixture(t, pool)
	for _, fleet := range []*fleetAllocation{nil} {
		changed, err := r.preemptForSandboxGrowth(context.Background(), pool, fleet, time.Now(), logr.Discard())
		if err != nil || changed {
			t.Fatalf("preempted without CI funding: changed=%v err=%v", changed, err)
		}
	}
}

func TestReservationRevokesBeforeTaintAndFailsClosed(t *testing.T) {
	for _, status := range []int{http.StatusNoContent, http.StatusServiceUnavailable} {
		t.Run(http.StatusText(status), func(t *testing.T) {
			node := linuxNodeWithResources("node-a", "runners-linux", 32, 64*1024)
			_, c := sandboxFixture(t, node, sandboxDaemonPod("daemon", node.Name, 12, 12, false))
			var called atomic.Bool
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
				called.Store(true)
				current := &corev1.Node{}
				if err := c.Get(req.Context(), client.ObjectKey{Name: node.Name}, current); err != nil {
					t.Error(err)
				}
				if isReserved(current) {
					t.Error("taint was written before revocation")
				}
				var grant scaling.SandboxAllocation
				if err := json.NewDecoder(req.Body).Decode(&grant); err != nil {
					t.Error(err)
				}
				if !grant.Reclaim || grant.MemoryBytes != 0 || grant.Pod != "daemon" {
					t.Errorf("not a revocation: %+v", grant)
				}
				w.WriteHeader(status)
			}))
			defer server.Close()
			signals := sandboxAllocationClient(t)
			signals.BaseURL = server.URL
			r := &RunnerPoolReconciler{Client: c, APIReader: c, SandboxesNamespace: "tuist-sandboxes", SignalsClient: signals}
			err := r.reserveNode(context.Background(), node, "ci", time.Now(), false)
			if !called.Load() || (err == nil) != (status == http.StatusNoContent) {
				t.Fatalf("called=%v err=%v", called.Load(), err)
			}
			current := &corev1.Node{}
			if err := c.Get(context.Background(), client.ObjectKey{Name: node.Name}, current); err != nil {
				t.Fatal(err)
			}
			if isReserved(current) != (status == http.StatusNoContent) {
				t.Fatal("failed revocation must not reserve a node")
			}
		})
	}
}

// A remote execution worker shares the node with the agent daemon, connects
// to the server under its own name and is revoked like it.
func TestReservationRevokesARemoteExecutionWorkerUnderItsOwnName(t *testing.T) {
	node := linuxNodeWithResources("node-a", "runners-linux", 32, 64*1024)
	worker := sandboxDaemonPod("worker", node.Name, 9, 9, false)
	worker.Labels = map[string]string{executionDaemonLabel: "true"}
	_, c := sandboxFixture(t, node, sandboxDaemonPod("daemon", node.Name, 1, 1, false), worker)
	revoked := map[string]string{}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		var grant scaling.SandboxAllocation
		if err := json.NewDecoder(req.Body).Decode(&grant); err != nil {
			t.Error(err)
		}
		if !grant.Reclaim {
			t.Errorf("not a revocation: %+v", grant)
		}
		revoked[grant.Node] = grant.Pod
		w.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()
	signals := sandboxAllocationClient(t)
	signals.BaseURL = server.URL
	r := &RunnerPoolReconciler{Client: c, APIReader: c, SandboxesNamespace: "tuist-sandboxes", SignalsClient: signals}
	if err := r.reserveNode(context.Background(), node, "ci", time.Now(), false); err != nil {
		t.Fatal(err)
	}
	if len(revoked) != 2 || revoked["node-a"] != "daemon" || revoked["node-a.remote-execution"] != "worker" {
		t.Fatalf("revoked = %v, want the agent daemon as node-a and the worker as node-a.remote-execution", revoked)
	}
	daemons, err := listSandboxDaemons(context.Background(), c, "tuist-sandboxes")
	if err != nil {
		t.Fatal(err)
	}
	// Both carve-outs come off the node's runner seats.
	if available := nodeWithoutSandboxes(node, daemons).Status.Allocatable.Memory().Value(); available != 54*gib {
		t.Fatalf("available = %d GiB, want 54", available/gib)
	}
}

func TestSandboxGrowthRetiresOnlyIdleRunnersEvenWithQueuedCI(t *testing.T) {
	pool := linuxFleetPool("small", 2, 8192, 0, 10)
	r, c := sandboxFixture(t, pool, linuxNode("node-a", 64),
		sandboxDaemonPod("daemon", "node-a", 16, 8, true),
		busyLinuxRunner("busy", pool.Name, "node-a", 8),
		idleLinuxRunner("idle", pool.Name, "node-a", 8, time.Hour))
	fleet := &fleetAllocation{members: map[string]fleetMember{pool.Name: {pool: pool, queued: 1}}}
	changed, err := r.preemptForSandboxGrowth(context.Background(), pool, fleet, time.Now(), logr.Discard())
	if err != nil || !changed {
		t.Fatalf("queued CI blocked sandbox growth: changed=%v err=%v", changed, err)
	}
	marked := markedPods(t, c, pool.Name)
	if len(marked) != 1 || marked[0] != "idle=sandboxes" {
		t.Fatalf("unexpected victims: %v", marked)
	}
}

// Each grant on a host running both carve-outs says what it counted the
// other at, so the server can take the other's later growth off it; a host
// with only the agent daemon sends none.
func TestSandboxAllocationsCountTheHostsOtherCarveOut(t *testing.T) {
	pool := linuxFleetPool("small", 1, 8192, 1, 10)
	shared := linuxNodeWithResources("node-a", "runners-linux", 32, 64*1024)
	alone := linuxNodeWithResources("node-b", "runners-linux", 32, 64*1024)
	worker := sandboxDaemonPod("worker", shared.Name, 9, 9, false)
	worker.Labels = map[string]string{executionDaemonLabel: "true"}
	r, _ := sandboxFixture(t, pool, shared, alone, sandboxDaemonPod("daemon", shared.Name, 3, 2, false), worker, sandboxDaemonPod("daemon-b", alone.Name, 1, 1, false))
	grants := map[string]scaling.SandboxAllocation{}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		var grant scaling.SandboxAllocation
		if err := json.NewDecoder(req.Body).Decode(&grant); err != nil {
			t.Error(err)
		}
		grants[grant.Node] = grant
		w.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()
	r.SignalsClient = sandboxAllocationClient(t)
	r.SignalsClient.BaseURL = server.URL
	r.SandboxesNamespace = "tuist-sandboxes"
	fleet := &fleetAllocation{members: map[string]fleetMember{pool.Name: {pool: pool}}}
	if err := r.publishSandboxAllocations(context.Background(), pool, fleet); err != nil {
		t.Fatal(err)
	}
	sibling := func(name string) int64 {
		grant, ok := grants[name]
		if !ok {
			t.Fatalf("no grant for %s: %v", name, grants)
		}
		if grant.SiblingMemoryBytes == nil {
			return -1
		}
		return *grant.SiblingMemoryBytes
	}
	if got := sibling("node-a"); got != 9*gib {
		t.Fatalf("agent daemon's grant counted the worker at %d, want 9 GiB", got)
	}
	if got := sibling("node-a.remote-execution"); got != 3*gib {
		t.Fatalf("worker's grant counted the agent daemon at %d, want its 3 GiB request", got)
	}
	if got := sibling("node-b"); got != -1 {
		t.Fatalf("a host with one carve-out sent sibling memory %d", got)
	}
}

// A host the cache-volumes agent holds for low disk takes no runners and has
// its sandboxes reclaimed, so the server archives its paused ones while
// sandboxd still runs, instead of after the kubelet evicted it.
func TestDiskGuardedHostIsNoCapacityAndReclaimsItsSandboxes(t *testing.T) {
	node := linuxNodeWithResources("node-a", "runners-linux", 32, 64*1024)
	node.Spec.Taints = append(node.Spec.Taints, corev1.Taint{Key: diskGuardTaintKey, Value: "true", Effect: corev1.TaintEffectNoSchedule})
	pool := linuxFleetPool("small", 1, 8192, 1, 10)
	fleet := &fleetAllocation{members: map[string]fleetMember{pool.Name: {pool: pool}}}
	daemon := sandboxDaemonPod("daemon", node.Name, 1, 1, false)

	if reason := nodeFilterReason(node); reason != nodeFilteredDiskGuard {
		t.Fatalf("nodeFilterReason = %q, want %q", reason, nodeFilteredDiskGuard)
	}
	if allocation := planSandboxAllocation(node, sandboxDaemon{name: daemon.Name, node: node.Name, memory: gib}, []corev1.Pod{*daemon}, fleet); !allocation.Reclaim || !allocation.DiskGuard {
		t.Fatalf("a disk-guarded host must be reclaimed and flagged so the server places no remote action there: %+v", allocation)
	}
	// A reclaim for another reason, such as a cordon, leaves remote
	// execution its floor, so it must not read as the disk guard.
	node.Spec.Taints = nil
	node.Spec.Unschedulable = true
	if allocation := planSandboxAllocation(node, sandboxDaemon{name: daemon.Name, node: node.Name, memory: gib}, []corev1.Pod{*daemon}, fleet); !allocation.Reclaim || allocation.DiskGuard {
		t.Fatalf("a cordoned host must be reclaimed without the disk guard: %+v", allocation)
	}
}

// A protected floor whose runner needs nearly a whole host seats only where
// no sandbox holds CPU. Each floor seat no idle runner holds yet gets a host,
// the one with the least sandbox CPU, whose grants then ask the server to
// avoid it. Nothing is revoked or shrunk: the server still places there when
// no other host can. Hosts a runner of the shape already holds are left
// alone, and a host stops being avoided once the floor is seated.
func TestSandboxAllocationsAvoidHostsForAnUnseatedProtectedFloor(t *testing.T) {
	big := linuxFleetPool("big", 2, 32768, 2, 10)
	big.Spec.PodCPUMilli = 30000
	big.Spec.Autoscaling.ProtectFloorFromSandboxes = true
	small := linuxFleetPool("small", 1, 8192, 1, 10)
	small.Spec.PodCPUMilli = 2000
	riseL := func(name string) *corev1.Node { return linuxNodeWithResources(name, "runners-linux", 31, 125*1024) }
	withCPU := func(pod *corev1.Pod, cores string) *corev1.Pod {
		pod.Spec.Containers[0].Resources.Requests[corev1.ResourceCPU] = resource.MustParse(cores)
		return pod
	}
	seated := withCPU(idleLinuxRunner("big-warm", big.Name, "node-a", 32, time.Hour), "30")
	seated.UID = "big-warm"
	objects := []client.Object{big, small, riseL("node-a"), riseL("node-b"), riseL("node-c"), riseL("node-d"),
		seated,
		withCPU(sandboxDaemonPod("daemon-a", "node-a", 1, 1, false), "350m"),
		withCPU(sandboxDaemonPod("daemon-b", "node-b", 8, 8, false), "6"),
		withCPU(sandboxDaemonPod("daemon-c", "node-c", 4, 4, false), "2"),
		withCPU(sandboxDaemonPod("daemon-d", "node-d", 1, 1, false), "350m"),
		withCPU(busyLinuxRunner("big-job", big.Name, "node-d", 32), "30"),
		withCPU(idleLinuxRunner("small-warm", small.Name, "node-c", 8, time.Hour), "2"),
	}
	for _, node := range []string{"node-b", "node-c"} {
		worker := sandboxDaemonPod("worker-"+node, node, 2, 2, false)
		worker.Labels = map[string]string{executionDaemonLabel: "true"}
		objects = append(objects, withCPU(worker, "200m"))
	}
	r, c := sandboxFixture(t, objects...)
	grants := map[string]scaling.SandboxAllocation{}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		var grant scaling.SandboxAllocation
		if err := json.NewDecoder(req.Body).Decode(&grant); err != nil {
			t.Error(err)
		}
		grants[grant.Node] = grant
		w.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()
	r.SignalsClient = sandboxAllocationClient(t)
	r.SignalsClient.BaseURL = server.URL
	r.SandboxesNamespace = "tuist-sandboxes"
	now := preemptionNow
	r.Now = func() time.Time { return now }
	fleet := &fleetAllocation{members: map[string]fleetMember{big.Name: {pool: big}, small.Name: {pool: small}}}
	avoidedFor := func() map[string]string {
		out := map[string]string{}
		for _, name := range []string{"node-a", "node-b", "node-c", "node-d"} {
			node := &corev1.Node{}
			if err := c.Get(context.Background(), client.ObjectKey{Name: name}, node); err != nil {
				t.Fatal(err)
			}
			if v := node.Annotations[sandboxAvoidForAnnotation]; v != "" {
				out[name] = v
			}
		}
		return out
	}

	if err := r.publishSandboxAllocations(context.Background(), big, fleet); err != nil {
		t.Fatal(err)
	}
	// One of the two seats is held on node-a; node-d holds a job. Of node-b
	// (6 CPUs of sandboxes) and node-c (2), node-c empties soonest.
	if got := avoidedFor(); len(got) != 1 || got["node-c"] != big.Name {
		t.Fatalf("avoided hosts = %v, want only node-c for %s", got, big.Name)
	}
	for _, name := range []string{"node-c", "node-c.remote-execution"} {
		if grant := grants[name]; !grant.Avoid || grant.Reclaim {
			t.Fatalf("%s: an avoided host's grant must carry avoid without being revoked: %+v", name, grant)
		}
	}
	// The room is what it would be without avoid, so placement can still
	// fall back to the host.
	if grant := grants["node-c"]; grant.MemoryBytes <= 4*gib || grant.CPUFreeMilli == 0 {
		t.Fatalf("an avoided host keeps its room: %+v", grant)
	}
	if grants["node-b"].Avoid || grants["node-b.remote-execution"].Avoid {
		t.Fatal("an open host must not be avoided")
	}
	floorTaints := func() map[string]string {
		out := map[string]string{}
		for _, name := range []string{"node-a", "node-b", "node-c", "node-d"} {
			node := &corev1.Node{}
			if err := c.Get(context.Background(), client.ObjectKey{Name: name}, node); err != nil {
				t.Fatal(err)
			}
			if v := floorTaintValue(node); v != "" {
				out[name] = v
			}
		}
		return out
	}
	// The avoided host also stops taking other pools' runners.
	if got := floorTaints(); len(got) != 1 || got["node-c"] != big.Name {
		t.Fatalf("floor taints = %v, want only node-c for %s", got, big.Name)
	}

	// Queued jobs come first once they have needed the host for
	// floorYieldAfter. Without node-c the fleet has about 26 CPUs free; 14
	// small jobs beyond small's one idle runner need 28, and 10 (20 CPUs)
	// fit. The taint comes back once they have fit for floorRetaintAfter.
	// The mark stays throughout, so the floor comes back to the same host.
	for _, tc := range []struct {
		after   time.Duration
		queued  int32
		tainted int
	}{
		{0, 15, 1},
		{floorYieldAfter - time.Second, 15, 1},
		{time.Second, 15, 0},
		{0, 11, 0},
		{floorRetaintAfter - time.Second, 11, 0},
		{time.Second, 11, 1},
	} {
		now = now.Add(tc.after)
		fleet.members[small.Name] = fleetMember{pool: small, queued: tc.queued}
		if err := r.publishSandboxAllocations(context.Background(), big, fleet); err != nil {
			t.Fatal(err)
		}
		if got, taints := avoidedFor(), floorTaints(); len(got) != 1 || got["node-c"] != big.Name || len(taints) != tc.tainted {
			t.Fatalf("%d small jobs queued at %s: avoided %v, tainted %v, want node-c avoided and %d tainted", tc.queued, now.Sub(preemptionNow), got, taints, tc.tainted)
		}
	}
	fleet.members[small.Name] = fleetMember{pool: small}

	// big's reconciler retires the other pools' idle runners on its host.
	pools := &RunnerPoolReconciler{Client: c, APIReader: c}
	if err := pools.retireIdlePodsOnFloorHosts(context.Background(), big); err != nil {
		t.Fatal(err)
	}
	if err := c.Get(context.Background(), client.ObjectKey{Namespace: "tuist-runners", Name: "small-warm"}, &corev1.Pod{}); !apierrors.IsNotFound(err) {
		t.Fatalf("small's idle runner on big's floor host must be retired, got %v", err)
	}
	if err := c.Get(context.Background(), client.ObjectKey{Namespace: "tuist-runners", Name: "big-warm"}, &corev1.Pod{}); err != nil {
		t.Fatalf("the floor's own runner must stay: %v", err)
	}

	// A second idle runner of the floor seats on node-b. node-c stays held
	// for floorHostHold after its last pick, so it is still empty if that
	// runner claims a job, and then reopens.
	second := withCPU(idleLinuxRunner("big-warm-2", big.Name, "node-b", 32, time.Hour), "30")
	second.UID = "big-warm-2"
	if err := c.Create(context.Background(), second); err != nil {
		t.Fatal(err)
	}
	now = now.Add(floorHostHold - time.Second)
	if err := r.publishSandboxAllocations(context.Background(), big, fleet); err != nil {
		t.Fatal(err)
	}
	if got, taints := avoidedFor(), floorTaints(); len(got) != 1 || got["node-c"] != big.Name || len(taints) != 1 {
		t.Fatalf("a seated floor keeps its host for the hold, avoided %v, tainted %v", got, taints)
	}
	now = now.Add(time.Second)
	if err := r.publishSandboxAllocations(context.Background(), big, fleet); err != nil {
		t.Fatal(err)
	}
	if got, taints := avoidedFor(), floorTaints(); len(got) != 0 || len(taints) != 0 {
		t.Fatalf("a seated floor must stop holding its hosts, still avoided %v, tainted %v", got, taints)
	}
	if grants["node-c"].Avoid || grants["node-c.remote-execution"].Avoid {
		t.Fatalf("reopened host's grants still avoided: %+v %+v", grants["node-c"], grants["node-c.remote-execution"])
	}
}

// A pool's dedicated hosts keep the floor taint through a queue of small
// jobs. The hosts its runners hold, busy or idle, count toward them, so a
// busy pool does not take more hosts than it is given.
func TestSandboxFloorHostsKeepDedicatedHostsThroughAQueue(t *testing.T) {
	riseL := func(name string) corev1.Node { return *linuxNodeWithResources(name, "runners-linux", 31, 125*1024) }
	nodes := []corev1.Node{riseL("node-a"), riseL("node-b"), riseL("node-c"), riseL("node-d"), riseL("node-e"), riseL("node-f")}
	small := linuxFleetPool("small", 1, 8192, 0, 100)
	small.Spec.PodCPUMilli = 2000
	queued := map[string]int32{small.Name: 100}
	busy := busyLinuxRunner("big-job", "big", "node-a", 32)
	busy.Spec.Containers[0].Resources.Requests[corev1.ResourceCPU] = resource.MustParse("30")

	// Remote execution hosts are picked last and never dedicated: with
	// three of them, the four picks are node-a, node-e, node-f and one
	// remote execution host, which yields.
	execution := []sandboxDaemon{{node: "node-b", execution: true}, {node: "node-c", execution: true}, {node: "node-d", execution: true}}

	for _, tc := range []struct {
		dedicated int32
		pods      []corev1.Pod
		daemons   []sandboxDaemon
		yielded   int
	}{
		{0, nil, nil, 4},
		{4, nil, nil, 0},
		{4, []corev1.Pod{*busy}, nil, 1},
		{4, nil, execution, 1},
	} {
		big := linuxFleetPool("big", 4, 32768, 4, 10)
		big.Spec.PodCPUMilli = 30000
		big.Spec.Autoscaling.ProtectFloorFromSandboxes = true
		big.Spec.Autoscaling.DedicatedHosts = tc.dedicated
		pools := map[string]*tuistv1.RunnerPool{big.Name: big, small.Name: small}

		avoided, _, yielded := sandboxFloorHosts(nodes, tc.pods, tc.daemons, pools, queued, nil)
		if len(avoided) != 4 || len(yielded) != tc.yielded {
			t.Fatalf("dedicatedHosts %d with %d runners and %d remote execution hosts: avoided %v, yielded %v, want 4 avoided and %d yielded", tc.dedicated, len(tc.pods), len(tc.daemons), avoided, yielded, tc.yielded)
		}
		for _, d := range tc.daemons {
			if avoided[d.node] != "" && !yielded[d.node] {
				t.Fatalf("remote execution host %s kept its floor taint through the queue", d.node)
			}
		}
	}
}

// A 16 vCPU floor never takes a remote execution host, even the emptiest
// one: its taint would keep the worker DaemonSet off the host, and the runner
// would take the CPU the worker grows its VMs into.
func TestSandboxFloorHostsSkipRemoteExecutionHostsForLargeShapes(t *testing.T) {
	big := linuxFleetPool("big", 1, 32768, 2, 10)
	big.Spec.PodCPUMilli = 30000
	big.Spec.LargeShapeHosts = true
	big.Spec.Autoscaling.ProtectFloorFromSandboxes = true
	riseL := func(name string) corev1.Node { return *linuxNodeWithResources(name, "runners-linux", 31, 125*1024) }
	execution := riseL("node-a")
	execution.Labels[podtemplate.RemoteExecutionHostLabel] = "true"
	nodes := []corev1.Node{execution, riseL("node-b")}
	daemons := []sandboxDaemon{{node: "node-b", cpuMilli: 4000}}

	avoided, _, _ := sandboxFloorHosts(nodes, nil, daemons, map[string]*tuistv1.RunnerPool{big.Name: big}, nil, nil)
	if len(avoided) != 1 || avoided["node-b"] != big.Name {
		t.Fatalf("avoided %v, want only node-b for %s", avoided, big.Name)
	}
}

// A large-shape floor stays within the labelled group even when it has more
// seats than the group has hosts: a seat on a shared host kept its small
// runners and new sandboxes off it (2026-12-11, about 2.3 shared hosts held
// on average while the 16 vCPU pools ran no jobs).
func TestSandboxFloorHostsKeepLargeShapeFloorsInTheGroup(t *testing.T) {
	big := linuxFleetPool("big", 1, 32768, 3, 10)
	big.Spec.PodCPUMilli = 30000
	big.Spec.LargeShapeHosts = true
	big.Spec.Autoscaling.ProtectFloorFromSandboxes = true
	riseL := func(name string) corev1.Node { return *linuxNodeWithResources(name, "runners-linux", 31, 125*1024) }
	labelled := riseL("node-a")
	labelled.Labels[podtemplate.LargeShapeHostLabel] = "true"
	nodes := []corev1.Node{labelled, riseL("node-b"), riseL("node-c")}

	avoided, _, _ := sandboxFloorHosts(nodes, nil, nil, map[string]*tuistv1.RunnerPool{big.Name: big}, nil, nil)
	if len(avoided) != 1 || avoided["node-a"] != big.Name {
		t.Fatalf("avoided %v, want only the labelled node-a for %s", avoided, big.Name)
	}
}

// Two floors never trade a host: one held for another pool's floor ranks
// after every open host, even one with more sandbox CPU, so a host half
// emptied for one floor is not handed to the other.
func TestSandboxFloorHostsPreferHostsNoOtherFloorHolds(t *testing.T) {
	big := linuxFleetPool("big", 1, 32768, 1, 10)
	big.Spec.PodCPUMilli = 30000
	big.Spec.Autoscaling.ProtectFloorFromSandboxes = true
	riseL := func(name string) corev1.Node { return *linuxNodeWithResources(name, "runners-linux", 31, 125*1024) }
	held := riseL("node-a")
	held.Annotations = map[string]string{sandboxAvoidForAnnotation: "other"}
	nodes := []corev1.Node{held, riseL("node-b")}
	daemons := []sandboxDaemon{{node: "node-b", cpuMilli: 4000}}

	avoided, _, yielded := sandboxFloorHosts(nodes, nil, daemons, map[string]*tuistv1.RunnerPool{big.Name: big}, nil, nil)
	if len(avoided) != 1 || avoided["node-b"] != big.Name || len(yielded) != 0 {
		t.Fatalf("avoided %v, yielded %v, want only node-b for %s", avoided, yielded, big.Name)
	}
}
