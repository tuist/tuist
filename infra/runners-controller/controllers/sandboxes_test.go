package controllers

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sort"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	clientgoscheme "k8s.io/client-go/kubernetes/scheme"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/internal/scaling"
)

const gib = int64(1024 * 1024 * 1024)

// sandboxDaemonPod is a sandboxd Pod asking for `askedGiB`, of which the
// kubelet has allocated `allocatedGiB`; a growth it deferred carries the
// PodResizePending condition.
func sandboxDaemonPod(name, node string, askedGiB, allocatedGiB int64, deferred bool) *corev1.Pod {
	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "tuist-sandboxes", Labels: map[string]string{sandboxdLabel: "true"}},
		Spec: corev1.PodSpec{
			NodeName: node,
			Containers: []corev1.Container{{
				Name: sandboxdContainer,
				Resources: corev1.ResourceRequirements{
					Requests: corev1.ResourceList{corev1.ResourceMemory: *resource.NewQuantity(askedGiB*gib, resource.BinarySI)},
				},
			}},
		},
		Status: corev1.PodStatus{
			Phase: corev1.PodRunning,
			ContainerStatuses: []corev1.ContainerStatus{{
				Name:               sandboxdContainer,
				AllocatedResources: corev1.ResourceList{corev1.ResourceMemory: *resource.NewQuantity(allocatedGiB*gib, resource.BinarySI)},
			}},
		},
	}
	if deferred {
		pod.Status.Conditions = []corev1.PodCondition{{
			Type:   podResizePendingType,
			Status: corev1.ConditionTrue,
			Reason: podResizeDeferredReason,
		}}
	}
	return pod
}

// idleLinuxRunner is a warm Linux runner whose poller started `warmFor`
// ago, holding `memGiB` on `node`.
func idleLinuxRunner(name, pool, node string, memGiB int64, warmFor time.Duration) *corev1.Pod {
	pod := newRunnerPod(name, "ghcr.io/tuist/tuist-linux-runner:test", corev1.PodPending, pool)
	pod.Spec.NodeName = node
	pod.Spec.Containers[0].Resources.Requests = corev1.ResourceList{corev1.ResourceMemory: *resource.NewQuantity(memGiB*gib, resource.BinarySI)}
	pod.Status.InitContainerStatuses = []corev1.ContainerStatus{{
		Name:  "poller",
		State: corev1.ContainerState{Running: &corev1.ContainerStateRunning{StartedAt: metav1.NewTime(preemptionNow.Add(-warmFor))}},
	}}
	return pod
}

func busyLinuxRunner(name, pool, node string, memGiB int64) *corev1.Pod {
	pod := idleLinuxRunner(name, pool, node, memGiB, time.Hour)
	pod.Labels["tuist.dev/runner-pool-owner"] = "tuist"
	return pod
}

func sandboxFixture(t *testing.T, objs ...client.Object) (*AutoscalerReconciler, client.Client) {
	t.Helper()
	scheme := runtime.NewScheme()
	_ = clientgoscheme.AddToScheme(scheme)
	_ = tuistv1.AddToScheme(scheme)
	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(objs...).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(scaling.Signals{Fleet: r.URL.Query().Get("fleet"), Claimed: 1, Occupied: 1, P95ConcurrentLastHour: 4})
	}))
	t.Cleanup(server.Close)
	tokenPath := filepath.Join(t.TempDir(), "token")
	_ = os.WriteFile(tokenPath, []byte("test-token"), 0o600)
	sc := scaling.NewClient(server.URL)
	sc.TokenPath = tokenPath

	return &AutoscalerReconciler{
		Client:             c,
		Scheme:             scheme,
		SignalsClient:      sc,
		PollInterval:       time.Millisecond,
		Now:                func() time.Time { return preemptionNow },
		SandboxesNamespace: "tuist-sandboxes",
	}, c
}

