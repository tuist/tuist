package podagent

import (
	"context"
	"encoding/json"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/envresolver"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"

	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
	"sigs.k8s.io/controller-runtime/pkg/event"
)

func TestCompletePodDeletionRemovesFinalizerAndDeletesPod(t *testing.T) {
	ctx := context.Background()
	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{
			Namespace:  "default",
			Name:       "xcresult-processor",
			Finalizers: []string{PodFinalizer},
		},
		Spec: corev1.PodSpec{
			Containers: []corev1.Container{{Name: "processor", Image: "ghcr.io/tuist/xcresult-processor:test"}},
		},
	}
	kubeClient := newPodTestClient(t, pod)
	storedPod := getPod(t, ctx, kubeClient, types.NamespacedName{Namespace: "default", Name: "xcresult-processor"})

	reconciler := &Reconciler{CachedClient: kubeClient}
	if err := reconciler.completePodDeletion(ctx, storedPod); err != nil {
		t.Fatalf("completePodDeletion: %v", err)
	}

	assertPodDeleted(t, ctx, kubeClient, types.NamespacedName{Namespace: "default", Name: "xcresult-processor"})
}

func TestCompletePodDeletionDeletesPodWithoutFinalizer(t *testing.T) {
	ctx := context.Background()
	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{
			Namespace: "default",
			Name:      "already-cleaned",
		},
		Spec: corev1.PodSpec{
			Containers: []corev1.Container{{Name: "processor", Image: "ghcr.io/tuist/xcresult-processor:test"}},
		},
	}
	kubeClient := newPodTestClient(t, pod)
	storedPod := getPod(t, ctx, kubeClient, types.NamespacedName{Namespace: "default", Name: "already-cleaned"})

	reconciler := &Reconciler{CachedClient: kubeClient}
	if err := reconciler.completePodDeletion(ctx, storedPod); err != nil {
		t.Fatalf("completePodDeletion: %v", err)
	}

	assertPodDeleted(t, ctx, kubeClient, types.NamespacedName{Namespace: "default", Name: "already-cleaned"})
}

// Regression guard: when a Pod is BOTH in a terminal phase AND has
// DeletionTimestamp set (the steady state once the runners-controller
// observes a Succeeded Pod and issues a Delete on it), the
// reconciler must run the deletion branch — drop the finalizer and
// force-complete the API-object deletion. The previous ordering had
// the terminal-phase early-return ahead of the DeletionTimestamp
// check, which left every Succeeded Pod wedged in Terminating with
// the vm-cleanup finalizer holding it open.
func TestReconcileTerminalPodWithDeletionTimestampRemovesFinalizer(t *testing.T) {
	ctx := context.Background()
	deletionTime := metav1.Now()
	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{
			Namespace:         "tuist-runners",
			Name:              "runner-stuck-terminating",
			Finalizers:        []string{PodFinalizer},
			DeletionTimestamp: &deletionTime,
		},
		Spec: corev1.PodSpec{
			Containers: []corev1.Container{{Name: "runner", Image: "ghcr.io/tuist/tuist-runner:test"}},
		},
		Status: corev1.PodStatus{Phase: corev1.PodSucceeded},
	}
	kubeClient := newPodTestClient(t, pod)
	reconciler := &Reconciler{
		CachedClient: kubeClient,
		// Tart and Store are unused on this path: deletePod ->
		// deleteByKey returns nil when Store.Get yields no entry,
		// which is the steady state for terminal Pods (the VM was
		// already cleaned up when its `tart run` exited).
		Store: NewStore(),
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{
		NamespacedName: types.NamespacedName{Namespace: "tuist-runners", Name: "runner-stuck-terminating"},
	}); err != nil {
		t.Fatalf("Reconcile: %v", err)
	}

	assertPodDeleted(t, ctx, kubeClient, types.NamespacedName{Namespace: "tuist-runners", Name: "runner-stuck-terminating"})
}

// TestRunningContainerStatusesReportsReady guards the kubectl READY
// column for VM-backed Pods. tart-kubelet has no per-container CRI, so
// it must synthesize containerStatuses; without ready=true a healthy
// VM reads 0/N READY and is easily misread as an outage. The statuses
// mirror the Pod Ready condition the reconciler sets when the VM is up.
func TestRunningContainerStatusesReportsReady(t *testing.T) {
	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Namespace: "tuist", Name: "xcresult-processor-abc"},
		Spec: corev1.PodSpec{
			Containers: []corev1.Container{{Name: "xcresult-processor", Image: "ghcr.io/tuist/tuist:sha-x"}},
		},
	}
	startedAt := metav1.Now()

	statuses := runningContainerStatuses(pod, "vm-abc", startedAt, true)

	if len(statuses) != 1 {
		t.Fatalf("expected 1 container status (Pod ↔ VM is 1:1), got %d", len(statuses))
	}
	cs := statuses[0]
	if !cs.Ready {
		t.Fatalf("expected Ready=true so kubectl shows N/N for a running VM")
	}
	if cs.Started == nil || !*cs.Started {
		t.Fatalf("expected Started=true, got %v", cs.Started)
	}
	if cs.State.Running == nil {
		t.Fatalf("expected Running state, got %+v", cs.State)
	}
	if !cs.State.Running.StartedAt.Equal(&startedAt) {
		t.Fatalf("expected StartedAt to mirror the VM start time")
	}
	if cs.Name != "xcresult-processor" || cs.Image != "ghcr.io/tuist/tuist:sha-x" {
		t.Fatalf("expected name/image mirrored from the spec, got %q/%q", cs.Name, cs.Image)
	}
	if cs.ContainerID != "tart://vm-abc" {
		t.Fatalf("expected ContainerID to carry the VM name, got %q", cs.ContainerID)
	}
}

