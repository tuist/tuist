package controllers

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	clientgoscheme "k8s.io/client-go/kubernetes/scheme"
	"k8s.io/utils/ptr"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
	"sigs.k8s.io/controller-runtime/pkg/client/interceptor"
	"sigs.k8s.io/controller-runtime/pkg/log"
	"sigs.k8s.io/controller-runtime/pkg/log/zap"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/internal/podtemplate"
	"github.com/tuist/tuist/infra/runners-controller/internal/scaling"
)

const reservationFleet = "runners-macos"

var reservationNow = time.Date(2026, 8, 26, 12, 0, 0, 0, time.UTC)

// largePool is the 12 vCPU shape: it needs both of an M4-XL's guest
// slots, so no host running two 6 vCPU guests can seat it.
func largePool() *tuistv1.RunnerPool {
	return &tuistv1.RunnerPool{
		ObjectMeta: metav1.ObjectMeta{Name: "macos-26-6-12vcpu-28gb", Namespace: "runners"},
		Spec: tuistv1.RunnerPoolSpec{
			OS:            "darwin",
			FleetSelector: reservationFleet,
			PodCPUMilli:   12000,
			PodMemoryMB:   28672,
		},
	}
}

func m4Node(name string) *corev1.Node {
	return &corev1.Node{
		ObjectMeta: metav1.ObjectMeta{
			Name: name,
			Labels: map[string]string{
				macosFleetLabel: reservationFleet,
				nodeOSLabel:     macosNodeOSDarwin,
			},
		},
		Status: corev1.NodeStatus{
			Allocatable: corev1.ResourceList{
				corev1.ResourceCPU:    *resource.NewQuantity(12, resource.DecimalSI),
				corev1.ResourceMemory: *resource.NewQuantity(28672*1024*1024, resource.BinarySI),
			},
			Conditions: []corev1.NodeCondition{{Type: corev1.NodeReady, Status: corev1.ConditionTrue}},
		},
	}
}

// m2Node cannot seat the large shape on either dimension.
func m2Node(name string) *corev1.Node {
	node := m4Node(name)
	node.Status.Allocatable = corev1.ResourceList{
		corev1.ResourceCPU:    *resource.NewQuantity(8, resource.DecimalSI),
		corev1.ResourceMemory: *resource.NewQuantity(14336*1024*1024, resource.BinarySI),
	}
	return node
}

func pendingPod(name, pool string, age time.Duration) *corev1.Pod {
	return &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{
			Name:              name,
			Namespace:         "runners",
			Labels:            map[string]string{"tuist.dev/runner-pool": pool},
			CreationTimestamp: metav1.NewTime(reservationNow.Add(-age)),
		},
		Status: corev1.PodStatus{Phase: corev1.PodPending},
	}
}

func placedPod(name, pool, node string, owner string) *corev1.Pod {
	pod := pendingPod(name, pool, time.Hour)
	pod.Spec.NodeName = node
	pod.Status.Phase = corev1.PodRunning
	if owner != "" {
		pod.Labels["tuist.dev/runner-pool-owner"] = owner
	}
	return pod
}

func seatedPod(name, pool, node string, seatedAt time.Time) *corev1.Pod {
	p := placedPod(name, pool, node, "")
	p.Status.Conditions = []corev1.PodCondition{{
		Type:               corev1.PodScheduled,
		Status:             corev1.ConditionTrue,
		LastTransitionTime: metav1.NewTime(seatedAt),
	}}
	return p
}

// smallPool is the 6 vCPU shape the large one competes with. A
// reservation is only taken for a shape that is large RELATIVE to what
// else runs on the fleet, so the sibling has to exist for the large
// shape to qualify.
func smallPool() *tuistv1.RunnerPool {
	return &tuistv1.RunnerPool{
		ObjectMeta: metav1.ObjectMeta{Name: "macos-26-6", Namespace: "runners"},
		Spec: tuistv1.RunnerPoolSpec{
			OS:            "darwin",
			FleetSelector: reservationFleet,
			PodCPUMilli:   6000,
			PodMemoryMB:   14336,
		},
	}
}

const (
	linuxReservationFleet = "runners-linux"
	linuxSmallPoolName    = "runner-pool-linux-2vcpu-8gb"
)

// linuxLargePool is the 64 GB ceiling shape. It costs a third of an
// AX162-R, which is what makes it starvable behind smaller Pods.
func linuxLargePool() *tuistv1.RunnerPool {
	return &tuistv1.RunnerPool{
		ObjectMeta: metav1.ObjectMeta{Name: "runner-pool-linux-16vcpu-64gb", Namespace: "runners"},
		Spec: tuistv1.RunnerPoolSpec{
			OS:            "linux",
			FleetSelector: linuxReservationFleet,
			PodCPUMilli:   16000,
			PodMemoryMB:   65536,
		},
	}
}

// linuxSmallPool is the default 2 vCPU / 8 GB shape the large one
// competes with for the same hosts.
func linuxSmallPool() *tuistv1.RunnerPool {
	return &tuistv1.RunnerPool{
		ObjectMeta: metav1.ObjectMeta{Name: linuxSmallPoolName, Namespace: "runners"},
		Spec: tuistv1.RunnerPoolSpec{
			OS:            "linux",
			FleetSelector: linuxReservationFleet,
			PodCPUMilli:   2000,
			PodMemoryMB:   8192,
		},
	}
}

// ax162Node carries the production AX162-R's allocatable, which is well
// short of its 256 GB of installed memory once kube and system
// reservations come off.
func ax162Node(name string) *corev1.Node {
	return &corev1.Node{
		ObjectMeta: metav1.ObjectMeta{
			Name: name,
			Labels: map[string]string{
				fleetNodePoolLabel: linuxReservationFleet,
				nodeOSLabel:        "linux",
			},
		},
		Status: corev1.NodeStatus{
			Allocatable: corev1.ResourceList{
				corev1.ResourceCPU:    *resource.NewQuantity(94, resource.DecimalSI),
				corev1.ResourceMemory: *resource.NewQuantity(227571*1024*1024, resource.BinarySI),
			},
			Conditions: []corev1.NodeCondition{{Type: corev1.NodeReady, Status: corev1.ConditionTrue}},
		},
	}
}

func reservationReconciler(objects ...client.Object) *RunnerPoolReconciler {
	scheme := runtime.NewScheme()
	_ = clientgoscheme.AddToScheme(scheme)
	_ = tuistv1.AddToScheme(scheme)
	return &RunnerPoolReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(objects...).Build(),
		Scheme: scheme,
		Now:    func() time.Time { return reservationNow },
	}
}

func nodeByName(t *testing.T, r *RunnerPoolReconciler, name string) *corev1.Node {
	t.Helper()
	node := &corev1.Node{}
	if err := r.Get(context.Background(), client.ObjectKey{Name: name}, node); err != nil {
		t.Fatalf("get node %s: %v", name, err)
	}
	return node
}

// A rack Node changes every few seconds (tart-kubelet status, cache-volume
// labels), while the reconcile spends seconds between reading the target and
// tainting it (pod lists, the sandbox revocation). Production failed 92% of its
// reservations on 2026-12-01 with "the object has been modified", leaving 16
// vCPU jobs waiting for a host. A reservation taken from a stale read must
// still land, and must keep a taint another actor added since that read.
func TestReservation_ReservesANodeThatChangedSinceItWasRead(t *testing.T) {
	r := reservationReconciler(ax162Node("node-a"))
	stale := nodeByName(t, r, "node-a")

	current := stale.DeepCopy()
	current.Labels["tuist.dev/heartbeat"] = "1"
	current.Spec.Taints = append(current.Spec.Taints, corev1.Taint{
		Key: "node.kubernetes.io/memory-pressure", Effect: corev1.TaintEffectNoSchedule,
	})
	if err := r.Update(context.Background(), current); err != nil {
		t.Fatal(err)
	}

	if err := r.reserveNode(context.Background(), stale, "pool-a", reservationNow, false); err != nil {
		t.Fatalf("reserve from a stale read: %v", err)
	}
	got := nodeByName(t, r, "node-a")
	if !isReserved(got) {
		t.Fatal("node was not reserved")
	}
	keptPressure := false
	for _, taint := range got.Spec.Taints {
		if taint.Key == "node.kubernetes.io/memory-pressure" {
			keptPressure = true
		}
	}
	if !keptPressure {
		t.Fatalf("taints = %v, dropped the taint added since the read", got.Spec.Taints)
	}
}

// The scenario the reservation exists for: both M4 guest slots are held
// by 6 vCPU jobs, a 12 vCPU Pod has waited past the grace period, and no
// coincidence of two simultaneously-free slots is going to arrive on its
// own while small jobs keep landing.
func TestReservation_HoldsAHostForAStarvedShape(t *testing.T) {
	pool := largePool()
	node := m4Node("m4-0")
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)

	r := reservationReconciler(pool, smallPool(), node, m4Node("m4-1"), starved,
		placedPod("small-0", "macos-26-6", "m4-0", "acme"),
		placedPod("small-1", "macos-26-6", "m4-0", "acme"),
		// m4-1 keeps the fleet above the last-host floor and is busier,
		// so m4-0 stays the host that converges soonest.
		placedPod("small-2", "macos-26-6", "m4-1", "acme"),
		placedPod("small-3", "macos-26-6", "m4-1", "acme"),
		placedPod("small-4", "macos-26-6", "m4-1", "acme"),
	)

	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	got := nodeByName(t, r, "m4-0")
	if !isReserved(got) {
		t.Fatalf("node was not reserved: %+v", got.Spec.Taints)
	}
	for _, taint := range got.Spec.Taints {
		if taint.Key == podtemplate.ReservationTaintKey {
			if taint.Value != podtemplate.ReservationValue(pool.Name) {
				t.Errorf("taint value = %q, want the starved pool", taint.Value)
			}
			if taint.Effect != corev1.TaintEffectNoSchedule {
				t.Errorf("taint effect = %q, want NoSchedule so running jobs survive", taint.Effect)
			}
		}
	}
	if got.Annotations[reservationAtAnnotation] == "" {
		t.Error("reservation must be stamped so it can time out")
	}
}

// A Pod that has only just been created is waiting for the scheduler,
// not starved. Draining a host for it would be expensive and wrong.
func TestReservation_WaitsOutTheGracePeriod(t *testing.T) {
	pool := largePool()
	node := m4Node("m4-0")
	fresh := pendingPod("large-0", pool.Name, 10*time.Second)

	r := reservationReconciler(pool, smallPool(), node, fresh)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*fresh}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if isReserved(nodeByName(t, r, "m4-0")) {
		t.Fatal("a Pod inside the grace period must not trigger a drain")
	}
}

// Only idle Pods are retired, and only those belonging to other pools.
// A Pod running a customer job is waited out, never evicted.
func TestReservation_RetiresIdlePodsButNeverRunningJobs(t *testing.T) {
	pool := largePool()
	node := m4Node("m4-0")
	node.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  podtemplate.ReservationValue(pool.Name),
		Effect: corev1.TaintEffectNoSchedule,
	}}
	node.Annotations = map[string]string{reservationAtAnnotation: reservationNow.Format(time.RFC3339)}

	starved := pendingPod("large-0", pool.Name, 5*time.Minute)
	idle := placedPod("small-idle", "macos-26-6", "m4-0", "")
	owned := placedPod("small-owned", "macos-26-6", "m4-0", "acme")

	r := reservationReconciler(pool, smallPool(), node, starved, idle, owned)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	remaining := &corev1.PodList{}
	if err := r.List(context.Background(), remaining, client.InNamespace("runners")); err != nil {
		t.Fatalf("list pods: %v", err)
	}
	names := map[string]bool{}
	for i := range remaining.Items {
		names[remaining.Items[i].Name] = true
	}

	if names["small-idle"] {
		t.Error("an idle Pod of another pool should have been retired to clear the seat")
	}
	if !names["small-owned"] {
		t.Error("a Pod running a customer job must never be evicted by a reservation")
	}
}

// Once the pool is served the host goes back into general circulation.
func TestReservation_ReleasesWhenThePoolIsServed(t *testing.T) {
	pool := largePool()
	node := m4Node("m4-0")
	node.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  podtemplate.ReservationValue(pool.Name),
		Effect: corev1.TaintEffectNoSchedule,
	}}
	node.Annotations = map[string]string{reservationAtAnnotation: reservationNow.Format(time.RFC3339)}

	placed := placedPod("large-0", pool.Name, "m4-0", "acme")

	r := reservationReconciler(pool, smallPool(), node, placed)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*placed}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if isReserved(nodeByName(t, r, "m4-0")) {
		t.Fatal("reservation should be released once the pool has its seat")
	}
}

// A reservation waiting on a six-hour job must not hold the host
// forever; the seats already cleared are worth more back in circulation.
func TestReservation_ReleasesOnTimeout(t *testing.T) {
	pool := largePool()
	node := m4Node("m4-0")
	node.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  podtemplate.ReservationValue(pool.Name),
		Effect: corev1.TaintEffectNoSchedule,
	}}
	node.Annotations = map[string]string{
		reservationAtAnnotation: reservationNow.Add(-reservationTimeout - time.Minute).Format(time.RFC3339),
	}
	starved := pendingPod("large-0", pool.Name, time.Hour)

	r := reservationReconciler(pool, smallPool(), node, starved)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if isReserved(nodeByName(t, r, "m4-0")) {
		t.Fatal("an expired reservation should have been released")
	}
}

// Hosts too small to ever seat the shape are not drained: no amount of
// waiting makes an M2-L fit a 12 vCPU guest.
func TestReservation_SkipsHostsThatCouldNeverSeatTheShape(t *testing.T) {
	pool := largePool()
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)

	r := reservationReconciler(pool, smallPool(), m2Node("m2-0"), m2Node("m2-1"), starved)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	for _, name := range []string{"m2-0", "m2-1"} {
		if isReserved(nodeByName(t, r, name)) {
			t.Fatalf("%s cannot seat the shape and must not be drained", name)
		}
	}
}

// Every reservation is capacity withdrawn from the small shapes, so only
// one host is held at a time across the whole fleet.
func TestReservation_HoldsAtMostOneHostFleetWide(t *testing.T) {
	pool := largePool()
	held := m4Node("m4-0")
	held.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  "some-other-pool",
		Effect: corev1.TaintEffectNoSchedule,
	}}
	free := m4Node("m4-1")
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)

	r := reservationReconciler(pool, smallPool(), held, free, starved)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if isReserved(nodeByName(t, r, "m4-1")) {
		t.Fatal("a second concurrent reservation would take a quarter of the fleet offline")
	}
}

