package macos

import (
	"context"
	"errors"
	"fmt"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/go-logr/logr"
	applesilicon "github.com/scaleway/scaleway-sdk-go/api/applesilicon/v1alpha1"
	"github.com/scaleway/scaleway-sdk-go/scw"
	"github.com/tuist/tuist/infra/cluster-api-provider-tuist/internal/capiconditions"
	corev1 "k8s.io/api/core/v1"
	rbacv1 "k8s.io/api/rbac/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/tools/record"
	"k8s.io/utils/ptr"
	clusterv1 "sigs.k8s.io/cluster-api/api/core/v1beta1"

	"github.com/tuist/tuist/infra/cluster-api-provider-tuist/controllers/shared"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"

	infrav1 "github.com/tuist/tuist/infra/cluster-api-provider-tuist/api/v1alpha1"
	"github.com/tuist/tuist/infra/cluster-api-provider-tuist/internal/credentials"
	"github.com/tuist/tuist/infra/cluster-api-provider-tuist/internal/scaleway"
	bootstrap "github.com/tuist/tuist/infra/macos-host-bootstrap"
)

// recordUpdateFailure is the safety primitive that bounds the
// drift-loop's retry behaviour. Tests document the contract:
// counter increments per call; only crosses into the terminal
// FailureReason state once the cap is reached; cap=0 disables
// terminal transition entirely (escape hatch documented on the
// flag).

// fakeRecorder is the FakeRecorder from client-go but its full
// import path is a mouthful and tests don't read the events back —
// just need a recorder that doesn't panic on Eventf.
func fakeRecorder() record.EventRecorder {
	return record.NewFakeRecorder(32)
}

// hostConfigDrift gates the host-config re-push: it fires when the
// operator's computed hash differs from what the Machine last recorded,
// which is what makes a script/fleet-config/binary change roll to
// existing hosts. The migration case (empty machine hash on upgrade)
// must drift exactly once.
func TestHostConfigDrift(t *testing.T) {
	cases := []struct {
		name         string
		operatorHash string
		machineHash  string
		want         bool
	}{
		{"matching hashes do not drift", "abc", "abc", false},
		{"differing hashes drift", "abc", "def", true},
		{"empty machine hash drifts once (migration)", "abc", "", true},
		{"empty operator hash never drifts", "", "abc", false},
		{"both empty does not drift", "", "", false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := hostConfigDrift(tc.operatorHash, tc.machineHash); got != tc.want {
				t.Fatalf("hostConfigDrift(%q, %q) = %v, want %v", tc.operatorHash, tc.machineHash, got, tc.want)
			}
		})
	}
}

func TestRecordUpdateFailure_IncrementsAttempts(t *testing.T) {
	machine := &infrav1.ScalewayAppleSiliconMachine{}
	recordUpdateFailure(machine, errors.New("boom"), 5, "broken-hash", logr.Discard(), fakeRecorder())
	if machine.Status.TartKubeletUpdateAttempts != 1 {
		t.Fatalf("attempts: got %d, want 1", machine.Status.TartKubeletUpdateAttempts)
	}
	if machine.Status.FailureReason != nil {
		t.Fatalf("did not expect terminal failure on attempt 1; got %q", *machine.Status.FailureReason)
	}
}

func TestRecordUpdateFailure_TransitionsToFailedAtCap(t *testing.T) {
	machine := &infrav1.ScalewayAppleSiliconMachine{}
	for i := 0; i < 5; i++ {
		recordUpdateFailure(machine, errors.New("boom"), 5, "broken-hash", logr.Discard(), fakeRecorder())
	}
	if machine.Status.TartKubeletUpdateAttempts != 5 {
		t.Fatalf("attempts: got %d, want 5", machine.Status.TartKubeletUpdateAttempts)
	}
	if machine.Status.FailureReason == nil {
		t.Fatal("expected FailureReason to be set after 5 attempts")
	}
	if got, want := *machine.Status.FailureReason, "TartKubeletUpdateExceededRetries"; got != want {
		t.Fatalf("FailureReason: got %q, want %q", got, want)
	}
	if machine.Status.Phase != "Failed" {
		t.Fatalf("Phase: got %q, want Failed", machine.Status.Phase)
	}
	if machine.Status.FailureMessage == nil {
		t.Fatal("expected FailureMessage to be set")
	}
	if got, want := machine.Status.FailedHostConfigHash, "broken-hash"; got != want {
		t.Fatalf("FailedHostConfigHash: got %q, want %q", got, want)
	}
}

// Regression for the silent-wedge: the reconcile tail is reached on every
// pass for a terminal machine (the drift gate skips, it does not return), so
// an unconditional Phase="Ready" there reset the "Failed" recordUpdateFailure
// had set. Machines then carried FailureReason while reporting Ready, and the
// "stuck Failed" alert — which needs phase="Failed" held for 30m — stayed
// green while hosts sat wedged on a stale tart-kubelet.
func TestTerminalPhasePinned(t *testing.T) {
	reason := "TartKubeletUpdateExceededRetries"
	cases := []struct {
		name          string
		failureReason *string
		want          bool
	}{
		{"terminal failure pins the phase", &reason, true},
		{"healthy machine keeps advancing to Ready", nil, false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := terminalPhasePinned(tc.failureReason); got != tc.want {
				t.Fatalf("terminalPhasePinned() = %v, want %v", got, tc.want)
			}
		})
	}
}

// A machine that exhausts its retry budget must still read as Failed after
// later reconciles fall through the tail — the exact sequence that hid three
// production hosts. Phase only returns to Ready once the terminal state is
// lifted.
func TestTerminalPhaseSurvivesSubsequentReconciles(t *testing.T) {
	machine := &infrav1.ScalewayAppleSiliconMachine{}
	for i := 0; i < 5; i++ {
		recordUpdateFailure(machine, errors.New("dial :22 i/o timeout"), 5, "desired-hash", logr.Discard(), fakeRecorder())
	}
	if machine.Status.Phase != "Failed" {
		t.Fatalf("Phase after cap: got %q, want Failed", machine.Status.Phase)
	}

	// Stand in for the reconcile tail running again on a terminal machine.
	for i := 0; i < 3; i++ {
		if !terminalPhasePinned(machine.Status.FailureReason) {
			machine.Status.Phase = "Ready"
		}
	}
	if machine.Status.Phase != "Failed" {
		t.Fatalf("terminal phase must survive later reconciles; got %q", machine.Status.Phase)
	}

	clearUpdateFailure(machine, "host config drifted since the failure was recorded", logr.Discard(), fakeRecorder())
	if terminalPhasePinned(machine.Status.FailureReason) {
		t.Fatal("clearing the terminal failure must unpin the phase")
	}
}

// Regression for the retry-cap defeat: a broken config never updates
// Status.HostConfigHash, so the self-heal must key on the FAILED hash — else
// every reconcile sees drift-vs-applied and clears the cap forever.
func TestShouldClearTerminalFailure(t *testing.T) {
	now := time.Date(2026, 8, 10, 12, 0, 0, 0, time.UTC)
	at := func(d time.Duration) *metav1.Time {
		return &metav1.Time{Time: now.Add(d)}
	}
	cases := []struct {
		name        string
		desired     string
		failed      string
		terminal    bool
		lastFailure *metav1.Time
		retryAfter  time.Duration
		wantClear   bool
	}{
		// Hash-drift exit.
		{"same broken config stays terminal (cap preserved)", "broken", "broken", true, at(-time.Minute), 30 * time.Minute, false},
		{"a new config clears and retries", "fixed", "broken", true, at(-time.Minute), 30 * time.Minute, true},
		{"not terminal never clears", "fixed", "broken", false, at(-time.Hour), 30 * time.Minute, false},
		{"empty desired hash never clears on drift", "", "broken", true, at(-time.Minute), 0, false},

		// Cooldown exit — what recovers a host that was merely unreachable
		// when the operator tried to push, and which hash drift alone leaves
		// terminal (and stale) indefinitely while its Node keeps taking jobs.
		{"cooldown elapsed re-arms the same config", "broken", "broken", true, at(-31 * time.Minute), 30 * time.Minute, true},
		{"cooldown exactly elapsed re-arms", "broken", "broken", true, at(-30 * time.Minute), 30 * time.Minute, true},
		{"inside the cooldown stays terminal", "broken", "broken", true, at(-29 * time.Minute), 30 * time.Minute, false},
		{"zero retryAfter disables the re-arm", "broken", "broken", true, at(-24 * time.Hour), 0, false},
		// Terminal CRs recorded before the timestamp field existed carry no
		// stamp; they must not be stranded forever.
		{"missing timestamp is treated as due", "broken", "broken", true, nil, 30 * time.Minute, true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := shouldClearTerminalFailure(tc.desired, tc.failed, tc.terminal, tc.lastFailure, tc.retryAfter, now)
			if got != tc.wantClear {
				t.Fatalf("shouldClearTerminalFailure(%q,%q,%v,%v,%v) = %v; want %v",
					tc.desired, tc.failed, tc.terminal, tc.lastFailure, tc.retryAfter, got, tc.wantClear)
			}
		})
	}
}

// The cooldown is measured from the last attempt, so every failure — not only
// the one that crosses the cap — has to stamp the clock. Without this a host
// that keeps failing would re-arm on a timestamp from its first attempt.
func TestRecordUpdateFailure_StampsLastFailureTime(t *testing.T) {
	machine := &infrav1.ScalewayAppleSiliconMachine{}
	recordUpdateFailure(machine, errors.New("boom"), 5, "broken-hash", logr.Discard(), fakeRecorder())
	first := machine.Status.LastUpdateFailureTime
	if first == nil {
		t.Fatal("expected LastUpdateFailureTime to be stamped on a non-terminal failure")
	}
	for i := 0; i < 4; i++ {
		recordUpdateFailure(machine, errors.New("boom"), 5, "broken-hash", logr.Discard(), fakeRecorder())
	}
	if machine.Status.FailureReason == nil {
		t.Fatal("expected the machine to be terminal after the cap")
	}
	if machine.Status.LastUpdateFailureTime.Before(first) {
		t.Fatal("expected LastUpdateFailureTime to advance with later attempts")
	}
}

