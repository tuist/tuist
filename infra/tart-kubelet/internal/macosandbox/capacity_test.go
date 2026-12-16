package macosandbox

import (
	"context"
	"encoding/json"
	"errors"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/nodeagent"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/client-go/kubernetes/fake"
	k8stesting "k8s.io/client-go/testing"
)

func capacityFixture() (*KubeCapacity, *corev1.Node, *Record) {
	node := &corev1.Node{ObjectMeta: metav1.ObjectMeta{Name: "mac-1", UID: "node-1"}, Status: corev1.NodeStatus{Allocatable: corev1.ResourceList{corev1.ResourceCPU: resource.MustParse("16"), corev1.ResourceMemory: resource.MustParse("48Gi")}, Conditions: []corev1.NodeCondition{{Type: corev1.NodeReady, Status: corev1.ConditionTrue}}}}
	grant, _ := json.Marshal(Grant{CPUMilli: 16000, MemoryBytes: 48 * 1024 * 1024 * 1024, Slots: 2, Allow: true, NodeUID: "node-1", ControlUID: "control-1", ObservedAt: time.Now()})
	node.Annotations = map[string]string{GrantAnnotation: string(grant)}
	k := &KubeCapacity{Kube: fake.NewSimpleClientset(node), Node: node.Name, NodeUID: string(node.UID), Namespace: Namespace, ControlUID: "control-1"}
	return k, node, &Record{NodeUID: "node-1", CreateArgs: protocol.CreateArgs{SandboxID: uuid.NewString(), VCPUs: 8, MemoryMB: 8192}}
}
func TestGrantRequiresFreshMatchingNodeAndControlIdentity(t *testing.T) {
	cases := []struct {
		name   string
		mutate func(*corev1.Node, *Grant)
	}{
		{"expired", func(_ *corev1.Node, g *Grant) { g.ObservedAt = time.Now().Add(-16 * time.Second) }},
		{"unknown CI", func(_ *corev1.Node, g *Grant) { g.Allow = false }},
		{"CPU occupied by CI", func(_ *corev1.Node, g *Grant) { g.CPUMilli = 4000 }},
		{"memory occupied by CI", func(_ *corev1.Node, g *Grant) { g.MemoryBytes = 4 * 1024 * 1024 * 1024 }},
		{"VM slots occupied by CI", func(_ *corev1.Node, g *Grant) { g.Slots = 0 }},
		{"replaced node", func(n *corev1.Node, _ *Grant) { n.UID = "replacement" }},
		{"replaced control", func(_ *corev1.Node, g *Grant) { g.ControlUID = "replacement" }},
		{"unknown health", func(n *corev1.Node, _ *Grant) { n.Status.Conditions = nil }},
		{"cordoned", func(n *corev1.Node, _ *Grant) { n.Spec.Unschedulable = true }},
		{"CI reservation", func(n *corev1.Node, _ *Grant) {
			n.Spec.Taints = []corev1.Taint{{Key: "tuist.dev/reserved-for", Effect: corev1.TaintEffectNoSchedule}}
		}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			k, n, r := capacityFixture()
			var grant Grant
			_ = json.Unmarshal([]byte(n.Annotations[GrantAnnotation]), &grant)
			tc.mutate(n, &grant)
			raw, _ := json.Marshal(grant)
			n.Annotations[GrantAnnotation] = string(raw)
			_, _ = k.Kube.CoreV1().Nodes().Update(context.Background(), n, metav1.UpdateOptions{})
			if !errors.Is(k.Allow(context.Background(), r), ErrCapacity) {
				t.Fatal("unsafe grant accepted")
			}
		})
	}
}
func TestExecutionReservationCountsPendingAndTerminatingCI(t *testing.T) {
	k, _, r := capacityFixture()
	ctx := context.Background()
	if err := k.Reserve(ctx, r); err != nil {
		t.Fatal(err)
	}
	for i, phase := range []corev1.PodPhase{corev1.PodPending, corev1.PodRunning} {
		pod := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Name: []string{"pending-ci", "terminating-ci"}[i], Namespace: "ci"}, Spec: corev1.PodSpec{NodeName: k.Node, Containers: []corev1.Container{{Name: "ci", Resources: corev1.ResourceRequirements{Requests: corev1.ResourceList{corev1.ResourceCPU: resource.MustParse("4"), corev1.ResourceMemory: resource.MustParse("8Gi")}}}}}, Status: corev1.PodStatus{Phase: phase}}
		if i == 1 {
			now := metav1.Now()
			pod.DeletionTimestamp = &now
			pod.Finalizers = []string{"runtime-fence"}
		}
		if _, err := k.Kube.CoreV1().Pods("ci").Create(ctx, pod, metav1.CreateOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	if !errors.Is(k.Fits(ctx), ErrCapacity) {
		t.Fatal("three VM slots admitted")
	}
	if err := k.Release(ctx, r); err != nil {
		t.Fatal(err)
	}
	if err := k.Fits(ctx); err != nil {
		t.Fatal(err)
	}
}