// A macOS shape that takes a whole host is served one drain per host like a
// Linux large shape, so it may hold a host per Pod to place too: on
// 2026-12-17 the rack's two 16 vCPU pools took its one reservation in turn
// and their jobs waited up to 14 minutes. A fleet keeps three quarters of
// its hosts unreserved, so a small one keeps a single reservation.
func TestReservation_WholeHostMacOSPoolHoldsAHostPerPodToPlace(t *testing.T) {
	for _, tc := range []struct {
		name  string
		hosts int
		want  int
	}{
		{name: "rack-sized fleet", hosts: 8, want: 2},
		{name: "small fleet", hosts: 4, want: 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			pool := largePool()
			held := m4Node("m4-0")
			held.Spec.Taints = []corev1.Taint{{
				Key:    podtemplate.ReservationTaintKey,
				Value:  podtemplate.ReservationValue(pool.Name),
				Effect: corev1.TaintEffectNoSchedule,
			}}
			held.Annotations = map[string]string{reservationAtAnnotation: reservationNow.Add(-time.Minute).Format(time.RFC3339)}
			objects := []client.Object{pool, smallPool(), held}
			for i := 1; i < tc.hosts; i++ {
				objects = append(objects, m4Node(fmt.Sprintf("m4-%d", i)))
			}
			var pods []corev1.Pod
			for i := 0; i < 2; i++ {
				pod := pendingPod(fmt.Sprintf("large-%d", i), pool.Name, 5*time.Minute)
				objects = append(objects, pod)
				pods = append(pods, *pod)
			}

			r := reservationReconciler(objects...)
			if err := r.reconcileReservation(context.Background(), pool, pods); err != nil {
				t.Fatalf("reconcileReservation: %v", err)
			}

			var nodes corev1.NodeList
			if err := r.List(context.Background(), &nodes); err != nil {
				t.Fatal(err)
			}
			if got := len(reservedNodes(nodes.Items, podtemplate.ReservationValue(pool.Name))); got != tc.want {
				t.Fatalf("pool holds %d hosts, want %d", got, tc.want)
			}
		})
	}
}

func heldLinuxNode(name, pool string, age time.Duration) *corev1.Node {
	node := ax162Node(name)
	node.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  podtemplate.ReservationValue(pool),
		Effect: corev1.TaintEffectNoSchedule,
	}}
	node.Annotations = map[string]string{reservationAtAnnotation: reservationNow.Add(-age).Format(time.RFC3339)}
	return node
}

// A large-shape pool needs a whole host per Pod, so one reservation at a
// time serves a burst one drain after another: 2026-12-11 07:36, the last
// 5 of Carousell's 15 16vcpu-32gb jobs waited 437 to 1,073 s. It takes a
// host per Pod still to place, up to maxParallelReservations fleet-wide;
// every other pool keeps the fleet's one reservation.
func TestReservation_LargeShapePoolHoldsAHostPerPodToPlace(t *testing.T) {
	for _, tc := range []struct {
		name       string
		largeShape bool
		pending    int
		othersHeld int
		want       int
	}{
		{name: "large shape with two Pods to place", largeShape: true, pending: 2, want: 2},
		{name: "large shape with one Pod to place", largeShape: true, pending: 1, want: 1},
		{name: "pool outside the large-shape group", largeShape: false, pending: 2, want: 1},
		{name: "fleet already at the parallel cap", largeShape: true, pending: 3, othersHeld: 2, want: 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			pool := linuxLargePool()
			pool.Spec.LargeShapeHosts = tc.largeShape
			objects := []client.Object{pool, linuxSmallPool(), heldLinuxNode("bm-0", pool.Name, time.Minute)}
			for i := 1; i <= 4; i++ {
				name := fmt.Sprintf("bm-%d", i)
				if i <= tc.othersHeld {
					objects = append(objects, heldLinuxNode(name, linuxSmallPoolName, time.Minute))
					continue
				}
				objects = append(objects, ax162Node(name))
			}
			var pods []corev1.Pod
			for i := 0; i < tc.pending; i++ {
				pod := pendingPod(fmt.Sprintf("large-%d", i), pool.Name, 5*time.Minute)
				objects = append(objects, pod)
				pods = append(pods, *pod)
			}

			r := reservationReconciler(objects...)
			if err := r.reconcileReservation(context.Background(), pool, pods); err != nil {
				t.Fatalf("reconcileReservation: %v", err)
			}

			var nodes corev1.NodeList
			if err := r.List(context.Background(), &nodes); err != nil {
				t.Fatal(err)
			}
			if got := len(reservedNodes(nodes.Items, podtemplate.ReservationValue(pool.Name))); got != tc.want {
				t.Fatalf("pool holds %d hosts, want %d", got, tc.want)
			}
		})
	}
}

// A large-shape pool's warm spare reserves only within the labelled group, so
// it does not retire small runners on a shared host for a runner no job waits
// for (2026-12-11 10:34: a 16vcpu-64gb spare reserved xnmp9 and six idle
// small runners went). A queued job still reserves a shared host.
func TestReservation_LargeShapeWarmSpareStaysInTheGroup(t *testing.T) {
	for _, tc := range []struct {
		name   string
		queued int32
		want   bool
	}{
		{name: "warm spare", queued: 0, want: false},
		{name: "queued job", queued: 1, want: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			pool := linuxLargePool()
			pool.Spec.LargeShapeHosts = true
			labelled := ax162Node("bm-0")
			labelled.Labels[podtemplate.LargeShapeHostLabel] = "true"
			starved := pendingPod("large-0", pool.Name, 5*time.Minute)
			r := reservationReconciler(pool, linuxSmallPool(), labelled, ax162Node("bm-1"), starved,
				placedPod("other-large-busy", pool.Name+"-images", "bm-0", "acme"),
			)
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
				_ = json.NewEncoder(w).Encode(scaling.Signals{Queued: tc.queued})
			}))
			defer server.Close()
			token := filepath.Join(t.TempDir(), "token")
			if err := os.WriteFile(token, []byte("test-token"), 0o600); err != nil {
				t.Fatal(err)
			}
			r.SignalsClient = scaling.NewClient(server.URL)
			r.SignalsClient.TokenPath = token

			if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
				t.Fatalf("reconcileReservation: %v", err)
			}
			if got := isReserved(nodeByName(t, r, "bm-1")); got != tc.want {
				t.Fatalf("shared bm-1 reserved = %v, want %v", got, tc.want)
			}
		})
	}
}

// A Pod of a pool holding several hosts can land elsewhere. The hosts it
// no longer needs go back at once, newest first, instead of each waiting
// out its timeout.
func TestReservation_ReleasesHostsBeyondThePodsToPlace(t *testing.T) {
	pool := linuxLargePool()
	pool.Spec.LargeShapeHosts = true
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)

	r := reservationReconciler(pool, linuxSmallPool(), starved, ax162Node("bm-2"),
		heldLinuxNode("bm-0", pool.Name, 4*time.Minute),
		heldLinuxNode("bm-1", pool.Name, time.Minute),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if !isReserved(nodeByName(t, r, "bm-0")) {
		t.Fatal("the older host, which has drained longest, should stay held")
	}
	if isReserved(nodeByName(t, r, "bm-1")) {
		t.Fatal("a host beyond the pool's one Pod to place should go back")
	}
}

// Once the fleet's first reservation is out, a small pool starved longer
// cannot take another, so a large-shape pool does not yield to it.
func TestReservation_ParallelReservationSkipsASiblingThatCannotTakeIt(t *testing.T) {
	small := starvedSince(linuxSmallPool(), 45*time.Minute)
	small.Spec.Replicas = 1
	large := starvedSince(linuxLargePool(), 5*time.Minute)
	large.Spec.LargeShapeHosts = true
	starved := []*corev1.Pod{pendingPod("large-0", large.Name, 5*time.Minute), pendingPod("large-1", large.Name, 5*time.Minute)}

	r := reservationReconciler(large, small, starved[0], starved[1],
		heldLinuxNode("ax-0", large.Name, time.Minute), ax162Node("ax-1"), ax162Node("ax-2"),
	)
	if err := r.reconcileReservation(context.Background(), large, []corev1.Pod{*starved[0], *starved[1]}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if !isReserved(nodeByName(t, r, "ax-1")) && !isReserved(nodeByName(t, r, "ax-2")) {
		t.Fatal("yielded a parallel reservation to a small pool that cannot take it")
	}
}

// A half-host shape with queued jobs takes parallel reservations past the
// fleet's first, one host per two Pods to place (2026-12-23 16:00: 16 vCPU
// held all three while 8vcpu-32gb waited 7.5 minutes for the first). Its
// candidate pool keeps to the first, and a warm spare takes no extra host.
func TestReservationRoom_HalfHostShapeTakesParallelHosts(t *testing.T) {
	pair := func() *tuistv1.RunnerPool {
		pool := linuxMidPool()
		pool.Name = "runner-pool-linux-8vcpu-32gb"
		pool.Spec.PairOnHost = true
		return pool
	}
	other := heldLinuxNode("ax-0", "runner-pool-linux-16vcpu-64gb", time.Minute)
	for _, tc := range []struct {
		name     string
		pool     *tuistv1.RunnerPool
		held     int
		unplaced int
		backed   bool
		want     bool
	}{
		{name: "second host for three Pods", pool: pair(), unplaced: 3, backed: true, want: true},
		{name: "one host seats both Pods", pool: pair(), held: 1, unplaced: 2, backed: true},
		{name: "warm spare", pool: pair(), unplaced: 3},
		{name: "candidate", pool: func() *tuistv1.RunnerPool {
			p := pair()
			p.Labels = map[string]string{runnerImageCandidateLabel: "true"}
			return p
		}(), unplaced: 3, backed: true},
		{name: "full-host shape without largeShapeHosts", pool: linuxMidPool(), unplaced: 3, backed: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			nodes := []corev1.Node{*other}
			for i := range tc.held {
				nodes = append(nodes, *heldLinuxNode(fmt.Sprintf("ax-h%d", i), tc.pool.Name, time.Minute))
			}
			nodes = append(nodes, *ax162Node("ax-free"))
			if got := reservationRoom(tc.pool, nodes, tc.unplaced, tc.backed); got != tc.want {
				t.Errorf("reservationRoom = %t, want %t", got, tc.want)
			}
		})
	}
}

// The host that converges soonest is the one with fewest customer jobs
// to wait out; ties break on name so a reservation does not wander.
func TestReservation_PrefersTheHostThatConvergesSoonest(t *testing.T) {
	pool := largePool()
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)

	r := reservationReconciler(pool, smallPool(), m4Node("m4-busy"), m4Node("m4-quiet"), starved,
		placedPod("job-0", "macos-26-6", "m4-busy", "acme"),
		placedPod("job-1", "macos-26-6", "m4-busy", "acme"),
		placedPod("idle-0", "macos-26-6", "m4-quiet", ""),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if !isReserved(nodeByName(t, r, "m4-quiet")) {
		t.Error("should reserve the host whose seats are only held by idle Pods")
	}
	if isReserved(nodeByName(t, r, "m4-busy")) {
		t.Error("should not reserve the host with two customer jobs to wait out")
	}
}

// Between hosts that converge equally soon, the one already holding the
// pool's golden image wins, so the starved job clones instead of pulling.
func TestReservation_PrefersAHostHoldingThePoolsImage(t *testing.T) {
	pool := largePool()
	pool.Spec.Image = "ghcr.io/tuist/tuist-runner:macos-26-1-1"
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)
	warm := m4Node("m4-b")
	warm.Labels[podtemplate.GoldenNodeAffinityKey(pool.Spec.Image)] = "true"

	r := reservationReconciler(pool, smallPool(), m4Node("m4-a"), warm, starved,
		placedPod("idle-a", "macos-26-6", "m4-a", ""),
		placedPod("idle-b", "macos-26-6", "m4-b", ""),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if !isReserved(nodeByName(t, r, "m4-b")) {
		t.Error("should reserve the host that already holds the pool's image")
	}
	if isReserved(nodeByName(t, r, "m4-a")) {
		t.Error("should not reserve the host that would have to pull the image")
	}
}

// Between hosts that converge equally soon and hold the image, the one
// holding the queued job's cache volumes wins, so the job starts them warm
// instead of on the host name order would pick.
func TestReservation_PrefersAHostHoldingTheQueuedJobsVolumes(t *testing.T) {
	pool := largePool()
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)

	r := reservationReconciler(pool, smallPool(), m4Node("m4-a"), m4Node("m4-b"), starved,
		placedPod("idle-a", "macos-26-6", "m4-a", ""),
		placedPod("idle-b", "macos-26-6", "m4-b", ""),
	)
	r.SignalsClient = signalsClientServing(t, scaling.Signals{Fleet: pool.Name, Queued: 1, PreferredNodes: []string{"m4-b"}})
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if !isReserved(nodeByName(t, r, "m4-b")) {
		t.Error("should reserve the host holding the queued job's cache volumes")
	}
	if isReserved(nodeByName(t, r, "m4-a")) {
		t.Error("should not reserve the host where the job would start its volumes empty")
	}
}

func TestReservation_WarmSpareCachePlacement(t *testing.T) {
	for _, tc := range []struct {
		name       string
		signals    scaling.Signals
		goldenA    bool
		busyB      bool
		unhealthyB bool
		want       string
	}{
		{name: "recent holder before a job arrives", signals: scaling.Signals{RecentPreferredNodes: []string{"m4-b"}}, want: "m4-b"},
		{name: "queued beats recent", signals: scaling.Signals{Queued: 1, PreferredNodes: []string{"m4-a"}, RecentPreferredNodes: []string{"m4-b"}}, want: "m4-a"},
		{name: "queued without a holder does not speculate", signals: scaling.Signals{Queued: 1, RecentPreferredNodes: []string{"m4-b"}}, want: "m4-a"},
		{name: "golden beats recent", signals: scaling.Signals{RecentPreferredNodes: []string{"m4-b"}}, goldenA: true, want: "m4-a"},
		{name: "convergence beats recent", signals: scaling.Signals{RecentPreferredNodes: []string{"m4-b"}}, busyB: true, want: "m4-a"},
		{name: "health beats recent", signals: scaling.Signals{RecentPreferredNodes: []string{"m4-b"}}, unhealthyB: true, want: "m4-a"},
		{name: "older server retains name order", want: "m4-a"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			pool := largePool()
			pool.Spec.Image = "ghcr.io/tuist/runner:test"
			a, b := m4Node("m4-a"), m4Node("m4-b")
			if tc.goldenA {
				a.Labels[podtemplate.GoldenNodeAffinityKey(pool.Spec.Image)] = "true"
			}
			if tc.unhealthyB {
				b.Spec.Unschedulable = true
			}
			owner := ""
			if tc.busyB {
				owner = "acme"
			}
			starved := pendingPod("large-0", pool.Name, 5*time.Minute)
			r := reservationReconciler(pool, smallPool(), a, b, m4Node("m4-c"), starved,
				placedPod("idle-a", "macos-26-6", a.Name, ""),
				placedPod("runner-b", "macos-26-6", b.Name, owner),
			)
			tc.signals.Fleet = pool.Name
			r.SignalsClient = signalsClientServing(t, tc.signals)
			if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
				t.Fatal(err)
			}
			for _, name := range []string{a.Name, b.Name, "m4-c"} {
				if got := isReserved(nodeByName(t, r, name)); got != (name == tc.want) {
					t.Errorf("node %s reserved = %v, want reservation on %s", name, got, tc.want)
				}
			}
		})
	}
}