func TestClearUpdateFailure_ResetsTerminalState(t *testing.T) {
	machine := &infrav1.ScalewayAppleSiliconMachine{}
	for i := 0; i < 5; i++ {
		recordUpdateFailure(machine, errors.New("boom"), 5, "broken-hash", logr.Discard(), fakeRecorder())
	}
	if machine.Status.FailureReason == nil {
		t.Fatal("precondition: expected terminal failure before clearing")
	}

	clearUpdateFailure(machine, "retry cooldown elapsed", logr.Discard(), fakeRecorder())

	// The stamp is deliberately kept: it records when the host last failed, so
	// a host that fails again isn't read as never-having-failed.
	if machine.Status.LastUpdateFailureTime == nil {
		t.Fatal("LastUpdateFailureTime: cleared, want retained")
	}
	if machine.Status.FailureReason != nil {
		t.Fatalf("FailureReason: got %q, want nil", *machine.Status.FailureReason)
	}
	if machine.Status.FailureMessage != nil {
		t.Fatalf("FailureMessage: got %q, want nil", *machine.Status.FailureMessage)
	}
	if machine.Status.TartKubeletUpdateAttempts != 0 {
		t.Fatalf("attempts: got %d, want 0", machine.Status.TartKubeletUpdateAttempts)
	}
	if machine.Status.Phase == "Failed" {
		t.Fatal("Phase: still Failed after clear")
	}
}

func TestClearUpdateFailure_NoOpWhenClean(t *testing.T) {
	machine := &infrav1.ScalewayAppleSiliconMachine{}
	rec := record.NewFakeRecorder(10)
	clearUpdateFailure(machine, "retry cooldown elapsed", logr.Discard(), rec)
	select {
	case ev := <-rec.Events:
		t.Fatalf("expected no event on a clean machine; got %q", ev)
	default:
	}
	if machine.Status.TartKubeletUpdateAttempts != 0 || machine.Status.FailureReason != nil {
		t.Fatal("clean machine mutated by clearUpdateFailure")
	}
}

func TestRecordUpdateFailure_DoesNotTransitionBeforeCap(t *testing.T) {
	machine := &infrav1.ScalewayAppleSiliconMachine{}
	for i := 0; i < 4; i++ {
		recordUpdateFailure(machine, errors.New("boom"), 5, "broken-hash", logr.Discard(), fakeRecorder())
	}
	if machine.Status.FailureReason != nil {
		t.Fatalf("did not expect terminal failure on attempt 4; got %q", *machine.Status.FailureReason)
	}
}

func TestRecordUpdateFailure_DisabledCap(t *testing.T) {
	machine := &infrav1.ScalewayAppleSiliconMachine{}
	for i := 0; i < 100; i++ {
		recordUpdateFailure(machine, errors.New("boom"), 0, "broken-hash", logr.Discard(), fakeRecorder())
	}
	if machine.Status.TartKubeletUpdateAttempts != 100 {
		t.Fatalf("attempts: got %d, want 100", machine.Status.TartKubeletUpdateAttempts)
	}
	if machine.Status.FailureReason != nil {
		t.Fatalf("cap=0 must never trigger terminal failure; got %q", *machine.Status.FailureReason)
	}
}

// nodeMissingAfterBootstrap is the drift detector that lets an
// already-bootstrapped Machine recover when its Node disappears
// (typically: upstream CAPI core deleting the Node during workload-
// cluster reconcile churn). The contract: the operator returns true
// only when it's confident the Node should already be registered —
// after BootstrappedCondition has been True for nodeBootstrapGrace —
// otherwise it would race the initial post-bootstrap registration
// and falsely re-bootstrap a healthy Machine.

func TestNodeMissingAfterBootstrap_NotBootstrapped(t *testing.T) {
	r := newReconciler(t)
	machine := &infrav1.ScalewayAppleSiliconMachine{ObjectMeta: metav1.ObjectMeta{Name: "m1"}}
	missing, err := r.nodeMissingAfterBootstrap(context.Background(), machine)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if missing {
		t.Fatal("not yet bootstrapped: drift detector must not fire")
	}
}

func TestNodeMissingAfterBootstrap_WithinGrace(t *testing.T) {
	r := newReconciler(t)
	machine := &infrav1.ScalewayAppleSiliconMachine{ObjectMeta: metav1.ObjectMeta{Name: "m1"}}
	conditions.MarkTrue(machine, BootstrappedCondition)
	// Just-flipped condition simulates the post-bootstrap requeue
	// before tart-kubelet's first registration has propagated.
	missing, err := r.nodeMissingAfterBootstrap(context.Background(), machine)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if missing {
		t.Fatal("within grace window: drift detector must wait")
	}
}

func TestNodeMissingAfterBootstrap_NodeExists(t *testing.T) {
	node := &corev1.Node{ObjectMeta: metav1.ObjectMeta{Name: "m1"}}
	r := newReconciler(t, node)
	machine := &infrav1.ScalewayAppleSiliconMachine{ObjectMeta: metav1.ObjectMeta{Name: "m1"}}
	conditions.MarkTrue(machine, BootstrappedCondition)
	backdateBootstrappedCondition(machine, 5*time.Minute)
	missing, err := r.nodeMissingAfterBootstrap(context.Background(), machine)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if missing {
		t.Fatal("Node present: drift detector must not fire")
	}
}

func TestNodeMissingAfterBootstrap_NodeGone(t *testing.T) {
	r := newReconciler(t)
	machine := &infrav1.ScalewayAppleSiliconMachine{ObjectMeta: metav1.ObjectMeta{Name: "m1"}}
	conditions.MarkTrue(machine, BootstrappedCondition)
	backdateBootstrappedCondition(machine, 5*time.Minute)
	missing, err := r.nodeMissingAfterBootstrap(context.Background(), machine)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if !missing {
		t.Fatal("Node missing past grace: drift detector must fire to drive re-bootstrap")
	}
}

func newReconciler(t *testing.T, objs ...runtime.Object) *ScalewayAppleSiliconMachineReconciler {
	t.Helper()
	scheme := runtime.NewScheme()
	if err := corev1.AddToScheme(scheme); err != nil {
		t.Fatalf("scheme: %v", err)
	}
	if err := infrav1.AddToScheme(scheme); err != nil {
		t.Fatalf("infrav1 scheme: %v", err)
	}
	if err := clusterv1.AddToScheme(scheme); err != nil {
		t.Fatalf("clusterv1 scheme: %v", err)
	}
	if err := rbacv1.AddToScheme(scheme); err != nil {
		t.Fatalf("rbacv1 scheme: %v", err)
	}
	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithRuntimeObjects(objs...).
		WithStatusSubresource(&infrav1.ScalewayAppleSiliconMachine{}).
		Build()
	return &ScalewayAppleSiliconMachineReconciler{
		Client:   c,
		Recorder: fakeRecorder(),
		// Real CredentialsManager backed by the same fake client. The
		// per-machine Delete methods tolerate IsNotFound, so reconcileDelete
		// can flow through Stages 2-3 without any pre-staged Secret /
		// ServiceAccount / ClusterRoleBinding fixtures.
		CredentialsManager: &credentials.Manager{
			Client:    c,
			Namespace: "ns",
		},
	}
}

func backdateBootstrappedCondition(machine *infrav1.ScalewayAppleSiliconMachine, by time.Duration) {
	// Mutating Status.Conditions directly: conditions.Set preserves
	// LastTransitionTime when state hasn't changed, which would no-op
	// the backdate in this test setup.
	for i, c := range machine.Status.Conditions {
		if c.Type == BootstrappedCondition {
			machine.Status.Conditions[i].LastTransitionTime = metav1.NewTime(time.Now().Add(-by))
			return
		}
	}
}

// Pause-annotation contract:
//   - cluster.x-k8s.io/paused on the infra CR latches reconcileNormal
//     off, so out-of-band cleanup (clear status.ServerID +
//     spec.ProviderID before kubectl delete) can't race the
//     adoption loop. reconcileDelete still runs on DeletionTimestamp
//     regardless of the annotation — pause must not block teardown.

func TestReconcile_PausedAnnotationSkipsAdoption(t *testing.T) {
	machine := &infrav1.ScalewayAppleSiliconMachine{
		ObjectMeta: metav1.ObjectMeta{
			Name:      "m1",
			Namespace: "ns",
			Annotations: map[string]string{
				"cluster.x-k8s.io/paused": "true",
			},
		},
		Spec: infrav1.ScalewayAppleSiliconMachineSpec{
			AdoptPoolPrefix: "tuist-pool-",
			Type:            "M2-L",
			Zone:            "fr-par-1",
			OS:              "macos-tahoe-26.3",
		},
	}
	r := newReconciler(t, machine)
	// Leaving r.ScalewayClient nil: if pause is honored, the
	// reconciler returns before any Scaleway call, so nothing
	// dereferences it. If pause is broken, the reconciler will
	// reach acquireServer and crash here — that's the failure
	// signal we want.
	result, err := r.Reconcile(context.Background(), ctrl.Request{
		NamespacedName: types.NamespacedName{Name: "m1", Namespace: "ns"},
	})
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if result.RequeueAfter != 0 || result.Requeue {
		t.Fatalf("paused CR must not be requeued; got %+v", result)
	}

	// Status should be untouched — no AdoptFromPool means no phase
	// transition into Adopting / Provisioning.
	got := &infrav1.ScalewayAppleSiliconMachine{}
	if err := r.Get(context.Background(), types.NamespacedName{Name: "m1", Namespace: "ns"}, got); err != nil {
		t.Fatalf("get machine: %v", err)
	}
	if got.Status.Phase != "" {
		t.Fatalf("paused CR phase should be untouched; got %q", got.Status.Phase)
	}
	if got.Status.ServerID != "" {
		t.Fatalf("paused CR must not have claimed a server; got %q", got.Status.ServerID)
	}
}