func TestVNCRelayRequestedUsesHostControlFile(t *testing.T) {
	dir := t.TempDir()
	r := &Reconciler{VNCControlDir: dir}
	pod := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Namespace: "tuist-runners", Name: "runner-abc"}}

	requested, err := r.vncRelayRequested(pod)
	if err != nil {
		t.Fatalf("vncRelayRequested without file: %v", err)
	}
	if requested {
		t.Fatal("relay requested without host control file")
	}

	if err := os.MkdirAll(filepath.Join(dir, "requests"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(r.vncRequestPath(pod.Namespace, pod.Name), []byte{}, 0o600); err != nil {
		t.Fatal(err)
	}
	requested, err = r.vncRelayRequested(pod)
	if err != nil {
		t.Fatalf("vncRelayRequested with file: %v", err)
	}
	if !requested {
		t.Fatal("relay not requested despite host control file")
	}
}

func TestVNCRelayRequestedUsesPodAnnotation(t *testing.T) {
	r := &Reconciler{VNCControlDir: t.TempDir()}
	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{
			Namespace:   "tuist-runners",
			Name:        "runner-annotated",
			Annotations: map[string]string{vncSessionIDAnnotation: "123", vncRelayTokenHashAnnotation: "token-hash"},
		},
	}

	requested, err := r.vncRelayRequested(pod)
	if err != nil {
		t.Fatalf("vncRelayRequested with pod annotation: %v", err)
	}
	if !requested {
		t.Fatal("relay not requested despite server-owned pod annotation")
	}
}

func TestVNCRelayRequestedRequiresTokenHashForPodAnnotation(t *testing.T) {
	r := &Reconciler{VNCControlDir: t.TempDir()}
	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{
			Namespace:   "tuist-runners",
			Name:        "runner-annotated",
			Annotations: map[string]string{vncSessionIDAnnotation: "123"},
		},
	}

	requested, err := r.vncRelayRequested(pod)
	if err != nil {
		t.Fatalf("vncRelayRequested with pod annotation: %v", err)
	}
	if requested {
		t.Fatal("relay requested without server-owned token hash annotation")
	}
}

func TestVNCCapableRunnerPodRequiresRunnerLabel(t *testing.T) {
	if vncCapableRunnerPod(&corev1.Pod{}) {
		t.Fatal("pod without runner label should not launch Tart VNC")
	}
	pod := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Labels: map[string]string{"tuist.dev/runner": "true"}}}
	if !vncCapableRunnerPod(pod) {
		t.Fatal("runner pod should launch Tart VNC")
	}
}

func TestVNCURLIncludesPassword(t *testing.T) {
	if got, want := vncURL("100.64.1.2", 49152, "secret-pass"), "vnc://:secret-pass@100.64.1.2:49152"; got != want {
		t.Fatalf("vncURL IPv4 = %q, want %q", got, want)
	}
	if got, want := vncURL("fd7a:115c:a1e0::1", 49152, "secret-pass"), "vnc://:secret-pass@[fd7a:115c:a1e0::1]:49152"; got != want {
		t.Fatalf("vncURL IPv6 = %q, want %q", got, want)
	}
}

func TestWriteVNCStateUsesHostControlStateAndRemovesItOnStop(t *testing.T) {
	dir := t.TempDir()
	r := &Reconciler{NodeIP: "127.0.0.1", VNCControlDir: dir}
	pod := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Namespace: "tuist-runners", Name: "runner-abc"}}

	fw, err := NewTCPForwarder("127.0.0.1:0", func() (string, error) {
		return "127.0.0.1:5901", nil
	}, TCPForwarderOptions{})
	if err != nil {
		t.Fatalf("NewTCPForwarder: %v", err)
	}
	entry := &Entry{VMName: "vm-runner-abc", VNCForwarder: fw}

	if err := r.writeVNCState(context.Background(), pod, entry, tart.VNCInfo{Host: "127.0.0.1", Port: 5901, Password: "secret-pass"}); err != nil {
		t.Fatalf("writeVNCState: %v", err)
	}

	statePath := r.vncStatePath(pod.Namespace, pod.Name)
	info, err := os.Stat(statePath)
	if err != nil {
		t.Fatalf("stat VNC state: %v", err)
	}
	if got, want := info.Mode().Perm(), os.FileMode(0o600); got != want {
		t.Fatalf("state mode = %v, want %v", got, want)
	}

	var state vncRelayState
	body, err := os.ReadFile(statePath)
	if err != nil {
		t.Fatalf("read VNC state: %v", err)
	}
	if err := json.Unmarshal(body, &state); err != nil {
		t.Fatalf("unmarshal VNC state: %v", err)
	}
	tcpAddr := fw.Addr().(*net.TCPAddr)
	if got, want := state.RelayURL, vncURL("127.0.0.1", tcpAddr.Port, "secret-pass"); got != want {
		t.Fatalf("relay_url = %q, want %q", got, want)
	}
	if got, want := state.RelayHost, "127.0.0.1"; got != want {
		t.Fatalf("relay_host = %q, want %q", got, want)
	}

	r.stopVNCForwarder(pod.Namespace, pod.Name, entry)
	if _, err := os.Stat(statePath); !os.IsNotExist(err) {
		t.Fatalf("state file still exists after stop: %v", err)
	}
}