func TestReservation_LogsThePlacementAlternatives(t *testing.T) {
	pool := largePool()
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)
	cordoned := m4Node("m4-c")
	cordoned.Spec.Unschedulable = true
	r := reservationReconciler(pool, smallPool(), m4Node("m4-a"), m4Node("m4-b"), cordoned, starved)
	r.SignalsClient = signalsClientServing(t, scaling.Signals{RecentPreferredNodes: []string{"m4-b", "m4-c"}})
	var output bytes.Buffer
	ctx := log.IntoContext(context.Background(), zap.New(zap.WriteTo(&output), zap.UseDevMode(false)))
	if err := r.reconcileReservation(ctx, pool, []corev1.Pod{*starved}); err != nil {
		t.Fatal(err)
	}
	var decision struct {
		Node         string           `json:"node"`
		Backed       bool             `json:"backed"`
		CacheSignals string           `json:"cacheSignals"`
		Candidates   []map[string]any `json:"candidates"`
		Recent       map[string]bool  `json:"recentVolumeHolders"`
	}
	if err := json.Unmarshal(bytes.TrimSpace(output.Bytes()), &decision); err != nil {
		t.Fatalf("decode reservation log: %v: %s", err, output.String())
	}
	if decision.Node != "m4-b" || decision.Backed || decision.CacheSignals != "available" || !decision.Recent["m4-c"] {
		t.Fatalf("missing decision context: %+v", decision)
	}
	if len(decision.Candidates) != 3 {
		t.Fatalf("missing alternatives: %+v", decision.Candidates)
	}
	for _, candidate := range decision.Candidates {
		if candidate["node"] == "m4-b" && (candidate["recentVolumeHolder"] != true || candidate["clearsAtOnce"] != true || candidate["excluded"] != "") {
			t.Errorf("missing selected holder ranking: %+v", candidate)
		}
		if candidate["node"] == "m4-c" && candidate["excluded"] == "" {
			t.Errorf("missing reason holder was excluded: %+v", candidate)
		}
	}
}

// Between hosts that converge equally soon and hold the image, the one with
// no macOS sandbox session wins: a session resumes only on its own Mac.
func TestReservation_PrefersAHostHoldingNoSandboxSession(t *testing.T) {
	pool := largePool()
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)
	held := m4Node("m4-a")
	held.Labels[podtemplate.MacosSandboxSessionsLabel] = "true"

	r := reservationReconciler(pool, smallPool(), held, m4Node("m4-b"), starved,
		placedPod("idle-a", "macos-26-6", "m4-a", ""),
		placedPod("idle-b", "macos-26-6", "m4-b", ""),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if !isReserved(nodeByName(t, r, "m4-b")) {
		t.Error("should reserve the host holding no sandbox session")
	}
	if isReserved(nodeByName(t, r, "m4-a")) {
		t.Error("should not reserve the host whose session can resume only there")
	}
}

// A native sandbox execution holds its slot until the session ends, so a host
// running one can never seat a shape that needs the whole host. Production,
// 2026-12-02 17:40: the 16 vCPU pool reserved such a host and held it to the
// timeout while its Pods stayed Pending.
func TestReservation_SkipsAHostAMacOSSandboxExecutionHolds(t *testing.T) {
	pool := largePool()
	requesting := func(pod *corev1.Pod, cpu int64) *corev1.Pod {
		pod.Spec.Containers = []corev1.Container{{Name: "vm", Resources: corev1.ResourceRequirements{Requests: corev1.ResourceList{
			corev1.ResourceCPU: *resource.NewQuantity(cpu, resource.DecimalSI),
		}}}}
		return pod
	}
	starved := requesting(pendingPod("large-0", pool.Name, 5*time.Minute), 12)
	execution := requesting(&corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Name: "macos-sbx-0", Namespace: "tuist-sandboxes", Labels: map[string]string{macosSandboxRole: "execution"}},
		Spec:       corev1.PodSpec{NodeName: "m4-a"},
		Status:     corev1.PodStatus{Phase: corev1.PodRunning},
	}, 6)

	r := reservationReconciler(pool, smallPool(), m4Node("m4-a"), m4Node("m4-b"), starved, execution,
		requesting(placedPod("idle-a", "macos-26-6", "m4-a", ""), 6),
		requesting(placedPod("idle-b", "macos-26-6", "m4-b", ""), 6),
	)
	r.SandboxesNamespace = "tuist-sandboxes"
	// Demand for the queued job, and the sandbox reclaim a reservation of
	// m4-a would publish before tainting it.
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.Method == http.MethodPost {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		_ = json.NewEncoder(w).Encode(scaling.Signals{Queued: 1})
	}))
	defer server.Close()
	token := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(token, []byte("test-token"), 0o600); err != nil {
		t.Fatal(err)
	}
	r.SignalsClient = scaling.NewClient(server.URL)
	r.SignalsClient.TokenPath = token
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if isReserved(nodeByName(t, r, "m4-a")) {
		t.Error("m4-a was reserved although its sandbox execution leaves no room for the shape")
	}
	if !isReserved(nodeByName(t, r, "m4-b")) {
		t.Error("m4-b seats the shape once its idle runner is retired and should be reserved")
	}
}

// Holding the image never outranks convergence: waiting on a customer job
// can take longer than a pull.
func TestReservation_PrefersConvergenceOverTheImage(t *testing.T) {
	pool := largePool()
	pool.Spec.Image = "ghcr.io/tuist/tuist-runner:macos-26-1-1"
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)
	warm := m4Node("m4-a")
	warm.Labels[podtemplate.GoldenNodeAffinityKey(pool.Spec.Image)] = "true"

	r := reservationReconciler(pool, smallPool(), warm, m4Node("m4-b"), starved,
		placedPod("job-a", "macos-26-6", "m4-a", "acme"),
		placedPod("idle-b", "macos-26-6", "m4-b", ""),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if !isReserved(nodeByName(t, r, "m4-b")) {
		t.Error("should reserve the host with no customer job to wait out")
	}
}

// Linux fleets opt out: those hosts are far larger than any shape, so a
// shape never needs one drained to fit.
// The Linux equivalent of the scenario above. A 64 GiB shape costs a
// third of an AX162-R, so it needs a contiguous third of a host that a
// trickle of 8 GiB Pods keeps carving up — the same starvation the macOS
// 12 vCPU shape hits, at a different granularity.
func TestReservation_HoldsALinuxHostForAStarvedShape(t *testing.T) {
	pool := linuxLargePool()
	node := ax162Node("bm-0")
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)

	r := reservationReconciler(pool, linuxSmallPool(), node, ax162Node("bm-1"), starved,
		placedPod("small-0", linuxSmallPoolName, "bm-0", "acme"),
		// bm-1 keeps the fleet above the last-host floor and is busier,
		// so bm-0 stays the host that converges soonest.
		placedPod("small-1", linuxSmallPoolName, "bm-1", "acme"),
		placedPod("small-2", linuxSmallPoolName, "bm-1", "acme"),
	)

	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	got := nodeByName(t, r, "bm-0")
	if !isReserved(got) {
		t.Fatalf("node was not reserved: %+v", got.Spec.Taints)
	}
	for _, taint := range got.Spec.Taints {
		if taint.Key != podtemplate.ReservationTaintKey {
			continue
		}
		if taint.Value != podtemplate.ReservationValue(pool.Name) {
			t.Errorf("taint value = %q, want the starved pool", taint.Value)
		}
		// NoSchedule and not NoExecute: the drain is progressive. Jobs
		// already running on the host finish and free their memory, and
		// the starved Pod lands as soon as its shape fits.
		if taint.Effect != corev1.TaintEffectNoSchedule {
			t.Errorf("taint effect = %q, want NoSchedule so running jobs survive", taint.Effect)
		}
	}
}

// A pool addresses its fleet by the labels its own Pods select on:
// `tuist.dev/fleet` on darwin, `node.cluster.x-k8s.io/pool` on linux.
// Both fleets live in one cluster and nothing stops an operator naming
// them alike, so the two hosts here carry the SAME fleet value under
// their respective labels. A selector keyed on the fleet name alone
// would hand each platform the other's host to drain.
func TestFleetNodes_AddressEachPlatformsHostsSeparately(t *testing.T) {
	mac := m4Node("m4-0")
	mac.Labels[macosFleetLabel] = linuxReservationFleet
	bare := ax162Node("bm-0")

	macPool := largePool()
	macPool.Spec.FleetSelector = linuxReservationFleet

	r := reservationReconciler(macPool, linuxLargePool(), mac, bare)

	linuxNodes, err := r.fleetNodes(context.Background(), linuxLargePool())
	if err != nil {
		t.Fatalf("fleetNodes(linux): %v", err)
	}
	if got := nodeNames(linuxNodes); len(got) != 1 || got[0] != "bm-0" {
		t.Errorf("linux fleet = %v, want just the bare-metal host", got)
	}

	macNodes, err := r.fleetNodes(context.Background(), macPool)
	if err != nil {
		t.Fatalf("fleetNodes(darwin): %v", err)
	}
	if got := nodeNames(macNodes); len(got) != 1 || got[0] != "m4-0" {
		t.Errorf("darwin fleet = %v, want just the Mac mini", got)
	}
}

func nodeNames(nodes []corev1.Node) []string {
	names := make([]string, 0, len(nodes))
	for i := range nodes {
		names = append(names, nodes[i].Name)
	}
	return names
}

// The drain is what makes the reservation useful on Linux, where a host
// carries many small Pods rather than two. `isIdle` reads the poller's
// exit, so an unclaimed Pod is retired and a claimed one is waited out.
func TestReservation_RetiresIdleLinuxPodsButNeverRunningJobs(t *testing.T) {
	pool := linuxLargePool()
	node := ax162Node("bm-0")
	node.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  podtemplate.ReservationValue(pool.Name),
		Effect: corev1.TaintEffectNoSchedule,
	}}
	node.Annotations = map[string]string{reservationAtAnnotation: reservationNow.Format(time.RFC3339)}

	starved := pendingPod("large-0", pool.Name, 5*time.Minute)
	idle := placedPod("small-idle", linuxSmallPoolName, "bm-0", "")
	owned := placedPod("small-owned", linuxSmallPoolName, "bm-0", "acme")

	r := reservationReconciler(pool, linuxSmallPool(), node, starved, idle, owned)
	// The large Pod binds only once the retired runner leaves the API, so the
	// retire drops it at once rather than waiting out Kata's teardown.
	graces := map[string]*int64{}
	r.Client = interceptor.NewClient(r.Client.(client.WithWatch), interceptor.Funcs{
		Delete: func(ctx context.Context, cl client.WithWatch, obj client.Object, opts ...client.DeleteOption) error {
			if _, ok := obj.(*corev1.Pod); ok {
				graces[obj.GetName()] = (&client.DeleteOptions{}).ApplyOptions(opts).GracePeriodSeconds
			}
			return cl.Delete(ctx, obj, opts...)
		},
	})
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}
	if grace, ok := graces["small-idle"]; !ok || grace == nil || *grace != 0 {
		t.Errorf("small-idle delete grace = %v, want 0", grace)
	}

	remaining := &corev1.PodList{}
	if err := r.List(context.Background(), remaining, client.InNamespace("runners")); err != nil {
		t.Fatalf("list pods: %v", err)
	}
	names := map[string]bool{}
	for i := range remaining.Items {
		names[remaining.Items[i].Name] = true
	}

	if names["small-idle"] {
		t.Error("an idle Pod of another pool should have been retired to clear memory")
	}
	if !names["small-owned"] {
		t.Error("a Pod running a customer job must never be evicted by a reservation")
	}
}

// A reservation taints a host NoSchedule for every pool but its own, so
// on a single-host fleet it stops job dispatch outright until it clears.
// The granularity guard does not catch this on Linux: a 64 GB shape
// genuinely IS coarser than its siblings on one big host, so it passes
// that test and would close the fleet. Reachable in practice — the
// Linux fleet is small and moving to smaller boxes.
// A reservation releases the moment its Pod binds, so the seat it just
// produced is exposed to the next reservation on the same host while
// dispatch is still reaching for it.
func TestReservation_DoesNotRetireAFreshlySeatedPod(t *testing.T) {
	pool := linuxLargePool()
	node := ax162Node("bm-0")
	node.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  podtemplate.ReservationValue(pool.Name),
		Effect: corev1.TaintEffectNoSchedule,
	}}
	node.Annotations = map[string]string{reservationAtAnnotation: reservationNow.Format(time.RFC3339)}

	starved := pendingPod("large-0", pool.Name, 5*time.Minute)
	fresh := seatedPod("small-fresh", linuxSmallPoolName, "bm-0", reservationNow.Add(-30*time.Second))
	stale := seatedPod("small-stale", linuxSmallPoolName, "bm-0", reservationNow.Add(-10*time.Minute))

	r := reservationReconciler(pool, linuxSmallPool(), node, starved, fresh, stale)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	remaining := &corev1.PodList{}
	if err := r.List(context.Background(), remaining, client.InNamespace("runners")); err != nil {
		t.Fatalf("list pods: %v", err)
	}
	names := map[string]bool{}
	for i := range remaining.Items {
		names[remaining.Items[i].Name] = true
	}

	if !names["small-fresh"] {
		t.Error("a Pod seated within the grace period must survive: dispatch has not had a chance to claim it")
	}
	if names["small-stale"] {
		t.Error("a Pod idle since well before the grace period should still be retired")
	}
}

func macOSPod(pod *corev1.Pod) *corev1.Pod {
	pod.Spec.NodeSelector = map[string]string{"kubernetes.io/os": "darwin"}
	return pod
}

// provisioningMacOSPod is bound to a host whose tart-kubelet is still
// pulling the image or creating the VM: Pending, with only the scheduler's
// PodScheduled condition on it.
func provisioningMacOSPod(name, pool, node string, boundAt time.Time) *corev1.Pod {
	pod := macOSPod(seatedPod(name, pool, node, boundAt))
	pod.Status.Phase = corev1.PodPending
	return pod
}

// bootedMacOSPod's VM is up. tart-kubelet has replaced its conditions and
// stamped the VM start as the Pod's start time.
func bootedMacOSPod(name, pool, node string, vmStartedAt time.Time) *corev1.Pod {
	pod := macOSPod(placedPod(name, pool, node, ""))
	startedAt := metav1.NewTime(vmStartedAt)
	pod.Status.StartTime = &startedAt
	return pod
}

func reservedM4Node(name string, pool *tuistv1.RunnerPool) *corev1.Node {
	node := m4Node(name)
	node.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  podtemplate.ReservationValue(pool.Name),
		Effect: corev1.TaintEffectNoSchedule,
	}}
	node.Annotations = map[string]string{reservationAtAnnotation: reservationNow.Format(time.RFC3339)}
	return node
}

func remainingPodNames(t *testing.T, r *RunnerPoolReconciler) map[string]bool {
	t.Helper()
	remaining := &corev1.PodList{}
	if err := r.List(context.Background(), remaining, client.InNamespace("runners")); err != nil {
		t.Fatalf("list pods: %v", err)
	}
	names := map[string]bool{}
	for i := range remaining.Items {
		names[remaining.Items[i].Name] = true
	}
	return names
}