func TestReconcile_PausedAnnotationOnOwnedCRSkipsAdoption(t *testing.T) {
	// Production path: the infra CR is owned by a CAPI Machine, which
	// is owned by a Cluster. Operator annotates just the infra CR.
	// Mirrors the recovery recipe in AGENTS.md.
	cluster := &clusterv1.Cluster{
		ObjectMeta: metav1.ObjectMeta{Name: "c1", Namespace: "ns"},
		Status:     clusterv1.ClusterStatus{InfrastructureReady: true},
	}
	ownerMachine := &clusterv1.Machine{
		ObjectMeta: metav1.ObjectMeta{Name: "m1", Namespace: "ns"},
		Spec:       clusterv1.MachineSpec{ClusterName: "c1"},
	}
	machine := &infrav1.ScalewayAppleSiliconMachine{
		ObjectMeta: metav1.ObjectMeta{
			Name:      "m1",
			Namespace: "ns",
			Annotations: map[string]string{
				"cluster.x-k8s.io/paused": "true",
			},
			OwnerReferences: []metav1.OwnerReference{{
				APIVersion: clusterv1.GroupVersion.String(),
				Kind:       "Machine",
				Name:       ownerMachine.Name,
				UID:        "owner-uid",
			}},
		},
		Spec: infrav1.ScalewayAppleSiliconMachineSpec{
			AdoptPoolPrefix: "tuist-pool-",
			Type:            "M2-L",
			Zone:            "fr-par-1",
			OS:              "macos-tahoe-26.3",
		},
	}
	r := newReconciler(t, cluster, ownerMachine, machine)
	result, err := r.Reconcile(context.Background(), ctrl.Request{
		NamespacedName: types.NamespacedName{Name: "m1", Namespace: "ns"},
	})
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if result.RequeueAfter != 0 || result.Requeue {
		t.Fatalf("paused owned CR must not be requeued; got %+v", result)
	}
	got := &infrav1.ScalewayAppleSiliconMachine{}
	if err := r.Get(context.Background(), types.NamespacedName{Name: "m1", Namespace: "ns"}, got); err != nil {
		t.Fatalf("get machine: %v", err)
	}
	if got.Status.Phase != "" {
		t.Fatalf("paused owned CR phase should be untouched; got %q", got.Status.Phase)
	}
}

func TestReconcile_PausedAnnotationDoesNotBlockDelete(t *testing.T) {
	// Pause gate must NOT interpose between DeletionTimestamp and
	// reconcileDelete — otherwise the cleanup recipe in AGENTS.md
	// can't proceed (operator annotates first, clears status, deletes;
	// the delete has to drain through to finalizer removal). When
	// status.ServerID is empty, reconcileDelete skips the Scaleway
	// release (Stage 1) and runs through Stages 2-5 against the fake
	// client — every Delete tolerates IsNotFound, so the CR's
	// finalizer drops and the object disappears.
	deletionTime := metav1.Now()
	machine := &infrav1.ScalewayAppleSiliconMachine{
		ObjectMeta: metav1.ObjectMeta{
			Name:              "m1",
			Namespace:         "ns",
			DeletionTimestamp: &deletionTime,
			Finalizers:        []string{MachineFinalizer},
			Annotations: map[string]string{
				"cluster.x-k8s.io/paused": "true",
			},
		},
		Status: infrav1.ScalewayAppleSiliconMachineStatus{
			// serverID empty: reconcileDelete will skip the Scaleway
			// release stage that needs a non-nil ScalewayClient.
			ServerID: "",
		},
	}
	r := newReconciler(t, machine)
	// Intentionally leaving r.ScalewayClient nil — Stage 1 must be
	// skipped because ServerID is empty, so we should never touch it.

	if _, err := r.Reconcile(context.Background(), ctrl.Request{
		NamespacedName: types.NamespacedName{Name: "m1", Namespace: "ns"},
	}); err != nil {
		t.Fatalf("unexpected reconcile error: %v", err)
	}

	// Finalizer removed → object fully gone from the fake client.
	got := &infrav1.ScalewayAppleSiliconMachine{}
	err := r.Get(context.Background(), types.NamespacedName{Name: "m1", Namespace: "ns"}, got)
	if err == nil {
		t.Fatalf("expected machine to be gone after delete reconcile; got finalizers=%v phase=%q",
			got.Finalizers, got.Status.Phase)
	}
	if !apierrors.IsNotFound(err) {
		t.Fatalf("expected NotFound, got: %v", err)
	}
}

// reconcileTailscaleEgressService contract:
//   - empty EgressProxyGroup short-circuits (OSS shape unaffected)
//   - missing MagicDNSSuffix when proxy-group is set returns an error
//     instead of writing a malformed FQDN annotation
//   - create path stamps name, namespace, labels, annotations, ports
//   - update path is idempotent: re-running with no spec change is a
//     noop, and the operator's externalName rewrite isn't clobbered

func TestReconcileTailscaleEgressService_Disabled(t *testing.T) {
	r := newReconciler(t)
	// EgressProxyGroup unset → short-circuit, no Service created.
	machine := &infrav1.ScalewayAppleSiliconMachine{ObjectMeta: metav1.ObjectMeta{Name: "m1"}}
	if err := r.reconcileTailscaleEgressService(context.Background(), machine); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	svcs := &corev1.ServiceList{}
	if err := r.Client.List(context.Background(), svcs); err != nil {
		t.Fatalf("list services: %v", err)
	}
	if len(svcs.Items) != 0 {
		t.Fatalf("expected no services created when egress disabled, got %d", len(svcs.Items))
	}
}

func TestReconcileTailscaleEgressService_MissingSuffix(t *testing.T) {
	r := newReconciler(t)
	r.EgressProxyGroup = "macmini-egress"
	r.EgressNamespace = "tailscale-operator"
	// MagicDNSSuffix deliberately left empty: would produce
	// `<machine>.` as the FQDN, which the Tailscale operator
	// silently rejects. Fail loudly instead.
	machine := &infrav1.ScalewayAppleSiliconMachine{ObjectMeta: metav1.ObjectMeta{Name: "m1"}}
	if err := r.reconcileTailscaleEgressService(context.Background(), machine); err == nil {
		t.Fatal("expected error when MagicDNSSuffix is empty but proxy-group is set")
	}
}

func TestReconcileTailscaleEgressService_Create(t *testing.T) {
	r := newReconciler(t)
	r.EgressProxyGroup = "macmini-egress"
	r.EgressNamespace = "tailscale-operator"
	r.EgressMagicDNSSuffix = "taild6d7bb.ts.net"
	machine := &infrav1.ScalewayAppleSiliconMachine{
		ObjectMeta: metav1.ObjectMeta{Name: "macmini-1"},
		Spec:       infrav1.ScalewayAppleSiliconMachineSpec{FleetName: "tuist-macos-fleet"},
	}
	if err := r.reconcileTailscaleEgressService(context.Background(), machine); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	got := &corev1.Service{}
	if err := r.Client.Get(context.Background(),
		types.NamespacedName{Namespace: "tailscale-operator", Name: "macmini-1"}, got); err != nil {
		t.Fatalf("get created service: %v", err)
	}
	if got.Spec.Type != corev1.ServiceTypeExternalName {
		t.Errorf("Spec.Type = %q, want ExternalName", got.Spec.Type)
	}
	if got.Annotations["tailscale.com/tailnet-fqdn"] != "macmini-1.taild6d7bb.ts.net" {
		t.Errorf("tailnet-fqdn = %q, want macmini-1.taild6d7bb.ts.net",
			got.Annotations["tailscale.com/tailnet-fqdn"])
	}
	if got.Annotations["tailscale.com/proxy-group"] != "macmini-egress" {
		t.Errorf("proxy-group = %q, want macmini-egress",
			got.Annotations["tailscale.com/proxy-group"])
	}
	if got.Labels["tuist.dev/macmini-egress"] != "true" {
		t.Errorf("macmini-egress label = %q, want true", got.Labels["tuist.dev/macmini-egress"])
	}
	if got.Labels["tuist.dev/fleet"] != "tuist-macos-fleet" {
		t.Errorf("fleet label = %q, want tuist-macos-fleet", got.Labels["tuist.dev/fleet"])
	}
	if len(got.Spec.Ports) != 6 {
		t.Fatalf("Spec.Ports len = %d, want 6", len(got.Spec.Ports))
	}
	// Ports must include the metrics scrape endpoints, pod-metrics:9091 for
	// the Tart guests' own telemetry, vnc-relay:5900 for dashboard
	// interactive access, and ssh:22 for the tart-kubelet drift update — all
	// through the Tailscale egress Service.
	portByName := map[string]int32{}
	for _, p := range got.Spec.Ports {
		portByName[p.Name] = p.Port
	}
	if portByName["node-exporter"] != 9100 {
		t.Errorf("node-exporter port = %d, want 9100", portByName["node-exporter"])
	}
	if portByName["tart-kubelet"] != 8080 {
		t.Errorf("tart-kubelet port = %d, want 8080", portByName["tart-kubelet"])
	}
	// Without this the guests' PromEx endpoint has no reachable route: the
	// cluster CNI installs no route to a mini's CGNAT address, so scraping
	// the Pod directly fails on every attempt.
	if portByName["pod-metrics"] != 9091 {
		t.Errorf("pod-metrics port = %d, want 9091", portByName["pod-metrics"])
	}
	if portByName["vnc-relay"] != DashboardVNCRelayPort {
		t.Errorf("vnc-relay port = %d, want %d", portByName["vnc-relay"], DashboardVNCRelayPort)
	}
	if portByName["ssh"] != 22 {
		t.Errorf("ssh port = %d, want 22 (tart-kubelet drift update over the tailnet)", portByName["ssh"])
	}
	// The server dials macOS sandbox port forwards here (Sandboxes.open_port/2).
	if portByName["sandbox-ports"] != SandboxPortRelayPort {
		t.Errorf("sandbox-ports port = %d, want %d", portByName["sandbox-ports"], SandboxPortRelayPort)
	}
}