func TestWriteVNCStatePatchesServerRelayAnnotations(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{
			Namespace:   "tuist-runners",
			Name:        "runner-annotated",
			Annotations: map[string]string{vncSessionIDAnnotation: "123", vncRelayTokenHashAnnotation: "token-hash"},
		},
	}
	kubeClient := newPodTestClient(t, pod)
	r := &Reconciler{
		CachedClient:  kubeClient,
		NodeIP:        "127.0.0.1",
		VNCControlDir: dir,
		VNCRelayHost:  "macmini-1.tailscale-operator.svc.cluster.local",
	}

	fw, err := NewTCPForwarder("127.0.0.1:0", func() (string, error) {
		return "127.0.0.1:5901", nil
	}, TCPForwarderOptions{})
	if err != nil {
		t.Fatalf("NewTCPForwarder: %v", err)
	}
	defer fw.Stop()

	entry := &Entry{VMName: "vm-runner-annotated", VNCForwarder: fw}
	storedPod := getPod(t, ctx, kubeClient, types.NamespacedName{Namespace: "tuist-runners", Name: "runner-annotated"})

	if err := r.writeVNCState(ctx, storedPod, entry, tart.VNCInfo{Host: "127.0.0.1", Port: 5901, Password: "secret-pass"}); err != nil {
		t.Fatalf("writeVNCState: %v", err)
	}

	updatedPod := getPod(t, ctx, kubeClient, types.NamespacedName{Namespace: "tuist-runners", Name: "runner-annotated"})
	tcpAddr := fw.Addr().(*net.TCPAddr)
	if got, want := updatedPod.Annotations[vncStateAnnotation], "ready"; got != want {
		t.Fatalf("state annotation = %q, want %q", got, want)
	}
	if got, want := updatedPod.Annotations[vncRelayHostAnnotation], "macmini-1.tailscale-operator.svc.cluster.local"; got != want {
		t.Fatalf("relay host annotation = %q, want %q", got, want)
	}
	if got, want := updatedPod.Annotations[vncRelayPortAnnotation], strconv.Itoa(tcpAddr.Port); got != want {
		t.Fatalf("relay port annotation = %q, want %q", got, want)
	}
	if updatedPod.Annotations[vncRelayReadyAtAnnotation] == "" {
		t.Fatal("missing relay ready timestamp annotation")
	}
}

func TestStartVNCForwarderUsesPersistedEndpointForRecoveredVM(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{
			Namespace: "tuist-runners",
			Name:      "runner-recovered",
			Annotations: map[string]string{
				vncSessionIDAnnotation:      "123",
				vncRelayTokenHashAnnotation: "token-hash",
			},
			Labels: map[string]string{"tuist.dev/runner": "true"},
		},
	}
	kubeClient := newPodTestClient(t, pod)
	port := freeTCPPort(t)
	r := &Reconciler{
		CachedClient:  kubeClient,
		NodeIP:        "127.0.0.1",
		VNCControlDir: dir,
		VNCRelayHost:  "macmini-1.tailscale-operator.svc.cluster.local",
		VNCRelayPort:  port,
	}
	entry := &Entry{VMName: "vm-runner-recovered"}

	if err := r.writeVNCEndpointState(pod, entry, tart.VNCInfo{Host: "127.0.0.1", Port: 5901, Password: "secret-pass"}); err != nil {
		t.Fatalf("writeVNCEndpointState: %v", err)
	}
	storedPod := getPod(t, ctx, kubeClient, types.NamespacedName{Namespace: "tuist-runners", Name: "runner-recovered"})

	if err := r.startVNCForwarder(ctx, storedPod, entry); err != nil {
		t.Fatalf("startVNCForwarder: %v", err)
	}
	defer entry.VNCForwarder.Stop()

	updatedPod := getPod(t, ctx, kubeClient, types.NamespacedName{Namespace: "tuist-runners", Name: "runner-recovered"})
	if got, want := updatedPod.Annotations[vncStateAnnotation], "ready"; got != want {
		t.Fatalf("state annotation = %q, want %q", got, want)
	}
	if got, want := updatedPod.Annotations[vncRelayHostAnnotation], "macmini-1.tailscale-operator.svc.cluster.local"; got != want {
		t.Fatalf("relay host annotation = %q, want %q", got, want)
	}
	if got, want := updatedPod.Annotations[vncRelayPortAnnotation], strconv.Itoa(port); got != want {
		t.Fatalf("relay port annotation = %q, want %q", got, want)
	}
}