// A cold image pull keeps a macOS Pod Pending for many minutes after it
// binds. Retiring it then throws the pull away while the job it was created
// for waits for a replacement to pull again.
func TestReservation_DoesNotRetireAMacOSPodStillCreatingItsVM(t *testing.T) {
	pool := largePool()
	node := reservedM4Node("m4-0", pool)
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)
	pulling := provisioningMacOSPod("small-pulling", "macos-26-6", "m4-0", reservationNow.Add(-14*time.Minute))
	wedged := provisioningMacOSPod("small-wedged", "macos-26-6", "m4-0", reservationNow.Add(-macOSProvisioningGrace-time.Minute))

	r := reservationReconciler(pool, smallPool(), node, starved, pulling, wedged)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	names := remainingPodNames(t, r)
	if !names["small-pulling"] {
		t.Error("a macOS Pod still creating its VM must not be retired")
	}
	if names["small-wedged"] {
		t.Error("a macOS Pod that has not come up within the provisioning grace should be retired")
	}
}

// The VM is up, but the guest has not had time to claim the job queued for
// it. Retiring it now loses the job's seat just as it is about to be used.
func TestReservation_DoesNotRetireAMacOSPodThatJustBooted(t *testing.T) {
	pool := largePool()
	node := reservedM4Node("m4-0", pool)
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)
	booted := bootedMacOSPod("small-booted", "macos-26-6", "m4-0", reservationNow.Add(-time.Minute))
	warm := bootedMacOSPod("small-warm", "macos-26-6", "m4-0", reservationNow.Add(-time.Hour))

	r := reservationReconciler(pool, smallPool(), node, starved, booted, warm)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	names := remainingPodNames(t, r)
	if !names["small-booted"] {
		t.Error("a macOS Pod whose VM just started must get its first dispatch poll")
	}
	if names["small-warm"] {
		t.Error("a macOS Pod idle long after booting should still be retired")
	}
}

// A host whose idle Pod is still creating its VM cannot be cleared straight
// away, so it must not rank as the host that converges soonest.
func TestReservation_PrefersAHostWithoutAProvisioningPod(t *testing.T) {
	pool := largePool()
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)

	r := reservationReconciler(pool, smallPool(), m4Node("m4-0"), m4Node("m4-1"), starved,
		provisioningMacOSPod("small-pulling", "macos-26-6", "m4-0", reservationNow.Add(-5*time.Minute)),
		bootedMacOSPod("small-warm", "macos-26-6", "m4-1", reservationNow.Add(-time.Hour)),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if isReserved(nodeByName(t, r, "m4-0")) {
		t.Error("the host with a Pod still creating its VM should not be reserved")
	}
	if !isReserved(nodeByName(t, r, "m4-1")) {
		t.Error("the host whose idle Pod can be retired now should be reserved")
	}
}

func TestReservation_NeverTakesTheFleetsLastHost(t *testing.T) {
	pool := linuxLargePool()
	node := ax162Node("bm-0")
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)

	r := reservationReconciler(pool, linuxSmallPool(), node, starved,
		placedPod("small-0", linuxSmallPoolName, "bm-0", "acme"),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if isReserved(nodeByName(t, r, "bm-0")) {
		t.Fatal("reserving the fleet's only host closes it to every pool")
	}
}

// A second host that is down is not a second host: reserving the one
// still serving work closes the fleet just the same.
func TestReservation_CountsOnlyHealthyHostsTowardTheFloor(t *testing.T) {
	pool := linuxLargePool()
	node := ax162Node("bm-0")
	down := ax162Node("bm-1")
	down.Status.Conditions = []corev1.NodeCondition{{Type: corev1.NodeReady, Status: corev1.ConditionFalse}}
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)

	r := reservationReconciler(pool, linuxSmallPool(), node, down, starved,
		placedPod("small-0", linuxSmallPoolName, "bm-0", "acme"),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if isReserved(nodeByName(t, r, "bm-0")) {
		t.Fatal("a NotReady sibling must not count as the host that keeps the fleet open")
	}
}

// The "large relative to the fleet" guard is platform-neutral. The
// default 2 vCPU / 8 GiB shape gets as many seats on a host as anything
// else does, so queueing behind other Pods is ordinary contention and
// draining a host for it would take a third of the Linux fleet out of
// service to no end.
func TestReservation_SkipsLinuxShapesThatAreNotLarge(t *testing.T) {
	pool := linuxSmallPool()
	node := ax162Node("bm-0")
	starved := pendingPod("small-0", pool.Name, 5*time.Minute)

	r := reservationReconciler(pool, linuxLargePool(), node, starved)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if isReserved(nodeByName(t, r, "bm-0")) {
		t.Fatal("the fleet's most granular shape must not reserve")
	}
}

// A deleted Linux pool has to hand its host back on the delete path.
// The orphan sweep is only a backstop, and it runs from OTHER pools'
// reconciles — on a fleet whose remaining pools are all scaled to zero
// it may not run promptly.
func TestReservation_ReleasedWhenTheOwningLinuxPoolIsDeleted(t *testing.T) {
	pool := linuxLargePool()
	node := ax162Node("bm-0")
	node.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  podtemplate.ReservationValue(pool.Name),
		Effect: corev1.TaintEffectNoSchedule,
	}}

	r := reservationReconciler(pool, node)
	if err := r.ReleaseReservationsForPool(context.Background(), pool); err != nil {
		t.Fatalf("ReleaseReservationsForPool: %v", err)
	}

	if isReserved(nodeByName(t, r, "bm-0")) {
		t.Fatal("a deleting Linux pool must release the host it held")
	}
}

// A homogeneous fleet whose hosts hold exactly one guest has nothing to
// accumulate: the shape already fits a single seat, so waiting for it is
// correct. Reserving there would take a one-host fleet entirely out of
// service for every other pool until the reservation cleared.
func TestReservation_SkipsFleetsWhereTheShapeIsNotLarge(t *testing.T) {
	pool := smallPool()
	node := m2Node("m2-0")
	starved := pendingPod("small-0", pool.Name, 5*time.Minute)

	r := reservationReconciler(pool, node, starved,
		placedPod("other-0", "macos-26-5", "m2-0", "acme"),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if isReserved(nodeByName(t, r, "m2-0")) {
		t.Fatal("a single-seat shape on a single-seat host must not reserve; it should just wait")
	}
}

// The 6 vCPU shape is not large on an M4-XL either — it fits any free
// seat, so it never needs a host drained for it.
func TestReservation_SkipsTheSmallShapeOnADualSeatHost(t *testing.T) {
	pool := smallPool()
	node := m4Node("m4-0")
	starved := pendingPod("small-0", pool.Name, 5*time.Minute)

	r := reservationReconciler(pool, largePool(), node, starved)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if isReserved(nodeByName(t, r, "m4-0")) {
		t.Fatal("the fleet's most granular shape must never trigger a reservation")
	}
}

// Still not large once the pool already holds a guest on every host. The
// guest it holds takes one of the host's two seats, but the shape itself
// still fits any seat another pool frees: on a full rack, reserving here
// only retires another pool's warm runner (production, 2026-11-25: 27.2
// reserved b08 and retired 26.5's only runner mid-pull).
func TestReservation_SkipsTheSmallShapeBesideItsOwnGuest(t *testing.T) {
	pool := smallPool()
	starved := pendingPod("small-2", pool.Name, 5*time.Minute)

	r := reservationReconciler(pool, largePool(), m4Node("m4-0"), m4Node("m4-1"), starved,
		placedPod("small-0", pool.Name, "m4-0", "acme"),
		placedPod("small-1", pool.Name, "m4-1", "acme"),
		placedPod("other-0", "macos-26-5", "m4-0", ""),
		placedPod("other-1", "macos-26-5", "m4-1", ""),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	for _, name := range []string{"m4-0", "m4-1"} {
		if isReserved(nodeByName(t, r, name)) {
			t.Fatalf("%s reserved for a shape that fits any free seat", name)
		}
	}
}

// The timeout is only a safety valve if the host actually goes back
// into circulation. `starvedPod` measures the Pod's own age, so the Pod
// that triggered the reservation is still long past the grace period the
// instant the taint lifts — without a cooldown the next reconcile
// re-reserves the same host and the small shapes never get it back.
func TestReservation_TimedOutHostRestsBeforeBeingReservedAgain(t *testing.T) {
	pool := largePool()
	node := m4Node("m4-0")
	node.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  podtemplate.ReservationValue(pool.Name),
		Effect: corev1.TaintEffectNoSchedule,
	}}
	node.Annotations = map[string]string{
		reservationAtAnnotation: reservationNow.Add(-reservationTimeout - time.Minute).Format(time.RFC3339),
	}
	// Pending since well before the grace period, as it would be after
	// fifteen minutes of waiting.
	starved := pendingPod("large-0", pool.Name, time.Hour)

	r := reservationReconciler(pool, smallPool(), node, starved)
	ctx := context.Background()

	// First pass times out and releases.
	if err := r.reconcileReservation(ctx, pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation (release): %v", err)
	}
	released := nodeByName(t, r, "m4-0")
	if isReserved(released) {
		t.Fatal("an expired reservation should have been released")
	}
	if released.Annotations[reservationCooldownAnnotation] == "" {
		t.Fatal("a timed-out release must rest the host")
	}

	// Second pass, same tick: the host must not be taken straight back.
	if err := r.reconcileReservation(ctx, pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation (retry): %v", err)
	}
	if isReserved(nodeByName(t, r, "m4-0")) {
		t.Fatal("host was re-reserved during its cooldown; the timeout is then a no-op")
	}
}

// Once the cooldown expires the pool may try again — the job is still
// queued and the host may since have freed up.
func TestReservation_ResumesAfterTheCooldownExpires(t *testing.T) {
	pool := largePool()
	node := m4Node("m4-0")
	node.Annotations = map[string]string{
		reservationCooldownAnnotation: reservationNow.Add(-time.Minute).Format(time.RFC3339),
	}
	starved := pendingPod("large-0", pool.Name, time.Hour)

	// m4-1 is busier, so the expired cooldown on m4-0 is the only thing
	// that could keep it from being chosen.
	r := reservationReconciler(pool, smallPool(), node, m4Node("m4-1"), starved,
		placedPod("small-0", "macos-26-6", "m4-1", "acme"),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if !isReserved(nodeByName(t, r, "m4-0")) {
		t.Fatal("an expired cooldown must not keep blocking the host")
	}
}

// A reservation that ended because the Pod landed achieved what it was
// for, so the host is handed straight back with no penalty.
func TestReservation_SuccessfulReleaseSetsNoCooldown(t *testing.T) {
	pool := largePool()
	node := m4Node("m4-0")
	node.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  podtemplate.ReservationValue(pool.Name),
		Effect: corev1.TaintEffectNoSchedule,
	}}
	node.Annotations = map[string]string{reservationAtAnnotation: reservationNow.Format(time.RFC3339)}
	placed := placedPod("large-0", pool.Name, "m4-0", "acme")

	r := reservationReconciler(pool, smallPool(), node, placed)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*placed}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if got := nodeByName(t, r, "m4-0"); got.Annotations[reservationCooldownAnnotation] != "" {
		t.Fatal("a successful reservation must not penalise the host")
	}
}

// A pool blocked on a resting host is still free to reserve a different
// eligible one, which is why the cooldown lives on the node.
func TestReservation_CooldownIsPerHostNotPerPool(t *testing.T) {
	pool := largePool()
	resting := m4Node("m4-0")
	resting.Annotations = map[string]string{
		reservationCooldownAnnotation: reservationNow.Add(time.Minute).Format(time.RFC3339),
	}
	fresh := m4Node("m4-1")
	starved := pendingPod("large-0", pool.Name, time.Hour)

	r := reservationReconciler(pool, smallPool(), resting, fresh, starved)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if isReserved(nodeByName(t, r, "m4-0")) {
		t.Error("the resting host must stay out of the running")
	}
	if !isReserved(nodeByName(t, r, "m4-1")) {
		t.Error("a sibling host with no cooldown should have been reserved instead")
	}
}

// A reservation names its owning pool, so only that pool can find and
// release it. Once the pool's CR is gone the taint is unreachable: the
// host is out of the fleet permanently AND its reservation keeps
// counting against the fleet-wide limit, blocking every future one.
func TestReservation_SweepsReservationsWhoseOwningPoolIsGone(t *testing.T) {
	pool := largePool()
	orphaned := m4Node("m4-0")
	orphaned.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  podtemplate.ReservationValue("macos-26-1-12vcpu-28gb"),
		Effect: corev1.TaintEffectNoSchedule,
	}}

	// No Pod is starved, so nothing but the sweep can act here.
	r := reservationReconciler(pool, smallPool(), orphaned)
	if err := r.reconcileReservation(context.Background(), pool, nil); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if isReserved(nodeByName(t, r, "m4-0")) {
		t.Fatal("a reservation whose pool no longer exists must be swept")
	}
}

// An orphaned reservation must not keep the fleet's one slot spoken for.
func TestReservation_OrphanDoesNotBlockANewReservation(t *testing.T) {
	pool := largePool()
	orphaned := m4Node("m4-0")
	orphaned.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  podtemplate.ReservationValue("long-gone-pool"),
		Effect: corev1.TaintEffectNoSchedule,
	}}
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)

	r := reservationReconciler(pool, smallPool(), orphaned, starved)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	node := nodeByName(t, r, "m4-0")
	for _, taint := range node.Spec.Taints {
		if taint.Key == podtemplate.ReservationTaintKey &&
			taint.Value != podtemplate.ReservationValue(pool.Name) {
			t.Fatal("the orphan still holds the host; the starved pool is blocked behind it")
		}
	}
}

// A pool being deleted returns through reconcileDelete without reaching
// reservation reconciliation, so the delete path has to hand the host
// back itself.
func TestReservation_ReleasedWhenTheOwningPoolIsDeleted(t *testing.T) {
	pool := largePool()
	node := m4Node("m4-0")
	node.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  podtemplate.ReservationValue(pool.Name),
		Effect: corev1.TaintEffectNoSchedule,
	}}

	r := reservationReconciler(pool, smallPool(), node)
	if err := r.ReleaseReservationsForPool(context.Background(), pool); err != nil {
		t.Fatalf("ReleaseReservationsForPool: %v", err)
	}

	if isReserved(nodeByName(t, r, "m4-0")) {
		t.Fatal("a deleting pool must hand its host back")
	}
}