// egressHost returns the tailnet egress DNS name the drift update dials
// (in place of the mini's public IP, whose inbound :22 a running runner
// filters). Empty when the tailnet egress is disabled, so the update
// falls back to the public IP on OSS / self-hosted clusters.
func TestEgressHost(t *testing.T) {
	r := newReconciler(t)

	if got := r.egressHost("macmini-1"); got != "" {
		t.Errorf("egressHost with egress disabled = %q, want empty (public-IP fallback)", got)
	}

	r.EgressProxyGroup = "macmini-egress"
	r.EgressNamespace = "tailscale-operator"
	r.EgressMagicDNSSuffix = "taild6d7bb.ts.net"
	want := "macmini-1.tailscale-operator.svc.cluster.local"
	if got := r.egressHost("macmini-1"); got != want {
		t.Errorf("egressHost = %q, want %q", got, want)
	}
}

func TestReconcileTailscaleEgressService_IdempotentAndPreservesOperatorRewrite(t *testing.T) {
	r := newReconciler(t)
	r.EgressProxyGroup = "macmini-egress"
	r.EgressNamespace = "tailscale-operator"
	r.EgressMagicDNSSuffix = "taild6d7bb.ts.net"
	machine := &infrav1.ScalewayAppleSiliconMachine{ObjectMeta: metav1.ObjectMeta{Name: "macmini-1"}}

	// First reconcile creates the Service with the placeholder
	// externalName.
	if err := r.reconcileTailscaleEgressService(context.Background(), machine); err != nil {
		t.Fatalf("first reconcile: %v", err)
	}

	// Simulate the Tailscale operator rewriting externalName to point
	// at the ClusterIP fronting the ProxyGroup — this is what happens
	// in a real cluster moments after the Service is admitted.
	got := &corev1.Service{}
	key := types.NamespacedName{Namespace: "tailscale-operator", Name: "macmini-1"}
	if err := r.Client.Get(context.Background(), key, got); err != nil {
		t.Fatalf("get after create: %v", err)
	}
	got.Spec.ExternalName = "ts-macmini-egress.tailscale-operator.svc.cluster.local"
	if err := r.Client.Update(context.Background(), got); err != nil {
		t.Fatalf("simulate operator rewrite: %v", err)
	}

	// Second reconcile must NOT clobber externalName — otherwise the
	// operator and the CAPI controller fight forever, each
	// re-stamping their own value every reconcile cycle.
	if err := r.reconcileTailscaleEgressService(context.Background(), machine); err != nil {
		t.Fatalf("second reconcile: %v", err)
	}
	if err := r.Client.Get(context.Background(), key, got); err != nil {
		t.Fatalf("get after re-reconcile: %v", err)
	}
	if got.Spec.ExternalName != "ts-macmini-egress.tailscale-operator.svc.cluster.local" {
		t.Errorf("re-reconcile clobbered operator's externalName rewrite (now %q)",
			got.Spec.ExternalName)
	}
}

// --- reconcileDelete -------------------------------------------------------
//
// End-to-end check that reconcileDelete always returns the Scaleway
// server to the pool via ReleaseToPool. Uses a real *scaleway.Client
// backed by a minimal in-memory API so the recorded side-effects
// (rename + reinstall) are visible.

// scalewayAPIStub is a tiny implementation of
// scaleway.AppleSiliconAPI sufficient for the deletion path. Every
// method we don't care about returns an error so an unexpected call
// is loud in test output rather than silently doing nothing.
type scalewayAPIStub struct {
	servers        []*applesilicon.Server
	listCalls      int
	updateCalls    int
	updatedNames   []string
	reinstalledIDs []string
	reinstallCalls int
	rebootedIDs    []string
	rebootCalls    int
	rebootError    error
	// osCatalog is what ListOS returns; nil means "every image any
	// fixture server is running", which is what a release path pinned
	// to a live host's own image needs.
	osCatalog        []*applesilicon.OS
	reinstalledOsIDs []*string
}

// ListServers returns the whole fixture as one page. AdoptFromPool
// treats a short page as the end of the listing, so a single call is
// enough as long as the fixture stays under the client's page size.
func (f *scalewayAPIStub) ListServers(*applesilicon.ListServersRequest, ...scw.RequestOption) (*applesilicon.ListServersResponse, error) {
	f.listCalls++
	return &applesilicon.ListServersResponse{
		Servers:    f.servers,
		TotalCount: uint32(len(f.servers)),
	}, nil
}

func (f *scalewayAPIStub) GetServer(req *applesilicon.GetServerRequest, _ ...scw.RequestOption) (*applesilicon.Server, error) {
	for _, s := range f.servers {
		if s.ID == req.ServerID {
			return s, nil
		}
	}
	return nil, errors.New("not found")
}

func (f *scalewayAPIStub) UpdateServer(req *applesilicon.UpdateServerRequest, _ ...scw.RequestOption) (*applesilicon.Server, error) {
	f.updateCalls++
	for _, s := range f.servers {
		if s.ID == req.ServerID {
			if req.Name != nil {
				s.Name = *req.Name
				f.updatedNames = append(f.updatedNames, *req.Name)
			}
			return s, nil
		}
	}
	return nil, errors.New("not found")
}

func (f *scalewayAPIStub) ReinstallServer(req *applesilicon.ReinstallServerRequest, _ ...scw.RequestOption) (*applesilicon.Server, error) {
	f.reinstallCalls++
	for _, s := range f.servers {
		if s.ID == req.ServerID {
			f.reinstalledIDs = append(f.reinstalledIDs, s.ID)
			f.reinstalledOsIDs = append(f.reinstalledOsIDs, req.OsID)
			return s, nil
		}
	}
	return nil, errors.New("not found")
}

func (f *scalewayAPIStub) ListOS(*applesilicon.ListOSRequest, ...scw.RequestOption) (*applesilicon.ListOSResponse, error) {
	catalog := f.osCatalog
	if catalog == nil {
		seen := map[string]bool{}
		for _, s := range f.servers {
			if s.Os == nil || seen[s.Os.Name] {
				continue
			}
			seen[s.Os.Name] = true
			catalog = append(catalog, &applesilicon.OS{ID: "os-" + s.Os.Name, Name: s.Os.Name})
		}
	}
	return &applesilicon.ListOSResponse{Os: catalog, TotalCount: uint32(len(catalog))}, nil
}

func (f *scalewayAPIStub) RebootServer(req *applesilicon.RebootServerRequest, _ ...scw.RequestOption) (*applesilicon.Server, error) {
	f.rebootCalls++
	if f.rebootError != nil {
		return nil, f.rebootError
	}
	for _, s := range f.servers {
		if s.ID == req.ServerID {
			f.rebootedIDs = append(f.rebootedIDs, s.ID)
			return s, nil
		}
	}
	return nil, errors.New("not found")
}

func TestReconcileDelete_ReleasesToPool(t *testing.T) {
	api := &scalewayAPIStub{
		servers: []*applesilicon.Server{{ID: "srv-1", Name: "tuist-tuist-macos-fleet-0"}},
	}
	machine := &infrav1.ScalewayAppleSiliconMachine{
		ObjectMeta: metav1.ObjectMeta{
			Name:       "macos-fleet-0",
			Namespace:  "ns",
			Finalizers: []string{MachineFinalizer},
		},
		Spec: infrav1.ScalewayAppleSiliconMachineSpec{
			AdoptPoolPrefix: "tuist-pool-",
			Zone:            "fr-par-1",
		},
		Status: infrav1.ScalewayAppleSiliconMachineStatus{ServerID: "srv-1"},
	}
	r := newReconciler(t)
	r.ScalewayClient = &scaleway.Client{API: api}

	if _, err := r.reconcileDelete(context.Background(), machine); err != nil {
		t.Fatalf("reconcileDelete: %v", err)
	}

	if got := api.reinstalledIDs; len(got) != 1 || got[0] != "srv-1" {
		t.Fatalf("expected ReinstallServer call for srv-1, got %v", got)
	}
	if got := api.updatedNames; len(got) != 1 || !startsWith(got[0], "tuist-pool-") {
		t.Fatalf("expected rename into the pool namespace, got %v", got)
	}
	if machine.Status.ServerID != "" {
		t.Fatalf("Status.ServerID should be cleared after release, got %q", machine.Status.ServerID)
	}
}

// TestReconcileDelete_LegacyCRWithoutPrefixSkipsRelease covers the
// compatibility path for CRs created under the older chart that only
// rendered `adoptPoolPrefix` when the value was non-empty. Those
// objects can't safely ReleaseToPool (the client refuses an empty
// prefix to avoid orphaning hosts outside the pool namespace), so
// the controller skips Stage 1 and proceeds to the rest of the
// teardown. Without this fallthrough, deleting a legacy CR would
// loop forever and block fleet shrinkage.
func TestReconcileDelete_LegacyCRWithoutPrefixSkipsRelease(t *testing.T) {
	api := &scalewayAPIStub{
		servers: []*applesilicon.Server{{ID: "srv-legacy", Name: "tuist-tuist-macos-fleet-legacy"}},
	}
	machine := &infrav1.ScalewayAppleSiliconMachine{
		ObjectMeta: metav1.ObjectMeta{
			Name:       "macos-fleet-legacy",
			Namespace:  "ns",
			Finalizers: []string{MachineFinalizer},
		},
		Spec: infrav1.ScalewayAppleSiliconMachineSpec{
			// Empty AdoptPoolPrefix — a drifted MachineTemplate clones this shape.
			Zone: "fr-par-1",
		},
		Status: infrav1.ScalewayAppleSiliconMachineStatus{ServerID: "srv-legacy"},
	}
	r := newReconciler(t)
	r.ScalewayClient = &scaleway.Client{API: api}

	result, err := r.reconcileDelete(context.Background(), machine)
	if err != nil {
		t.Fatalf("reconcileDelete: %v", err)
	}
	if result.RequeueAfter != 0 || result.Requeue {
		t.Fatalf("legacy CR delete must not requeue; got %+v", result)
	}
	if len(api.reinstalledIDs) != 0 {
		t.Fatalf("legacy CR must NOT trigger Scaleway release; got reinstalls for %v", api.reinstalledIDs)
	}
	if len(api.updatedNames) != 0 {
		t.Fatalf("legacy CR must NOT rename the server; got %v", api.updatedNames)
	}
	if machine.Status.ServerID != "" {
		t.Fatalf("Status.ServerID should be cleared even when release is skipped, got %q", machine.Status.ServerID)
	}
}