func freeTCPPort(t *testing.T) int {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen for free port: %v", err)
	}
	defer l.Close()
	return l.Addr().(*net.TCPAddr).Port
}

func newPodTestClient(t *testing.T, objects ...runtime.Object) client.Client {
	t.Helper()
	scheme := runtime.NewScheme()
	if err := corev1.AddToScheme(scheme); err != nil {
		t.Fatalf("add core scheme: %v", err)
	}
	return fake.NewClientBuilder().WithScheme(scheme).WithRuntimeObjects(objects...).Build()
}

func assertPodDeleted(t *testing.T, ctx context.Context, kubeClient client.Client, name types.NamespacedName) {
	t.Helper()
	pod := &corev1.Pod{}
	if err := kubeClient.Get(ctx, name, pod); !apierrors.IsNotFound(err) {
		t.Fatalf("pod still exists: %v", err)
	}
}

func getPod(t *testing.T, ctx context.Context, kubeClient client.Client, name types.NamespacedName) *corev1.Pod {
	t.Helper()
	pod := &corev1.Pod{}
	if err := kubeClient.Get(ctx, name, pod); err != nil {
		t.Fatalf("get pod: %v", err)
	}
	return pod
}

func TestTerminatedContainerStatusesCarriesExitCodeAndFinish(t *testing.T) {
	// Without these the terminal PodStatus has no containerStatuses at
	// all, and every consumer keyed on state.terminated — the
	// controller's exit-code forensics line, its abnormal-end death-log
	// capture, and the finishedAt that dates the billing session — is
	// blind on macOS.
	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Namespace: "tuist-runners", Name: "runner-abc"},
		Spec: corev1.PodSpec{
			Containers: []corev1.Container{{Name: "runner", Image: "ghcr.io/tuist/runner:sha-x"}},
		},
	}
	startedAt := metav1.NewTime(time.Now().Add(-90 * time.Second))
	finishedAt := metav1.Now()

	statuses := terminatedContainerStatuses(pod, "vm-abc", startedAt, finishedAt, 143, runnerExitReasonError)

	if len(statuses) != 1 {
		t.Fatalf("expected 1 container status (Pod ↔ VM is 1:1), got %d", len(statuses))
	}
	cs := statuses[0]
	if cs.State.Terminated == nil {
		t.Fatalf("expected Terminated state, got %+v", cs.State)
	}
	if cs.State.Terminated.ExitCode != 143 {
		t.Fatalf("expected the runner's exit code, got %d", cs.State.Terminated.ExitCode)
	}
	if cs.State.Terminated.Reason != runnerExitReasonError {
		t.Fatalf("expected reason %q, got %q", runnerExitReasonError, cs.State.Terminated.Reason)
	}
	if !cs.State.Terminated.FinishedAt.Equal(&finishedAt) {
		t.Fatalf("expected FinishedAt to date the stop rather than leaving the controller to guess")
	}
	if cs.Ready {
		t.Fatalf("expected Ready=false for a stopped VM")
	}
	if cs.Name != "runner" || cs.ContainerID != "tart://vm-abc" {
		t.Fatalf("expected name/ContainerID mirrored, got %q/%q", cs.Name, cs.ContainerID)
	}
}

func TestRunnerTerminationPrefersGuestReport(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, runnerExitFile), []byte("2\n"), 0o644); err != nil {
		t.Fatalf("write runner-rc: %v", err)
	}
	r := &Reconciler{}

	// tart run exited zero because the guest's EXIT trap halts the VM on
	// every path. Only the guest knows the runner itself failed.
	code, reason := r.runnerTermination(&Entry{StatusDir: dir}, nil)

	if code != 2 || reason != runnerExitReasonError {
		t.Fatalf("expected the guest-reported failure, got %d/%q", code, reason)
	}
}

func TestRunnerTerminationReportsCleanGuestExit(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, runnerExitFile), []byte("0"), 0o644); err != nil {
		t.Fatalf("write runner-rc: %v", err)
	}
	r := &Reconciler{}

	code, reason := r.runnerTermination(&Entry{StatusDir: dir}, nil)

	if code != 0 || reason != runnerExitReasonCompleted {
		t.Fatalf("expected a clean guest exit, got %d/%q", code, reason)
	}
}

func TestRunnerTerminationDistinguishesUnreportedFromClean(t *testing.T) {
	// No status share at all: the cache-volume feature is off on this
	// host, so the guest had nowhere to write. tart's zero must not be
	// laundered into "the runner completed" — the reason has to say the
	// exit code is only tart's view.
	r := &Reconciler{}

	code, reason := r.runnerTermination(&Entry{StatusDir: ""}, nil)

	if code != 0 || reason != runnerExitReasonUnreported {
		t.Fatalf("expected an unreported exit, got %d/%q", code, reason)
	}
}

func TestRunnerTerminationFallsBackToTartExitCode(t *testing.T) {
	// The VM crashed before the trap could run, so `tart run`'s own
	// failure is all there is.
	r := &Reconciler{}
	runErr := exec.Command("sh", "-c", "exit 3").Run()
	if runErr == nil {
		t.Fatalf("expected the probe command to fail")
	}

	code, reason := r.runnerTermination(&Entry{StatusDir: t.TempDir()}, runErr)

	if code != 3 || reason != runnerExitReasonTartFailed {
		t.Fatalf("expected tart's exit code under the tart-failed reason, got %d/%q", code, reason)
	}
}