func TestSandboxDaemonsReadWhatTheSchedulerCountsAndWhatAGrowthWaitsFor(t *testing.T) {
	unbound := sandboxDaemonPod("sandboxd-unbound", "", 8, 8, false)
	r, _ := sandboxFixture(t,
		sandboxDaemonPod("sandboxd-a", "node-a", 16, 8, true),
		sandboxDaemonPod("sandboxd-b", "node-b", 8, 8, false),
		unbound,
	)

	daemons, err := r.sandboxDaemons(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	sort.Slice(daemons, func(a, b int) bool { return daemons[a].name < daemons[b].name })
	if len(daemons) != 2 {
		t.Fatalf("daemons = %+v, want the two bound ones", daemons)
	}
	if daemons[0].memory != 16*gib || daemons[0].deferred != 8*gib {
		t.Errorf("deferred growth: %+v, want 16 GiB counted and 8 GiB waiting", daemons[0])
	}
	if daemons[1].memory != 8*gib || daemons[1].deferred != 0 {
		t.Errorf("steady daemon: %+v, want 8 GiB and nothing waiting", daemons[1])
	}
}

// With a vmm container the server grows that one; the daemon's own stays
// fixed. Both hold node memory.
func TestSandboxDaemonsCountTheVMMContainer(t *testing.T) {
	pod := sandboxDaemonPod("sandboxd-a", "node-a", 16, 8, true)
	pod.Spec.Containers[0].Name = "vmm"
	pod.Status.ContainerStatuses[0].Name = "vmm"
	half := *resource.NewQuantity(gib/2, resource.BinarySI)
	pod.Spec.Containers = append(pod.Spec.Containers, corev1.Container{
		Name:      sandboxdContainer,
		Resources: corev1.ResourceRequirements{Requests: corev1.ResourceList{corev1.ResourceMemory: half}},
	})
	pod.Status.ContainerStatuses = append(pod.Status.ContainerStatuses, corev1.ContainerStatus{
		Name:               sandboxdContainer,
		AllocatedResources: corev1.ResourceList{corev1.ResourceMemory: half},
	})
	r, _ := sandboxFixture(t, pod)

	daemons, err := r.sandboxDaemons(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if len(daemons) != 1 || daemons[0].memory != 16*gib+gib/2 || daemons[0].deferred != 8*gib {
		t.Fatalf("daemons = %+v, want 16.5 GiB counted and vmm's 8 GiB growth waiting", daemons)
	}
}

func TestSandboxDaemonsAreOffWithoutANamespace(t *testing.T) {
	r, _ := sandboxFixture(t, sandboxDaemonPod("sandboxd-a", "node-a", 16, 8, true))
	r.SandboxesNamespace = ""

	if daemons, err := r.sandboxDaemons(context.Background()); len(daemons) != 0 || err != nil {
		t.Fatalf("daemons = %+v, err = %v, want none when the chart runs no sandboxes", daemons, err)
	}
}

func TestFleetBudgetKeepsSandboxCarveOutsOut(t *testing.T) {
	r, _ := sandboxFixture(t,
		linuxNode("node-a", 64),
		linuxNode("node-b", 64),
		sandboxDaemonPod("sandboxd-a", "node-a", 16, 8, true),
		sandboxDaemonPod("sandboxd-b", "node-b", 8, 8, false),
		sandboxDaemonPod("sandboxd-elsewhere", "node-c", 32, 32, false),
	)
	r.MemReserveFraction = 0.9

	budget, err := r.fleetAllocatableResource(context.Background(), "runners-linux", corev1.ResourceMemory)
	if err != nil {
		t.Fatal(err)
	}
	// 0.9 of 128 GiB, less the 16 GiB growth the scheduler already counts
	// and the 8 GiB floor; the daemon on a node outside the fleet is not
	// this fleet's.
	total := float64(128 * gib)
	want := int64(total*0.9) - 24*gib
	if budget != want {
		t.Fatalf("budget = %d, want %d", budget, want)
	}
}

func TestPlanSandboxPreemptionTakesTheOldestWarmRunnersUntilTheGrowthIsCovered(t *testing.T) {
	pod := func(name string, memGiB int64) *corev1.Pod {
		return idleLinuxRunner(name, "linux-8gb", "node-a", memGiB, time.Hour)
	}
	candidates := map[string][]sandboxCandidate{
		"node-a": {
			{pod: pod("young", 8), pool: "linux-8gb", since: preemptionNow.Add(-5 * time.Minute)},
			{pod: pod("old", 8), pool: "linux-8gb", since: preemptionNow.Add(-time.Hour)},
			{pod: pod("middle", 4), pool: "linux-4gb", since: preemptionNow.Add(-30 * time.Minute)},
		},
		"node-b": {
			{pod: pod("other-node", 8), pool: "linux-8gb", since: preemptionNow.Add(-time.Hour)},
		},
	}

	got := planSandboxPreemption(map[string]sandboxRoom{"node-a": {memory: 10 * gib}}, nil, candidates)
	var names []string
	for _, c := range got {
		names = append(names, c.pod.Name)
	}
	if fmt.Sprint(names) != "[old middle]" {
		t.Fatalf("chosen = %v, want the oldest runners until 10 GiB is covered", names)
	}

	if got := planSandboxPreemption(map[string]sandboxRoom{"node-a": {memory: 10 * gib}}, map[string]sandboxRoom{"node-a": {memory: 10 * gib}}, candidates); len(got) != 0 {
		t.Fatalf("chosen = %d runners, want none once retiring runners already cover the growth", len(got))
	}

	// A CPU growth is covered by the runners' CPU, Pod-level budget and
	// overhead included, whatever memory they hold: 5000m takes two 4250m
	// runners, and 1000m already leaving takes only one.
	exclusive := func(name string, since time.Duration) sandboxCandidate {
		pod := pod(name, 16)
		pod.Spec.Resources = &corev1.ResourceRequirements{Requests: corev1.ResourceList{corev1.ResourceCPU: resource.MustParse("4")}}
		pod.Spec.Overhead = corev1.ResourceList{corev1.ResourceCPU: resource.MustParse("250m")}
		return sandboxCandidate{pod: pod, pool: "linux-4vcpu", since: preemptionNow.Add(-since)}
	}
	cpuCandidates := map[string][]sandboxCandidate{"node-a": {exclusive("a", time.Minute), exclusive("b", time.Hour), exclusive("c", 2*time.Hour)}}
	names = nil
	for _, c := range planSandboxPreemption(map[string]sandboxRoom{"node-a": {cpuMilli: 5000}}, nil, cpuCandidates) {
		names = append(names, c.pod.Name)
	}
	if fmt.Sprint(names) != "[c b]" {
		t.Fatalf("chosen = %v, want the two oldest runners for 5000m", names)
	}
	if got := planSandboxPreemption(map[string]sandboxRoom{"node-a": {cpuMilli: 5000}}, map[string]sandboxRoom{"node-a": {cpuMilli: 1000}}, cpuCandidates); len(got) != 1 {
		t.Fatalf("chosen = %d runners, want one once 1000m is already leaving", len(got))
	}
}

func TestAutoscaler_RetiresIdleRunnersForADeferredCPUGrowth(t *testing.T) {
	pool := linuxFleetPool("linux-8gb", 3, 8192, 0, 10)
	withCPU := func(pod *corev1.Pod) *corev1.Pod {
		pod.Spec.Containers[0].Resources.Requests[corev1.ResourceCPU] = resource.MustParse("4")
		return pod
	}
	// The memory carve-out is steady; the CPU request waits for 2 cores.
	daemon := sandboxDaemonPod("sandboxd-a", "node-a", 8, 8, true)
	daemon.Spec.Containers[0].Resources.Requests[corev1.ResourceCPU] = resource.MustParse("2250m")
	daemon.Status.ContainerStatuses[0].AllocatedResources[corev1.ResourceCPU] = resource.MustParse("250m")
	r, c := sandboxFixture(t,
		pool,
		linuxNode("node-a", 64),
		daemon,
		withCPU(busyLinuxRunner("busy-a", pool.Name, "node-a", 8)),
		withCPU(idleLinuxRunner("idle-a-old", pool.Name, "node-a", 8, time.Hour)),
		withCPU(idleLinuxRunner("idle-a-young", pool.Name, "node-a", 8, 10*time.Minute)),
	)

	reconcileOnce(t, r, pool.Name)

	if marked := markedPods(t, c, pool.Name); fmt.Sprint(marked) != "[idle-a-old=sandboxes]" {
		t.Fatalf("marked = %v, want only the oldest idle runner for the CPU growth", marked)
	}
}

func TestAutoscaler_RetiresIdleRunnersOnANodeWhoseSandboxGrowthIsDeferred(t *testing.T) {
	pool := linuxFleetPool("linux-8gb", 5, 8192, 0, 10)
	r, c := sandboxFixture(t,
		pool,
		linuxNode("node-a", 64),
		linuxNode("node-b", 64),
		sandboxDaemonPod("sandboxd-a", "node-a", 16, 8, true),
		busyLinuxRunner("busy-a", pool.Name, "node-a", 8),
		idleLinuxRunner("idle-a-old", pool.Name, "node-a", 8, time.Hour),
		idleLinuxRunner("idle-a-young", pool.Name, "node-a", 8, 10*time.Minute),
		idleLinuxRunner("idle-a-just-warm", pool.Name, "node-a", 8, 30*time.Second),
		idleLinuxRunner("idle-b", pool.Name, "node-b", 8, time.Hour),
	)

	reconcileOnce(t, r, pool.Name)

	marked := markedPods(t, c, pool.Name)
	if fmt.Sprint(marked) != "[idle-a-old=sandboxes]" {
		t.Fatalf("marked = %v, want only the oldest idle runner on the node whose growth waits", marked)
	}
	got := &tuistv1.RunnerPool{}
	_ = c.Get(context.Background(), client.ObjectKeyFromObject(pool), got)
	if got.Spec.Replicas != 4 {
		t.Fatalf("Replicas = %d, want 4", got.Spec.Replicas)
	}

	// The next tick sees that runner on its way off the node and takes no
	// more for the same growth.
	reconcileOnce(t, r, pool.Name)
	if marked := markedPods(t, c, pool.Name); len(marked) != 1 {
		t.Fatalf("marked = %v after a second tick, want still one", marked)
	}
}

func TestAutoscaler_LeavesRunnersAloneWithoutADeferredGrowth(t *testing.T) {
	pool := linuxFleetPool("linux-8gb", 2, 8192, 2, 10)
	r, c := sandboxFixture(t,
		pool,
		linuxNode("node-a", 64),
		sandboxDaemonPod("sandboxd-a", "node-a", 16, 16, false),
		idleLinuxRunner("idle-a", pool.Name, "node-a", 8, time.Hour),
		idleLinuxRunner("idle-b", pool.Name, "node-a", 8, time.Hour),
	)

	reconcileOnce(t, r, pool.Name)

	if marked := markedPods(t, c, pool.Name); len(marked) != 0 {
		t.Fatalf("marked = %v, want none", marked)
	}
}

func TestAutoscaler_RemembersARetiredRunnerAfterItLeavesTheAPI(t *testing.T) {
	pool := linuxFleetPool("linux-8gb", 2, 8192, 0, 10)
	r, c := sandboxFixture(t,
		pool,
		linuxNode("node-a", 64),
		sandboxDaemonPod("sandboxd-a", "node-a", 9, 8, true),
		idleLinuxRunner("idle-old", pool.Name, "node-a", 8, time.Hour),
		idleLinuxRunner("idle-young", pool.Name, "node-a", 8, 10*time.Minute),
	)

	reconcileOnce(t, r, pool.Name)
	if marked := markedPods(t, c, pool.Name); fmt.Sprint(marked) != "[idle-old=sandboxes]" {
		t.Fatalf("marked = %v, want the oldest idle runner", marked)
	}

	// The retired Pod is gone before the kubelet applies the growth.
	gone := &corev1.Pod{}
	_ = c.Get(context.Background(), client.ObjectKey{Namespace: "tuist-runners", Name: "idle-old"}, gone)
	if err := c.Delete(context.Background(), gone); err != nil {
		t.Fatal(err)
	}

	reconcileOnce(t, r, pool.Name)
	if marked := markedPods(t, c, pool.Name); len(marked) != 0 {
		t.Fatalf("marked = %v, want no second runner for the same 1 GiB growth", marked)
	}
}

func TestSandboxShapeCapsUsePerNodeAllocations(t *testing.T) {
	for _, tc := range []struct {
		name             string
		asked, allocated int64
	}{
		{"steady", 40, 40},
		{"deferred growth", 40, 1},
		{"unapplied shrink", 1, 40},
	} {
		t.Run(tc.name, func(t *testing.T) {
			a := linuxNodeWithResources("node-a", "runners-linux", 32, 64*1024)
			b := linuxNodeWithResources("node-b", "runners-linux", 32, 64*1024)
			r, _ := sandboxFixture(t, a, b)
			// The daemon namespace is deliberately absent from the cache.
			r.APIReader = fake.NewClientBuilder().WithScheme(r.Scheme).WithObjects(
				sandboxDaemonPod("sandboxd", a.Name, tc.asked, tc.allocated, tc.asked > tc.allocated),
			).Build()
			shape := podShape{cpuMilli: 8000, memoryMB: 32 * 1024}
			caps, _, err := r.shapePlacementCaps(context.Background(), linuxFleetPool("large", 1, 32768, 0, 4), map[string]podShape{shape.key(): shape})
			if err != nil {
				t.Fatal(err)
			}
			if caps[shape.key()] != 2 {
				t.Fatalf("caps = %v, want two seats on node-b and none on node-a", caps)
			}
			var original corev1.Node
			if err := r.Get(context.Background(), client.ObjectKey{Name: a.Name}, &original); err != nil {
				t.Fatal(err)
			}
			if original.Status.Allocatable.Memory().Value() != 64*gib {
				t.Fatal("accounting mutated the node's allocatable")
			}
		})
	}
}

func TestSandboxDaemonCountsUntilTerminationFinishes(t *testing.T) {
	pod := sandboxDaemonPod("draining", "node-a", 16, 8, true)
	stamp := metav1.NewTime(preemptionNow)
	pod.DeletionTimestamp = &stamp
	pod.Finalizers = []string{"test/draining"}
	done := sandboxDaemonPod("done", "node-a", 16, 16, false)
	done.Status.Phase = corev1.PodSucceeded
	r, _ := sandboxFixture(t, pod, done)
	daemons, err := r.sandboxDaemons(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if len(daemons) != 1 || daemons[0].memory != 16*gib || daemons[0].deferred != 0 {
		t.Fatalf("daemons = %+v, want draining allocation without further preemption", daemons)
	}
}

type sandboxReadFailure struct{ client.Reader }

func (r sandboxReadFailure) List(ctx context.Context, list client.ObjectList, opts ...client.ListOption) error {
	if _, ok := list.(*corev1.PodList); ok {
		return fmt.Errorf("sandbox namespace unavailable")
	}
	return r.Reader.List(ctx, list, opts...)
}

func TestSandboxReadFailureDoesNotReserveAHost(t *testing.T) {
	pool := linuxMidPool()
	starved := kataPod(pendingPod("large", pool.Name, 5*time.Minute), 16000, 32768)
	r := reservationReconciler(pool, linuxSmallPool(), riseLNode("node-a"), riseLNode("node-b"), starved)
	r.SandboxesNamespace = "tuist-sandboxes"
	r.APIReader = sandboxReadFailure{Reader: r.Client}
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err == nil {
		t.Fatal("want sandbox read failure")
	}
	for _, name := range []string{"node-a", "node-b"} {
		if isReserved(nodeByName(t, r, name)) {
			t.Fatalf("reserved %s without knowing its sandbox allocation", name)
		}
	}
}

func TestReservationCountsSandboxMemoryBesideRunningJobs(t *testing.T) {
	for _, tc := range []struct {
		name             string
		asked, allocated int64
	}{
		{"growth", 32, 1}, {"shrink", 1, 32},
	} {
		t.Run(tc.name, func(t *testing.T) {
			pool := linuxMidPool()
			starved := kataPod(pendingPod("large", pool.Name, 45*time.Second), 16000, 32768)
			a, b := riseLNode("node-a"), riseLNode("node-b")
			a.Status.Allocatable[corev1.ResourceMemory] = resource.MustParse("64Gi")
			b.Status.Allocatable[corev1.ResourceMemory] = resource.MustParse("64Gi")
			r := reservationReconciler(pool, linuxSmallPool(), a, b, starved,
				kataPod(placedPod("a-job", linuxSmallPoolName, a.Name, "owner"), 2000, 8192),
				kataPod(placedPod("a-warm", linuxSmallPoolName, a.Name, ""), 2000, 8192),
				kataPod(placedPod("b-job", linuxSmallPoolName, b.Name, "owner"), 2000, 8192),
				kataPod(placedPod("b-warm", linuxSmallPoolName, b.Name, ""), 2000, 8192),
				sandboxDaemonPod("sandboxd", a.Name, tc.asked, tc.allocated, tc.asked > tc.allocated),
			)
			r.SandboxesNamespace = "tuist-sandboxes"
			if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
				t.Fatal(err)
			}
			if isReserved(nodeByName(t, r, a.Name)) {
				t.Fatal("node-a cannot fit the runner plus Kata overhead beside its sandbox allocation")
			}
			if !isReserved(nodeByName(t, r, b.Name)) {
				t.Fatal("node-b should be reserved once idle runners can make room")
			}
		})
	}
}

func TestReservationWaitsForJobsWhenSandboxMemoryPreventsEarlyFit(t *testing.T) {
	pool := linuxMidPool()
	starved := kataPod(pendingPod("large", pool.Name, 45*time.Second), 16000, 32768)
	a, b := riseLNode("node-a"), riseLNode("node-b")
	a.Status.Allocatable[corev1.ResourceMemory] = resource.MustParse("80Gi")
	b.Status.Allocatable[corev1.ResourceMemory] = resource.MustParse("80Gi")
	r := reservationReconciler(pool, linuxSmallPool(), a, b, starved,
		kataPod(placedPod("a-job", "job", a.Name, "owner"), 2000, 16384),
		kataPod(placedPod("a-warm", linuxSmallPoolName, a.Name, ""), 2000, 8192),
		kataPod(placedPod("b-job", "job", b.Name, "owner"), 2000, 16384),
		kataPod(placedPod("b-warm", linuxSmallPoolName, b.Name, ""), 2000, 8192),
		sandboxDaemonPod("sandboxd-a", a.Name, 32, 32, false),
		sandboxDaemonPod("sandboxd-b", b.Name, 32, 32, false),
	)
	r.SandboxesNamespace = "tuist-sandboxes"
	r.SignalsClient = sandboxAllocationClient(t)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{a.Name, b.Name} {
		if isReserved(nodeByName(t, r, name)) {
			t.Fatalf("%s cannot clear until a running job finishes", name)
		}
	}
	// After the normal grace, a progressive drain is still useful: the shape
	// fits beside the daemon once the running job finishes naturally.
	r.Now = func() time.Time { return reservationNow.Add(3 * time.Minute) }
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatal(err)
	}
	if !isReserved(nodeByName(t, r, a.Name)) {
		t.Fatal("want a progressive drain after the full grace")
	}
}

func TestSandboxShapeCapsIncludeDaemonCPURequest(t *testing.T) {
	node := linuxNodeWithResources("node-a", "runners-linux", 16, 64*1024)
	pod := sandboxDaemonPod("sandboxd", node.Name, 1, 1, false)
	pod.Spec.Containers[0].Resources.Requests[corev1.ResourceCPU] = resource.MustParse("250m")
	r, _ := sandboxFixture(t, node, pod)
	shape := podShape{cpuMilli: 8000, memoryMB: 8192}
	caps, _, err := r.shapePlacementCaps(context.Background(), linuxFleetPool("small", 1, 8192, 0, 4), map[string]podShape{shape.key(): shape})
	if err != nil {
		t.Fatal(err)
	}
	if caps[shape.key()] != 1 {
		t.Fatalf("caps = %v, want one 8-CPU runner beside the daemon's 250m", caps)
	}
}

func TestSandboxAccountingPropagatesReadFailures(t *testing.T) {
	r, _ := sandboxFixture(t, linuxNodeWithResources("node-a", "runners-linux", 32, 64*1024))
	r.APIReader = sandboxReadFailure{Reader: r.Client}
	pool := linuxFleetPool("small", 1, 8192, 0, 4)
	shape := podShape{cpuMilli: 8000, memoryMB: 8192}
	if _, _, err := r.shapePlacementCaps(context.Background(), pool, map[string]podShape{shape.key(): shape}); err == nil {
		t.Fatal("want unknown sandbox allocation to fail shape calculation")
	}
	if _, err := r.fleetAllocatableResource(context.Background(), "runners-linux", corev1.ResourceMemory); err == nil {
		t.Fatal("want unknown sandbox allocation to fail byte-budget calculation")
	}
}

func TestSandboxMemoryKeepsAppliedResourcesDuringShrink(t *testing.T) {
	pod := sandboxDaemonPod("sandboxd", "node-a", 1, 1, false)
	pod.Status.ContainerStatuses[0].Resources = &corev1.ResourceRequirements{
		Requests: corev1.ResourceList{corev1.ResourceMemory: resource.MustParse("40Gi")},
	}
	r, _ := sandboxFixture(t, pod)
	daemons, err := r.sandboxDaemons(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if len(daemons) != 1 || daemons[0].memory != 40*gib {
		t.Fatalf("daemons = %+v, want the still-applied 40 GiB", daemons)
	}
}

// growingSince gives the node the growth taint the reporter adds at `at`.
func growingSince(node *corev1.Node, at time.Time) *corev1.Node {
	node.Spec.Taints = append(node.Spec.Taints, corev1.Taint{Key: sandboxGrowthTaintKey, Value: "true", Effect: corev1.TaintEffectPreferNoSchedule})
	node.Annotations = map[string]string{sandboxGrowthSinceAnnotation: at.UTC().Format(time.RFC3339)}
	return node
}

// scheduledAt sets when the runner was bound to its node.
func scheduledAt(pod *corev1.Pod, at time.Time) *corev1.Pod {
	pod.Status.Conditions = append(pod.Status.Conditions, corev1.PodCondition{
		Type: corev1.PodScheduled, Status: corev1.ConditionTrue, LastTransitionTime: metav1.NewTime(at),
	})
	return pod
}

func TestAutoscaler_RetiresARunnerThatLandedOnAWaitingGrowthWithoutTheGrace(t *testing.T) {
	pool := linuxFleetPool("linux-8gb", 4, 8192, 0, 10)
	deferred := preemptionNow.Add(-time.Minute)
	r, c := sandboxFixture(t,
		pool,
		growingSince(linuxNode("node-a", 64), deferred),
		// Waits for 16 GiB: every eligible runner below would be taken.
		sandboxDaemonPod("sandboxd-a", "node-a", 24, 8, true),
		// On the node before the growth was deferred: keeps the grace.
		scheduledAt(idleLinuxRunner("was-here", pool.Name, "node-a", 8, 90*time.Second), deferred.Add(-2*time.Minute)),
		// A refill that took the memory the growth was waiting for.
		scheduledAt(idleLinuxRunner("refill", pool.Name, "node-a", 8, 20*time.Second), deferred.Add(30*time.Second)),
		// A refill that may still claim the job it was created for.
		scheduledAt(idleLinuxRunner("refill-just-warm", pool.Name, "node-a", 8, 5*time.Second), deferred.Add(50*time.Second)),
	)

	reconcileOnce(t, r, pool.Name)

	if marked := markedPods(t, c, pool.Name); fmt.Sprint(marked) != "[refill=sandboxes]" {
		t.Fatalf("marked = %v, want only the refill that has stayed unclaimed past arrivalGrace", marked)
	}
}

func TestAutoscaler_TaintsNodesWhileASandboxGrowthWaits(t *testing.T) {
	pool := linuxFleetPool("linux-8gb", 0, 8192, 0, 10)
	tier := corev1.Taint{Key: "tuist.dev/runner-tier", Value: "bare-metal", Effect: corev1.TaintEffectNoSchedule}
	nodeA := linuxNodeWithResources("node-a", "runners-linux", 32, 64*1024)
	nodeA.Spec.Taints = []corev1.Taint{tier}
	// node-b still carries a taint from before a controller restart.
	nodeB := linuxNodeWithResources("node-b", "runners-linux", 32, 64*1024)
	nodeB.Spec.Taints = []corev1.Taint{tier, {Key: sandboxGrowthTaintKey, Value: "true", Effect: corev1.TaintEffectPreferNoSchedule}}
	daemon := sandboxDaemonPod("sandboxd-a", "node-a", 16, 8, true)
	r, c := sandboxFixture(t, pool, nodeA, nodeB, daemon, sandboxDaemonPod("sandboxd-b", "node-b", 8, 8, false))
	now := preemptionNow
	r.Now = func() time.Time { return now }

	taints := func() map[string]string {
		t.Helper()
		out := map[string]string{}
		for _, name := range []string{"node-a", "node-b"} {
			var node corev1.Node
			if err := c.Get(context.Background(), client.ObjectKey{Name: name}, &node); err != nil {
				t.Fatal(err)
			}
			out[name] = fmt.Sprint(node.Spec.Taints)
		}
		return out
	}
	growth := fmt.Sprint([]corev1.Taint{tier, {Key: sandboxGrowthTaintKey, Value: "true", Effect: corev1.TaintEffectPreferNoSchedule}})
	plain := fmt.Sprint([]corev1.Taint{tier})

	r.renewFleetGrants(context.Background(), []*tuistv1.RunnerPool{pool})
	if got := taints(); got["node-a"] != growth || got["node-b"] != plain {
		t.Fatalf("taints = %v, want the growth taint only on node-a, beside its other taints", got)
	}
	var tainted corev1.Node
	_ = c.Get(context.Background(), client.ObjectKey{Name: "node-a"}, &tainted)
	if since, ok := sandboxGrowthSince(&tainted); !ok || !since.Equal(preemptionNow) {
		t.Fatalf("growth since = %v, %v, want the time node-a was tainted", since, ok)
	}

	// The growth goes through; the next step usually follows within seconds.
	var pod corev1.Pod
	_ = c.Get(context.Background(), client.ObjectKeyFromObject(daemon), &pod)
	pod.Status.Conditions = nil
	pod.Status.ContainerStatuses[0].AllocatedResources[corev1.ResourceMemory] = *resource.NewQuantity(16*gib, resource.BinarySI)
	if err := c.Status().Update(context.Background(), &pod); err != nil {
		t.Fatal(err)
	}
	now = preemptionNow.Add(sandboxGrowthTaintLinger - time.Second)
	r.renewFleetGrants(context.Background(), []*tuistv1.RunnerPool{pool})
	if got := taints(); got["node-a"] != growth {
		t.Fatalf("node-a taints = %s during the linger, want the growth taint kept", got["node-a"])
	}

	now = preemptionNow.Add(sandboxGrowthTaintLinger)
	r.renewFleetGrants(context.Background(), []*tuistv1.RunnerPool{pool})
	if got := taints(); got["node-a"] != plain {
		t.Fatalf("node-a taints = %s after the linger, want the growth taint lifted", got["node-a"])
	}
	_ = c.Get(context.Background(), client.ObjectKey{Name: "node-a"}, &tainted)
	if _, ok := tainted.Annotations[sandboxGrowthSinceAnnotation]; ok {
		t.Fatal("growth since annotation kept after the taint was lifted")
	}
}

func TestAutoscaler_ARefillTakesBackTheMemoryARetiredRunnerFreed(t *testing.T) {
	pool := linuxFleetPool("linux-8gb", 2, 8192, 0, 10)
	r, c := sandboxFixture(t,
		pool,
		growingSince(linuxNode("node-a", 64), preemptionNow.Add(-time.Minute)),
		sandboxDaemonPod("sandboxd-a", "node-a", 9, 8, true),
		withUID(idleLinuxRunner("idle-old", pool.Name, "node-a", 8, time.Hour)),
	)
	now := preemptionNow
	r.Now = func() time.Time { return now }

	reconcileOnce(t, r, pool.Name)
	gone := &corev1.Pod{}
	_ = c.Get(context.Background(), client.ObjectKey{Namespace: "tuist-runners", Name: "idle-old"}, gone)
	if err := c.Delete(context.Background(), gone); err != nil {
		t.Fatal(err)
	}

	// The pool's replacement lands on the node and takes the memory back
	// before the kubelet applies the growth, which still waits.
	refill := withUID(scheduledAt(idleLinuxRunner("refill", pool.Name, "node-a", 8, -15*time.Second), preemptionNow.Add(5*time.Second)))
	if err := c.Create(context.Background(), refill); err != nil {
		t.Fatal(err)
	}
	now = preemptionNow.Add(30 * time.Second)
	reconcileOnce(t, r, pool.Name)

	if marked := markedPods(t, c, pool.Name); fmt.Sprint(marked) != "[refill=sandboxes]" {
		t.Fatalf("marked = %v, want the refill retired: the retired runner's memory is no longer on its way back", marked)
	}
}

// withUID gives the Pod a UID of its own, which the fake client leaves
// empty and the retired-runner memory is keyed by.
func withUID(pod *corev1.Pod) *corev1.Pod {
	pod.UID = types.UID(pod.Name)
	return pod
}