// TestReconcileDelete_LegacyCRUsesDefaultPrefix is the same legacy CR
// (empty Spec.AdoptPoolPrefix), but with a controller-level
// DefaultAdoptPoolPrefix configured. The release must now happen
// against the default prefix instead of being skipped — closing the
// strand-on-delete hole at the source for legacy CRs.
func TestReconcileDelete_LegacyCRUsesDefaultPrefix(t *testing.T) {
	api := &scalewayAPIStub{
		servers: []*applesilicon.Server{{ID: "srv-legacy", Name: "tuist-tuist-macos-fleet-legacy"}},
	}
	machine := &infrav1.ScalewayAppleSiliconMachine{
		ObjectMeta: metav1.ObjectMeta{
			Name:       "macos-fleet-legacy",
			Namespace:  "ns",
			Finalizers: []string{MachineFinalizer},
		},
		Spec: infrav1.ScalewayAppleSiliconMachineSpec{
			// Empty AdoptPoolPrefix — a drifted MachineTemplate clones this shape.
			Zone: "fr-par-1",
		},
		Status: infrav1.ScalewayAppleSiliconMachineStatus{ServerID: "srv-legacy"},
	}
	r := newReconciler(t)
	r.ScalewayClient = &scaleway.Client{API: api}
	r.DefaultAdoptPoolPrefix = "tuist-pool-"

	if _, err := r.reconcileDelete(context.Background(), machine); err != nil {
		t.Fatalf("reconcileDelete: %v", err)
	}
	if got := api.reinstalledIDs; len(got) != 1 || got[0] != "srv-legacy" {
		t.Fatalf("legacy CR with controller default must release to pool; got reinstalls %v", got)
	}
	if got := api.updatedNames; len(got) != 1 || !startsWith(got[0], "tuist-pool-") {
		t.Fatalf("expected rename into the default pool namespace, got %v", got)
	}
	if machine.Status.ServerID != "" {
		t.Fatalf("Status.ServerID should be cleared after release, got %q", machine.Status.ServerID)
	}
}

func startsWith(s, prefix string) bool {
	return len(s) >= len(prefix) && s[:len(prefix)] == prefix
}

// --- adopt-pool-prefix resolution ------------------------------------------

// poolServer is a pre-ordered host in the shape AdoptFromPool accepts:
// delivered, Ready, and matching the requested SKU + OS.
func poolServer(id, name string) *applesilicon.Server {
	return &applesilicon.Server{
		ID:        id,
		Name:      name,
		Type:      "M2-L",
		Delivered: true,
		Status:    applesilicon.ServerStatusReady,
		Os:        &applesilicon.OS{Name: "macos-tahoe-26.3"},
	}
}

func newAdoptMachine(name string) *infrav1.ScalewayAppleSiliconMachine {
	return &infrav1.ScalewayAppleSiliconMachine{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "ns"},
		Spec: infrav1.ScalewayAppleSiliconMachineSpec{
			// Empty AdoptPoolPrefix — a drifted MachineTemplate clones this shape.
			Type: "M2-L",
			Zone: "fr-par-1",
			OS:   "Tahoe",
		},
	}
}

// A CR cloned from a MachineTemplate that never received
// `adoptPoolPrefix` must still adopt, against the operator-global
// default. This is the path that keeps a MachineSet scale-up working
// on a drifted template instead of failing the clone outright.
func TestAcquireServer_FallsBackToControllerDefaultPrefix(t *testing.T) {
	api := &scalewayAPIStub{servers: []*applesilicon.Server{poolServer("srv-pool-1", "tuist-pool-001")}}
	machine := newAdoptMachine("macos-fleet-abc12")
	r := newReconciler(t)
	r.ScalewayClient = &scaleway.Client{API: api}
	r.DefaultAdoptPoolPrefix = "tuist-pool-"

	srv, requeue, err := r.acquireServer(context.Background(), machine)
	if err != nil {
		t.Fatalf("acquireServer: %v", err)
	}
	if requeue != 0 {
		t.Fatalf("a successful adopt must not requeue; got %v", requeue)
	}
	if srv == nil || srv.ID != "srv-pool-1" {
		t.Fatalf("expected to claim srv-pool-1; got %+v", srv)
	}
	if got := api.servers[0].Name; got != machine.Name {
		t.Fatalf("claim must promote the server name to the Machine name; got %q", got)
	}
}

// With neither a spec prefix nor an operator default there is no pool
// to scan, and an unprefixed scan would claim a server belonging to
// another fleet. Refuse and requeue rather than adopting something
// arbitrary — the operator fixes this by setting either value, neither
// of which needs the CR recreated.
func TestAcquireServer_NoPrefixAnywhereRefusesToScan(t *testing.T) {
	api := &scalewayAPIStub{servers: []*applesilicon.Server{poolServer("srv-pool-1", "tuist-pool-001")}}
	machine := newAdoptMachine("macos-fleet-abc12")
	r := newReconciler(t)
	r.ScalewayClient = &scaleway.Client{API: api}

	srv, requeue, err := r.acquireServer(context.Background(), machine)
	if err != nil {
		t.Fatalf("acquireServer must not return a hard error; got %v", err)
	}
	if srv != nil {
		t.Fatalf("must not claim a host without a pool prefix; got %+v", srv)
	}
	if requeue == 0 {
		t.Fatal("expected a requeue so the fix lands without recreating the CR")
	}
	if api.listCalls != 0 {
		t.Fatalf("must not scan Scaleway at all; got %d ListServers calls", api.listCalls)
	}
	cond := conditions.Get(machine, shared.ProvisionedCondition)
	if cond == nil || cond.Reason != "NoAdoptPoolPrefix" {
		t.Fatalf("expected a NoAdoptPoolPrefix condition; got %+v", cond)
	}
}

// --- handleBootstrapFailure ------------------------------------------------
//
// Tiered host recovery contract:
//   - Every call increments BootstrapAttempts and flips the
//     Bootstrapped condition to False with reason BootstrapFailed.
//   - At rebootAfter the controller asks Scaleway to reboot once
//     (gated on BootstrapRebootIssued).
//   - At maxAttempts the controller releases the host to the pool;
//     the counter + reboot flag reset because they describe the
//     now-discarded host.
//   - Scaleway API errors at either tier are non-fatal — the
//     machine stays in the failed state and the next call retries.

// recoveryStub is the smallest in-memory bootstrapRecoveryClient
// sufficient to drive the controller helper. It records every call so
// tests can assert on the exact API surface the recovery code
// triggered, and lets each method's first call inject an error.
type recoveryStub struct {
	rebootCalls  []recoveryCall
	rebootErr    error
	releaseCalls []recoveryReleaseCall
	releaseErr   error
	// unpublishedOS models Scaleway having retired an image: a
	// release pinned to it comes back as ErrOSNotPublished, an
	// unpinned one succeeds.
	unpublishedOS string
}

type recoveryCall struct {
	id   string
	zone string
}

type recoveryReleaseCall struct {
	id         string
	zone       string
	poolPrefix string
	osName     string
}

func (s *recoveryStub) RebootServer(_ context.Context, id, zone string) error {
	s.rebootCalls = append(s.rebootCalls, recoveryCall{id: id, zone: zone})
	if s.rebootErr != nil {
		return s.rebootErr
	}
	return nil
}

func (s *recoveryStub) ReleaseToPool(_ context.Context, id, zone, poolPrefix string, pin scaleway.ReleasePin) error {
	s.releaseCalls = append(s.releaseCalls, recoveryReleaseCall{id: id, zone: zone, poolPrefix: poolPrefix, osName: pin.Family})
	if s.unpublishedOS != "" && pin.Family == s.unpublishedOS {
		return fmt.Errorf("%w: %q not listed", scaleway.ErrOSNotPublished, pin.Family)
	}
	if s.releaseErr != nil {
		return s.releaseErr
	}
	return nil
}

// secretCleanerStub records the per-machine bootstrap Secret deletes
// the recovery helper issues on release. An optional error injection
// covers the non-fatal degraded path.
type secretCleanerStub struct {
	deletedMachines []string
	deleteErr       error
}

func (s *secretCleanerStub) DeleteMachineBootstrap(_ context.Context, machineName string) error {
	s.deletedMachines = append(s.deletedMachines, machineName)
	if s.deleteErr != nil {
		return s.deleteErr
	}
	return nil
}

func newBootstrapFailureMachine(serverID, poolPrefix string) *infrav1.ScalewayAppleSiliconMachine {
	return &infrav1.ScalewayAppleSiliconMachine{
		ObjectMeta: metav1.ObjectMeta{Name: "machine-x", Namespace: "ns"},
		Spec: infrav1.ScalewayAppleSiliconMachineSpec{
			AdoptPoolPrefix: poolPrefix,
			Zone:            "fr-par-1",
		},
		Status: infrav1.ScalewayAppleSiliconMachineStatus{ServerID: serverID},
	}
}

func TestHandleBootstrapFailure_IncrementsAttempts(t *testing.T) {
	machine := newBootstrapFailureMachine("srv-1", "tuist-pool-")
	stub := &recoveryStub{}
	res := handleBootstrapFailure(context.Background(), machine, errors.New("ssh wedged"), stub, &secretCleanerStub{}, fakeRecorder(), logr.Discard(), 3, 8, machine.Spec.AdoptPoolPrefix)

	if machine.Status.BootstrapAttempts != 1 {
		t.Fatalf("expected attempts=1, got %d", machine.Status.BootstrapAttempts)
	}
	if !conditions.IsFalse(machine, BootstrappedCondition) {
		t.Fatalf("expected Bootstrapped condition False")
	}
	if res.RequeueAfter != 60*time.Second {
		t.Fatalf("expected 60s requeue, got %v", res.RequeueAfter)
	}
	if len(stub.rebootCalls)+len(stub.releaseCalls) != 0 {
		t.Fatalf("first failure must not call Reboot or Release; got %+v / %+v", stub.rebootCalls, stub.releaseCalls)
	}
}