func TestRunnerTerminationIgnoresUnparseableGuestReport(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, runnerExitFile), []byte("not-a-number"), 0o644); err != nil {
		t.Fatalf("write runner-rc: %v", err)
	}
	r := &Reconciler{}

	code, reason := r.runnerTermination(&Entry{StatusDir: dir}, nil)

	if code != 0 || reason != runnerExitReasonUnreported {
		t.Fatalf("expected a torn report to read as unreported, got %d/%q", code, reason)
	}
}

// The end-to-end shape the runners-controller actually consumes: a
// stopped VM's published PodStatus must carry a terminated container
// status. Before this existed the terminal status was built fresh with
// only Phase/Reason/Message, wiping the running statuses published
// earlier, so `containerStatuses[runner].state.terminated` was nil on
// every macOS runner death — and with it the controller's exit-code
// forensics, its abnormal-end log capture, and the finishedAt that dates
// the billing session.
func TestPodStatusOnStoppedVMPublishesTerminatedContainer(t *testing.T) {
	dir := t.TempDir()
	bin := filepath.Join(dir, "faketart")
	// No `tart run` process for this VM, so IsRunning is false and
	// podStatus takes the terminal branch. Everything else no-ops.
	if err := os.WriteFile(bin, []byte("#!/bin/sh\nexit 0\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	statusDir := filepath.Join(dir, "status")
	if err := os.MkdirAll(statusDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(statusDir, "runner-rc"), []byte("1"), 0o644); err != nil {
		t.Fatal(err)
	}

	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Namespace: "tuist-runners", Name: "runner-e2e"},
		Spec: corev1.PodSpec{
			Containers: []corev1.Container{{Name: "runner", Image: "ghcr.io/tuist/runner:sha-x"}},
		},
	}

	store := NewStore()
	store.Put("tuist-runners", "runner-e2e", &Entry{
		VMName:    "vm-e2e",
		StartTS:   metav1.NewTime(time.Now().Add(-90 * time.Second)),
		StatusDir: statusDir,
	})

	r := &Reconciler{Tart: &tart.Client{Binary: bin}, Store: store, NodeName: "mini-1"}

	status, err := r.podStatus(context.Background(), pod)
	if err != nil {
		t.Fatalf("podStatus: %v", err)
	}
	if status.Phase != corev1.PodSucceeded {
		t.Fatalf("expected Succeeded for a stopped VM, got %q", status.Phase)
	}
	if len(status.ContainerStatuses) != 1 {
		t.Fatalf("expected a container status on the terminal PodStatus, got %d", len(status.ContainerStatuses))
	}
	term := status.ContainerStatuses[0].State.Terminated
	if term == nil {
		t.Fatalf("expected terminated state, got %+v", status.ContainerStatuses[0].State)
	}
	if term.ExitCode != 1 {
		t.Fatalf("expected the guest-reported exit code 1, got %d", term.ExitCode)
	}
	if term.FinishedAt.IsZero() {
		t.Fatalf("expected FinishedAt to be set so the controller need not fall back to its own clock")
	}
}

func TestRunnerTerminationRejectsOutOfRangeGuestReport(t *testing.T) {
	// A wait status is a byte. Anything else is a torn read of a file
	// the guest was still writing, and must not be trusted: it decides
	// clean versus abnormal, so a value that wrapped or truncated onto 0
	// would report a dead runner as a successful job.
	for _, raw := range []string{"4294967296", "2147483648", "256", "-1"} {
		t.Run(raw, func(t *testing.T) {
			dir := t.TempDir()
			if err := os.WriteFile(filepath.Join(dir, runnerExitFile), []byte(raw), 0o644); err != nil {
				t.Fatalf("write runner-rc: %v", err)
			}
			r := &Reconciler{}

			code, reason := r.runnerTermination(&Entry{StatusDir: dir}, nil)

			if reason != runnerExitReasonUnreported {
				t.Fatalf("expected %q for an out-of-range report, got %d/%q", runnerExitReasonUnreported, code, reason)
			}
		})
	}
}

func TestRunnerTerminationAcceptsSignalledExitCode(t *testing.T) {
	// 128+signal is a real wait status the shell reports (143 = SIGTERM),
	// and the idle-runner watchdog produces exactly that.
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, runnerExitFile), []byte("143"), 0o644); err != nil {
		t.Fatalf("write runner-rc: %v", err)
	}
	r := &Reconciler{}

	code, reason := r.runnerTermination(&Entry{StatusDir: dir}, nil)

	if code != 143 || reason != runnerExitReasonError {
		t.Fatalf("expected 143/%q, got %d/%q", runnerExitReasonError, code, reason)
	}
}