// A host already holding one of this pool's own Pods cannot be cleared
// for a second: the reaper never retires own-pool Pods. Ranking on
// occupancy alone made that host look ideal, because its own idle Pod
// counts as zero occupancy.
func TestReservation_SkipsHostsItsOwnPodAlreadyFills(t *testing.T) {
	pool := largePool()
	occupied := m4Node("m4-a") // holds this pool's own idle Pod
	free := m4Node("m4-b")     // holds two other-pool jobs
	starved := pendingPod("large-1", pool.Name, 5*time.Minute)

	r := reservationReconciler(pool, smallPool(), occupied, free, starved,
		placedPod("large-0", pool.Name, "m4-a", ""),
		placedPod("small-0", "macos-26-6", "m4-b", "acme"),
		placedPod("small-1", "macos-26-6", "m4-b", "acme"),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if isReserved(nodeByName(t, r, "m4-a")) {
		t.Fatal("reserved a host its own Pod fills; that host can never seat the second Pod")
	}
	if !isReserved(nodeByName(t, r, "m4-b")) {
		t.Fatal("should have reserved the host whose occupants can actually be cleared")
	}
}

// starvedSince stamps a pool as having been unable to place since `ago`,
// the state a pool reaches after its first reconcile with unplaced work.
func starvedSince(pool *tuistv1.RunnerPool, ago time.Duration) *tuistv1.RunnerPool {
	stamp := metav1.NewTime(reservationNow.Add(-ago))
	pool.Status.UnplaceableSince = &stamp
	return pool
}

// The regression this whole change exists for. The reaper deletes an
// unplaced Pod at `startTimeoutSeconds` and the pool recreates it, so
// every five minutes the pool's Pods are all younger than the two-minute
// grace period. The old per-Pod age test read that as "pool is served"
// and released a reservation part-way through draining a host, handing
// the seats back to the small shapes that had taken them in the first
// place. Production, 2026-09-04 08:24:24: a reap and a release logged in
// the same second while the pool went 3 -> 2 -> 1 -> 0 Running.
func TestReservation_SurvivesTheUnschedulableReapCycle(t *testing.T) {
	pool := starvedSince(linuxLargePool(), 40*time.Minute)
	pool.Spec.Replicas = 1
	node := ax162Node("ax-0")
	node.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  podtemplate.ReservationValue(pool.Name),
		Effect: corev1.TaintEffectNoSchedule,
	}}
	node.Annotations = map[string]string{
		reservationAtAnnotation: reservationNow.Add(-3 * time.Minute).UTC().Format(time.RFC3339),
	}

	// The replacement the reaper's recreate just produced: far too young
	// to have counted under the old rule.
	fresh := pendingPod("large-replacement", pool.Name, 20*time.Second)

	r := reservationReconciler(pool, linuxSmallPool(), node, ax162Node("ax-1"), fresh)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*fresh}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if !isReserved(nodeByName(t, r, "ax-0")) {
		t.Fatal("released a reservation because the reaper had just recycled the Pod; the pool is not served")
	}
	if pool.Status.UnplaceableSince == nil {
		t.Fatal("starvation clock cleared while demand was still unplaced")
	}
	if got := pool.Status.UnplaceableSince.Time; !got.Equal(reservationNow.Add(-40 * time.Minute)) {
		t.Errorf("starvation clock restarted at %v; the reap must not reset it", got)
	}
}

// A pool that has placed everything it wants is served, and must hand
// the host back rather than sit on it until the timeout.
func TestReservation_ClearsTheClockOncePlaced(t *testing.T) {
	pool := starvedSince(linuxLargePool(), 40*time.Minute)
	pool.Spec.Replicas = 1
	node := ax162Node("ax-0")
	node.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  podtemplate.ReservationValue(pool.Name),
		Effect: corev1.TaintEffectNoSchedule,
	}}
	placed := placedPod("large-0", pool.Name, "ax-0", "acme")

	r := reservationReconciler(pool, linuxSmallPool(), node, ax162Node("ax-1"), placed)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*placed}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if isReserved(nodeByName(t, r, "ax-0")) {
		t.Fatal("held a reservation for a pool whose demand is placed")
	}
	if pool.Status.UnplaceableSince != nil {
		t.Error("starvation clock must clear once the pool places its demand")
	}
}

// The fleet has one reservation and it went to whichever pool reconciled
// first. Small shapes starve often and converge in seconds, so they kept
// re-taking it while the coarse shape — the only one that cannot be
// served without a drain — waited over an hour.
func TestReservation_OldestStarvationGoesFirst(t *testing.T) {
	small := starvedSince(linuxSmallPool(), 45*time.Minute)
	small.Spec.Replicas = 1
	large := starvedSince(linuxLargePool(), 5*time.Minute)
	large.Spec.Replicas = 1
	starved := pendingPod("large-0", large.Name, 5*time.Minute)

	r := reservationReconciler(large, small, ax162Node("ax-0"), ax162Node("ax-1"), starved)
	if err := r.reconcileReservation(context.Background(), large, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if isReserved(nodeByName(t, r, "ax-0")) || isReserved(nodeByName(t, r, "ax-1")) {
		t.Fatal("took the fleet's only reservation ahead of a pool that has been starved longer")
	}
}

// ...and the symmetric case: first in line takes it. Ordering on
// starvation age rather than shape size is what keeps both the coarse
// shape and the default shape from being cut in line indefinitely.
func TestReservation_FirstInLineTakesTheReservation(t *testing.T) {
	small := starvedSince(linuxSmallPool(), 5*time.Minute)
	small.Spec.Replicas = 1
	large := starvedSince(linuxLargePool(), 45*time.Minute)
	large.Spec.Replicas = 1
	starved := pendingPod("large-0", large.Name, 45*time.Minute)

	r := reservationReconciler(large, small, ax162Node("ax-0"), ax162Node("ax-1"), starved,
		placedPod("small-0", small.Name, "ax-0", "acme"),
	)
	if err := r.reconcileReservation(context.Background(), large, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if !isReserved(nodeByName(t, r, "ax-0")) && !isReserved(nodeByName(t, r, "ax-1")) {
		t.Fatal("the longest-starved pool must get the fleet's reservation")
	}
}

// A queued job does not wait behind a sibling whose unplaced Pods are only
// warm spares. On 2026-12-02 a 16 vCPU warm floor short since 08:25 held the
// fleet's one reservation ahead of a queued job on the other 16 vCPU shape.
// A sibling with a queued job of its own still goes first.
func TestReservation_AQueuedJobDoesNotYieldToAWarmFloor(t *testing.T) {
	for _, tc := range []struct {
		name          string
		siblingQueued int32
		want          bool
	}{
		{name: "sibling only short of warm spares", siblingQueued: 0, want: true},
		{name: "sibling has a queued job", siblingQueued: 1, want: false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			small := starvedSince(linuxSmallPool(), 90*time.Minute)
			small.Spec.Replicas = 1
			large := starvedSince(linuxLargePool(), 45*time.Minute)
			large.Spec.Replicas = 1
			starved := pendingPod("large-0", large.Name, 45*time.Minute)

			r := reservationReconciler(large, small, ax162Node("ax-0"), ax162Node("ax-1"), starved,
				pendingPod("small-warm", small.Name, 90*time.Minute),
				placedPod("small-0", small.Name, "ax-0", "acme"),
			)
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
				queued := int32(1)
				if req.URL.Query().Get("fleet") == small.Name {
					queued = tc.siblingQueued
				}
				_ = json.NewEncoder(w).Encode(scaling.Signals{Queued: queued})
			}))
			defer server.Close()
			token := filepath.Join(t.TempDir(), "token")
			if err := os.WriteFile(token, []byte("test-token"), 0o600); err != nil {
				t.Fatal(err)
			}
			r.SignalsClient = scaling.NewClient(server.URL)
			r.SignalsClient.TokenPath = token
			if err := r.reconcileReservation(context.Background(), large, []corev1.Pod{*starved}); err != nil {
				t.Fatalf("reconcileReservation: %v", err)
			}

			got := isReserved(nodeByName(t, r, "ax-0")) || isReserved(nodeByName(t, r, "ax-1"))
			if got != tc.want {
				t.Fatalf("reserved = %v, want %v", got, tc.want)
			}
		})
	}
}

// Yielding must not become its own starvation. A shape no host can seat
// even empty never stops being starved, so a pool must step over it
// rather than queue behind it forever.
func TestReservation_DoesNotYieldToAnUnseatableShape(t *testing.T) {
	// 512 GB per Pod: no node on this fleet can seat it, ever.
	unseatable := starvedSince(linuxLargePool(), 90*time.Minute)
	unseatable.Name = "runner-pool-linux-impossible"
	unseatable.Spec.PodMemoryMB = 524288
	unseatable.Spec.Replicas = 1

	large := starvedSince(linuxLargePool(), 10*time.Minute)
	large.Spec.Replicas = 1
	starved := pendingPod("large-0", large.Name, 10*time.Minute)

	r := reservationReconciler(large, unseatable, linuxSmallPool(),
		ax162Node("ax-0"), ax162Node("ax-1"), starved,
		placedPod("small-0", linuxSmallPoolName, "ax-0", "acme"),
	)
	if err := r.reconcileReservation(context.Background(), large, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if !isReserved(nodeByName(t, r, "ax-0")) && !isReserved(nodeByName(t, r, "ax-1")) {
		t.Fatal("blocked forever behind a shape no drain could ever serve")
	}
}

// A nested-virtualization pool reasons about the KVM-proven hosts only,
// the same set its Pods' nodeSelector restricts the scheduler to.
func TestFleetNodesOfANestedVirtualizationPoolAreTheKVMHosts(t *testing.T) {
	node := func(name string, kvm bool) *corev1.Node {
		labels := map[string]string{fleetNodePoolLabel: "runners-linux", nodeOSLabel: "linux"}
		if kvm {
			labels[podtemplate.KVMNodeLabel] = "true"
		}
		return &corev1.Node{ObjectMeta: metav1.ObjectMeta{Name: name, Labels: labels}}
	}
	scheme := runtime.NewScheme()
	_ = clientgoscheme.AddToScheme(scheme)
	c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(node("kvm", true), node("plain", false)).Build()
	r := &RunnerPoolReconciler{Client: c, Scheme: scheme}

	pool := &tuistv1.RunnerPool{Spec: tuistv1.RunnerPoolSpec{OS: "linux", FleetSelector: "runners-linux", RuntimeClass: "kata-qemu"}}
	all, err := r.fleetNodes(context.Background(), pool)
	if err != nil || len(all) != 2 {
		t.Fatalf("plain pool fleet = %d nodes (err %v), want both", len(all), err)
	}

	pool.Spec.NestedVirtualization = true
	kvm, err := r.fleetNodes(context.Background(), pool)
	if err != nil || len(kvm) != 1 || kvm[0].Name != "kvm" {
		t.Fatalf("nested pool fleet = %v (err %v), want only the KVM host", kvm, err)
	}
}

// Every image keeps a warm runner, so on a quiet fleet each host can hold an
// idle one. A host holding only idle runners clears at once, so the starved
// shape takes it after idleHostReservationGrace rather than reservationGrace.
func TestReservation_TakesAnIdleHostEarly(t *testing.T) {
	pool := largePool()
	starved := pendingPod("large-0", pool.Name, 45*time.Second)

	r := reservationReconciler(pool, smallPool(), m4Node("m4-0"), m4Node("m4-1"), starved,
		bootedMacOSPod("small-warm-0", "macos-26-6", "m4-0", reservationNow.Add(-time.Hour)),
		bootedMacOSPod("small-warm-1", "macos-26-6", "m4-1", reservationNow.Add(-time.Hour)),
		placedPod("small-owned", "macos-26-6", "m4-1", "acme"),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if !isReserved(nodeByName(t, r, "m4-0")) {
		t.Error("the host holding only an idle runner should be reserved before reservationGrace")
	}
	if isReserved(nodeByName(t, r, "m4-1")) {
		t.Error("the host running a job should not be reserved")
	}
}

func TestReservation_FastReclaim(t *testing.T) {
	type fixture struct {
		sibling       *tuistv1.RunnerPool
		pending       *corev1.Pod
		victims       []*corev1.Pod
		nodes         []*corev1.Node
		extra         []client.Object
		signals       scaling.Signals
		victimSignals scaling.Signals
	}
	for _, tc := range []struct {
		name          string
		change        func(*fixture)
		linux         bool
		freshClaim    bool
		failedSignals bool
		failedVictim  bool
		want          bool
	}{
		{name: "surplus warm runners yield at five seconds", want: true},
		{name: "allocated Linux warm runners yield at five seconds", linux: true, want: true},
		{name: "Linux victim queue remains covered elsewhere", linux: true, want: true, change: func(f *fixture) {
			f.sibling.Spec.Replicas = 3
			f.victimSignals.Queued = 1
			elsewhere := f.victims[0].DeepCopy()
			elsewhere.Name, elsewhere.Spec.NodeName = "elsewhere", "m4-1"
			busy := elsewhere.DeepCopy()
			busy.Name = "busy"
			busy.Labels["tuist.dev/runner-pool-owner"] = "test-account"
			f.extra = append(f.extra, elsewhere, busy)
		}},
		{name: "Linux victim has dispatchable work", linux: true, change: func(f *fixture) {
			f.victimSignals.Queued = 1
		}},
		{name: "Linux victim keeps a withheld contender", linux: true, change: func(f *fixture) {
			f.victimSignals.Withheld = 1
		}},
		{name: "Linux victim demand unavailable", linux: true, failedVictim: true},
		{name: "Linux victim claimed since target selection", linux: true, freshClaim: true},
		{name: "Linux demand still needs five seconds", linux: true, change: func(f *fixture) {
			f.pending.Status.Conditions[0].LastTransitionTime = metav1.NewTime(reservationNow.Add(-4 * time.Second))
		}},
		{name: "before five seconds", change: func(f *fixture) {
			f.pending.Status.Conditions[0].LastTransitionTime = metav1.NewTime(reservationNow.Add(-4 * time.Second))
		}},
		{name: "not a capacity rejection", change: func(f *fixture) { f.pending.Status.Conditions[0].Message = "untolerated taint" }},
		{name: "queue drained", change: func(f *fixture) { f.signals.Queued = 0 }},
		{name: "withheld only", change: func(f *fixture) { f.signals = scaling.Signals{Withheld: 100} }},
		{name: "signals unavailable", failedSignals: true},
		{name: "no surplus", change: func(f *fixture) { f.sibling.Spec.Replicas = 2 }},
		{name: "not enough surplus to clear host", change: func(f *fixture) { f.sibling.Spec.Replicas = 1 }},
		{name: "manual pool", change: func(f *fixture) { f.sibling.Spec.Autoscaling.Enabled = false }},
		{name: "busy runner", change: func(f *fixture) { f.victims[0].Labels["tuist.dev/runner-pool-owner"] = "acme" }},
		{name: "claimed since cached target selection", freshClaim: true},
		{name: "newly warm runner", change: func(f *fixture) {
			f.victims[0].Status.ContainerStatuses[0].State.Running.StartedAt = metav1.NewTime(reservationNow.Add(-time.Minute))
		}},
		{name: "booting runner", change: func(f *fixture) {
			f.victims[0].Status.Phase = corev1.PodPending
			f.victims[0].Status.ContainerStatuses = nil
		}},
		{name: "stale runner", change: func(f *fixture) { f.victims[0].Spec.Containers[0].Image = "old-image" }},
		{name: "already marked for reclaim", change: func(f *fixture) {
			f.victims[0].Annotations = map[string]string{preemptedForAnnotation: f.pending.Labels["tuist.dev/runner-pool"], preemptedAtAnnotation: reservationNow.Format(time.RFC3339)}
		}},
		{name: "already freeing", change: func(f *fixture) {
			f.victims[0].Finalizers = []string{"test"}
			stamp := metav1.NewTime(reservationNow.Add(-time.Second))
			f.victims[0].DeletionTimestamp = &stamp
		}},
		{name: "bound idle runner can serve the queue", change: func(f *fixture) {
			f.extra = append(f.extra, placedPod("own-idle", largePool().Name, "m4-1", ""))
		}},
		{name: "native sandboxes hold both VM slots", change: func(f *fixture) {
			for _, node := range f.nodes {
				node.Status.Allocatable[corev1.ResourceCPU] = resource.MustParse("24")
				node.Status.Allocatable[corev1.ResourceMemory] = resource.MustParse("64Gi")
			}
			for _, name := range []string{"native-a", "native-b"} {
				pod := placedPod(name, "", "m4-0", "")
				pod.Namespace = "tuist-sandboxes"
				pod.Labels = map[string]string{macosSandboxRole: "execution"}
				pod.Spec.Containers = []corev1.Container{{Name: "execution", Resources: corev1.ResourceRequirements{Requests: corev1.ResourceList{
					corev1.ResourceCPU: resource.MustParse("1"), corev1.ResourceMemory: resource.MustParse("1Gi"),
				}}}}
				f.extra = append(f.extra, pod)
			}
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			pool := largePool()
			f := fixture{
				sibling: smallPool(), pending: pendingPod("large-pending", pool.Name, 5*time.Second),
				nodes: []*corev1.Node{m4Node("m4-0"), m4Node("m4-1")}, signals: scaling.Signals{Queued: 1},
			}
			f.sibling.Spec.Autoscaling = &tuistv1.RunnerPoolAutoscaling{Enabled: true}
			f.pending.Status.Conditions = []corev1.PodCondition{{Type: corev1.PodScheduled, Status: corev1.ConditionFalse,
				Reason: "Unschedulable", Message: insufficientCPU, LastTransitionTime: metav1.NewTime(reservationNow.Add(-5 * time.Second))}}
			f.pending.Spec.Containers = []corev1.Container{{Name: "runner", Resources: corev1.ResourceRequirements{Requests: corev1.ResourceList{
				corev1.ResourceCPU: resource.MustParse("12"), corev1.ResourceMemory: resource.MustParse("28Gi"),
			}}}}
			for _, name := range []string{"warm-a", "warm-b"} {
				pod := bootedMacOSPod(name, f.sibling.Name, "m4-0", reservationNow.Add(-time.Hour))
				pod.Spec.Containers = []corev1.Container{{Name: "runner", Resources: corev1.ResourceRequirements{Requests: corev1.ResourceList{
					corev1.ResourceCPU: resource.MustParse("6"), corev1.ResourceMemory: resource.MustParse("14Gi"),
				}}}}
				pod.Status.ContainerStatuses = []corev1.ContainerStatus{{Name: "runner", State: corev1.ContainerState{
					Running: &corev1.ContainerStateRunning{StartedAt: metav1.NewTime(reservationNow.Add(-time.Hour))},
				}}}
				f.victims = append(f.victims, pod)
			}
			if tc.linux {
				pool.Spec.OS, f.sibling.Spec.OS = "linux", "linux"
				pool.Spec.FleetSelector, f.sibling.Spec.FleetSelector = linuxReservationFleet, linuxReservationFleet
				pool.Spec.PodCPUMilli, pool.Spec.PodMemoryMB = 30000, 65536
				f.sibling.Spec.Replicas = 2
				f.nodes = []*corev1.Node{riseLNode("m4-0"), riseLNode("m4-1")}
				kataPod(f.pending, 30000, 65536)
				for _, pod := range f.victims {
					kataPod(pod, 15000, 16384)
					pod.Status.InitContainerStatuses = []corev1.ContainerStatus{{Name: "poller", State: corev1.ContainerState{
						Running: &corev1.ContainerStateRunning{StartedAt: metav1.NewTime(reservationNow.Add(-time.Hour))},
					}}}
				}
			}
			if tc.change != nil {
				tc.change(&f)
			}
			objects := []client.Object{pool, f.sibling, f.pending, f.nodes[0], f.nodes[1], f.victims[0], f.victims[1]}
			objects = append(objects, f.extra...)
			r := reservationReconciler(objects...)
			if tc.freshClaim {
				f.victims[0].Labels["tuist.dev/runner-pool-owner"] = "acme"
				r.APIReader = fake.NewClientBuilder().WithScheme(r.Scheme).WithObjects(objects...).Build()
			}
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
				victim := req.URL.Query().Get("fleet") == f.sibling.Name
				if tc.failedSignals || (tc.failedVictim && victim) {
					w.WriteHeader(http.StatusServiceUnavailable)
					return
				}
				if victim {
					_ = json.NewEncoder(w).Encode(f.victimSignals)
				} else {
					_ = json.NewEncoder(w).Encode(f.signals)
				}
			}))
			defer server.Close()
			token := filepath.Join(t.TempDir(), "token")
			if err := os.WriteFile(token, []byte("test-token"), 0o600); err != nil {
				t.Fatal(err)
			}
			r.SignalsClient = scaling.NewClient(server.URL)
			r.SignalsClient.TokenPath = token
			err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*f.pending})
			if (err != nil) != (tc.failedSignals || tc.failedVictim) {
				t.Fatalf("reconcileReservation: %v", err)
			}
			if got := isReserved(nodeByName(t, r, "m4-0")); got != tc.want {
				t.Errorf("reserved = %v, want %v", got, tc.want)
			}
			if isReserved(nodeByName(t, r, "m4-1")) {
				t.Error("must not reserve a different host")
			}
		})
	}
}