// A grant can count an idle runner as reclaimable that CI never retires.
// The reservation must refuse well before the command's deadline, which the
// server shares, so the server tries another host instead of timing out.
func TestReserveRefusesWhenCINeverGivesUpTheSlot(t *testing.T) {
	k, _, r := capacityFixture()
	k.CIWait = 300 * time.Millisecond
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	for _, name := range []string{"runner-a", "runner-b"} {
		pod := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "ci"}, Spec: corev1.PodSpec{NodeName: k.Node, Containers: []corev1.Container{{Name: "ci", Resources: corev1.ResourceRequirements{Requests: corev1.ResourceList{corev1.ResourceCPU: resource.MustParse("4"), corev1.ResourceMemory: resource.MustParse("8Gi")}}}}}, Status: corev1.PodStatus{Phase: corev1.PodRunning}}
		if _, err := k.Kube.CoreV1().Pods("ci").Create(ctx, pod, metav1.CreateOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	err := k.Reserve(ctx, r)
	if !errors.Is(err, ErrCapacity) {
		t.Fatalf("want ErrCapacity, got %v", err)
	}
	if ctx.Err() != nil {
		t.Fatal("refused only at the caller's deadline")
	}
}

// A request to the API server that hangs must not hold the create until
// the command's deadline, which the server shares (2026-12-02: ber1 b11's
// Node Get ran 2m0.01s and the server recorded "node did not answer in
// time"). One cut short is retried within CIWait; one that never answers
// refuses, which the server answers by trying the next host.
func TestReserveDoesNotWaitOnAHungAPIRequest(t *testing.T) {
	for _, tc := range []struct {
		name    string
		hangs   func(get int) bool
		hangFor time.Duration
		want    error
	}{
		{"hung once, then answering", func(get int) bool { return get == 2 }, 300 * time.Millisecond, nil},
		{"never answering", func(int) bool { return true }, time.Hour, ErrCapacity},
	} {
		t.Run(tc.name, func(t *testing.T) {
			k, _, r := capacityFixture()
			k.CIWait = 2 * time.Second
			k.APITimeout = 100 * time.Millisecond
			stuck := make(chan struct{})
			defer close(stuck)
			gets := 0
			var mu sync.Mutex
			k.Kube.(*fake.Clientset).PrependReactor("get", "nodes", func(k8stesting.Action) (bool, runtime.Object, error) {
				mu.Lock()
				gets++
				hang := tc.hangs(gets)
				mu.Unlock()
				if hang {
					// The fake client serializes requests, so a hung one
					// that never ends would also hang the retries.
					select {
					case <-stuck:
					case <-time.After(tc.hangFor):
					}
				}
				return false, nil, nil
			})
			ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			defer cancel()
			start := time.Now()
			err := k.Reserve(ctx, r)
			if tc.want == nil && err != nil || tc.want != nil && !errors.Is(err, tc.want) {
				t.Fatalf("want %v, got %v", tc.want, err)
			}
			if elapsed := time.Since(start); elapsed > time.Second {
				t.Fatalf("waited %s on a hung request", elapsed)
			}
		})
	}
}

func TestRecoveryRecreatesChargeWhileAdmissionRevoked(t *testing.T) {
	k, n, r := capacityFixture()
	ctx := context.Background()
	n.Annotations = nil
	_, _ = k.Kube.CoreV1().Nodes().Update(ctx, n, metav1.UpdateOptions{})
	if k.Reserve(ctx, r) == nil {
		t.Fatal("new admission without grant")
	}
	if err := k.Hold(ctx, r); err != nil {
		t.Fatal(err)
	}
	pod, err := k.Kube.CoreV1().Pods(Namespace).Get(ctx, reservationName(r.SandboxID, "mac-1"), metav1.GetOptions{})
	if err != nil {
		t.Fatal(err)
	}
	if len(pod.Finalizers) != 1 || pod.Finalizers[0] != ReservationFinalizer {
		t.Fatal("missing fence")
	}
	// The scheduler must see the sandbox's VM slot, or it binds a runner into it.
	if q := pod.Spec.Containers[0].Resources.Requests[nodeagent.MacosVMResource]; q.Value() != 1 {
		t.Fatalf("reservation requests %s VM slots, want 1", q.String())
	}
	r.NodeUID = "other-node"
	if k.Release(ctx, r) == nil {
		t.Fatal("released another owner's charge")
	}
}