func TestPodStatusDatesFinishFromTheGuestReportNotTheReconcile(t *testing.T) {
	// Running Pods are polled every 30s, so the reconcile that notices
	// the stop can be up to that plus teardown after the process ended.
	// Stamping FinishedAt here would date the billing session from when
	// we looked rather than from when the runner exited.
	dir := t.TempDir()
	bin := filepath.Join(dir, "faketart")
	if err := os.WriteFile(bin, []byte("#!/bin/sh\nexit 0\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	// Under a real UserDataDir, so the teardown inside podStatus actually
	// removes the share. A temp dir outside it would let the read succeed
	// after cleanup and hide an ordering bug.
	userData := filepath.Join(dir, "userdata")
	statusDir := filepath.Join(userData, "vm-finish", "status")
	if err := os.MkdirAll(statusDir, 0o755); err != nil {
		t.Fatal(err)
	}
	rc := filepath.Join(statusDir, runnerExitFile)
	if err := os.WriteFile(rc, []byte("0"), 0o644); err != nil {
		t.Fatal(err)
	}
	// The guest wrote its report as it halted, five minutes before this
	// reconcile observed the VM gone.
	exited := time.Now().Add(-5 * time.Minute).Truncate(time.Second)
	if err := os.Chtimes(rc, exited, exited); err != nil {
		t.Fatal(err)
	}

	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Namespace: "tuist-runners", Name: "runner-finish"},
		Spec: corev1.PodSpec{
			Containers: []corev1.Container{{Name: "runner", Image: "img"}},
		},
	}
	store := NewStore()
	store.Put("tuist-runners", "runner-finish", &Entry{
		VMName:    "vm-finish",
		StartTS:   metav1.NewTime(time.Now().Add(-30 * time.Minute)),
		StatusDir: statusDir,
	})
	r := &Reconciler{Tart: &tart.Client{Binary: bin, UserDataDir: userData}, Store: store, NodeName: "mini-1"}

	status, err := r.podStatus(context.Background(), pod)
	if err != nil {
		t.Fatalf("podStatus: %v", err)
	}
	if _, err := os.Stat(statusDir); !os.IsNotExist(err) {
		t.Fatalf("expected the status share to be torn down by the reconcile, stat err = %v", err)
	}
	if len(status.ContainerStatuses) != 1 {
		t.Fatalf("expected a container status, got %d", len(status.ContainerStatuses))
	}
	got := status.ContainerStatuses[0].State.Terminated.FinishedAt.Time
	if drift := got.Sub(exited); drift < -2*time.Second || drift > 2*time.Second {
		t.Fatalf("FinishedAt = %v, want the guest's report time %v (drift %v)", got, exited, drift)
	}
}

// A lasting 403 backs off to the usual 30 s instead of retrying every
// 250 ms, and a Pod that got its grant starts again at 250 ms.
func TestNodeAccessRetryBacksOff(t *testing.T) {
	r := &Reconciler{}
	var got []time.Duration
	for i := 0; i < 9; i++ {
		got = append(got, r.nodeAccessRetry("a"))
	}
	want := []time.Duration{
		250 * time.Millisecond, 500 * time.Millisecond, time.Second, 2 * time.Second, 4 * time.Second,
		8 * time.Second, 16 * time.Second, 30 * time.Second, 30 * time.Second,
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("retries = %v, want %v", got, want)
	}
	if other := r.nodeAccessRetry("b"); other != 250*time.Millisecond {
		t.Fatalf("another Pod's first retry = %v", other)
	}
	r.nodeAccessGranted("a")
	if again := r.nodeAccessRetry("a"); again != 250*time.Millisecond {
		t.Fatalf("retry after the grant landed = %v", again)
	}
}