// A host that would have to wait out a job is only worth draining once the
// Pod has waited the full reservationGrace.
func TestReservation_WaitsTheFullGraceForABusyHost(t *testing.T) {
	pool := largePool()
	starved := pendingPod("large-0", pool.Name, 45*time.Second)

	r := reservationReconciler(pool, smallPool(), m4Node("m4-0"), m4Node("m4-1"), starved,
		placedPod("small-owned-0", "macos-26-6", "m4-0", "acme"),
		placedPod("small-owned-1", "macos-26-6", "m4-1", "acme"),
		bootedMacOSPod("small-booted", "macos-26-6", "m4-1", reservationNow.Add(-time.Minute)),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	for _, name := range []string{"m4-0", "m4-1"} {
		if isReserved(nodeByName(t, r, name)) {
			t.Errorf("%s was reserved before reservationGrace although it runs a job", name)
		}
	}
}

func linuxMidPool() *tuistv1.RunnerPool {
	return &tuistv1.RunnerPool{
		ObjectMeta: metav1.ObjectMeta{Name: "runner-pool-linux-16vcpu-32gb", Namespace: "runners"},
		Spec: tuistv1.RunnerPoolSpec{
			OS:            "linux",
			FleetSelector: linuxReservationFleet,
			PodCPUMilli:   16000,
			PodMemoryMB:   32768,
		},
	}
}

// riseLNode carries an OVH RISE-L's allocatable: 16 cores / 32 threads and
// 128 GB, less the kubelet reservation.
func riseLNode(name string) *corev1.Node {
	node := ax162Node(name)
	node.Status.Allocatable = corev1.ResourceList{
		corev1.ResourceCPU:    *resource.NewQuantity(31, resource.DecimalSI),
		corev1.ResourceMemory: *resource.NewQuantity(125773035215, resource.BinarySI),
	}
	return node
}

// kataPod gives a runner Pod its shape's request and the kata RuntimeClass
// overhead, as admission does.
func kataPod(pod *corev1.Pod, cpuMilli, memoryMB int64) *corev1.Pod {
	pod.Spec.Containers = []corev1.Container{{
		Name: "runner",
		Resources: corev1.ResourceRequirements{Requests: corev1.ResourceList{
			corev1.ResourceCPU:    *resource.NewMilliQuantity(cpuMilli, resource.DecimalSI),
			corev1.ResourceMemory: *resource.NewQuantity(memoryMB*1024*1024, resource.BinarySI),
		}},
	}}
	pod.Spec.Overhead = corev1.ResourceList{
		corev1.ResourceCPU:    resource.MustParse("250m"),
		corev1.ResourceMemory: resource.MustParse("2560Mi"),
	}
	return pod
}

func cacheVolumeAgentPod(name, node string, seatedAt time.Time) *corev1.Pod {
	return &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{
			Name:              name,
			Namespace:         "runners",
			Labels:            map[string]string{"app.kubernetes.io/component": "runner-cache-volumes"},
			CreationTimestamp: metav1.NewTime(seatedAt),
		},
		Spec: corev1.PodSpec{NodeName: node},
		Status: corev1.PodStatus{
			Phase: corev1.PodRunning,
			Conditions: []corev1.PodCondition{{
				Type:               corev1.PodScheduled,
				Status:             corev1.ConditionTrue,
				LastTransitionTime: metav1.NewTime(seatedAt),
			}},
		},
	}
}