// When a Mac stops answering mid-create, the server creates the sandbox on
// another Mac while the first still holds its reservation until it deletes
// the incomplete create. Each Mac holds its own (2026-12-01: named after the
// sandbox alone, every fallback failed with "execution reservation ownership
// changed").
func TestCreateSucceedsWhileAnotherMacHoldsTheSameSandbox(t *testing.T) {
	k, _, record := capacityFixture()
	m, _, _, args := harness(t)
	args.SandboxID = record.SandboxID
	m.Capacity = k
	ctx := context.Background()
	other := &KubeCapacity{Kube: k.Kube, Node: "mac-2", NodeUID: "node-2", Namespace: Namespace}
	if err := other.Hold(ctx, &Record{NodeUID: "node-2", CreateArgs: args}); err != nil {
		t.Fatal(err)
	}
	if err := m.Create(ctx, args); err != nil {
		t.Fatalf("create refused while another Mac holds the sandbox: %v", err)
	}
	if err := m.Delete(ctx, args.SandboxID); err != nil {
		t.Fatal(err)
	}
	if _, err := k.Kube.CoreV1().Pods(Namespace).Get(ctx, reservationName(args.SandboxID, "mac-1"), metav1.GetOptions{}); !apierrors.IsNotFound(err) {
		t.Fatalf("own reservation not released: %v", err)
	}
	pod, err := k.Kube.CoreV1().Pods(Namespace).Get(ctx, reservationName(args.SandboxID, "mac-2"), metav1.GetOptions{})
	if err != nil || pod.Spec.NodeName != "mac-2" || pod.DeletionTimestamp != nil {
		t.Fatalf("released another Mac's reservation: %v", err)
	}
}

// A reservation created before names included the Mac keeps working until the
// sandbox leaves it, and another Mac's legacy one is never released.
func TestLegacyReservationIsHeldAndReleasedOnlyByItsMac(t *testing.T) {
	k, _, r := capacityFixture()
	ctx := context.Background()
	legacy := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Name: legacyReservationName(r.SandboxID), Namespace: Namespace, Labels: map[string]string{RoleLabel: "execution", IDLabel: r.SandboxID}, Annotations: map[string]string{NodeUIDAnnotation: "node-1"}, Finalizers: []string{ReservationFinalizer}}, Spec: corev1.PodSpec{NodeName: "mac-1", Containers: []corev1.Container{{Name: "sandbox", Resources: corev1.ResourceRequirements{Requests: corev1.ResourceList{corev1.ResourceCPU: resource.MustParse("8"), corev1.ResourceMemory: resource.MustParse("8192Mi")}}}}}}
	if _, err := k.Kube.CoreV1().Pods(Namespace).Create(ctx, legacy, metav1.CreateOptions{}); err != nil {
		t.Fatal(err)
	}
	other := &KubeCapacity{Kube: k.Kube, Node: "mac-2", NodeUID: "node-2", Namespace: Namespace}
	if err := other.Release(ctx, &Record{NodeUID: "node-2", CreateArgs: r.CreateArgs}); err != nil {
		t.Fatal(err)
	}
	if err := k.Hold(ctx, r); err != nil {
		t.Fatal(err)
	}
	if _, err := k.Kube.CoreV1().Pods(Namespace).Get(ctx, reservationName(r.SandboxID, "mac-1"), metav1.GetOptions{}); !apierrors.IsNotFound(err) {
		t.Fatalf("second reservation created beside the legacy one: %v", err)
	}
	if err := k.Release(ctx, r); err != nil {
		t.Fatal(err)
	}
	if _, err := k.Kube.CoreV1().Pods(Namespace).Get(ctx, legacyReservationName(r.SandboxID), metav1.GetOptions{}); !apierrors.IsNotFound(err) {
		t.Fatalf("legacy reservation not released: %v", err)
	}
}

func TestCILaunchRepairsForceDeletedResidentCharge(t *testing.T) {
	k, _, record := capacityFixture()
	m, runtime, _, args := harness(t)
	args.SandboxID = record.SandboxID
	m.Capacity = k
	ctx := context.Background()
	if err := m.Create(ctx, args); err != nil {
		t.Fatal(err)
	}
	if err := k.Kube.CoreV1().Pods(Namespace).Delete(ctx, reservationName(args.SandboxID, "mac-1"), metav1.DeleteOptions{}); err != nil {
		t.Fatal(err)
	}
	service := &Service{manager: m, capacity: k, ready: true}
	release, err := service.LaunchGuard(ctx, "ci")
	if err != nil {
		t.Fatal(err)
	}
	release()
	pod, err := k.Kube.CoreV1().Pods(Namespace).Get(ctx, reservationName(args.SandboxID, "mac-1"), metav1.GetOptions{})
	if err != nil || len(pod.Finalizers) != 1 || runtime.states[args.SandboxID] != "running" {
		t.Fatalf("resident charge not repaired: %v", err)
	}
	pod.Status.Phase = corev1.PodSucceeded
	if _, err = k.Kube.CoreV1().Pods(Namespace).Update(ctx, pod, metav1.UpdateOptions{}); err != nil {
		t.Fatal(err)
	}
	if release, err = service.LaunchGuard(ctx, "ci"); err == nil {
		release()
		t.Fatal("terminal reservation permitted a live VM to disappear from accounting")
	}
}