// fakeTartVM is a tart stand-in for a warm create: the Pod image's golden
// exists, `tart run` lives until the returned halt file appears (or exits 1 at
// once when failRun), and `tart ip` waits for the boot file like a booting
// guest.
func fakeTartVM(t *testing.T, failRun bool) (bin, boot, halt string) {
	t.Helper()
	dir := t.TempDir()
	boot, halt = filepath.Join(dir, "booted"), filepath.Join(dir, "halted")
	if err := os.WriteFile(filepath.Join(dir, "vm-"+goldenVMName(pulledImage)), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	// Each loop also ends once the test's directory is gone, so a failed test
	// leaves no fake VM that a later run's pgrep would adopt.
	run := `while [ ! -f '` + halt + `' ] && [ -d '` + dir + `' ]; do sleep 0.05; done`
	if failRun {
		run = `echo 'Failed to create new HostKey' >&2; exit 1`
	}
	script := "#!/bin/sh\n" +
		"echo \"$1 $3\" >> '" + dir + "/calls'\n" +
		"case \"$1\" in\n" +
		"get) if [ -f '" + dir + "/vm-'\"$2\" ]; then echo '{}'; exit 0; fi; echo 'the specified VM \"x\" does not exist' >&2; exit 1;;\n" +
		"clone) eval last=\\${$#}; touch '" + dir + "/vm-'\"$last\";;\n" +
		"set) [ ! -f '" + dir + "/refuse-set' ] || exit 1;;\n" +
		"run) " + run + ";;\n" +
		"ip) while [ ! -f '" + boot + "' ] && [ -d '" + dir + "' ]; do sleep 0.05; done; echo 192.168.64.7;;\n" +
		"esac\n" +
		"exit 0\n"
	bin = filepath.Join(dir, "faketart")
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return bin, boot, halt
}

func vmTestReconciler(t *testing.T, bin string, kubeClient client.Client, events chan event.GenericEvent) *Reconciler {
	dir := t.TempDir()
	return &Reconciler{
		CachedClient:  kubeClient,
		NodeName:      "mini-1",
		Tart:          &tart.Client{Binary: bin, UserDataDir: filepath.Join(dir, "userdata"), LogDir: filepath.Join(dir, "logs")},
		Resolver:      &envresolver.Resolver{K8s: kubeClient},
		Store:         NewStore(),
		requeueEvents: events,
	}
}

// Starting a VM must not hold the single reconcile worker while the guest
// boots, and a VM that halts must reach its Pod at once: on 2026-12-18 an
// exited VM's Pod stayed Running for up to 30 s, until its periodic requeue,
// and held its host's slot the whole time.
func TestStartedVMIsWatchedOffTheReconcileWorker(t *testing.T) {
	ctx := context.Background()
	bin, boot, halt := fakeTartVM(t, false)
	pod := runnerPod("runner-booting")
	key := types.NamespacedName{Namespace: pod.Namespace, Name: pod.Name}
	kubeClient := newPodTestClient(t, pod)
	events := make(chan event.GenericEvent, 8)
	r := vmTestReconciler(t, bin, kubeClient, events)

	start := time.Now()
	if _, err := r.Reconcile(ctx, ctrl.Request{NamespacedName: key}); err != nil {
		t.Fatalf("Reconcile: %v", err)
	}
	if took := time.Since(start); took > 3*time.Second {
		t.Fatalf("starting the VM held the reconcile for %v while the guest had no IP", took)
	}
	if got := getPod(t, ctx, kubeClient, key); got.Status.Phase != corev1.PodPending {
		t.Fatalf("phase = %q before the guest has an IP, want Pending", got.Status.Phase)
	}

	if err := os.WriteFile(boot, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	awaitPodEvent(t, events, pod.Name)
	if _, err := r.Reconcile(ctx, ctrl.Request{NamespacedName: key}); err != nil {
		t.Fatalf("Reconcile: %v", err)
	}
	if got := getPod(t, ctx, kubeClient, key); got.Status.Phase != corev1.PodRunning || got.Status.PodIP != "192.168.64.7" {
		t.Fatalf("phase = %q podIP = %q once the guest has an IP, want Running on 192.168.64.7", got.Status.Phase, got.Status.PodIP)
	}

	if err := os.WriteFile(halt, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	awaitPodEvent(t, events, pod.Name)
	if _, err := r.Reconcile(ctx, ctrl.Request{NamespacedName: key}); err != nil {
		t.Fatalf("Reconcile: %v", err)
	}
	if got := getPod(t, ctx, kubeClient, key); got.Status.Phase != corev1.PodSucceeded {
		t.Fatalf("phase = %q after the VM halted, want Succeeded", got.Status.Phase)
	}
}

// A `tart run` that dies while starting (a host whose Aqua session went away)
// is retried on the same Pod, as when the start waited it out, not published
// as the Pod's end.
func TestImmediateTartRunExitRetriesTheStart(t *testing.T) {
	ctx := context.Background()
	bin, _, _ := fakeTartVM(t, true)
	pod := runnerPod("runner-no-session")
	key := types.NamespacedName{Namespace: pod.Namespace, Name: pod.Name}
	kubeClient := newPodTestClient(t, pod)
	events := make(chan event.GenericEvent, 8)
	r := vmTestReconciler(t, bin, kubeClient, events)

	if _, err := r.Reconcile(ctx, ctrl.Request{NamespacedName: key}); err != nil {
		t.Fatalf("Reconcile: %v", err)
	}
	awaitPodEvent(t, events, pod.Name)
	result, err := r.Reconcile(ctx, ctrl.Request{NamespacedName: key})
	if err != nil {
		t.Fatalf("Reconcile: %v", err)
	}
	got := getPod(t, ctx, kubeClient, key)
	if got.Status.Phase != corev1.PodPending || got.Status.Reason != "TartCreateFailed" || result.RequeueAfter <= 0 {
		t.Fatalf("phase = %q reason = %q requeue = %v, want a Pending TartCreateFailed retry", got.Status.Phase, got.Status.Reason, result.RequeueAfter)
	}
	if r.Store.Get(pod.Namespace, pod.Name) != nil {
		t.Fatal("the failed start kept its Store entry, so the retry would not start the VM again")
	}

	// A sibling may know the MAC of the failed start, so the retry needs another.
	if _, err := r.Reconcile(ctx, ctrl.Request{NamespacedName: key}); err != nil {
		t.Fatalf("Reconcile: %v", err)
	}
	awaitPodEvent(t, events, pod.Name)
	if starts, want := vmStarts(t, bin), []string{"run", "new MAC", "run"}; !slices.Equal(starts, want) {
		t.Fatalf("starts = %v, want %v", starts, want)
	}
}

// vmStarts lists what a fakeTartVM was asked to run and give a new MAC.
func vmStarts(t *testing.T, bin string) []string {
	t.Helper()
	calls, err := os.ReadFile(filepath.Join(filepath.Dir(bin), "calls"))
	if err != nil {
		t.Fatal(err)
	}
	var starts []string
	for line := range strings.Lines(string(calls)) {
		if strings.HasPrefix(line, "run ") {
			starts = append(starts, "run")
		} else if strings.TrimSpace(line) == "set --random-mac" {
			starts = append(starts, "new MAC")
		}
	}
	return starts
}

// `tart set` rewrites a running VM's MAC without complaint, which would leave
// the host looking for the wrong one.
func TestRunningVMIsAdoptedWithItsMAC(t *testing.T) {
	ctx := context.Background()
	bin, boot, halt := fakeTartVM(t, false)
	pod := runnerPod("runner-unbound")
	key := types.NamespacedName{Namespace: pod.Namespace, Name: pod.Name}
	r := vmTestReconciler(t, bin, newPodTestClient(t, pod), make(chan event.GenericEvent, 8))

	vmName := VMNameForPod(pod)
	for _, file := range []string{boot, filepath.Join(filepath.Dir(bin), "vm-"+vmName)} {
		if err := os.WriteFile(file, nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	run := exec.Command(bin, "run", vmName)
	if err := run.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.WriteFile(halt, nil, 0o600); _ = run.Wait() })
	// The fake records its own run; wait for it, so it is not mistaken for another.
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(10 * time.Millisecond) {
		if _, err := os.Stat(filepath.Join(filepath.Dir(bin), "calls")); err == nil {
			break
		}
	}

	if _, err := r.Reconcile(ctx, ctrl.Request{NamespacedName: key}); err != nil {
		t.Fatalf("Reconcile: %v", err)
	}
	if r.Store.Get(pod.Namespace, pod.Name) == nil {
		t.Fatal("the running VM was not adopted")
	}
	if starts, want := vmStarts(t, bin), []string{"run"}; !slices.Equal(starts, want) {
		t.Fatalf("starts = %v, want %v", starts, want)
	}
}

func TestVMDoesNotStartAgainWithItsOldMAC(t *testing.T) {
	ctx := context.Background()
	bin, _, _ := fakeTartVM(t, false)
	pod := runnerPod("runner-old-mac")
	key := types.NamespacedName{Namespace: pod.Namespace, Name: pod.Name}
	kubeClient := newPodTestClient(t, pod)
	r := vmTestReconciler(t, bin, kubeClient, make(chan event.GenericEvent, 8))
	for _, name := range []string{"vm-" + VMNameForPod(pod), "refuse-set"} {
		if err := os.WriteFile(filepath.Join(filepath.Dir(bin), name), nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}

	result, err := r.Reconcile(ctx, ctrl.Request{NamespacedName: key})
	if err != nil {
		t.Fatalf("Reconcile: %v", err)
	}
	if got := getPod(t, ctx, kubeClient, key); got.Status.Phase != corev1.PodPending || result.RequeueAfter <= 0 {
		t.Fatalf("phase = %q requeue = %v, want a Pending retry", got.Status.Phase, result.RequeueAfter)
	}
	if r.Store.Get(pod.Namespace, pod.Name) != nil {
		t.Fatal("the VM was started with the MAC it had")
	}
}

// A VM adopted after a tart-kubelet restart has no RunHandle to report its
// exit, so its Pod must still be re-enqueued when `tart run` ends: on
// 2026-12-21 one such Pod read Running for 38 s, until its periodic requeue.
func TestAdoptedVMExitReachesItsPodAtOnce(t *testing.T) {
	ctx := context.Background()
	bin, boot, halt := fakeTartVM(t, false)
	pod := runnerPod("runner-adopted")
	key := types.NamespacedName{Namespace: pod.Namespace, Name: pod.Name}
	kubeClient := newPodTestClient(t, pod)
	events := make(chan event.GenericEvent, 8)
	r := vmTestReconciler(t, bin, kubeClient, events)

	vmName := VMNameForPod(pod)
	if err := os.WriteFile(boot, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	run := exec.Command(bin, "run", vmName)
	if err := run.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.WriteFile(halt, nil, 0o600); _ = run.Wait() })
	r.Store.Put(pod.Namespace, pod.Name, &Entry{PodName: pod.Name, VMName: vmName, StartTS: metav1.Now(), BootObserved: true})

	if _, err := r.Reconcile(ctx, ctrl.Request{NamespacedName: key}); err != nil {
		t.Fatalf("Reconcile: %v", err)
	}
	if got := getPod(t, ctx, kubeClient, key); got.Status.Phase != corev1.PodRunning {
		t.Fatalf("phase = %q for the adopted VM, want Running", got.Status.Phase)
	}

	if err := os.WriteFile(halt, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	awaitPodEvent(t, events, pod.Name)
	if _, err := r.Reconcile(ctx, ctrl.Request{NamespacedName: key}); err != nil {
		t.Fatalf("Reconcile: %v", err)
	}
	if got := getPod(t, ctx, kubeClient, key); got.Status.Phase != corev1.PodSucceeded {
		t.Fatalf("phase = %q after the adopted VM halted, want Succeeded", got.Status.Phase)
	}
}