// A reboot would leave a FileVault host at the unlock screen with no sshd,
// which is why bootstrap refused to restart it; recovery must not either.
func TestHandleBootstrapFailure_DoesNotRebootAFileVaultHost(t *testing.T) {
	machine := newBootstrapFailureMachine("srv-1", "tuist-pool-")
	machine.Status.BootstrapAttempts = 2
	stub := &recoveryStub{}
	fileVault := fmt.Errorf("gui session: %w", &bootstrap.GUISessionError{User: "m1", RestartUnsafe: true, Reason: "FileVault is not off"})

	handleBootstrapFailure(context.Background(), machine, fileVault, stub, &secretCleanerStub{}, fakeRecorder(), logr.Discard(), 3, 8, machine.Spec.AdoptPoolPrefix)

	if len(stub.rebootCalls) != 0 {
		t.Fatalf("rebooted a FileVault host: %+v", stub.rebootCalls)
	}
	if machine.Status.BootstrapRebootIssued {
		t.Fatal("BootstrapRebootIssued set although no reboot was issued")
	}
	if got := conditions.GetReason(machine, BootstrappedCondition); got != "GUISessionMissing" {
		t.Fatalf("reason = %q, want GUISessionMissing", got)
	}
}

func TestHandleBootstrapFailure_RebootsAtThresholdOnce(t *testing.T) {
	// At rebootAfter the controller fires RebootServer once and
	// marks the attempt. Subsequent failures (gated on the issued
	// flag) must not re-fire the reboot — that would extend any
	// recovery window we just opened.
	machine := newBootstrapFailureMachine("srv-1", "tuist-pool-")
	machine.Status.BootstrapAttempts = 2 // next call lands at 3
	stub := &recoveryStub{}

	res := handleBootstrapFailure(context.Background(), machine, errors.New("sudo locked"), stub, &secretCleanerStub{}, fakeRecorder(), logr.Discard(), 3, 8, machine.Spec.AdoptPoolPrefix)
	if res.RequeueAfter != 60*time.Second {
		t.Fatalf("expected 60s requeue, got %v", res.RequeueAfter)
	}
	if len(stub.rebootCalls) != 1 {
		t.Fatalf("expected one reboot at threshold, got %d", len(stub.rebootCalls))
	}
	if stub.rebootCalls[0] != (recoveryCall{id: "srv-1", zone: "fr-par-1"}) {
		t.Fatalf("unexpected reboot call shape: %+v", stub.rebootCalls[0])
	}
	if !machine.Status.BootstrapRebootIssued {
		t.Fatalf("Status.BootstrapRebootIssued must flip true after a successful reboot")
	}

	// Drive attempts past the threshold without crossing maxAttempts.
	// The reboot must not fire again because BootstrapRebootIssued is set.
	res = handleBootstrapFailure(context.Background(), machine, errors.New("still wedged"), stub, &secretCleanerStub{}, fakeRecorder(), logr.Discard(), 3, 8, machine.Spec.AdoptPoolPrefix)
	if len(stub.rebootCalls) != 1 {
		t.Fatalf("reboot must be one-shot per host; got %d calls", len(stub.rebootCalls))
	}
	if machine.Status.BootstrapAttempts != 4 {
		t.Fatalf("expected attempts=4 after post-reboot retry, got %d", machine.Status.BootstrapAttempts)
	}
	if res.RequeueAfter != 60*time.Second {
		t.Fatalf("expected 60s requeue on post-reboot retry, got %v", res.RequeueAfter)
	}
}

func TestHandleBootstrapFailure_RetiredOSPinStillReleases(t *testing.T) {
	// Every Machine created before an operator repoints its fleet
	// carries the retired pin in its own spec. If an unsatisfiable pin
	// failed the release, those Machines would wedge on delete — host
	// still claimed and billing, finalizer never clearing — and the
	// fleet could never shed one to get a correctly-pinned
	// replacement. Release must fall through to the server type
	// default instead.
	machine := newBootstrapFailureMachine("srv-1", "tuist-pool-")
	machine.Spec.OS = "macos-tahoe-26.3"
	machine.Status.BootstrapAttempts = 7
	machine.Status.BootstrapRebootIssued = true

	stub := &recoveryStub{unpublishedOS: "macos-tahoe-26.3"}
	secrets := &secretCleanerStub{}
	handleBootstrapFailure(context.Background(), machine, errors.New("unrecoverable"), stub, secrets, fakeRecorder(), logr.Discard(), 3, 8, machine.Spec.AdoptPoolPrefix)

	if len(stub.releaseCalls) != 2 {
		t.Fatalf("expected the pinned release to be retried unpinned, got %d call(s): %+v",
			len(stub.releaseCalls), stub.releaseCalls)
	}
	if stub.releaseCalls[0].osName != "macos-tahoe-26.3" {
		t.Fatalf("first release should honour the fleet pin, got %q", stub.releaseCalls[0].osName)
	}
	if stub.releaseCalls[1].osName != "" {
		t.Fatalf("retry should be unpinned so Scaleway picks the type default, got %q", stub.releaseCalls[1].osName)
	}
	if machine.Status.ServerID != "" {
		t.Fatalf("host must be considered released so the Machine can finalize, got %q", machine.Status.ServerID)
	}
}

func TestHandleBootstrapFailure_ReleasesToPoolAtMax(t *testing.T) {
	// Full release-path contract: Scaleway ReleaseToPool is called
	// once, the per-machine bootstrap Secret is deleted (so the
	// previous host's TOFU fingerprint can't poison the next
	// adopt), counters reset, and outwardly-visible state tied to
	// the discarded host (Status.Ready, Status.Phase,
	// Spec.ProviderID, Status.Addresses, shared.ProvisionedCondition)
	// reverts to its pre-adoption shape.
	machine := newBootstrapFailureMachine("srv-1", "tuist-pool-")
	machine.Status.BootstrapAttempts = 7        // next call lands at 8 = maxAttempts
	machine.Status.BootstrapRebootIssued = true // assume reboot already tried earlier
	// Pre-populate the outwardly-visible state from the prior
	// successful provisioning to assert the release path rolls them
	// back. (Status.Ready can be True on a previously-bootstrapped
	// Machine that started failing again — Node drift, host
	// regression — and would otherwise lie to CAPI / operators
	// during the recovery window.)
	machine.Status.Ready = true
	machine.Status.Phase = "Ready"
	providerID := "scw-applesilicon://fr-par-1/srv-1"
	machine.Spec.ProviderID = &providerID
	machine.Status.Addresses = []clusterv1.MachineAddress{{
		Type:    clusterv1.MachineExternalIP,
		Address: "62.210.0.1",
	}}
	conditions.MarkTrue(machine, shared.ProvisionedCondition)

	stub := &recoveryStub{}
	secrets := &secretCleanerStub{}
	handleBootstrapFailure(context.Background(), machine, errors.New("unrecoverable"), stub, secrets, fakeRecorder(), logr.Discard(), 3, 8, machine.Spec.AdoptPoolPrefix)

	if len(stub.releaseCalls) != 1 {
		t.Fatalf("expected one release call at max attempts, got %d", len(stub.releaseCalls))
	}
	if stub.releaseCalls[0] != (recoveryReleaseCall{id: "srv-1", zone: "fr-par-1", poolPrefix: "tuist-pool-"}) {
		t.Fatalf("unexpected release call shape: %+v", stub.releaseCalls[0])
	}
	if got := secrets.deletedMachines; len(got) != 1 || got[0] != "machine-x" {
		t.Fatalf("expected per-machine bootstrap Secret to be deleted on release; got %v", got)
	}
	if machine.Status.ServerID != "" {
		t.Fatalf("Status.ServerID must clear after release; got %q", machine.Status.ServerID)
	}
	if machine.Status.BootstrapAttempts != 0 || machine.Status.BootstrapRebootIssued {
		t.Fatalf("counters/flags must reset after release; got attempts=%d issued=%v",
			machine.Status.BootstrapAttempts, machine.Status.BootstrapRebootIssued)
	}
	if machine.Status.Ready {
		t.Fatal("Status.Ready must flip false on release — the discarded host is no longer attached")
	}
	if machine.Status.Phase != "Pending" {
		t.Fatalf("Status.Phase must revert to Pending on release, got %q", machine.Status.Phase)
	}
	if machine.Spec.ProviderID != nil {
		t.Fatalf("Spec.ProviderID must clear on release, got %q", *machine.Spec.ProviderID)
	}
	if len(machine.Status.Addresses) != 0 {
		t.Fatalf("Status.Addresses must clear on release, got %+v", machine.Status.Addresses)
	}
	if !conditions.IsFalse(machine, shared.ProvisionedCondition) {
		t.Fatal("shared.ProvisionedCondition must flip False on release; the host is gone")
	}
}

func TestHandleBootstrapFailure_RebootRetriesAfterAPIError(t *testing.T) {
	// Regression: an earlier draft used `attempts == rebootAfter`,
	// which meant a failed RebootServer at attempt 3 with the
	// one-shot guard staying false was never retried on attempt 4+
	// (the equality stopped matching). Use `>=` so the next reconcile
	// retries the cheap recovery before escalating to release.
	machine := newBootstrapFailureMachine("srv-1", "tuist-pool-")
	machine.Status.BootstrapAttempts = 2 // next call lands at 3
	stub := &recoveryStub{rebootErr: errors.New("scaleway 503")}

	handleBootstrapFailure(context.Background(), machine, errors.New("ssh wedged"), stub, &secretCleanerStub{}, fakeRecorder(), logr.Discard(), 3, 8, machine.Spec.AdoptPoolPrefix)
	if len(stub.rebootCalls) != 1 {
		t.Fatalf("expected one reboot attempt on attempt 3, got %d", len(stub.rebootCalls))
	}
	if machine.Status.BootstrapRebootIssued {
		t.Fatal("BootstrapRebootIssued must stay false on RebootServer error so the next reconcile retries")
	}

	// Clear the injected error and drive a second failure (attempt 4).
	// The reboot tier should fire again — that's the whole point of
	// not consuming the one-shot flag on the prior error.
	stub.rebootErr = nil
	handleBootstrapFailure(context.Background(), machine, errors.New("ssh wedged again"), stub, &secretCleanerStub{}, fakeRecorder(), logr.Discard(), 3, 8, machine.Spec.AdoptPoolPrefix)
	if len(stub.rebootCalls) != 2 {
		t.Fatalf("expected retry-after-error to fire a second reboot at attempt 4, got %d total calls", len(stub.rebootCalls))
	}
	if !machine.Status.BootstrapRebootIssued {
		t.Fatal("BootstrapRebootIssued must flip true after the successful retry")
	}
	if machine.Status.BootstrapAttempts != 4 {
		t.Fatalf("expected attempts=4 after second call, got %d", machine.Status.BootstrapAttempts)
	}
}