// Every Linux host runs some job during working hours, so a host with no job
// at all rarely exists. A host whose idle Pods are all that stand between the
// starved shape and a seat clears as fast as one holding only idle Pods.
func TestReservation_TakesALinuxHostEarlyWhenItsIdlePodsMakeRoom(t *testing.T) {
	pool := linuxMidPool()
	starved := kataPod(pendingPod("mid-0", pool.Name, 45*time.Second), 16000, 32768)

	r := reservationReconciler(pool, linuxSmallPool(), riseLNode("rl-0"), riseLNode("rl-1"), starved,
		kataPod(placedPod("rl-0-job", "runner-pool-linux-8vcpu-16gb", "rl-0", "acme"), 8000, 16384),
		kataPod(placedPod("rl-0-warm", "runner-pool-linux-16vcpu-64gb", "rl-0", ""), 16000, 65536),
		kataPod(placedPod("rl-1-job-0", "runner-pool-linux-8vcpu-16gb", "rl-1", "acme"), 8000, 16384),
		kataPod(placedPod("rl-1-job-1", "runner-pool-linux-8vcpu-16gb", "rl-1", "acme"), 8000, 16384),
		kataPod(placedPod("rl-1-job-2", "runner-pool-linux-8vcpu-16gb", "rl-1", "acme"), 8000, 16384),
		kataPod(placedPod("rl-1-warm", linuxSmallPoolName, "rl-1", ""), 2000, 8192),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if !isReserved(nodeByName(t, r, "rl-0")) {
		t.Error("the host that seats the shape once its idle Pod is retired should be reserved before reservationGrace")
	}
	if isReserved(nodeByName(t, r, "rl-1")) {
		t.Error("the host whose jobs leave no room for the shape should not be reserved")
	}
}

func TestReservation_WaitsTheFullGraceWhenNoLinuxHostClearsAtOnce(t *testing.T) {
	pool := linuxMidPool()
	starved := kataPod(pendingPod("mid-0", pool.Name, 45*time.Second), 16000, 32768)

	r := reservationReconciler(pool, linuxSmallPool(), riseLNode("rl-0"), riseLNode("rl-1"), starved,
		kataPod(placedPod("rl-0-job-0", "runner-pool-linux-8vcpu-16gb", "rl-0", "acme"), 8000, 16384),
		kataPod(placedPod("rl-0-job-1", "runner-pool-linux-8vcpu-16gb", "rl-0", "acme"), 8000, 16384),
		kataPod(placedPod("rl-0-warm", linuxSmallPoolName, "rl-0", ""), 2000, 8192),
		kataPod(placedPod("rl-1-job-0", "runner-pool-linux-8vcpu-16gb", "rl-1", "acme"), 8000, 16384),
		kataPod(placedPod("rl-1-job-1", "runner-pool-linux-8vcpu-16gb", "rl-1", "acme"), 8000, 16384),
		kataPod(placedPod("rl-1-warm", linuxSmallPoolName, "rl-1", ""), 2000, 8192),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	for _, name := range []string{"rl-0", "rl-1"} {
		if isReserved(nodeByName(t, r, name)) {
			t.Errorf("%s was reserved before reservationGrace although its jobs leave no room", name)
		}
	}
}

// A shape that already fits beside a host's jobs, with nothing to retire, is
// held back by something the runners namespace does not show.
func TestReservation_LinuxEarlyPathNeedsAnIdlePodToRetire(t *testing.T) {
	pool := linuxMidPool()
	starved := kataPod(pendingPod("mid-0", pool.Name, 45*time.Second), 16000, 32768)

	r := reservationReconciler(pool, linuxSmallPool(), riseLNode("rl-0"), riseLNode("rl-1"), starved,
		kataPod(placedPod("rl-0-job", "runner-pool-linux-8vcpu-16gb", "rl-0", "acme"), 8000, 16384),
		kataPod(placedPod("rl-1-job", "runner-pool-linux-8vcpu-16gb", "rl-1", "acme"), 8000, 16384),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	for _, name := range []string{"rl-0", "rl-1"} {
		if isReserved(nodeByName(t, r, name)) {
			t.Errorf("%s was reserved early with no idle Pod to retire", name)
		}
	}
}

func TestReservation_NeverRetiresTheCacheVolumeAgent(t *testing.T) {
	pool := linuxMidPool()
	node := riseLNode("rl-0")
	node.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  podtemplate.ReservationValue(pool.Name),
		Effect: corev1.TaintEffectNoSchedule,
	}}
	node.Annotations = map[string]string{reservationAtAnnotation: reservationNow.Format(time.RFC3339)}

	starved := pendingPod("mid-0", pool.Name, 5*time.Minute)
	r := reservationReconciler(pool, linuxSmallPool(), node, riseLNode("rl-1"), starved,
		cacheVolumeAgentPod("cache-volumes-0", "rl-0", reservationNow.Add(-time.Hour)),
		placedPod("small-idle", linuxSmallPoolName, "rl-0", ""),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	remaining := remainingPodNames(t, r)
	if !remaining["cache-volumes-0"] {
		t.Error("the cache-volume agent is not a runner and must survive the drain")
	}
	if remaining["small-idle"] {
		t.Error("an idle runner of another pool should still be retired")
	}
}

func TestReservation_AFreshCacheVolumeAgentDoesNotHoldBackTheEarlyPath(t *testing.T) {
	pool := linuxMidPool()
	starved := kataPod(pendingPod("mid-0", pool.Name, 45*time.Second), 16000, 32768)

	r := reservationReconciler(pool, linuxSmallPool(), riseLNode("rl-0"), riseLNode("rl-1"), starved,
		cacheVolumeAgentPod("cache-volumes-0", "rl-0", reservationNow.Add(-30*time.Second)),
		kataPod(placedPod("rl-0-warm", "runner-pool-linux-16vcpu-64gb", "rl-0", ""), 16000, 65536),
		kataPod(placedPod("rl-1-job", "runner-pool-linux-16vcpu-64gb", "rl-1", "acme"), 16000, 65536),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if !isReserved(nodeByName(t, r, "rl-0")) {
		t.Error("a host holding only an idle runner and the cache-volume agent should be reserved before reservationGrace")
	}
}

// A 15-core shape needs 30.25 of a RISE-L's 31 CPUs, so the Pods outside the
// runners namespace decide whether a host can be cleared at all: on
// 2026-12-01 a host holding only DaemonSets and one remote-execution gateway
// replica was reserved and its starved Pod never fit.
func TestReservation_CountsPodsOutsideTheRunnersNamespace(t *testing.T) {
	pool := linuxMidPool()
	pool.Spec.PodCPUMilli = 30000
	starved := kataPod(pendingPod("mid-0", pool.Name, 5*time.Minute), 30000, 32768)
	other := func(namespace, name, node string, cpuMilli int64) *corev1.Pod {
		return &corev1.Pod{
			ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: namespace},
			Spec: corev1.PodSpec{NodeName: node, Containers: []corev1.Container{{
				Name: "main",
				Resources: corev1.ResourceRequirements{Requests: corev1.ResourceList{
					corev1.ResourceCPU: *resource.NewMilliQuantity(cpuMilli, resource.DecimalSI),
				}},
			}}},
			Status: corev1.PodStatus{Phase: corev1.PodRunning},
		}
	}

	r := reservationReconciler(pool, linuxSmallPool(), riseLNode("rl-0"), riseLNode("rl-1"), starved,
		other("kube-system", "daemons-rl-0", "rl-0", 700),
		other("tuist-sandboxes", "remote-execution-gateway-0", "rl-0", 100),
		other("kube-system", "daemons-rl-1", "rl-1", 700),
		kataPod(placedPod("rl-1-warm", linuxSmallPoolName, "rl-1", ""), 2000, 8192),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if isReserved(nodeByName(t, r, "rl-0")) {
		t.Error("rl-0 was reserved although its DaemonSets and gateway leave 30.2 CPUs for a 30.25 CPU Pod")
	}
	if !isReserved(nodeByName(t, r, "rl-1")) {
		t.Error("rl-1 seats the shape once its idle runner is retired and should be reserved")
	}
}

func reserveFor(node *corev1.Node, pool *tuistv1.RunnerPool, ago time.Duration) *corev1.Node {
	node.Spec.Taints = []corev1.Taint{{
		Key:    podtemplate.ReservationTaintKey,
		Value:  podtemplate.ReservationValue(pool.Name),
		Effect: corev1.TaintEffectNoSchedule,
	}}
	node.Annotations = map[string]string{
		reservationAtAnnotation: reservationNow.Add(-ago).UTC().Format(time.RFC3339),
	}
	return node
}

// A RISE-L seats one 16 vCPU Pod, so a pool short three of them is served
// one host at a time. Production, 2026-10-29 08:54: the reservation seated
// its Pod in 32 s and then held the host until the 15 minute timeout while
// the pool's other two Pods waited for it.
func TestReservation_HandsBackAHostOnceItSeatsWhatItCan(t *testing.T) {
	pool := starvedSince(linuxMidPool(), 3*time.Minute)
	pool.Spec.Replicas = 3
	seated := kataPod(placedPod("mid-0", pool.Name, "rl-0", ""), 16000, 32768)
	waiting := []*corev1.Pod{
		kataPod(pendingPod("mid-1", pool.Name, 3*time.Minute), 16000, 32768),
		kataPod(pendingPod("mid-2", pool.Name, 3*time.Minute), 16000, 32768),
	}

	r := reservationReconciler(pool, linuxSmallPool(),
		reserveFor(riseLNode("rl-0"), pool, 30*time.Second), riseLNode("rl-1"),
		seated, waiting[0], waiting[1],
		kataPod(placedPod("rl-1-warm", "runner-pool-linux-4vcpu-16gb", "rl-1", ""), 4000, 16384),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*seated, *waiting[0], *waiting[1]}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	released := nodeByName(t, r, "rl-0")
	if isReserved(released) {
		t.Fatal("held a host that cannot seat another Pod of the pool")
	}
	if inReservationCooldown(released, reservationNow) {
		t.Error("a host that seated its Pod must go back without a cooldown")
	}
	if !isReserved(nodeByName(t, r, "rl-1")) {
		t.Fatal("the pool's next Pod should get the next host in the same pass")
	}
}

// A host with room for another of the pool's Pods keeps accumulating
// seats for it.
func TestReservation_KeepsAHostThatCanSeatAnotherOwnPod(t *testing.T) {
	pool := starvedSince(linuxMidPool(), 3*time.Minute)
	pool.Spec.Replicas = 2
	seated := kataPod(placedPod("mid-0", pool.Name, "ax-0", ""), 16000, 32768)
	waiting := kataPod(pendingPod("mid-1", pool.Name, 3*time.Minute), 16000, 32768)

	r := reservationReconciler(pool, linuxSmallPool(),
		reserveFor(ax162Node("ax-0"), pool, 30*time.Second), ax162Node("ax-1"),
		seated, waiting,
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*seated, *waiting}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}

	if !isReserved(nodeByName(t, r, "ax-0")) {
		t.Fatal("released a host that still has room for the pool's next Pod")
	}
	if isReserved(nodeByName(t, r, "ax-1")) {
		t.Fatal("took a second reservation while the first is still useful")
	}
}

// An exclusive-CPU runner carries its budget at Pod level, with no
// container CPU or memory. Every capacity reader must still count the
// whole budget, or reservations, preemption and sandbox admission would
// see a running job as nearly free.
func TestExclusiveCPURunnerCountsItsPodLevelBudget(t *testing.T) {
	pool := &tuistv1.RunnerPool{
		ObjectMeta: metav1.ObjectMeta{Name: "linux-4vcpu-16gb", Namespace: "tuist-runners"},
		Spec: tuistv1.RunnerPoolSpec{
			OS:            "linux",
			RuntimeClass:  "kata-qemu",
			FleetSelector: "runners-linux",
			Image:         "ghcr.io/tuist/tuist-linux-runner:test",
			PodCPUMilli:   4000,
			PodMemoryMB:   16384,
			ExclusiveCPUs: true,
		},
	}
	pod, err := podtemplate.Build(pool, "runner-0", "runner-0", "http://dispatch", "http://internal-dispatch", "docker:28-dind", "", "", "", "", "")
	if err != nil {
		t.Fatalf("Build: %v", err)
	}
	pod.Spec.Overhead = corev1.ResourceList{
		corev1.ResourceCPU:    resource.MustParse("250m"),
		corev1.ResourceMemory: resource.MustParse("1Gi"),
	}

	footprint := podFootprint(pod)
	if got := footprint.Cpu().MilliValue(); got != 4250 {
		t.Errorf("podFootprint cpu = %dm, want 4250m", got)
	}
	if got := footprint.Memory().Value(); got != 17*gib {
		t.Errorf("podFootprint memory = %d, want 17Gi", got)
	}
	if got := podMemory(pod); got != 17*gib {
		t.Errorf("podMemory = %d, want 17Gi", got)
	}
	if got := allocationPodMemory(pod); got != 17*gib {
		t.Errorf("allocationPodMemory = %d, want 17Gi", got)
	}
	if got := fleetNodeSelector(pool)[podtemplate.PodLevelResourceManagersNodeLabel]; got != "true" {
		t.Errorf("fleetNodeSelector reserves hosts without %s", podtemplate.PodLevelResourceManagersNodeLabel)
	}
}

// A warm spare (no queued job behind it) must not hold the fleet's one
// reservation while it waits out a job, and must not take a sibling's warm
// runner of its own size. A Pod a queued job is waiting for still does both.
func TestReservation_WarmSpareTakesOnlyAHostThatClearsWithoutCost(t *testing.T) {
	sibling := largePool()
	sibling.Name = "macos-27-1-12vcpu-28gb"
	for _, tc := range []struct {
		name          string
		queued        int32
		smallReplicas int32
		ownIdle       bool
		m4Pod         *corev1.Pod
		want          bool
		retired       string
	}{
		{name: "spare does not wait out a job", m4Pod: placedPod("small-busy", "macos-26-6", "m4-0", "acme")},
		{name: "queued job waits out a job", queued: 1, m4Pod: placedPod("small-busy", "macos-26-6", "m4-0", "acme"), want: true},
		{name: "spare leaves a same-size warm runner", m4Pod: bootedMacOSPod("large-warm", sibling.Name, "m4-0", reservationNow.Add(-time.Hour))},
		{name: "queued job takes a same-size warm runner", queued: 1, m4Pod: bootedMacOSPod("large-warm", sibling.Name, "m4-0", reservationNow.Add(-time.Hour)), want: true, retired: "large-warm"},
		{name: "spare takes smaller idle runners", m4Pod: bootedMacOSPod("small-warm", "macos-26-6", "m4-0", reservationNow.Add(-time.Hour)), want: true, retired: "small-warm"},
		// 2026-12-06: a runner within its pool's allocation is recreated at
		// once and takes the next freed seat, so retiring it for a spare
		// only swaps which pool boots. That holds only while the spare's own
		// pool has an idle runner: 2026-12-07, a pool with none never placed
		// its spare on a fully allocated rack and started every job cold.
		{name: "spare leaves smaller idle runners their pool is allocated", smallReplicas: 3, ownIdle: true, m4Pod: bootedMacOSPod("small-warm", "macos-26-6", "m4-0", reservationNow.Add(-time.Hour))},
		{name: "spare with no idle runner takes smaller idle runners their pool is allocated", smallReplicas: 3, want: true, retired: "small-warm", m4Pod: bootedMacOSPod("small-warm", "macos-26-6", "m4-0", reservationNow.Add(-time.Hour))},
		{name: "spare takes a smaller idle runner beyond its pool's allocation", smallReplicas: 2, m4Pod: bootedMacOSPod("small-warm", "macos-26-6", "m4-0", reservationNow.Add(-time.Hour)), want: true, retired: "small-warm"},
		{name: "queued job takes smaller idle runners their pool is allocated", queued: 1, smallReplicas: 3, m4Pod: bootedMacOSPod("small-warm", "macos-26-6", "m4-0", reservationNow.Add(-time.Hour)), want: true, retired: "small-warm"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			pool := largePool()
			starved := pendingPod("large-0", pool.Name, 5*time.Minute)
			small := smallPool()
			small.Spec.Replicas = tc.smallReplicas
			objects := []client.Object{pool, sibling, small, m4Node("m4-0"), m4Node("m4-1"), starved, tc.m4Pod,
				placedPod("small-1", "macos-26-6", "m4-1", "acme"),
				placedPod("small-2", "macos-26-6", "m4-1", "acme"),
			}
			pods := []corev1.Pod{*starved}
			if tc.ownIdle {
				idle := bootedMacOSPod("large-idle", pool.Name, "m4-2", reservationNow.Add(-time.Hour))
				objects = append(objects, m4Node("m4-2"), idle)
				pods = append(pods, *idle)
			}
			r := reservationReconciler(objects...)
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
				_ = json.NewEncoder(w).Encode(scaling.Signals{Queued: tc.queued})
			}))
			defer server.Close()
			token := filepath.Join(t.TempDir(), "token")
			if err := os.WriteFile(token, []byte("test-token"), 0o600); err != nil {
				t.Fatal(err)
			}
			r.SignalsClient = scaling.NewClient(server.URL)
			r.SignalsClient.TokenPath = token

			for range 2 { // reserve, then clear the held host
				if err := r.reconcileReservation(context.Background(), pool, pods); err != nil {
					t.Fatalf("reconcileReservation: %v", err)
				}
			}
			if got := isReserved(nodeByName(t, r, "m4-0")); got != tc.want {
				t.Errorf("m4-0 reserved = %v, want %v", got, tc.want)
			}
			if isReserved(nodeByName(t, r, "m4-1")) {
				t.Error("m4-1 runs two jobs and must not be reserved")
			}
			if tc.retired != "" && remainingPodNames(t, r)[tc.retired] {
				t.Errorf("%s should have been retired to clear the host", tc.retired)
			}
			if !tc.want && !remainingPodNames(t, r)[tc.m4Pod.Name] {
				t.Errorf("%s must survive", tc.m4Pod.Name)
			}
		})
	}
}

// A reserved host's grant asks the server to pause its idle sandboxes and
// shrink the daemons to their floor, so a reservation counts them at that
// floor. On 2026-12-03 every production host ran sandboxes holding 2.4 to
// 8.3 CPUs, the 16vcpu-64gb pool (30.01 of 31 CPUs) took no reservation from
// 15:18 to 17:07, and its queued jobs waited up to 8,700 s.
func TestReservation_CountsSandboxDaemonsAtTheirFloor(t *testing.T) {
	pool := linuxMidPool()
	pool.Spec.PodCPUMilli = 30000
	starved := kataPod(pendingPod("mid-0", pool.Name, 5*time.Minute), 30000, 32768)
	daemon := func(name, node string, vmmCPUMilli int64) *corev1.Pod {
		requests := func(cpuMilli, memory int64) corev1.ResourceRequirements {
			return corev1.ResourceRequirements{Requests: corev1.ResourceList{
				corev1.ResourceCPU:    *resource.NewMilliQuantity(cpuMilli, resource.DecimalSI),
				corev1.ResourceMemory: *resource.NewQuantity(memory, resource.BinarySI),
			}}
		}
		return &corev1.Pod{
			ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "tuist-sandboxes", Labels: map[string]string{sandboxdLabel: "true"}},
			Spec: corev1.PodSpec{NodeName: node, Containers: []corev1.Container{
				{Name: sandboxdContainer, Resources: requests(100, 512<<20), Env: []corev1.EnvVar{
					{Name: "MEMORY_FLOOR_GIB", Value: "1"},
					{Name: "CPU_FLOOR_MILLI", Value: "250"},
				}},
				{Name: vmmContainer, Resources: requests(vmmCPUMilli, 20*gib)},
			}},
			Status: corev1.PodStatus{Phase: corev1.PodRunning},
		}
	}

	r := reservationReconciler(pool, linuxSmallPool(), riseLNode("rl-0"), riseLNode("rl-1"), starved,
		daemon("sandboxd-0", "rl-0", 8250),
		daemon("sandboxd-1", "rl-1", 6250),
		kataPod(placedPod("rl-1-warm", linuxSmallPoolName, "rl-1", ""), 2000, 8192),
	)
	r.SandboxesNamespace = "tuist-sandboxes"
	// Demand for the queued job, and the sandbox reclaim the reservation
	// publishes before tainting.
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.Method == http.MethodPost {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		_ = json.NewEncoder(w).Encode(scaling.Signals{Queued: 1})
	}))
	defer server.Close()
	token := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(token, []byte("test-token"), 0o600); err != nil {
		t.Fatal(err)
	}
	r.SignalsClient = scaling.NewClient(server.URL)
	r.SignalsClient.TokenPath = token
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}
	if isReserved(nodeByName(t, r, "rl-0")) {
		t.Error("rl-0 was reserved although rl-1's sandboxes hold less above their floor")
	}
	if !isReserved(nodeByName(t, r, "rl-1")) {
		t.Fatal("rl-1 seats the shape once its sandboxes are at their floor and should be reserved")
	}

	// Its sandboxes have not shrunk yet: a later pass keeps the host rather
	// than reading it as seated and handing it back, which would take it
	// again at once and restart its timeout on every pass.
	reservedAt := nodeByName(t, r, "rl-1").Annotations[reservationAtAnnotation]
	r.Now = func() time.Time { return reservationNow.Add(time.Minute) }
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}
	if !isReserved(nodeByName(t, r, "rl-1")) {
		t.Fatal("released rl-1 before its sandboxes reached their floor")
	}
	if got := nodeByName(t, r, "rl-1").Annotations[reservationAtAnnotation]; got != reservedAt {
		t.Errorf("rl-1 was handed back and reserved again (reserved at %s, now %s)", reservedAt, got)
	}
}