func TestHandleBootstrapFailure_ReleaseSwallowsSecretDeleteError(t *testing.T) {
	// The Secret-delete step is "best effort": the host has already
	// been returned to Scaleway by the time we get here, so failing
	// the release on a Secret-API blip would leave us with no way
	// to roll back. The error is recorded as an event and we
	// continue with the state reset.
	machine := newBootstrapFailureMachine("srv-1", "tuist-pool-")
	machine.Status.BootstrapAttempts = 7
	stub := &recoveryStub{}
	secrets := &secretCleanerStub{deleteErr: errors.New("api server unreachable")}

	handleBootstrapFailure(context.Background(), machine, errors.New("unrecoverable"), stub, secrets, fakeRecorder(), logr.Discard(), 3, 8, machine.Spec.AdoptPoolPrefix)

	if len(stub.releaseCalls) != 1 {
		t.Fatalf("Scaleway release must still happen even when Secret delete errors; got %d release calls", len(stub.releaseCalls))
	}
	if machine.Status.ServerID != "" {
		t.Fatalf("Secret-delete failure must not block the state reset; ServerID still %q", machine.Status.ServerID)
	}
}

func TestHandleBootstrapFailure_ReleaseAPIErrorKeepsState(t *testing.T) {
	// Scaleway 5xx / network blip at release time: stay in the
	// failed state so the next reconcile retries the release. We
	// must NOT clear ServerID or the counter — that would let the
	// adoption stage try to claim a new host while the old one is
	// still wedged in our account.
	machine := newBootstrapFailureMachine("srv-1", "tuist-pool-")
	machine.Status.BootstrapAttempts = 7
	stub := &recoveryStub{releaseErr: errors.New("scaleway 503")}

	handleBootstrapFailure(context.Background(), machine, errors.New("unrecoverable"), stub, &secretCleanerStub{}, fakeRecorder(), logr.Discard(), 3, 8, machine.Spec.AdoptPoolPrefix)

	if machine.Status.ServerID != "srv-1" {
		t.Fatalf("ServerID must persist when release fails; got %q", machine.Status.ServerID)
	}
	if machine.Status.BootstrapAttempts != 8 {
		t.Fatalf("attempts must still increment when release fails; got %d", machine.Status.BootstrapAttempts)
	}
}

func TestHandleBootstrapFailure_RebootAPIErrorDoesNotConsumeOneShot(t *testing.T) {
	// If RebootServer returns an error, BootstrapRebootIssued must
	// stay false — otherwise the one-shot guard would consume the
	// reboot tier on a Scaleway 5xx without actually rebooting,
	// and the controller would never retry the cheap recovery.
	machine := newBootstrapFailureMachine("srv-1", "tuist-pool-")
	machine.Status.BootstrapAttempts = 2
	stub := &recoveryStub{rebootErr: errors.New("scaleway 503")}

	handleBootstrapFailure(context.Background(), machine, errors.New("ssh wedged"), stub, &secretCleanerStub{}, fakeRecorder(), logr.Discard(), 3, 8, machine.Spec.AdoptPoolPrefix)

	if len(stub.rebootCalls) != 1 {
		t.Fatalf("expected one reboot attempt despite error, got %d", len(stub.rebootCalls))
	}
	if machine.Status.BootstrapRebootIssued {
		t.Fatalf("BootstrapRebootIssued must stay false on RebootServer error to preserve the one-shot retry")
	}
}

func TestHandleBootstrapFailure_LegacyCRWithoutPoolPrefixNeverReleases(t *testing.T) {
	// Legacy CRs adopted under the old (no-prefix) chart contract
	// can't be safely returned to the pool — the client refuses an
	// empty prefix to avoid orphaning hosts outside the pool
	// namespace. Cap behaviour: stay in the failed state, never
	// trigger release. (Operator can clear FailureReason + ServerID
	// out-of-band to recover.)
	machine := newBootstrapFailureMachine("srv-legacy", "")
	machine.Status.BootstrapAttempts = 7

	stub := &recoveryStub{}
	handleBootstrapFailure(context.Background(), machine, errors.New("unrecoverable"), stub, &secretCleanerStub{}, fakeRecorder(), logr.Discard(), 3, 8, machine.Spec.AdoptPoolPrefix)

	if len(stub.releaseCalls) != 0 {
		t.Fatalf("legacy CR (no pool prefix) must not trigger release; got %+v", stub.releaseCalls)
	}
	if machine.Status.ServerID == "" {
		t.Fatalf("legacy CR ServerID must persist; release path was bypassed")
	}
}

func TestHandleBootstrapFailure_DisabledThresholdsSkipBothTiers(t *testing.T) {
	// Setting either threshold to 0 disables that tier. Pure-retry
	// mode (both 0) is the operator escape hatch when fleet-wide
	// disruption shouldn't be automated.
	machine := newBootstrapFailureMachine("srv-1", "tuist-pool-")
	machine.Status.BootstrapAttempts = 100
	stub := &recoveryStub{}

	handleBootstrapFailure(context.Background(), machine, errors.New("boom"), stub, &secretCleanerStub{}, fakeRecorder(), logr.Discard(), 0, 0, machine.Spec.AdoptPoolPrefix)

	if len(stub.rebootCalls) != 0 || len(stub.releaseCalls) != 0 {
		t.Fatalf("zero thresholds must skip both tiers; got reboots=%+v releases=%+v",
			stub.rebootCalls, stub.releaseCalls)
	}
}

// The drift loop is only honest if what it pushes is what the operator stamps.
// hostConfig builds what a given Mac mini receives; desiredHostConfigHash is
// the fingerprint the reconciler writes to Status.HostConfigHash to mean "this
// host is converged". If those two ever describe different configs the host is
// recorded as running something it never received, and the skew is invisible
// until something downstream needs the part that was dropped.
//
// That is not a hypothetical: node_exporter, the log shipper, the cache-volume
// flags and the Tailscale tags were each lost this way, the last one freezing
// the production fleet once the credential swap to a Tailscale OAuth client
// made an untagged join impossible.
//
// The per-host/fleet-wide split itself is pinned in the bootstrap package
// (TestWithPerHostReplacesExactlyThePerHostFields). What is checked here is the
// operator's side of the contract: that both ends resolve the per-machine
// fields the same way.
func TestHostConfig_HashMatchesWhatIsStampedOnTheMachine(t *testing.T) {
	r := &ScalewayAppleSiliconMachineReconciler{
		FleetConfig: bootstrap.Config{
			TartKubeletBinary:     []byte("tart-kubelet-binary"),
			TailscaleBinaries:     []byte("tailscale-binaries"),
			NodeExporterBinary:    []byte("node-exporter-binary"),
			LogShipperBinary:      []byte("log-shipper-binary"),
			LogShipURL:            "http://alloy.example.ts.net:3100/loki/api/v1/push",
			LogShipEnv:            "production",
			TailscaleTags:         []string{"tag:tuist-macmini-production"},
			TailscaleAcceptRoutes: true,
			VMKuraEgressCIDR:      "10.128.0.0/12",
			VMClusterDNSIP:        "10.96.0.10",
			VMCachePNCIDR:         "172.16.0.0/22",
			SSHIngressAllowCIDRs:  []string{"116.202.0.10/32"},
			HostCPU:               8,
			HostMemoryMB:          14336,
			MaxPods:               3,
			RunnerCacheVolumeGiB:  80,
			VNCRelayPort:          DashboardVNCRelayPort,
		},
	}

	// Per-host values, all distinct from the fleet config's zeroes, so a field
	// that leaks into the fingerprint cannot coincidentally match.
	perHost := bootstrap.PerHost{
		IP:                   "51.15.1.1",
		SSHUser:              "m1",
		UserPassword:         "sudo-password",
		SSHPrivateKey:        []byte("ssh-private-key"),
		NodeName:             "tuist-tuist-runners-fleet-mndbc-2t7nk",
		ProviderID:           "scw-applesilicon://fr-par-1/c0b4b946",
		Kubeconfig:           "apiVersion: v1\nkind: Config\n",
		TailscaleAuthKey:     "tskey-client-secret",
		VNCRelayHost:         "vnc-relay.example",
		VMCachePNVLAN:        42,
		KnownHostFingerprint: "SHA256:abc",
		NodeLabels:           map[string]string{"tuist.dev/fleet": "runners"},
		DisableVMGC:          true,
	}

	for _, tc := range []struct {
		name    string
		machine *infrav1.ScalewayAppleSiliconMachine
	}{
		{
			name:    "fleet defaults",
			machine: &infrav1.ScalewayAppleSiliconMachine{},
		},
		{
			// The case a single fleet-wide hash got wrong: the operator pushed
			// the overridden config and then stamped the fleet's hash on it, so
			// the host read as converged to a config it had never been sent and
			// a later change to the overridden field could not drift it.
			name: "per-machine host size override",
			machine: func() *infrav1.ScalewayAppleSiliconMachine {
				m := &infrav1.ScalewayAppleSiliconMachine{}
				m.Spec.HostCPU = 10
				m.Spec.HostMemoryMB = 20480
				return m
			}(),
		},
		{
			// A dual-guest SKU overrides every field the larger mini changes
			// at once. Same hazard as above, wider: four resolvers now feed
			// hostConfig, and any one of them missing from
			// desiredHostConfigHash reproduces the converged-to-a-config-it-
			// never-received bug for that field alone.
			name: "per-machine dual-guest SKU",
			machine: func() *infrav1.ScalewayAppleSiliconMachine {
				m := &infrav1.ScalewayAppleSiliconMachine{}
				m.Spec.HostCPU = 12
				m.Spec.HostMemoryMB = 28672
				m.Spec.MaxPods = 4
				m.Spec.GuestCapacity = 2
				m.Spec.RunnerCacheVolumeGiB = ptr.To(240)
				return m
			}(),
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			pushed := r.hostConfig(tc.machine, perHost)
			if want, have := r.desiredHostConfigHash(tc.machine), bootstrap.HostConfigHash(pushed); want != have {
				t.Fatalf("hash of pushed config = %s, stamped hash = %s\n"+
					"the host would be recorded as converged to a config it never received", have, want)
			}
		})
	}
}

// A per-machine override must actually move the fingerprint. Without this, a
// hash that ignored the override would satisfy the test above trivially -- both
// sides would agree on a value that does not describe the pushed config.
func TestDesiredHostConfigHash_MovesWithPerMachineOverride(t *testing.T) {
	r := &ScalewayAppleSiliconMachineReconciler{
		FleetConfig: bootstrap.Config{HostCPU: 8, HostMemoryMB: 14336, MaxPods: 3},
	}
	base := &infrav1.ScalewayAppleSiliconMachine{}
	overridden := &infrav1.ScalewayAppleSiliconMachine{}
	overridden.Spec.HostCPU = 10

	if r.desiredHostConfigHash(base) == r.desiredHostConfigHash(overridden) {
		t.Fatal("a machine overriding HostCPU hashes the same as one on the fleet default; " +
			"the override is not reaching the fingerprint")
	}
}

// Every per-Machine SKU field has to move the fingerprint on its own. A field
// resolved in hostConfig but absent from the hash pushes fine once and can
// then never be changed again: the host reads as converged and the drift loop
// has nothing to compare against.
func TestDesiredHostConfigHash_MovesWithEverySKUField(t *testing.T) {
	r := &ScalewayAppleSiliconMachineReconciler{
		FleetConfig: bootstrap.Config{
			HostCPU:              8,
			HostMemoryMB:         14336,
			MaxPods:              3,
			RunnerCacheVolumeGiB: 80,
			VNCRelayPort:         DashboardVNCRelayPort,
		},
		DefaultGuestCapacity: 1,
	}
	base := &infrav1.ScalewayAppleSiliconMachine{}

	for name, set := range map[string]func(*infrav1.ScalewayAppleSiliconMachineSpec){
		"HostCPU":              func(s *infrav1.ScalewayAppleSiliconMachineSpec) { s.HostCPU = 12 },
		"HostMemoryMB":         func(s *infrav1.ScalewayAppleSiliconMachineSpec) { s.HostMemoryMB = 28672 },
		"MaxPods":              func(s *infrav1.ScalewayAppleSiliconMachineSpec) { s.MaxPods = 4 },
		"GuestCapacity":        func(s *infrav1.ScalewayAppleSiliconMachineSpec) { s.GuestCapacity = 2 },
		"RunnerCacheVolumeGiB": func(s *infrav1.ScalewayAppleSiliconMachineSpec) { s.RunnerCacheVolumeGiB = ptr.To(240) },
	} {
		t.Run(name, func(t *testing.T) {
			m := &infrav1.ScalewayAppleSiliconMachine{}
			set(&m.Spec)
			if r.desiredHostConfigHash(base) == r.desiredHostConfigHash(m) {
				t.Fatalf("a machine overriding %s hashes the same as one on the fleet default; "+
					"the override is not reaching the fingerprint", name)
			}
		})
	}
}

// The existing single-guest fleet must not drift when this operator ships.
// GuestCapacity resolves to 1 for every Machine that does not set it, and the
// plist renderer omits both guest-sized flags at that value, so the config a
// live M2-L receives is byte-identical to what it already runs. If this ever
// fails, deploying the operator silently rolls launchd on every mini in every
// macOS fleet.
func TestDesiredHostConfigHash_UnchangedForSingleGuestMachines(t *testing.T) {
	fleet := bootstrap.Config{
		TartKubeletBinary:    []byte("tart-kubelet-binary"),
		HostCPU:              8,
		HostMemoryMB:         14336,
		MaxPods:              3,
		RunnerCacheVolumeGiB: 80,
		VNCRelayPort:         DashboardVNCRelayPort,
	}
	r := &ScalewayAppleSiliconMachineReconciler{FleetConfig: fleet, DefaultGuestCapacity: 1}

	// What the operator hashed before guest capacity existed: the fleet config
	// as-is, with neither guest-sized field set.
	if want, have := bootstrap.HostConfigHash(fleet), r.desiredHostConfigHash(&infrav1.ScalewayAppleSiliconMachine{}); want != have {
		t.Fatalf("single-guest hash = %s, want the pre-existing %s; "+
			"shipping this operator would drift every mini in the fleet", have, want)
	}
}

// The relay port is pinned per host but a relay is per Pod, so the egress
// Service has to front one port per guest. Without this the second guest on a
// dual-guest mini binds a port the ProxyGroup does not forward — the relay
// comes up, tart-kubelet advertises it on the Pod annotation, and the
// dashboard session times out with nothing obviously wrong on the host.
func TestReconcileTailscaleEgressService_DeclaresARelayPortPerGuest(t *testing.T) {
	for _, tc := range []struct {
		name      string
		guests    int
		wantPorts map[string]int32
	}{
		{
			name:      "single guest keeps the historical single port",
			guests:    1,
			wantPorts: map[string]int32{"vnc-relay": DashboardVNCRelayPort},
		},
		{
			name:   "dual guest fronts both ports",
			guests: 2,
			wantPorts: map[string]int32{
				"vnc-relay":   DashboardVNCRelayPort,
				"vnc-relay-2": DashboardVNCRelayPort + 1,
			},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r := newReconciler(t)
			r.EgressProxyGroup = "macmini-egress"
			r.EgressNamespace = "tailscale-operator"
			r.EgressMagicDNSSuffix = "taild6d7bb.ts.net"
			r.DefaultGuestCapacity = 1

			machine := &infrav1.ScalewayAppleSiliconMachine{
				ObjectMeta: metav1.ObjectMeta{Name: "macmini-1"},
				Spec: infrav1.ScalewayAppleSiliconMachineSpec{
					FleetName:     "tuist-runners-fleet",
					GuestCapacity: tc.guests,
				},
			}
			if err := r.reconcileTailscaleEgressService(context.Background(), machine); err != nil {
				t.Fatalf("unexpected error: %v", err)
			}

			got := &corev1.Service{}
			if err := r.Client.Get(context.Background(),
				types.NamespacedName{Namespace: "tailscale-operator", Name: "macmini-1"}, got); err != nil {
				t.Fatalf("get created service: %v", err)
			}

			relayPorts := map[string]int32{}
			for _, p := range got.Spec.Ports {
				if strings.HasPrefix(p.Name, "vnc-relay") {
					relayPorts[p.Name] = p.Port
				}
			}
			if !reflect.DeepEqual(relayPorts, tc.wantPorts) {
				t.Errorf("relay ports = %v, want %v", relayPorts, tc.wantPorts)
			}

			// The scrape and SSH ports are what makes the mini reachable at
			// all; a relay range that displaced one of them would take the
			// fleet's metrics or its drift-update path down with it.
			for _, name := range []string{"node-exporter", "tart-kubelet", "pod-metrics", "ssh"} {
				found := false
				for _, p := range got.Spec.Ports {
					if p.Name == name {
						found = true
					}
				}
				if !found {
					t.Errorf("port %q missing from the egress Service", name)
				}
			}
		})
	}
}

// The cache quota resolves on presence, so an explicit 0 turns cache volumes
// off on that host instead of collapsing into "unset" and inheriting a
// non-zero fleet default. Staging a new SKU cold and enabling its cache once
// validated depends on that distinction; with a scalar field the operator
// would silently get 80 GiB on a host it asked to run cold.
func TestRunnerCacheVolumeGiBFor_DistinguishesExplicitZeroFromUnset(t *testing.T) {
	const fleetDefault = 80

	for _, tc := range []struct {
		name string
		spec *int
		want int
	}{
		{name: "unset inherits the fleet default", spec: nil, want: fleetDefault},
		{name: "explicit zero disables cache volumes", spec: ptr.To(0), want: 0},
		{name: "explicit value overrides", spec: ptr.To(240), want: 240},
		// Not an intent anyone can have, and a negative quota would fail the
		// diskutil call at bootstrap; degrade to the fleet default instead.
		{name: "negative degrades to the fleet default", spec: ptr.To(-1), want: fleetDefault},
	} {
		t.Run(tc.name, func(t *testing.T) {
			m := &infrav1.ScalewayAppleSiliconMachine{}
			m.Spec.RunnerCacheVolumeGiB = tc.spec
			if got := runnerCacheVolumeGiBFor(m, fleetDefault); got != tc.want {
				t.Fatalf("runnerCacheVolumeGiBFor = %d, want %d", got, tc.want)
			}
		})
	}
}

// An explicit 0 has to move the fingerprint too. If it hashed the same as
// unset, a host switched to the cold path would read as already-converged and
// never receive the launchd config that drops --runner-cache-root.
func TestDesiredHostConfigHash_MovesWhenCacheVolumesAreExplicitlyDisabled(t *testing.T) {
	r := &ScalewayAppleSiliconMachineReconciler{
		FleetConfig:          bootstrap.Config{RunnerCacheVolumeGiB: 80},
		DefaultGuestCapacity: 1,
	}
	unset := &infrav1.ScalewayAppleSiliconMachine{}
	disabled := &infrav1.ScalewayAppleSiliconMachine{}
	disabled.Spec.RunnerCacheVolumeGiB = ptr.To(0)

	if r.desiredHostConfigHash(unset) == r.desiredHostConfigHash(disabled) {
		t.Fatal("a machine disabling cache volumes hashes the same as one on the fleet default; " +
			"the host would never be told to stop using them")
	}
}