// Agent sandboxes above their floor are mostly in a turn, which the
// reservation does not wait out, while a CI job ends: on 2026-12-10 from
// 11:42 to 12:00 the 16vcpu-32gb pool reserved six such hosts in a row ahead
// of hosts running a job, released each after sandboxTurnReservationWait,
// and seated nothing. A remote execution worker's VMs are waited out, so
// they still rank as before.
func TestReservation_PrefersAHostRunningAJobOverOneHeldByAgentSandboxes(t *testing.T) {
	for _, tc := range []struct {
		name      string
		execution bool
		want      string
	}{
		{name: "agent sandboxes", want: "rl-job"},
		{name: "remote execution VMs", execution: true, want: "rl-sandbox"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			pool := linuxMidPool()
			pool.Spec.PodCPUMilli = 30000
			starved := kataPod(pendingPod("mid-0", pool.Name, 5*time.Minute), 30000, 32768)
			daemon := &corev1.Pod{
				ObjectMeta: metav1.ObjectMeta{Name: "daemon-0", Namespace: "tuist-sandboxes", Labels: map[string]string{sandboxdLabel: "true"}},
				Spec: corev1.PodSpec{NodeName: "rl-sandbox", Containers: []corev1.Container{
					{Name: sandboxdContainer, Resources: corev1.ResourceRequirements{Requests: corev1.ResourceList{
						corev1.ResourceCPU:    *resource.NewMilliQuantity(4250, resource.DecimalSI),
						corev1.ResourceMemory: *resource.NewQuantity(gib, resource.BinarySI),
					}}, Env: []corev1.EnvVar{
						{Name: "MEMORY_FLOOR_GIB", Value: "1"},
						{Name: "CPU_FLOOR_MILLI", Value: "250"},
					}},
				}},
				Status: corev1.PodStatus{Phase: corev1.PodRunning},
			}
			if tc.execution {
				daemon.Labels = map[string]string{executionDaemonLabel: "true"}
			}

			// rl-job sorts first by name too, so the sandbox host wins only on rank.
			r := reservationReconciler(pool, linuxSmallPool(), riseLNode("rl-sandbox"), riseLNode("rl-job"), starved, daemon,
				kataPod(placedPod("job-0", linuxSmallPoolName, "rl-job", "acme"), 2000, 8192),
			)
			r.SandboxesNamespace = "tuist-sandboxes"
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
				if req.Method == http.MethodPost {
					w.WriteHeader(http.StatusNoContent)
					return
				}
				_ = json.NewEncoder(w).Encode(scaling.Signals{Queued: 1})
			}))
			defer server.Close()
			token := filepath.Join(t.TempDir(), "token")
			if err := os.WriteFile(token, []byte("test-token"), 0o600); err != nil {
				t.Fatal(err)
			}
			r.SignalsClient = scaling.NewClient(server.URL)
			r.SignalsClient.TokenPath = token
			if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
				t.Fatalf("reconcileReservation: %v", err)
			}
			for _, name := range []string{"rl-sandbox", "rl-job"} {
				if got := isReserved(nodeByName(t, r, name)); got != (name == tc.want) {
					t.Errorf("%s reserved = %t, want the reservation on %s", name, got, tc.want)
				}
			}
		})
	}
}

// Agent sandboxes still above their floor once the reclaim has had its time
// are in a turn, which can outlast the reservation (2026-12-08 jdkg4,
// 2026-12-10 lh6sp), so the host is rested and another one reserved. A
// remote execution worker's VMs end within ten minutes and are waited out.
func TestReservation_RestsAHostHeldBySandboxTurns(t *testing.T) {
	for _, tc := range []struct {
		name      string
		execution bool
		released  bool
		// age of the reservation; 0 means past sandboxTurnReservationWait.
		age time.Duration
		// queued jobs the signals report; nil leaves demand unknown (backed).
		queued *int32
		// turnsReleasedAgo marks the host as released for turns that long ago.
		turnsReleasedAgo time.Duration
		rest             time.Duration
	}{
		{name: "agent sandboxes in a turn", released: true, rest: sandboxTurnReservationRest},
		{name: "remote execution VMs", execution: true},
		// 2026-12-23 16:17 to 16:47: srstt and 2j9rr were each released for
		// turns, taken again and released again, seating nothing.
		{name: "turns again within the hour", released: true, turnsReleasedAgo: 20 * time.Minute, rest: reservationCooldown},
		{name: "turns again after the hour", released: true, turnsReleasedAgo: 2 * time.Hour, rest: sandboxTurnReservationRest},
		// 2026-12-23 18:03 to 18:16: an 8vcpu-32gb spare held the fleet's
		// first reservation 3 minutes at a time on hosts in a turn.
		{name: "warm spare stops waiting sooner", released: true, age: time.Minute, queued: ptr.To[int32](0), rest: sandboxTurnReservationRest},
		{name: "queued job waits the full turn wait", age: time.Minute, queued: ptr.To[int32](1)},
	} {
		t.Run(tc.name, func(t *testing.T) {
			pool := linuxMidPool()
			pool.Spec.PodCPUMilli = 30000
			starved := kataPod(pendingPod("mid-0", pool.Name, 10*time.Minute), 30000, 32768)
			daemon := &corev1.Pod{
				ObjectMeta: metav1.ObjectMeta{Name: "daemon-0", Namespace: "tuist-sandboxes", Labels: map[string]string{sandboxdLabel: "true"}},
				Spec: corev1.PodSpec{NodeName: "rl-0", Containers: []corev1.Container{
					{Name: sandboxdContainer, Resources: corev1.ResourceRequirements{Requests: corev1.ResourceList{
						corev1.ResourceCPU:    *resource.NewMilliQuantity(4250, resource.DecimalSI),
						corev1.ResourceMemory: *resource.NewQuantity(gib, resource.BinarySI),
					}}, Env: []corev1.EnvVar{
						{Name: "MEMORY_FLOOR_GIB", Value: "1"},
						{Name: "CPU_FLOOR_MILLI", Value: "250"},
					}},
				}},
				Status: corev1.PodStatus{Phase: corev1.PodRunning},
			}
			if tc.execution {
				daemon.Labels = map[string]string{executionDaemonLabel: "true"}
			}
			node := riseLNode("rl-0")
			node.Spec.Taints = append(node.Spec.Taints, corev1.Taint{
				Key:    podtemplate.ReservationTaintKey,
				Value:  podtemplate.ReservationValue(pool.Name),
				Effect: corev1.TaintEffectNoSchedule,
			})
			age := tc.age
			if age == 0 {
				age = sandboxTurnReservationWait + time.Minute
			}
			node.Annotations = map[string]string{
				reservationAtAnnotation: reservationNow.Add(-age).Format(time.RFC3339),
			}
			if tc.turnsReleasedAgo > 0 {
				node.Annotations[sandboxTurnReleasedAtAnnotation] = reservationNow.Add(-tc.turnsReleasedAgo).Format(time.RFC3339)
			}

			r := reservationReconciler(pool, linuxSmallPool(), node, riseLNode("rl-1"), starved, daemon)
			r.SandboxesNamespace = "tuist-sandboxes"
			if tc.queued != nil {
				server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
					if req.Method == http.MethodPost {
						w.WriteHeader(http.StatusNoContent)
						return
					}
					_ = json.NewEncoder(w).Encode(scaling.Signals{Queued: *tc.queued})
				}))
				defer server.Close()
				token := filepath.Join(t.TempDir(), "token")
				if err := os.WriteFile(token, []byte("test-token"), 0o600); err != nil {
					t.Fatal(err)
				}
				r.SignalsClient = scaling.NewClient(server.URL)
				r.SignalsClient.TokenPath = token
			}
			if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
				t.Fatalf("reconcileReservation: %v", err)
			}

			held := nodeByName(t, r, "rl-0")
			if isReserved(held) == tc.released {
				t.Fatalf("rl-0 reserved = %t, want %t", isReserved(held), !tc.released)
			}
			if !tc.released {
				return
			}
			if !inReservationCooldown(held, reservationNow) {
				t.Error("rl-0 was released without a cooldown, so it would be reserved again at once")
			}
			// Only briefly the first time, though: a host rested as long as a
			// timed-out one is out of the running for the burst it was
			// reserved for (2026-12-21).
			if !inReservationCooldown(held, reservationNow.Add(tc.rest-time.Second)) || inReservationCooldown(held, reservationNow.Add(tc.rest+time.Second)) {
				t.Errorf("rl-0 rests until %s, want %s", held.Annotations[reservationCooldownAnnotation], tc.rest)
			}
			if held.Annotations[sandboxTurnReleasedAtAnnotation] != reservationNow.UTC().Format(time.RFC3339) {
				t.Errorf("rl-0 %s = %q, want this release recorded", sandboxTurnReleasedAtAnnotation, held.Annotations[sandboxTurnReleasedAtAnnotation])
			}
			if !isReserved(nodeByName(t, r, "rl-1")) {
				t.Error("rl-1 seats the shape and should take the reservation")
			}
		})
	}
}

// A candidate pool never takes a host from its siblings (2026-12-03).
func TestReservation_RunnerImageCandidateTakesNoHost(t *testing.T) {
	pool := largePool()
	pool.Labels = map[string]string{runnerImageCandidateLabel: "true"}
	starved := pendingPod("large-0", pool.Name, 5*time.Minute)
	r := reservationReconciler(pool, smallPool(), m4Node("m4-0"), m4Node("m4-1"), starved,
		placedPod("small-0", "macos-26-6", "m4-0", "acme"),
		placedPod("small-1", "macos-26-6", "m4-0", "acme"),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}
	for _, name := range []string{"m4-0", "m4-1"} {
		if isReserved(nodeByName(t, r, name)) {
			t.Fatalf("%s was reserved for a candidate pool", name)
		}
	}
}

// A Linux candidate's only Pods are the line probe's, which no other pool
// can run, so a full fleet reserves a host for it (2026-12-16).
func TestReservation_LinuxRunnerImageCandidateReservesForItsProbe(t *testing.T) {
	pool := linuxLargePool()
	pool.Name += "-candidate"
	pool.Labels = map[string]string{runnerImageCandidateLabel: "true"}
	starved := pendingPod("probe-0", pool.Name, 5*time.Minute)
	r := reservationReconciler(pool, linuxSmallPool(), ax162Node("bm-0"), ax162Node("bm-1"), starved,
		placedPod("small-0", linuxSmallPoolName, "bm-0", "acme"),
		placedPod("small-1", linuxSmallPoolName, "bm-1", "acme"),
		placedPod("small-2", linuxSmallPoolName, "bm-1", "acme"),
	)
	if err := r.reconcileReservation(context.Background(), pool, []corev1.Pod{*starved}); err != nil {
		t.Fatalf("reconcileReservation: %v", err)
	}
	if !isReserved(nodeByName(t, r, "bm-0")) {
		t.Fatal("bm-0 was not reserved for the Linux candidate's probe")
	}
}

func largeShapeRiseLNode(name string) *corev1.Node {
	node := riseLNode(name)
	node.Labels[podtemplate.LargeShapeHostLabel] = "true"
	return node
}

// An 8vcpu-32gb pool starved for a minute borrows a large-shape host held
// only by an idle warm 16 vCPU runner, while another warm 16 vCPU runner
// stays for the large shapes' own jobs. Replaying 2026-12-11 to 12-16 this
// cut customer 8vcpu-32gb waits over a minute from 179 to 60.
func TestReservation_BorrowsALargeShapeHostKeepingOneWarmRunner(t *testing.T) {
	for _, tc := range []struct {
		name        string
		starvedFor  time.Duration
		largeQueued int32
		busyBig1    bool
		want        string
	}{
		{name: "two warm, none queued", starvedFor: 5 * time.Minute, want: "big-0"},
		{name: "last warm runner", starvedFor: 5 * time.Minute, busyBig1: true},
		{name: "large shape has a queued job", starvedFor: 5 * time.Minute, largeQueued: 1},
		{name: "refused for under a minute", starvedFor: 45 * time.Second},
	} {
		t.Run(tc.name, func(t *testing.T) {
			borrower := starvedSince(&tuistv1.RunnerPool{
				ObjectMeta: metav1.ObjectMeta{Name: "runner-pool-linux-8vcpu-32gb", Namespace: "runners"},
				Spec: tuistv1.RunnerPoolSpec{
					OS: "linux", FleetSelector: linuxReservationFleet,
					PodCPUMilli: 14000, PodMemoryMB: 37 * 1024, BorrowLargeShapeHosts: true,
				},
			}, tc.starvedFor)
			large := linuxLargePool()
			large.Spec.LargeShapeHosts = true
			large.Spec.PodCPUMilli = 30000
			starved := pendingPod("borrower-0", borrower.Name, tc.starvedFor)

			warm := func(name, node string) *corev1.Pod {
				pod := warmLinuxRunnerPod(name, large.Spec.Image, large.Name, "")
				pod.Namespace = "runners"
				pod.Spec.NodeName = node
				return pod
			}
			second := warm("large-warm-1", "big-1")
			if tc.busyBig1 {
				second.Labels["tuist.dev/runner-pool-owner"] = "acme"
			}
			r := reservationReconciler(borrower, large, linuxSmallPool(), starved,
				largeShapeRiseLNode("big-0"), largeShapeRiseLNode("big-1"), warm("large-warm-0", "big-0"), second)
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
				queued := int32(2)
				if req.URL.Query().Get("fleet") == large.Name {
					queued = tc.largeQueued
				}
				_ = json.NewEncoder(w).Encode(scaling.Signals{Queued: queued})
			}))
			defer server.Close()
			token := filepath.Join(t.TempDir(), "token")
			if err := os.WriteFile(token, []byte("test-token"), 0o600); err != nil {
				t.Fatal(err)
			}
			r.SignalsClient = scaling.NewClient(server.URL)
			r.SignalsClient.TokenPath = token

			if err := r.reconcileReservation(context.Background(), borrower, []corev1.Pod{*starved}); err != nil {
				t.Fatalf("reconcileReservation: %v", err)
			}
			for _, name := range []string{"big-0", "big-1"} {
				node := nodeByName(t, r, name)
				lent := node.Labels[podtemplate.LargeShapeLentLabel] == podtemplate.ReservationValue(borrower.Name)
				if want := name == tc.want; isReserved(node) != want || lent != want {
					t.Fatalf("%s reserved = %v, lent = %v, want %v", name, isReserved(node), lent, want)
				}
			}
			if tc.want == "" {
				return
			}
			if err := r.releaseReservation(context.Background(), nodeByName(t, r, tc.want), time.Time{}); err != nil {
				t.Fatal(err)
			}
			if _, ok := nodeByName(t, r, tc.want).Labels[podtemplate.LargeShapeLentLabel]; ok {
				t.Fatal("release left the host lent")
			}
		})
	}
}
