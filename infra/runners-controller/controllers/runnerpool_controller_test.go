package controllers

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/tools/record"
	"k8s.io/utils/ptr"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
	"sigs.k8s.io/controller-runtime/pkg/client/interceptor"
	"sigs.k8s.io/controller-runtime/pkg/controller/controllerutil"
	ctrlmetrics "sigs.k8s.io/controller-runtime/pkg/metrics"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/internal/metrics"
	"github.com/tuist/tuist/infra/runners-controller/internal/podtemplate"
	"github.com/tuist/tuist/infra/runners-controller/internal/scaling"
	"github.com/tuist/tuist/infra/runners-controller/internal/sessions"
)

func nn(ns, name string) types.NamespacedName {
	return types.NamespacedName{Namespace: ns, Name: name}
}

func mustScheme(t *testing.T) *runtime.Scheme {
	t.Helper()
	s := runtime.NewScheme()
	if err := corev1.AddToScheme(s); err != nil {
		t.Fatalf("add corev1: %v", err)
	}
	if err := tuistv1.AddToScheme(s); err != nil {
		t.Fatalf("add tuistv1: %v", err)
	}
	return s
}

func newPool(name, image string, replicas int32) *tuistv1.RunnerPool {
	return &tuistv1.RunnerPool{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "tuist-runners"},
		Spec: tuistv1.RunnerPoolSpec{
			Replicas:      replicas,
			Image:         image,
			FleetSelector: "tuist-runners-fleet",
			DispatchLabel: "tuist-macos",
			PodCPUMilli:   8000,
			PodMemoryMB:   14336,
		},
	}
}

func newLinuxKataPool(name string, replicas, maxProvisioningPerNode int32) *tuistv1.RunnerPool {
	pool := newPool(name, "ghcr.io/tuist/tuist-linux-runner:test", replicas)
	pool.Spec.OS = "linux"
	pool.Spec.RuntimeClass = "kata-qemu"
	pool.Spec.Provisioning = &tuistv1.RunnerPoolProvisioning{
		MaxConcurrentPerNode: ptr.To(maxProvisioningPerNode),
		StartTimeoutSeconds:  ptr.To[int32](300),
	}
	return pool
}

func readyLinuxRunnerNode(name, fleetSelector string) *corev1.Node {
	return &corev1.Node{
		ObjectMeta: metav1.ObjectMeta{
			Name: name,
			Labels: map[string]string{
				fleetNodePoolLabel: fleetSelector,
			},
		},
		Status: corev1.NodeStatus{Conditions: []corev1.NodeCondition{{
			Type:   corev1.NodeReady,
			Status: corev1.ConditionTrue,
		}}},
	}
}

func newRunnerPod(name, image string, phase corev1.PodPhase, poolName string) *corev1.Pod {
	return &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{
			Name:      name,
			Namespace: "tuist-runners",
			Labels: map[string]string{
				"tuist.dev/runner":      "true",
				"tuist.dev/runner-pool": poolName,
			},
		},
		Spec: corev1.PodSpec{
			Containers: []corev1.Container{{Name: "runner", Image: image}},
		},
		Status: corev1.PodStatus{Phase: phase},
	}
}

func warmLinuxRunnerPod(name, image, poolName, runtimeClassRevision string) *corev1.Pod {
	pod := newRunnerPod(name, image, corev1.PodPending, poolName)
	if runtimeClassRevision != "" {
		pod.Annotations = map[string]string{
			podtemplate.RuntimeClassRevisionAnnotation: runtimeClassRevision,
		}
	}
	pod.Status.InitContainerStatuses = []corev1.ContainerStatus{{
		Name:  "poller",
		State: corev1.ContainerState{Running: &corev1.ContainerStateRunning{}},
	}}
	return pod
}

func TestIsStaleImage(t *testing.T) {
	pool := newPool("p", "ghcr.io/tuist/tuist-runner@sha256:new", 1)

	cases := []struct {
		name      string
		podImage  string
		wantStale bool
	}{
		{"matching digest", "ghcr.io/tuist/tuist-runner@sha256:new", false},
		{"different digest", "ghcr.io/tuist/tuist-runner@sha256:old", true},
		{"tag vs digest", "ghcr.io/tuist/tuist-runner:1.0.0", true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			pod := newRunnerPod("p-runner-x", tc.podImage, corev1.PodPending, "p")
			if got := isStaleImage(pod, pool); got != tc.wantStale {
				t.Fatalf("isStaleImage(%q vs %q) = %v, want %v",
					tc.podImage, pool.Spec.Image, got, tc.wantStale)
			}
		})
	}
}

// The server switches a warm Pod's image before its runner starts, while the
// Pod is still Pending; read as stale, it would be reaped with its job.
func TestIsStaleImage_SwitchedToItsJobsImage(t *testing.T) {
	pool := newPool("p", "ghcr.io/tuist/tuist-runner@sha256:new", 1)
	pod := newRunnerPod("p-runner-x", "ghcr.io/acme/ci@sha256:job", corev1.PodPending, "p")
	pod.Annotations = map[string]string{podtemplate.SwitchedImageAnnotation: "ghcr.io/acme/ci@sha256:job"}
	if isStaleImage(pod, pool) {
		t.Fatal("a Pod switched to its job's image must not be stale")
	}
}

func TestIsStaleImage_EmptyContainers(t *testing.T) {
	// Defensive: a Pod that somehow has no containers shouldn't be
	// classified as stale (it isn't a runner Pod we'd want to delete).
	pool := newPool("p", "ghcr.io/tuist/tuist-runner@sha256:new", 1)
	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Name: "p-runner-x", Namespace: "tuist-runners"},
		Spec:       corev1.PodSpec{Containers: nil},
	}
	if isStaleImage(pod, pool) {
		t.Fatalf("expected isStaleImage to be false for empty-containers pod")
	}
}

func TestIsStaleRuntimeClassRevision(t *testing.T) {
	pool := newLinuxKataPool("pool", 1, 1)
	pool.Annotations = map[string]string{
		podtemplate.RuntimeClassRevisionAnnotation: "current",
	}
	current := warmLinuxRunnerPod("current", "image", pool.Name, "current")
	stale := warmLinuxRunnerPod("stale", "image", pool.Name, "old")
	missing := warmLinuxRunnerPod("missing", "image", pool.Name, "")

	if isStaleRuntimeClassRevision(current, pool) {
		t.Fatal("current RuntimeClass revision was classified as stale")
	}
	if !isStaleRuntimeClassRevision(stale, pool) {
		t.Fatal("old RuntimeClass revision was not classified as stale")
	}
	if !isStaleRuntimeClassRevision(missing, pool) {
		t.Fatal("missing RuntimeClass revision was not classified as stale")
	}
	delete(pool.Annotations, podtemplate.RuntimeClassRevisionAnnotation)
	if isStaleRuntimeClassRevision(stale, pool) {
		t.Fatal("revision was classified as stale when the pool has no desired revision")
	}
}

func TestIsStaleExclusiveCPUs(t *testing.T) {
	pool := newLinuxKataPool("pool", 1, 1)
	shared := warmLinuxRunnerPod("shared", "image", pool.Name, "")
	exclusive := warmLinuxRunnerPod("exclusive", "image", pool.Name, "")
	exclusive.Spec.Resources = &corev1.ResourceRequirements{Requests: corev1.ResourceList{corev1.ResourceCPU: resource.MustParse("4")}}

	if isStaleExclusiveCPUs(shared, pool) || !isStaleExclusiveCPUs(exclusive, pool) {
		t.Fatal("with exclusive CPUs off, only the Pod-level Pod should be stale")
	}
	pool.Spec.ExclusiveCPUs = true
	if !isStaleExclusiveCPUs(shared, pool) || isStaleExclusiveCPUs(exclusive, pool) {
		t.Fatal("with exclusive CPUs on, only the container-level Pod should be stale")
	}

	exclusive.Annotations = map[string]string{podtemplate.KataKernelParamsAnnotation: "psi=1"}
	if isStaleExclusiveCPUs(exclusive, pool) {
		t.Fatal("a Pod built with the pool's kernel params should not be stale")
	}
	pool.Spec.GuestVCPUs = 2
	if !isStaleExclusiveCPUs(exclusive, pool) {
		t.Fatal("a Pod built before guestVCPUs was set should be stale")
	}
	exclusive.Annotations[podtemplate.KataKernelParamsAnnotation] = podtemplate.KataKernelParams(pool)
	if isStaleExclusiveCPUs(exclusive, pool) {
		t.Fatal("a Pod built with guestVCPUs should not be stale")
	}
}

func TestIsStaleAgentImage(t *testing.T) {
	pool := newLinuxKataPool("pool", 1, 1)
	pod := warmLinuxRunnerPod("pod", "image", pool.Name, "")
	if isStaleAgentImage(pod, pool) {
		t.Fatal("a Pod without an agent is current for a pool without one")
	}
	pool.Spec.AgentImage = "agent@sha256:a"
	if !isStaleAgentImage(pod, pool) {
		t.Fatal("a Pod built before the pool gained an agent image should be stale")
	}
	pod.Annotations = map[string]string{podtemplate.AgentImageAnnotation: "agent@sha256:a"}
	if isStaleAgentImage(pod, pool) {
		t.Fatal("a Pod built with the pool's agent image should not be stale")
	}
	pool.Spec.AgentImage = "agent@sha256:b"
	if !isStaleAgentImage(pod, pool) || !isStaleRunner(pod, pool) {
		t.Fatal("a Pod built with an older agent image should be stale")
	}
	pool.Spec.AgentImage = ""
	if !isStaleAgentImage(pod, pool) {
		t.Fatal("a Pod with an agent should be stale once the pool drops it")
	}
}

func TestPodPhaseReplicaCounts(t *testing.T) {
	pending := newRunnerPod("p-pending", "img", corev1.PodPending, "p")
	running := newRunnerPod("p-running", "img", corev1.PodRunning, "p")
	unknown := newRunnerPod("p-unknown", "img", corev1.PodUnknown, "p")

	counts := podPhaseReplicaCounts{}
	counts.add(pending)
	counts.add(running)
	counts.add(unknown)

	if counts.pending != 1 || counts.running != 1 || counts.unknown != 1 {
		t.Fatalf("counts after add = %+v, want pending=1 running=1 unknown=1", counts)
	}

	counts.remove(pending)
	counts.remove(pending)
	counts.remove(running)

	if counts.pending != 0 || counts.running != 0 || counts.unknown != 1 {
		t.Fatalf("counts after remove = %+v, want pending=0 running=0 unknown=1", counts)
	}
}

func TestIsIdle(t *testing.T) {
	withPoller := func(name string, state corev1.ContainerState) *corev1.Pod {
		p := newRunnerPod(name, "img", corev1.PodPending, "p")
		p.Status.InitContainerStatuses = []corev1.ContainerStatus{
			{Name: "dind", State: corev1.ContainerState{Running: &corev1.ContainerStateRunning{}}},
			{Name: "poller", State: state},
		}
		return p
	}
	owner := newRunnerPod("p-owner", "img", corev1.PodPending, "p")
	owner.Labels["tuist.dev/runner-pool-owner"] = "acme"
	committed := newRunnerPod("p-committed", "img", corev1.PodRunning, "p")
	committed.Labels["tuist.dev/runner-account"] = "7"

	cases := []struct {
		name string
		pod  *corev1.Pod
		want bool
	}{
		{"warm, no label, no init status", newRunnerPod("p-warm", "img", corev1.PodPending, "p"), true},
		{"owner label set", owner, false},
		{"account label set, owner label never landed", committed, false},
		// The poller exits the moment it stages a claim, so a
		// terminated poller means "claimed" even without the
		// best-effort owner label.
		{"poller terminated, no label", withPoller("p-claimed", corev1.ContainerState{Terminated: &corev1.ContainerStateTerminated{ExitCode: 0}}), false},
		{"poller still running, no label", withPoller("p-polling", corev1.ContainerState{Running: &corev1.ContainerStateRunning{}}), true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := isIdle(tc.pod); got != tc.want {
				t.Fatalf("isIdle = %v, want %v", got, tc.want)
			}
		})
	}
}

func TestRunnerTerminated(t *testing.T) {
	withRunner := func(state corev1.ContainerState) *corev1.Pod {
		p := newRunnerPod("p", "img", corev1.PodFailed, "p")
		p.Status.ContainerStatuses = []corev1.ContainerStatus{
			{Name: "dind", State: corev1.ContainerState{Terminated: &corev1.ContainerStateTerminated{ExitCode: 0}}},
			{Name: "runner", State: state},
		}
		return p
	}

	t.Run("guest-OOM fingerprint (137/Error) is captured", func(t *testing.T) {
		got := runnerTerminated(withRunner(corev1.ContainerState{
			Terminated: &corev1.ContainerStateTerminated{ExitCode: 137, Signal: 9, Reason: "Error"},
		}))
		if got == nil || got.ExitCode != 137 || got.Reason != "Error" {
			t.Fatalf("runnerTerminated = %+v, want exitCode=137 reason=Error", got)
		}
	})

	t.Run("falls back to LastTerminationState", func(t *testing.T) {
		p := newRunnerPod("p", "img", corev1.PodRunning, "p")
		p.Status.ContainerStatuses = []corev1.ContainerStatus{
			{Name: "runner", LastTerminationState: corev1.ContainerState{
				Terminated: &corev1.ContainerStateTerminated{ExitCode: 1},
			}},
		}
		if got := runnerTerminated(p); got == nil || got.ExitCode != 1 {
			t.Fatalf("runnerTerminated = %+v, want exitCode=1 from LastTerminationState", got)
		}
	})

	t.Run("no runner container returns nil", func(t *testing.T) {
		p := newRunnerPod("p", "img", corev1.PodRunning, "p")
		p.Status.ContainerStatuses = []corev1.ContainerStatus{
			{Name: "dind", State: corev1.ContainerState{Running: &corev1.ContainerStateRunning{}}},
		}
		if got := runnerTerminated(p); got != nil {
			t.Fatalf("runnerTerminated = %+v, want nil", got)
		}
	})

	t.Run("running runner returns nil", func(t *testing.T) {
		if got := runnerTerminated(withRunner(corev1.ContainerState{Running: &corev1.ContainerStateRunning{}})); got != nil {
			t.Fatalf("runnerTerminated = %+v, want nil", got)
		}
	})
}

// TestReconcile_DeletesStalePendingPodAndCreatesReplacement is the
// behaviour that fixes the operator-side dance we hit while rolling
// out runner-image bumps: when the chart rewrites the digest pin,
// stale Pending Pods previously had to be deleted by hand or they
// sat forever on the old image. The controller now drops them on
// the next reconcile, and the gap-fill creates a current-image Pod.
func TestReconcile_DeletesStalePendingPodAndCreatesReplacement(t *testing.T) {
	scheme := mustScheme(t)
	pool := newPool("p", "ghcr.io/tuist/tuist-runner@sha256:new", 1)
	stalePod := newRunnerPod("p-runner-stale", "ghcr.io/tuist/tuist-runner@sha256:old", corev1.PodPending, "p")
	// Pod + SA are created as siblings by `createRunner`; if the
	// recycle path forgot to delete the SA, every image roll would
	// leak runner SAs into the namespace and tart-kubelet's
	// projected-token cache would keep re-validating SAs whose
	// Pods are already gone. Seed the sibling SA so the test
	// catches that regression.
	staleSA := &corev1.ServiceAccount{
		ObjectMeta: metav1.ObjectMeta{
			Name:      "p-runner-stale",
			Namespace: "tuist-runners",
		},
	}

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, stalePod, staleSA).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch"}
	_, err := r.Reconcile(context.Background(), ctrl.Request{
		NamespacedName: nn(pool.Namespace, pool.Name),
	})
	if err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	// Stale Pending Pod should be deleted.
	pods := &corev1.PodList{}
	if err := c.List(context.Background(), pods); err != nil {
		t.Fatalf("list pods: %v", err)
	}
	for _, p := range pods.Items {
		if p.Name == "p-runner-stale" {
			t.Fatalf("expected stale pending pod to be deleted, still present")
		}
	}

	// Exactly one replacement Pod should be created, on the current image.
	if len(pods.Items) != 1 {
		t.Fatalf("expected 1 replacement pod, got %d: %+v", len(pods.Items), podNames(pods.Items))
	}
	if got := pods.Items[0].Spec.Containers[0].Image; got != pool.Spec.Image {
		t.Fatalf("replacement pod image = %q, want %q", got, pool.Spec.Image)
	}

	// Sibling SA must be deleted alongside the Pod; the replacement
	// flow recreates a fresh SA with the same name as the new Pod.
	sa := &corev1.ServiceAccount{}
	err = c.Get(context.Background(), nn("tuist-runners", "p-runner-stale"), sa)
	if err == nil {
		t.Fatalf("expected stale SA p-runner-stale to be deleted, still present")
	}
}

// TestReconcile_ThrottlesStalePendingReapToRollCap guards the roll
// concurrency cap on the stale-Pending reap path. Before, every stale
// Pending Pod was reaped in a single reconcile, so a digest roll made
// the whole fleet `tart pull` the new image at once. Now the reap shares
// the roll budget: with 5 replicas and a 40% cap (floor = 2), only 2
// stale Pods retire per reconcile and the rest keep serving the old
// image until the budget frees.
func TestReconcile_ThrottlesStalePendingReapToRollCap(t *testing.T) {
	scheme := mustScheme(t)
	const (
		oldImage = "ghcr.io/tuist/tuist-runner@sha256:old"
		newImage = "ghcr.io/tuist/tuist-runner@sha256:new"
	)
	pool := newPool("p", newImage, 5)
	pool.Spec.Rollout = &tuistv1.RunnerPoolRollout{MaxConcurrentPercent: 40}
	p0 := newRunnerPod("p-runner-s0", oldImage, corev1.PodPending, "p")
	p1 := newRunnerPod("p-runner-s1", oldImage, corev1.PodPending, "p")
	p2 := newRunnerPod("p-runner-s2", oldImage, corev1.PodPending, "p")
	p3 := newRunnerPod("p-runner-s3", oldImage, corev1.PodPending, "p")
	p4 := newRunnerPod("p-runner-s4", oldImage, corev1.PodPending, "p")

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, p0, p1, p2, p3, p4).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch"}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	pods := &corev1.PodList{}
	if err := c.List(context.Background(), pods); err != nil {
		t.Fatalf("list pods: %v", err)
	}
	oldCount, newCount := 0, 0
	for i := range pods.Items {
		if pods.Items[i].Spec.Containers[0].Image == oldImage {
			oldCount++
		} else {
			newCount++
		}
	}
	// cap = floor(40% * 5) = 2: exactly 2 stale Pods retired + replaced
	// this tick; the other 3 keep serving the old image.
	if oldCount != 3 {
		t.Fatalf("expected 3 stale pods remaining (cap=2 reaped), got %d", oldCount)
	}
	if newCount != 2 {
		t.Fatalf("expected 2 current-image replacements, got %d", newCount)
	}
	if len(pods.Items) != 5 {
		t.Fatalf("expected pool to stay at 5 pods, got %d", len(pods.Items))
	}
}

// TestReconcile_LeavesStalePendingClaimedPodAlone covers the
// isIdle guard on the stale-Pending reap. With the Linux
// token-isolation Pod shape the poller runs as an init container, so
// a Pod that has just claimed a job is briefly Pending (poller init
// exiting, runner main starting). The server stamps
// `runner-pool-owner` at claim time; the reap must skip such Pods or
// an image roll racing a claim would kill the job mid-flight.
func TestReconcile_LeavesStalePendingClaimedPodAlone(t *testing.T) {
	scheme := mustScheme(t)
	pool := newPool("p", "ghcr.io/tuist/tuist-runner@sha256:new", 1)
	claimed := newRunnerPod("p-runner-claimed", "ghcr.io/tuist/tuist-runner@sha256:old", corev1.PodPending, "p")
	claimed.Labels["tuist.dev/runner-pool-owner"] = "acme"

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, claimed).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch"}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{
		NamespacedName: nn(pool.Namespace, pool.Name),
	}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	pods := &corev1.PodList{}
	if err := c.List(context.Background(), pods); err != nil {
		t.Fatalf("list pods: %v", err)
	}
	var survived bool
	for _, p := range pods.Items {
		if p.Name == "p-runner-claimed" {
			survived = true
		}
	}
	if !survived {
		t.Fatalf("claimed stale pending pod was reaped; the isIdle guard should protect a just-claimed Pod")
	}
	// alive=1 (the claimed pod counts), gap=0 — no replacement.
	if len(pods.Items) != 1 {
		t.Fatalf("expected no replacement while claimed pod is alive, got %d: %+v", len(pods.Items), podNames(pods.Items))
	}
}

// TestReconcile_LeavesStalePendingPollerExitedPodAlone covers the
// label-independent half of the stale-Pending guard. The server's
// owner-label stamp is best-effort (it degrades to "running without
// the label" if the apiserver patch keeps failing), so a genuinely
// claimed Pod can be Pending with no owner label while the poller
// exits and the runner starts. The terminated poller is the reliable
// "claimed" signal, and the reap must honor it.
func TestReconcile_LeavesStalePendingPollerExitedPodAlone(t *testing.T) {
	scheme := mustScheme(t)
	pool := newPool("p", "ghcr.io/tuist/tuist-runner@sha256:new", 1)
	claiming := newRunnerPod("p-runner-claiming", "ghcr.io/tuist/tuist-runner@sha256:old", corev1.PodPending, "p")
	// No owner label (stamp failed), but the poller has staged the JIT
	// and exited.
	claiming.Status.InitContainerStatuses = []corev1.ContainerStatus{
		{Name: "poller", State: corev1.ContainerState{Terminated: &corev1.ContainerStateTerminated{ExitCode: 0}}},
	}

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, claiming).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch"}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{
		NamespacedName: nn(pool.Namespace, pool.Name),
	}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	pods := &corev1.PodList{}
	if err := c.List(context.Background(), pods); err != nil {
		t.Fatalf("list pods: %v", err)
	}
	var survived bool
	for _, p := range pods.Items {
		if p.Name == "p-runner-claiming" {
			survived = true
		}
	}
	if !survived {
		t.Fatalf("stale Pending pod with an exited poller was reaped; the poller-terminated signal should protect a just-claimed Pod even without the owner label")
	}
	if len(pods.Items) != 1 {
		t.Fatalf("expected no replacement while the claiming pod is alive, got %d: %+v", len(pods.Items), podNames(pods.Items))
	}
}

// TestReconcile_LeavesStaleRunningPodAlone documents the deliberate
// asymmetry between Pending and Running stale Pods. A Running stale
// Pod may be mid-customer-job; deleting it would kill the workload
// and is more disruptive than waiting for the single-shot lifecycle
// to turn it over to Succeeded, where the existing reap path
// replaces it with a current-image Pod.
func TestReconcile_LeavesStaleRunningPodAlone(t *testing.T) {
	scheme := mustScheme(t)
	pool := newPool("p", "ghcr.io/tuist/tuist-runner@sha256:new", 1)
	stalePod := newRunnerPod("p-runner-running", "ghcr.io/tuist/tuist-runner@sha256:old", corev1.PodRunning, "p")

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, stalePod).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch"}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{
		NamespacedName: nn(pool.Namespace, pool.Name),
	}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	pods := &corev1.PodList{}
	if err := c.List(context.Background(), pods); err != nil {
		t.Fatalf("list pods: %v", err)
	}
	found := false
	for _, p := range pods.Items {
		if p.Name == "p-runner-running" {
			found = true
			break
		}
	}
	if !found {
		t.Fatalf("expected running stale pod to survive reconcile")
	}
	// Replicas=1, alive=1 (the running stale pod), gap=0 — no replacement created.
	if len(pods.Items) != 1 {
		t.Fatalf("expected no replacement while running stale pod is alive, got %d", len(pods.Items))
	}
}

// An image roll lands while a macOS Pod is still pulling the old image for
// a queued job. Reaping it makes that job wait for a replacement to pull the
// new image from scratch; letting it finish runs the job on the old image.
func TestReconcile_LeavesStaleMacOSPodCreatingItsVMAlone(t *testing.T) {
	scheme := mustScheme(t)
	now := time.Date(2026, 10, 21, 10, 17, 56, 0, time.UTC)
	pool := newPool("p", "ghcr.io/tuist/tuist-runner@sha256:new", 1)
	pulling := newRunnerPod("p-runner-pulling", "ghcr.io/tuist/tuist-runner@sha256:old", corev1.PodPending, "p")
	pulling.Spec.NodeName = "mini-0"
	pulling.Spec.NodeSelector = map[string]string{"kubernetes.io/os": "darwin"}
	pulling.Status.Conditions = []corev1.PodCondition{{
		Type:               corev1.PodScheduled,
		Status:             corev1.ConditionTrue,
		LastTransitionTime: metav1.NewTime(now.Add(-6 * time.Minute)),
	}}

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, pulling).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch", Now: func() time.Time { return now }}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	pods := &corev1.PodList{}
	if err := c.List(context.Background(), pods); err != nil {
		t.Fatalf("list pods: %v", err)
	}
	if len(pods.Items) != 1 || pods.Items[0].Name != "p-runner-pulling" {
		t.Fatalf("expected the provisioning stale pod to survive with no replacement, got %v", podNames(pods.Items))
	}
}

// A stale macOS Pod whose VM just started gets its first dispatch poll
// before the roll drains it, so it can claim the job it was created for.
// One that has been warm for longer is drained as before.
func TestReconcile_DrainsStaleMacOSPodOnlyAfterItsFirstPoll(t *testing.T) {
	scheme := mustScheme(t)
	now := time.Date(2026, 10, 21, 10, 17, 56, 0, time.UTC)
	pool := newPool("p", "ghcr.io/tuist/tuist-runner@sha256:new", 2)
	booted := func(name string, vmStartedAt time.Time) *corev1.Pod {
		pod := newRunnerPod(name, "ghcr.io/tuist/tuist-runner@sha256:old", corev1.PodRunning, "p")
		pod.Spec.NodeName = "mini-0"
		pod.Spec.NodeSelector = map[string]string{"kubernetes.io/os": "darwin"}
		startedAt := metav1.NewTime(vmStartedAt)
		pod.Status.StartTime = &startedAt
		return pod
	}
	fresh := booted("p-runner-fresh", now.Add(-time.Minute))
	warm := booted("p-runner-warm", now.Add(-time.Hour))

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, fresh, warm).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch", Now: func() time.Time { return now }}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	for name, wantDrained := range map[string]bool{"p-runner-fresh": false, "p-runner-warm": true} {
		pod := &corev1.Pod{}
		if err := c.Get(context.Background(), nn("tuist-runners", name), pod); err != nil {
			t.Fatalf("get %s: %v", name, err)
		}
		if drained := pod.Labels[drainEligibleLabel] == "true"; drained != wantDrained {
			t.Errorf("%s drain-eligible = %v, want %v", name, drained, wantDrained)
		}
	}
}

// A warm sandbox VM never polls dispatch, so a drain-eligible label never
// retires it: on 2026-12-15 the default image's warm pools kept a stale VM
// for about six hours after a roll and creates booted cold. The roll reaps
// it and creates a current one, even when an earlier controller labelled it.
func TestReconcile_ReplacesStaleWarmSandboxPod(t *testing.T) {
	scheme := mustScheme(t)
	now := time.Date(2026, 12, 15, 9, 10, 0, 0, time.UTC)
	pool := newPool("p", "ghcr.io/tuist/tuist-runner@sha256:new", 1)
	pool.Spec.OS = "darwin"
	t.Cleanup(func() { metrics.ClearRunnerPool(pool.Name) })
	pool.Labels = map[string]string{podtemplate.MacosSandboxWarmLabel: "true"}
	stale := newRunnerPod("p-runner-stale", "ghcr.io/tuist/tuist-runner@sha256:old", corev1.PodRunning, "p")
	stale.Labels[drainEligibleLabel] = "true"
	stale.Spec.NodeName = "mini-0"
	stale.Spec.NodeSelector = map[string]string{"kubernetes.io/os": "darwin"}
	startedAt := metav1.NewTime(now.Add(-4 * time.Hour))
	stale.Status.StartTime = &startedAt

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, stale).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch", Now: func() time.Time { return now }}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	pods := &corev1.PodList{}
	if err := c.List(context.Background(), pods); err != nil {
		t.Fatalf("list pods: %v", err)
	}
	if len(pods.Items) != 1 || pods.Items[0].Name == "p-runner-stale" || pods.Items[0].Spec.Containers[0].Image != pool.Spec.Image {
		t.Fatalf("expected the stale warm pod replaced by one on the pool's image, got %v", podNames(pods.Items))
	}
}

// TestReconcile_NoDeletionWhenImageMatches is the regression test
// for the obvious worry: the new stale-image branch should be a
// no-op when the Pod's image already matches the pool's image.
func TestReconcile_NoDeletionWhenImageMatches(t *testing.T) {
	scheme := mustScheme(t)
	image := "ghcr.io/tuist/tuist-runner@sha256:current"
	pool := newPool("p", image, 1)
	pendingPod := newRunnerPod("p-runner-current", image, corev1.PodPending, "p")

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, pendingPod).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch"}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{
		NamespacedName: nn(pool.Namespace, pool.Name),
	}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	pods := &corev1.PodList{}
	if err := c.List(context.Background(), pods); err != nil {
		t.Fatalf("list pods: %v", err)
	}
	if len(pods.Items) != 1 || pods.Items[0].Name != "p-runner-current" {
		t.Fatalf("expected current-image pod to survive reconcile untouched, got %v", podNames(pods.Items))
	}
}

func TestReconcile_RollsStaleRuntimeClassRevisionAtConfiguredCap(t *testing.T) {
	scheme := mustScheme(t)
	pool := newLinuxKataPool("p", 2, 4)
	pool.Spec.Rollout = &tuistv1.RunnerPoolRollout{MaxConcurrentPercent: 50}
	pool.Annotations = map[string]string{
		podtemplate.RuntimeClassRevisionAnnotation: "current",
	}
	node := readyLinuxRunnerNode("runner-node", pool.Spec.FleetSelector)
	old0 := warmLinuxRunnerPod("p-runner-old-0", pool.Spec.Image, pool.Name, "old")
	old1 := warmLinuxRunnerPod("p-runner-old-1", pool.Spec.Image, pool.Name, "old")

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, node, old0, old1).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()
	r := &RunnerPoolReconciler{
		Client:              c,
		Scheme:              scheme,
		DispatchURL:         "http://dispatch",
		DispatchInternalURL: "http://dispatch-internal",
	}
	request := ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}

	if _, err := r.Reconcile(context.Background(), request); err != nil {
		t.Fatalf("first reconcile: %v", err)
	}

	pods := &corev1.PodList{}
	if err := c.List(context.Background(), pods); err != nil {
		t.Fatalf("list pods after first reconcile: %v", err)
	}
	oldNames := map[string]bool{old0.Name: true, old1.Name: true}
	oldRemaining := 0
	var replacement *corev1.Pod
	for i := range pods.Items {
		pod := &pods.Items[i]
		if oldNames[pod.Name] {
			oldRemaining++
		} else {
			replacement = pod
		}
	}
	if oldRemaining != 1 || replacement == nil || len(pods.Items) != 2 {
		t.Fatalf("first reconcile left %d old Pods and replacement %v; want one of each", oldRemaining, replacement != nil)
	}
	if got := replacement.Annotations[podtemplate.RuntimeClassRevisionAnnotation]; got != "current" {
		t.Fatalf("replacement RuntimeClass revision = %q, want current", got)
	}
	if err := c.Get(context.Background(), client.ObjectKeyFromObject(replacement), replacement); err != nil {
		t.Fatalf("get replacement before status update: %v", err)
	}
	replacement.Status = corev1.PodStatus{
		Phase: corev1.PodPending,
		InitContainerStatuses: []corev1.ContainerStatus{{
			Name:  "poller",
			State: corev1.ContainerState{Running: &corev1.ContainerStateRunning{}},
		}},
	}
	if err := c.Status().Update(context.Background(), replacement); err != nil {
		t.Fatalf("mark replacement warm: %v", err)
	}

	if _, err := r.Reconcile(context.Background(), request); err != nil {
		t.Fatalf("second reconcile: %v", err)
	}

	pods = &corev1.PodList{}
	if err := c.List(context.Background(), pods); err != nil {
		t.Fatalf("list pods after second reconcile: %v", err)
	}
	for i := range pods.Items {
		if oldNames[pods.Items[i].Name] {
			t.Fatalf("old-revision Pod %q survived after the warm replacement freed the roll slot", pods.Items[i].Name)
		}
	}
	if len(pods.Items) != 2 {
		t.Fatalf("expected pool to remain at 2 Pods, got %d", len(pods.Items))
	}
}

// Turning exclusiveCPUs on changes the Pod template without touching the
// image or the RuntimeClass revision. The roll must still replace idle
// warm Pods, or the pool keeps container-level Pods forever.
func TestReconcile_RollsIdlePodsWhenExclusiveCPUsTurnsOn(t *testing.T) {
	scheme := mustScheme(t)
	pool := newLinuxKataPool("p", 1, 4)
	pool.Spec.PodCPUMilli = 2000
	pool.Spec.PodMemoryMB = 8192
	pool.Spec.ExclusiveCPUs = true
	node := readyLinuxRunnerNode("runner-node", pool.Spec.FleetSelector)
	node.Labels[podtemplate.PodLevelResourceManagersNodeLabel] = "true"
	old := warmLinuxRunnerPod("p-runner-old", pool.Spec.Image, pool.Name, "")

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, node, old).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()
	r := &RunnerPoolReconciler{
		Client:              c,
		Scheme:              scheme,
		DispatchURL:         "http://dispatch",
		DispatchInternalURL: "http://dispatch-internal",
	}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	pods := &corev1.PodList{}
	if err := c.List(context.Background(), pods); err != nil {
		t.Fatalf("list pods: %v", err)
	}
	if len(pods.Items) != 1 || pods.Items[0].Name == old.Name {
		t.Fatalf("pods = %v, want only a replacement for %s", podNames(pods.Items), old.Name)
	}
	if pods.Items[0].Spec.Resources == nil {
		t.Fatal("replacement has no Pod-level budget")
	}
}

func TestReconcile_LeavesClaimedAndRunningPodsWithStaleRuntimeClassRevisionAlone(t *testing.T) {
	scheme := mustScheme(t)
	pool := newLinuxKataPool("p", 2, 4)
	pool.Annotations = map[string]string{
		podtemplate.RuntimeClassRevisionAnnotation: "current",
	}
	node := readyLinuxRunnerNode("runner-node", pool.Spec.FleetSelector)
	claimed := warmLinuxRunnerPod("p-runner-claimed", pool.Spec.Image, pool.Name, "old")
	claimed.Labels["tuist.dev/runner-pool-owner"] = "account"
	running := newRunnerPod("p-runner-running", pool.Spec.Image, corev1.PodRunning, pool.Name)
	running.Annotations = map[string]string{
		podtemplate.RuntimeClassRevisionAnnotation: "old",
	}

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, node, claimed, running).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()
	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch"}

	if _, err := r.Reconcile(context.Background(), ctrl.Request{
		NamespacedName: nn(pool.Namespace, pool.Name),
	}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	if err := c.Get(context.Background(), client.ObjectKeyFromObject(claimed), &corev1.Pod{}); err != nil {
		t.Fatalf("claimed Pod with a stale RuntimeClass revision was interrupted: %v", err)
	}
	if err := c.Get(context.Background(), client.ObjectKeyFromObject(running), &corev1.Pod{}); err != nil {
		t.Fatalf("Running Pod with a stale RuntimeClass revision was interrupted: %v", err)
	}
}

func TestReconcile_CurrentTemplateUnavailableCapacityPausesRuntimeClassRoll(t *testing.T) {
	scheme := mustScheme(t)
	pool := newLinuxKataPool("p", 2, 4)
	pool.Spec.Rollout = &tuistv1.RunnerPoolRollout{MaxConcurrentPercent: 50}
	pool.Annotations = map[string]string{
		podtemplate.RuntimeClassRevisionAnnotation: "current",
	}
	node := readyLinuxRunnerNode("runner-node", pool.Spec.FleetSelector)
	stale := warmLinuxRunnerPod("p-runner-stale", pool.Spec.Image, pool.Name, "old")
	scalingUp := newRunnerPod("p-runner-scaling", pool.Spec.Image, corev1.PodPending, pool.Name)
	scalingUp.Annotations = map[string]string{
		podtemplate.RuntimeClassRevisionAnnotation: "current",
	}

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, node, stale, scalingUp).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()
	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch"}

	if _, err := r.Reconcile(context.Background(), ctrl.Request{
		NamespacedName: nn(pool.Namespace, pool.Name),
	}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	if err := c.Get(context.Background(), client.ObjectKeyFromObject(stale), &corev1.Pod{}); err != nil {
		t.Fatalf("stale warm Pod was reaped while current-template capacity was already unavailable: %v", err)
	}
}

// TestReconcile_StampsImageRolledAtOnFirstReconcile establishes
// the baseline the server-side drain endpoint reads. Without this
// stamp, the server can't compute a per-Pod drain slot — every
// stale Pod would either drain immediately (thundering herd) or
// never (depending on the fallback). The first reconcile of a
// fresh pool must set both `ObservedImage` and `ImageRolledAt`.
func TestReconcile_StampsImageRolledAtOnFirstReconcile(t *testing.T) {
	scheme := mustScheme(t)
	pool := newPool("p", "ghcr.io/tuist/tuist-runner@sha256:initial", 0)

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch"}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{
		NamespacedName: nn(pool.Namespace, pool.Name),
	}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	updated := &tuistv1.RunnerPool{}
	if err := c.Get(context.Background(), nn(pool.Namespace, pool.Name), updated); err != nil {
		t.Fatalf("get pool: %v", err)
	}
	if updated.Status.ObservedImage != pool.Spec.Image {
		t.Fatalf("ObservedImage = %q, want %q", updated.Status.ObservedImage, pool.Spec.Image)
	}
	if updated.Status.ImageRolledAt.IsZero() {
		t.Fatalf("ImageRolledAt is zero, expected stamp on first reconcile")
	}
	if updated.Status.PreviousImage != "" {
		t.Fatalf("PreviousImage = %q, want empty for a pool that has run one image", updated.Status.PreviousImage)
	}
}

// TestReconcile_BumpsImageRolledAtOnSpecImageChange covers the
// digest-pin bump path. When `spec.image` flips to a new value,
// the controller must overwrite `ObservedImage` and reset
// `ImageRolledAt` to the moment of observation — that timestamp is
// the t=0 the server uses to compute per-Pod drain slots, so a
// stale ImageRolledAt would cause Pods to drain at the wrong
// moment relative to the actual roll.
func TestReconcile_BumpsImageRolledAtOnSpecImageChange(t *testing.T) {
	scheme := mustScheme(t)
	oldImage := "ghcr.io/tuist/tuist-runner@sha256:old"
	newImage := "ghcr.io/tuist/tuist-runner@sha256:new"

	previousRoll := metav1.NewTime(metav1.Now().Add(-time.Hour))
	pool := newPool("p", newImage, 0)
	pool.Status.ObservedImage = oldImage
	pool.Status.ImageRolledAt = previousRoll

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch"}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{
		NamespacedName: nn(pool.Namespace, pool.Name),
	}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	updated := &tuistv1.RunnerPool{}
	if err := c.Get(context.Background(), nn(pool.Namespace, pool.Name), updated); err != nil {
		t.Fatalf("get pool: %v", err)
	}
	if updated.Status.ObservedImage != newImage {
		t.Fatalf("ObservedImage = %q, want %q", updated.Status.ObservedImage, newImage)
	}
	if !updated.Status.ImageRolledAt.After(previousRoll.Time) {
		t.Fatalf("ImageRolledAt = %v, expected to be after previous %v", updated.Status.ImageRolledAt, previousRoll)
	}
	if updated.Status.PreviousImage != oldImage {
		t.Fatalf("PreviousImage = %q, want %q so hosts holding it follow the release", updated.Status.PreviousImage, oldImage)
	}
}

// TestReconcile_LeavesImageRolledAtAloneWhenImageUnchanged is the
// regression test: a steady-state reconcile (no image change) must
// not bump the timestamp, or the staggered drain schedule would
// keep resetting and stale Pods would never become slot-eligible.
func TestReconcile_LeavesImageRolledAtAloneWhenImageUnchanged(t *testing.T) {
	scheme := mustScheme(t)
	image := "ghcr.io/tuist/tuist-runner@sha256:steady"
	// JSON round-trip truncates to second precision; mint the
	// fixture at second precision so the equality assert is stable.
	priorRoll := metav1.NewTime(metav1.Now().Add(-10 * time.Minute).Truncate(time.Second))

	pool := newPool("p", image, 0)
	pool.Status.ObservedImage = image
	pool.Status.ImageRolledAt = priorRoll

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch"}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{
		NamespacedName: nn(pool.Namespace, pool.Name),
	}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	updated := &tuistv1.RunnerPool{}
	if err := c.Get(context.Background(), nn(pool.Namespace, pool.Name), updated); err != nil {
		t.Fatalf("get pool: %v", err)
	}
	if !updated.Status.ImageRolledAt.Equal(&priorRoll) {
		t.Fatalf("ImageRolledAt = %v, expected unchanged %v", updated.Status.ImageRolledAt, priorRoll)
	}
}

// TestReconcile_DrainsPoolOnDeleteWithoutKillingRunningPod is the
// regression test for the cascade-GC kill: a helm upgrade that drops
// or renames a RunnerPool deletes the CR, and because Pods carry an
// owner reference to it, Kubernetes GC would otherwise cascade-delete
// every Pod the pool owns — including runners mid-job. The drain
// finalizer must hold the CR Terminating while a mid-job Pod is still
// running, reap only the idle Pods, and release the CR once the last
// in-flight runner has exited.
func TestReconcile_DrainsPoolOnDeleteWithoutKillingRunningPod(t *testing.T) {
	scheme := mustScheme(t)
	image := "ghcr.io/tuist/tuist-runner@sha256:current"
	pool := newPool("p", image, 2)

	// Idle pod: warm-polling, no owner label — safe to reap on drain.
	idle := newRunnerPod("p-runner-idle", image, corev1.PodRunning, "p")
	idleSA := &corev1.ServiceAccount{ObjectMeta: metav1.ObjectMeta{Name: "p-runner-idle", Namespace: "tuist-runners"}}
	// Mid-job pod: the server stamped the owner label at claim time —
	// must survive the drain.
	busy := newRunnerPod("p-runner-busy", image, corev1.PodRunning, "p")
	busy.Labels["tuist.dev/runner-pool-owner"] = "acme"
	busySA := &corev1.ServiceAccount{ObjectMeta: metav1.ObjectMeta{Name: "p-runner-busy", Namespace: "tuist-runners"}}

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, idle, idleSA, busy, busySA).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch"}
	ctx := context.Background()

	// First reconcile installs the drain finalizer.
	if _, err := r.Reconcile(ctx, ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}
	got := &tuistv1.RunnerPool{}
	if err := c.Get(ctx, nn(pool.Namespace, pool.Name), got); err != nil {
		t.Fatalf("get pool: %v", err)
	}
	if !controllerutil.ContainsFinalizer(got, runnerPoolFinalizer) {
		t.Fatalf("expected drain finalizer to be installed")
	}

	// helm-style delete: the finalizer holds the CR Terminating.
	if err := c.Delete(ctx, got); err != nil {
		t.Fatalf("delete pool: %v", err)
	}

	// Drain reconcile: idle pod reaped, mid-job pod survives, CR remains.
	if _, err := r.Reconcile(ctx, ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("drain reconcile: %v", err)
	}
	if err := c.Get(ctx, nn("tuist-runners", "p-runner-busy"), &corev1.Pod{}); err != nil {
		t.Fatalf("expected mid-job pod to survive drain: %v", err)
	}
	if err := c.Get(ctx, nn("tuist-runners", "p-runner-idle"), &corev1.Pod{}); err == nil {
		t.Fatalf("expected idle pod to be reaped during drain")
	}
	if err := c.Get(ctx, nn(pool.Namespace, pool.Name), got); err != nil {
		t.Fatalf("expected pool to remain Terminating while a runner is mid-job: %v", err)
	}

	// The job finishes: the single-shot pod exits and goes away. With
	// no live runner left, the next reconcile finds running == 0 and
	// releases the finalizer, so the CR (and the now-unblocked GC) can
	// finalize.
	busyLive := &corev1.Pod{}
	if err := c.Get(ctx, nn("tuist-runners", "p-runner-busy"), busyLive); err != nil {
		t.Fatalf("get busy pod: %v", err)
	}
	if err := c.Delete(ctx, busyLive); err != nil {
		t.Fatalf("remove finished busy pod: %v", err)
	}

	if _, err := r.Reconcile(ctx, ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("final drain reconcile: %v", err)
	}
	// The controller's contract is to release the finalizer once the
	// pool is drained; the apiserver then GCs the CR. Assert the
	// finalizer is gone (the CR is either deleted or no longer holds
	// it) rather than the fake client's GC behaviour.
	drained := &tuistv1.RunnerPool{}
	switch err := c.Get(ctx, nn(pool.Namespace, pool.Name), drained); {
	case apierrors.IsNotFound(err):
		// CR collected — fully drained.
	case err != nil:
		t.Fatalf("get pool after drain: %v", err)
	case controllerutil.ContainsFinalizer(drained, runnerPoolFinalizer):
		t.Fatalf("expected drain finalizer to be released after the drain completed")
	}
}

func podNames(pods []corev1.Pod) []string {
	out := make([]string, len(pods))
	for i, p := range pods {
		out[i] = p.Name
	}
	return out
}

func TestOldestPendingAgeTracksTheOldest(t *testing.T) {
	now := time.Date(2026, 7, 17, 3, 0, 0, 0, time.UTC)

	newest := newRunnerPod("p-newest", "img", corev1.PodPending, "p")
	newest.CreationTimestamp = metav1.NewTime(now.Add(-30 * time.Second))
	oldest := newRunnerPod("p-oldest", "img", corev1.PodPending, "p")
	oldest.CreationTimestamp = metav1.NewTime(now.Add(-4 * time.Hour))
	running := newRunnerPod("p-running", "img", corev1.PodRunning, "p")
	running.CreationTimestamp = metav1.NewTime(now.Add(-8 * time.Hour))

	counts := podPhaseReplicaCounts{}
	counts.add(newest)
	counts.add(oldest)
	// A Pod that booted long ago is not waiting on anything, so its age
	// must not leak into the gauge.
	counts.add(running)

	if got := counts.oldestPendingAge(now); got != 4*time.Hour {
		t.Fatalf("oldest pending age = %v, want 4h", got)
	}

	// Reaping the oldest has to reveal the next-oldest. A running max
	// would keep reporting 4h here.
	counts.remove(oldest)
	if got := counts.oldestPendingAge(now); got != 30*time.Second {
		t.Fatalf("oldest pending age after reaping the oldest = %v, want 30s", got)
	}

	counts.remove(newest)
	if got := counts.oldestPendingAge(now); got != 0 {
		t.Fatalf("oldest pending age with nothing pending = %v, want 0", got)
	}
}

func TestOldestPendingAgeEmpty(t *testing.T) {
	counts := podPhaseReplicaCounts{}
	if got := counts.oldestPendingAge(time.Now()); got != 0 {
		t.Fatalf("oldest pending age on an empty pool = %v, want 0", got)
	}
}

// oldestPendingGauge reads the published gauge out of the shared
// controller-runtime registry: the metric is unexported in its own
// package, and the registry is the same surface Prometheus scrapes.
// Returns the value for `pool` and the total number of series.
func oldestPendingGauge(t *testing.T, pool string) (float64, int) {
	t.Helper()
	families, err := ctrlmetrics.Registry.Gather()
	if err != nil {
		t.Fatalf("gather: %v", err)
	}
	var value float64
	var series int
	for _, f := range families {
		if f.GetName() != "tuist_runners_pool_oldest_pending_pod_age_seconds" {
			continue
		}
		series = len(f.GetMetric())
		for _, m := range f.GetMetric() {
			for _, l := range m.GetLabel() {
				if l.GetName() == "pool" && l.GetValue() == pool {
					value = m.GetGauge().GetValue()
				}
			}
		}
	}
	return value, series
}

// A Linux warm-standby Pod runs its dispatch poller as an init container,
// and kubelet holds a Pod in Pending for as long as any init container
// runs — so an idle Linux runner reports Pending for hours by design.
// Publishing the un-booted age for Linux would peg every idle pool at its
// warm-pool age and read as wedged. Tart pools have no such state.
func TestOldestPendingPodAgeIsDarwinOnly(t *testing.T) {
	now := time.Date(2026, 7, 17, 3, 0, 0, 0, time.UTC)

	for _, tc := range []struct {
		os         string
		pool       string
		wantAge    float64
		wantSeries int
	}{
		{os: "darwin", pool: "p-darwin", wantAge: 3600, wantSeries: 1},
		{os: "linux", pool: "p-linux", wantAge: 0, wantSeries: 0},
	} {
		t.Run(tc.os, func(t *testing.T) {
			metrics.ClearRunnerPool(tc.pool)
			t.Cleanup(func() { metrics.ClearRunnerPool(tc.pool) })

			scheme := mustScheme(t)
			pool := newPool(tc.pool, "img", 1)
			pool.Spec.OS = tc.os

			pending := newRunnerPod(tc.pool+"-runner-a", "img", corev1.PodPending, tc.pool)
			pending.CreationTimestamp = metav1.NewTime(now.Add(-time.Hour))

			c := fake.NewClientBuilder().
				WithScheme(scheme).
				WithObjects(pool, pending).
				WithStatusSubresource(&tuistv1.RunnerPool{}).
				Build()

			r := &RunnerPoolReconciler{
				Client:      c,
				Scheme:      scheme,
				DispatchURL: "http://dispatch",
				Now:         func() time.Time { return now },
			}
			if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
				t.Fatalf("reconcile: %v", err)
			}

			gotAge, gotSeries := oldestPendingGauge(t, tc.pool)
			if gotAge != tc.wantAge {
				t.Errorf("%s pool oldest pending age = %v, want %v", tc.os, gotAge, tc.wantAge)
			}
			if gotSeries != tc.wantSeries {
				t.Errorf("%s pool published %d series, want %d", tc.os, gotSeries, tc.wantSeries)
			}
		})
	}
}

// idleReplicasGauge reads the published idle gauge out of the shared
// controller-runtime registry, the same surface Prometheus scrapes.
func idleReplicasGauge(t *testing.T, pool string) float64 {
	t.Helper()
	families, err := ctrlmetrics.Registry.Gather()
	if err != nil {
		t.Fatalf("gather: %v", err)
	}
	var value float64
	for _, f := range families {
		if f.GetName() != "tuist_runners_pool_idle_replicas" {
			continue
		}
		for _, m := range f.GetMetric() {
			for _, l := range m.GetLabel() {
				if l.GetName() == "pool" && l.GetValue() == pool {
					value = m.GetGauge().GetValue()
				}
			}
		}
	}
	return value
}

// Warm capacity has to be countable on its own. phaseReplicas cannot
// substitute: a Pod running a customer job and a Pod polling for work are
// both Running, so "jobs are queued while warm Pods sit idle" — the
// dispatch-starvation signature — is inexpressible without this series.
func TestReconcilePublishesIdleReplicas(t *testing.T) {
	const poolName = "p"

	metrics.ClearRunnerPool(poolName)
	t.Cleanup(func() { metrics.ClearRunnerPool(poolName) })

	scheme := mustScheme(t)
	pool := newPool(poolName, "img", 3)
	pool.Spec.OS = "darwin"

	// Two unclaimed warm Pods and one running a customer job. Only the
	// unclaimed pair is idle capacity.
	idleA := newRunnerPod(poolName+"-runner-a", "img", corev1.PodRunning, poolName)
	idleB := newRunnerPod(poolName+"-runner-b", "img", corev1.PodRunning, poolName)
	claimed := newRunnerPod(poolName+"-runner-c", "img", corev1.PodRunning, poolName)
	claimed.Labels["tuist.dev/runner-pool-owner"] = "acme"

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, idleA, idleB, claimed).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{
		Client:      c,
		Scheme:      scheme,
		DispatchURL: "http://dispatch",
	}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	if got := idleReplicasGauge(t, poolName); got != 2 {
		t.Fatalf("idle replicas = %v, want 2 (the claimed Pod is not idle capacity)", got)
	}
}

// A fully-busy pool must publish 0, not carry its last non-zero sample.
// A stale reading here would look like warm capacity ignoring queued work
// and fire starvation on a pool that is simply saturated.
func TestReconcileDrainsIdleReplicasWhenFullyClaimed(t *testing.T) {
	const poolName = "p"

	metrics.ClearRunnerPool(poolName)
	t.Cleanup(func() { metrics.ClearRunnerPool(poolName) })

	scheme := mustScheme(t)
	pool := newPool(poolName, "img", 1)
	pool.Spec.OS = "darwin"

	claimed := newRunnerPod(poolName+"-runner-a", "img", corev1.PodRunning, poolName)
	claimed.Labels["tuist.dev/runner-pool-owner"] = "acme"

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, claimed).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{
		Client:      c,
		Scheme:      scheme,
		DispatchURL: "http://dispatch",
	}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	if got := idleReplicasGauge(t, poolName); got != 0 {
		t.Fatalf("idle replicas on a fully-claimed pool = %v, want 0", got)
	}
}

// A darwin Pod that never got a node has no VM and cannot accept a job,
// so it is not warm capacity however long it has been alive. Counting it
// would invert the starvation signal: a pool starved of Mac minis would
// report idle Pods sitting on queued work, which is the fingerprint of
// dispatch failing, not of a capacity shortfall.
func TestIdleReplicasExcludesUnschedulableDarwinPods(t *testing.T) {
	const poolName = "p"

	metrics.ClearRunnerPool(poolName)
	t.Cleanup(func() { metrics.ClearRunnerPool(poolName) })

	scheme := mustScheme(t)
	pool := newPool(poolName, "img", 3)
	pool.Spec.OS = "darwin"

	// One booted warm Pod, plus two that never scheduled (the shape of a
	// Mac mini fleet at 100% memory: unclaimed, unowned, no node).
	booted := newRunnerPod(poolName+"-runner-a", "img", corev1.PodRunning, poolName)
	stuckA := newRunnerPod(poolName+"-runner-b", "img", corev1.PodPending, poolName)
	stuckB := newRunnerPod(poolName+"-runner-c", "img", corev1.PodPending, poolName)

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, booted, stuckA, stuckB).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{
		Client:      c,
		Scheme:      scheme,
		DispatchURL: "http://dispatch",
	}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	if got := idleReplicasGauge(t, poolName); got != 1 {
		t.Fatalf("idle replicas = %v, want 1 (only the booted Pod is capacity)", got)
	}
}

// linuxPod builds a Linux runner Pod with an explicit `poller` init
// container state. Linux warm runners are Pending for their whole idle
// life, so the phase alone says nothing; the poller's state decides.
func linuxPod(name, poolName string, pollerState *corev1.ContainerState) *corev1.Pod {
	p := newRunnerPod(name, "img", corev1.PodPending, poolName)
	if pollerState != nil {
		p.Status.InitContainerStatuses = []corev1.ContainerStatus{
			{Name: "dind", State: corev1.ContainerState{Running: &corev1.ContainerStateRunning{}}},
			{Name: "poller", State: *pollerState},
		}
	}
	return p
}

func reconcileLinuxPool(t *testing.T, poolName string, pods ...*corev1.Pod) {
	t.Helper()

	scheme := mustScheme(t)
	pool := newPool(poolName, "img", int32(len(pods)))
	pool.Spec.OS = "linux"

	objs := []client.Object{pool}
	for _, p := range pods {
		objs = append(objs, p)
	}

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(objs...).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch"}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}
}

// The mirror case: on Linux the dispatch poller is an init container, so
// kubelet reports a warm idle runner as Pending for its entire life.
// Applying the darwin rule here would report every idle Linux pool as
// having zero warm capacity and silence starvation on the platform.
func TestIdleReplicasCountsRunningLinuxPollers(t *testing.T) {
	const poolName = "p"

	metrics.ClearRunnerPool(poolName)
	t.Cleanup(func() { metrics.ClearRunnerPool(poolName) })

	running := &corev1.ContainerState{Running: &corev1.ContainerStateRunning{}}
	reconcileLinuxPool(t, poolName,
		linuxPod(poolName+"-runner-a", poolName, running),
		linuxPod(poolName+"-runner-b", poolName, running),
	)

	if got := idleReplicasGauge(t, poolName); got != 2 {
		t.Fatalf("idle replicas on a Linux pool = %v, want 2 (a running poller is warm)", got)
	}
}

// The Linux twin of the darwin unschedulable case. An unscheduled Linux
// Pod is Pending, unowned, and has no poller status at all, so
// `pollerTerminated` reports false for it. Counting it would classify a
// Linux pool that is merely out of hosts as starved, inverting the
// signal on the other platform.
func TestIdleReplicasExcludesUnscheduledLinuxPods(t *testing.T) {
	const poolName = "p"

	metrics.ClearRunnerPool(poolName)
	t.Cleanup(func() { metrics.ClearRunnerPool(poolName) })

	running := &corev1.ContainerState{Running: &corev1.ContainerStateRunning{}}
	reconcileLinuxPool(t, poolName,
		linuxPod(poolName+"-runner-a", poolName, running),
		// No init status: never scheduled, or still pulling.
		linuxPod(poolName+"-runner-b", poolName, nil),
	)

	if got := idleReplicasGauge(t, poolName); got != 1 {
		t.Fatalf("idle replicas = %v, want 1 (the unscheduled Pod is not capacity)", got)
	}
}

// A poller still Waiting has not begun polling, so the Pod cannot accept
// a job yet either.
func TestIdleReplicasExcludesWaitingLinuxPoller(t *testing.T) {
	const poolName = "p"

	metrics.ClearRunnerPool(poolName)
	t.Cleanup(func() { metrics.ClearRunnerPool(poolName) })

	reconcileLinuxPool(t, poolName,
		linuxPod(poolName+"-runner-a", poolName, &corev1.ContainerState{
			Waiting: &corev1.ContainerStateWaiting{Reason: "PodInitializing"},
		}),
	)

	if got := idleReplicasGauge(t, poolName); got != 0 {
		t.Fatalf("idle replicas = %v, want 0 (a waiting poller is not warm)", got)
	}
}

// An unplaced Pod counts as a start timeout only while a queued job waits for
// it. Two jobs are queued and one is taken by the pool's placed idle runner,
// so of three unplaceable Pods one stands for a job and two are warm spares:
// on 2026-12-12 the 16 vCPU 64 GB pool reaped 144 such spares overnight with
// no job waiting. All three are still reaped.
func TestUnschedulableReapCountsOnlyPodsAQueuedJobWaitsFor(t *testing.T) {
	scheme := mustScheme(t)
	pool := newLinuxKataPool("linux-large", 4, 4)
	metrics.ClearRunnerPool(pool.Name)
	t.Cleanup(func() { metrics.ClearRunnerPool(pool.Name) })

	placed := newRunnerPod("linux-large-runner-idle", pool.Spec.Image, corev1.PodPending, pool.Name)
	placed.Spec.NodeName = "runner-node"
	placed.Status.InitContainerStatuses = []corev1.ContainerStatus{
		{Name: "dind", State: corev1.ContainerState{Running: &corev1.ContainerStateRunning{}}},
		{Name: "poller", State: corev1.ContainerState{Running: &corev1.ContainerStateRunning{}}},
	}
	objs := []client.Object{pool, readyLinuxRunnerNode("runner-node", pool.Spec.FleetSelector), placed}
	for _, name := range []string{"a", "b", "c"} {
		objs = append(objs, unschedulableRunnerPod("linux-large-runner-"+name, pool.Name, time.Unix(1000, 0)))
	}
	c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(objs...).WithStatusSubresource(&tuistv1.RunnerPool{}).Build()

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		_ = json.NewEncoder(w).Encode(scaling.Signals{Queued: 2})
	}))
	t.Cleanup(server.Close)
	token := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(token, []byte("test-token"), 0o600); err != nil {
		t.Fatal(err)
	}
	signals := scaling.NewClient(server.URL)
	signals.TokenPath = token

	r := &RunnerPoolReconciler{
		Client:        c,
		Scheme:        scheme,
		DispatchURL:   "http://dispatch",
		SignalsClient: signals,
		Now:           func() time.Time { return time.Unix(1000, 0).Add(time.Hour) },
	}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	for _, name := range []string{"a", "b", "c"} {
		var pod corev1.Pod
		err := c.Get(context.Background(), nn(pool.Namespace, "linux-large-runner-"+name), &pod)
		if err == nil && pod.DeletionTimestamp.IsZero() {
			t.Fatalf("unplaceable Pod %s was not reaped", name)
		}
	}
	if got := podStartTimeouts(t, pool.Name, "unschedulable"); got != 1 {
		t.Fatalf("unschedulable start timeouts = %v, want 1 (one queued job beyond the idle runner)", got)
	}
}

func podStartTimeouts(t *testing.T, pool, reason string) float64 {
	t.Helper()
	families, err := ctrlmetrics.Registry.Gather()
	if err != nil {
		t.Fatalf("gather: %v", err)
	}
	for _, f := range families {
		if f.GetName() != "tuist_runners_pool_pod_start_timeouts_total" {
			continue
		}
		for _, m := range f.GetMetric() {
			labels := map[string]string{}
			for _, l := range m.GetLabel() {
				labels[l.GetName()] = l.GetValue()
			}
			if labels["pool"] == pool && labels["reason"] == reason {
				return m.GetCounter().GetValue()
			}
		}
	}
	return 0
}

func TestReconcileCapsLinuxKataProvisioningAcrossSiblingPools(t *testing.T) {
	scheme := mustScheme(t)
	poolA := newLinuxKataPool("linux-a", 8, 4)
	poolB := newLinuxKataPool("linux-b", 8, 4)
	node := readyLinuxRunnerNode("runner-node", poolA.Spec.FleetSelector)

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(poolA, poolB, node).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()
	r := &RunnerPoolReconciler{
		Client:      c,
		Scheme:      scheme,
		DispatchURL: "http://dispatch",
		DindImage:   "docker:dind",
	}

	result, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(poolA.Namespace, poolA.Name)})
	if err != nil {
		t.Fatalf("reconcile first pool: %v", err)
	}
	if result.RequeueAfter != provisioningRequeueAfter {
		t.Fatalf("first pool requeue = %s, want %s while gap remains", result.RequeueAfter, provisioningRequeueAfter)
	}

	// The sibling has a gap and nothing provisioning, so the first pool's
	// share of the ceiling is 3 of 4: one slot is left for the sibling rather
	// than the first pool to reconcile taking the whole budget.
	var pods corev1.PodList
	if err := c.List(context.Background(), &pods); err != nil {
		t.Fatalf("list first pool pods: %v", err)
	}
	if len(pods.Items) != 3 {
		t.Fatalf("first reconcile created %d Pods, want its share of 3 under the shared cap 4", len(pods.Items))
	}

	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(poolB.Namespace, poolB.Name)}); err != nil {
		t.Fatalf("reconcile sibling pool: %v", err)
	}
	pods = corev1.PodList{}
	if err := c.List(context.Background(), &pods); err != nil {
		t.Fatalf("list sibling pool pods: %v", err)
	}
	if len(pods.Items) != 4 {
		t.Fatalf("sibling reconcile should take the reserved slot up to the shared cap: got %d Pods, want 4", len(pods.Items))
	}
	siblingPods := 0
	for i := range pods.Items {
		if pods.Items[i].Labels["tuist.dev/runner-pool"] == poolB.Name {
			siblingPods++
		}
	}
	if siblingPods != 1 {
		t.Fatalf("sibling created %d Pods, want exactly the 1 slot reserved for it", siblingPods)
	}

	gotPool := &tuistv1.RunnerPool{}
	if err := c.Get(context.Background(), nn(poolA.Namespace, poolA.Name), gotPool); err != nil {
		t.Fatalf("get first pool: %v", err)
	}
	if gotPool.Status.ObservedReplicas != 3 {
		t.Fatalf("ObservedReplicas = %d, want only the 3 Pods actually created", gotPool.Status.ObservedReplicas)
	}
}

func TestReconcileLinuxKataProvisioningAdvancesWhenPollerStarts(t *testing.T) {
	scheme := mustScheme(t)
	pool := newLinuxKataPool("linux", 6, 4)
	node := readyLinuxRunnerNode("runner-node", pool.Spec.FleetSelector)
	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, node).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()
	r := &RunnerPoolReconciler{
		Client:      c,
		Scheme:      scheme,
		DispatchURL: "http://dispatch",
		DindImage:   "docker:dind",
	}

	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("initial reconcile: %v", err)
	}
	var pods corev1.PodList
	if err := c.List(context.Background(), &pods); err != nil {
		t.Fatalf("list pods: %v", err)
	}
	if len(pods.Items) != 4 {
		t.Fatalf("initial Pods = %d, want 4", len(pods.Items))
	}

	started := pods.Items[0].DeepCopy()
	started.Status.InitContainerStatuses = []corev1.ContainerStatus{{
		Name:  "poller",
		State: corev1.ContainerState{Running: &corev1.ContainerStateRunning{}},
	}}
	if err := c.Status().Update(context.Background(), started); err != nil {
		t.Fatalf("mark poller running: %v", err)
	}

	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile after poller start: %v", err)
	}
	pods = corev1.PodList{}
	if err := c.List(context.Background(), &pods); err != nil {
		t.Fatalf("list replenished pods: %v", err)
	}
	if len(pods.Items) != 5 {
		t.Fatalf("Pods after one poller started = %d, want 5", len(pods.Items))
	}
}

func TestProvisioningAdmissionCountsLocalCreateReservations(t *testing.T) {
	scheme := mustScheme(t)
	pool := newLinuxKataPool("linux", 2, 1)
	node := readyLinuxRunnerNode("runner-node", pool.Spec.FleetSelector)
	c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(pool, node).Build()
	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, Now: func() time.Time { return time.Unix(1000, 0) }}
	r.reserveCreatedRunner(pool, "not-in-cache-yet")

	admission, err := r.provisioningAdmission(context.Background(), pool)
	if err != nil {
		t.Fatalf("provisioningAdmission: %v", err)
	}
	if admission.pendingForFleet != 1 || admission.available != 0 || admission.blockedReason != "fleet_cap" {
		t.Fatalf("admission with local reservation = %+v, want pending=1 available=0 fleet_cap", admission)
	}
}

func TestReconcileDoesNotCreateLinuxKataPodWithoutHealthyNode(t *testing.T) {
	scheme := mustScheme(t)
	pool := newLinuxKataPool("linux", 3, 4)
	node := readyLinuxRunnerNode("runner-node", pool.Spec.FleetSelector)
	node.Status.Conditions[0].Status = corev1.ConditionFalse
	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, node).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()
	r := &RunnerPoolReconciler{
		Client:      c,
		Scheme:      scheme,
		DispatchURL: "http://dispatch",
		DindImage:   "docker:dind",
	}

	result, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)})
	if err != nil {
		t.Fatalf("reconcile: %v", err)
	}
	if result.RequeueAfter != provisioningRequeueAfter {
		t.Fatalf("requeue = %s, want %s", result.RequeueAfter, provisioningRequeueAfter)
	}
	var pods corev1.PodList
	if err := c.List(context.Background(), &pods); err != nil {
		t.Fatalf("list pods: %v", err)
	}
	if len(pods.Items) != 0 {
		t.Fatalf("created %d Pods with no healthy node, want 0", len(pods.Items))
	}
}

func TestReconcileReapsBoundLinuxPodWhosePollerNeverStarts(t *testing.T) {
	now := time.Unix(10_000, 0)
	scheme := mustScheme(t)
	pool := newLinuxKataPool("linux", 1, 4)
	pool.Spec.Provisioning.StartTimeoutSeconds = ptr.To[int32](300)
	node := readyLinuxRunnerNode("runner-node", pool.Spec.FleetSelector)
	pod := linuxPod("linux-runner-stuck", pool.Name, nil)
	pod.Spec.NodeName = node.Name
	pod.CreationTimestamp = metav1.NewTime(now.Add(-6 * time.Minute))
	pod.Status.Conditions = []corev1.PodCondition{{
		Type:               corev1.PodScheduled,
		Status:             corev1.ConditionTrue,
		LastTransitionTime: metav1.NewTime(now.Add(-6 * time.Minute)),
	}}
	sa := &corev1.ServiceAccount{ObjectMeta: metav1.ObjectMeta{Name: pod.Name, Namespace: pod.Namespace}}
	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, node, pod, sa).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()
	recorder := record.NewFakeRecorder(1)
	r := &RunnerPoolReconciler{
		Client:      c,
		Scheme:      scheme,
		DispatchURL: "http://dispatch",
		DindImage:   "docker:dind",
		Now:         func() time.Time { return now },
		Recorder:    recorder,
	}

	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}
	if err := c.Get(context.Background(), nn(pod.Namespace, pod.Name), &corev1.Pod{}); !apierrors.IsNotFound(err) {
		t.Fatalf("timed-out Pod get error = %v, want NotFound", err)
	}
	select {
	case event := <-recorder.Events:
		if event == "" {
			t.Fatal("empty timeout event")
		}
	default:
		t.Fatal("expected RunnerPodStartTimedOut event")
	}
}

func TestStartTimeoutIgnoresUnboundAndClaimedPods(t *testing.T) {
	now := time.Unix(10_000, 0)
	pool := newLinuxKataPool("linux", 1, 4)

	unbound := linuxPod("unbound", pool.Name, nil)
	unbound.CreationTimestamp = metav1.NewTime(now.Add(-time.Hour))
	if startTimedOut(unbound, pool, now) {
		t.Fatal("unbound Pod timed out; scheduler waiting must not churn")
	}

	recentlyBound := linuxPod("recently-bound", pool.Name, nil)
	recentlyBound.Spec.NodeName = "runner-node"
	recentlyBound.CreationTimestamp = metav1.NewTime(now.Add(-time.Hour))
	recentlyBound.Status.Conditions = []corev1.PodCondition{{
		Type:               corev1.PodScheduled,
		Status:             corev1.ConditionTrue,
		LastTransitionTime: metav1.NewTime(now.Add(-time.Minute)),
	}}
	if startTimedOut(recentlyBound, pool, now) {
		t.Fatal("recently bound Pod inherited its unscheduled age instead of starting a fresh timeout clock")
	}

	claimed := linuxPod("claimed", pool.Name, nil)
	claimed.Spec.NodeName = "runner-node"
	claimed.CreationTimestamp = metav1.NewTime(now.Add(-time.Hour))
	claimed.Status.Conditions = []corev1.PodCondition{{
		Type:               corev1.PodScheduled,
		Status:             corev1.ConditionTrue,
		LastTransitionTime: metav1.NewTime(now.Add(-time.Hour)),
	}}
	claimed.Labels["tuist.dev/runner-pool-owner"] = "account"
	if startTimedOut(claimed, pool, now) {
		t.Fatal("claimed Pod timed out; customer work must be protected")
	}
}

// newSessionRecorder stands up a stub of the Tuist server's
// `pods/stopped` endpoint plus a sessions client pointed at it.
func newSessionRecorder(t *testing.T) (*sessions.Client, *recorder, func()) {
	t.Helper()

	rec := &recorder{}
	server := httptest.NewServer(http.HandlerFunc(rec.handler))

	tokenPath := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(tokenPath, []byte("tok"), 0o600); err != nil {
		t.Fatalf("write token: %v", err)
	}

	sc := sessions.NewClient(server.URL + "/api/internal/runners")
	sc.TokenPath = tokenPath
	return sc, rec, server.Close
}

func TestReapRunner_ClosesSessionBeforeDeletingPod(t *testing.T) {
	// The ordering IS the fix. Reporting after the Delete would be the
	// same race that closed 22% of sessions never.
	finished := time.Date(2026, 8, 14, 15, 12, 0, 0, time.UTC)
	pod := runnerPodWithTerminated("tuist-pod-reaped", finished, corev1.PodSucceeded)

	sc, rec, stop := newSessionRecorder(t)
	defer stop()

	scheme := mustScheme(t)
	c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(pod).Build()
	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, SessionsClient: sc}

	if err := r.reapRunner(context.Background(), pod); err != nil {
		t.Fatalf("reapRunner: %v", err)
	}

	reqs := rec.all()
	if len(reqs) != 1 {
		t.Fatalf("got %d stopped reports, want 1", len(reqs))
	}
	if reqs[0].PodName != "tuist-pod-reaped" {
		t.Errorf("pod_name = %q, want tuist-pod-reaped", reqs[0].PodName)
	}
	// The Pod was still in hand, so we resolve the real finishedAt
	// rather than an upper bound.
	if !reqs[0].EndedAt.Equal(finished) {
		t.Errorf("ended_at = %v, want finishedAt %v", reqs[0].EndedAt, finished)
	}

	remaining := &corev1.Pod{}
	err := c.Get(context.Background(), nn("tuist-runners", "tuist-pod-reaped"), remaining)
	if !apierrors.IsNotFound(err) {
		t.Errorf("Pod still present after reap: err = %v", err)
	}
}

func TestReapRunner_DeletesEvenWhenTheReportFails(t *testing.T) {
	// A Tuist-server outage must not leave terminal Pods and their
	// ServiceAccounts piling up; the backstop reconciler covers the
	// close we dropped.
	pod := runnerPodWithTerminated("tuist-pod-unreportable", time.Now(), corev1.PodSucceeded)

	sc := sessions.NewClient("http://127.0.0.1:1/api/internal/runners")
	tokenPath := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(tokenPath, []byte("tok"), 0o600); err != nil {
		t.Fatalf("write token: %v", err)
	}
	sc.TokenPath = tokenPath

	scheme := mustScheme(t)
	c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(pod).Build()
	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, SessionsClient: sc}

	if err := r.reapRunner(context.Background(), pod); err != nil {
		t.Fatalf("reapRunner: %v", err)
	}

	remaining := &corev1.Pod{}
	err := c.Get(context.Background(), nn("tuist-runners", "tuist-pod-unreportable"), remaining)
	if !apierrors.IsNotFound(err) {
		t.Errorf("Pod survived a failed report: err = %v", err)
	}
}

// The server labels a Pod right after claiming a job for it, and the
// controller's copy of the Pod can predate that label.
func TestReapRunner_KeepsARunnerClaimedSinceItWasRead(t *testing.T) {
	for name, reap := range map[string]func(*RunnerPoolReconciler, *corev1.Pod) error{
		"scale-down": func(r *RunnerPoolReconciler, p *corev1.Pod) error { return r.reapAlivePod(context.Background(), p) },
		"seat needed": func(r *RunnerPoolReconciler, p *corev1.Pod) error {
			return r.retireIdleRunnerForSeat(context.Background(), p)
		},
	} {
		t.Run(name, func(t *testing.T) {
			sc, rec, stop := newSessionRecorder(t)
			defer stop()
			scheme := mustScheme(t)
			c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(newRunnerPod("claimed", "img", corev1.PodRunning, "p")).Build()
			r := &RunnerPoolReconciler{Client: c, Scheme: scheme, SessionsClient: sc}

			stale := &corev1.Pod{}
			key := nn("tuist-runners", "claimed")
			if err := c.Get(context.Background(), key, stale); err != nil {
				t.Fatal(err)
			}
			claimed := stale.DeepCopy()
			claimed.Labels["tuist.dev/runner-pool-owner"] = "acme"
			if err := c.Update(context.Background(), claimed); err != nil {
				t.Fatal(err)
			}

			if err := reap(r, stale); !errors.Is(err, errRunnerClaimed) {
				t.Fatalf("reap = %v, want errRunnerClaimed", err)
			}
			if err := c.Get(context.Background(), key, &corev1.Pod{}); err != nil {
				t.Errorf("the claimed runner was deleted: %v", err)
			}
			// A stopped report would release the claim of the kept runner.
			if got := len(rec.all()); got != 0 {
				t.Errorf("got %d stopped reports, want 0", got)
			}
		})
	}
}

// claimBeforeDelete labels a runner for a job in the instant before the
// controller's first delete of it reaches the API server.
func claimBeforeDelete(t *testing.T) interceptor.Funcs {
	claimed := false
	return interceptor.Funcs{Delete: func(ctx context.Context, cl client.WithWatch, obj client.Object, opts ...client.DeleteOption) error {
		if _, ok := obj.(*corev1.Pod); ok && !claimed {
			claimed = true
			live := &corev1.Pod{}
			if err := cl.Get(ctx, client.ObjectKeyFromObject(obj), live); err != nil {
				t.Fatal(err)
			}
			live.Labels["tuist.dev/runner-pool-owner"] = "acme"
			if err := cl.Update(ctx, live); err != nil {
				t.Fatal(err)
			}
		}
		return cl.Delete(ctx, obj, opts...)
	}}
}

func TestReconcile_ScaleDownCountsARunnerClaimedBeforeItsDelete(t *testing.T) {
	scheme := mustScheme(t)
	pool := newPool("p", "img", 0)
	c := fake.NewClientBuilder().WithScheme(scheme).
		WithObjects(pool, newRunnerPod("p-runner-a", "img", corev1.PodRunning, "p")).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		WithInterceptorFuncs(claimBeforeDelete(t)).Build()
	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch"}

	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}
	if err := c.Get(context.Background(), nn("tuist-runners", "p-runner-a"), &corev1.Pod{}); err != nil {
		t.Errorf("the claimed runner was deleted: %v", err)
	}
	got := &tuistv1.RunnerPool{}
	if err := c.Get(context.Background(), nn(pool.Namespace, pool.Name), got); err != nil {
		t.Fatal(err)
	}
	if got.Status.ObservedReplicas != 1 {
		t.Errorf("observed replicas = %d, want the kept runner counted", got.Status.ObservedReplicas)
	}
}

// Releasing the finalizer lets garbage collection delete the pool's Pods.
func TestReconcile_PoolDeleteWaitsForARunnerClaimedBeforeItsDelete(t *testing.T) {
	scheme := mustScheme(t)
	pool := newPool("p", "img", 1)
	controllerutil.AddFinalizer(pool, runnerPoolFinalizer)
	pool.DeletionTimestamp = ptr.To(metav1.Now())
	c := fake.NewClientBuilder().WithScheme(scheme).
		WithObjects(pool, newRunnerPod("p-runner-a", "img", corev1.PodRunning, "p")).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		WithInterceptorFuncs(claimBeforeDelete(t)).Build()
	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch"}

	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}
	if err := c.Get(context.Background(), nn("tuist-runners", "p-runner-a"), &corev1.Pod{}); err != nil {
		t.Errorf("the claimed runner was deleted: %v", err)
	}
	if err := c.Get(context.Background(), nn(pool.Namespace, pool.Name), &tuistv1.RunnerPool{}); err != nil {
		t.Errorf("the pool was released while its runner has a job: %v", err)
	}
}

// A delete with grace period 0 is two writes, so a label can land on a Pod
// that is already going. The server hands that job back.
func TestReapRunner_DeletesARunnerLabelledWhileTerminating(t *testing.T) {
	scheme := mustScheme(t)
	pod := newRunnerPod("going", "img", corev1.PodPending, "p")
	pod.Finalizers = []string{"test/hold"}
	c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(pod).Build()
	r := &RunnerPoolReconciler{Client: c, Scheme: scheme}
	ctx := context.Background()
	key := nn("tuist-runners", "going")

	stale := &corev1.Pod{}
	if err := c.Get(ctx, key, stale); err != nil {
		t.Fatal(err)
	}
	if err := c.Delete(ctx, stale.DeepCopy()); err != nil {
		t.Fatal(err)
	}
	going := &corev1.Pod{}
	if err := c.Get(ctx, key, going); err != nil {
		t.Fatal(err)
	}
	going.Labels["tuist.dev/runner-pool-owner"] = "acme"
	if err := c.Update(ctx, going); err != nil {
		t.Fatal(err)
	}
	if err := r.retireIdleRunnerForSeat(ctx, stale); err != nil {
		t.Errorf("retire = %v, want the terminating runner treated as gone", err)
	}
}

func TestReapRunner_DeletesAnIdleRunnerWhoseStatusChanged(t *testing.T) {
	sc, rec, stop := newSessionRecorder(t)
	defer stop()
	scheme := mustScheme(t)
	c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(newRunnerPod("beating", "img", corev1.PodRunning, "p")).Build()
	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, SessionsClient: sc}

	stale := &corev1.Pod{}
	key := nn("tuist-runners", "beating")
	if err := c.Get(context.Background(), key, stale); err != nil {
		t.Fatal(err)
	}
	beaten := stale.DeepCopy()
	beaten.Annotations = map[string]string{guestHeartbeatStateAnnotation: "polling"}
	if err := c.Update(context.Background(), beaten); err != nil {
		t.Fatal(err)
	}

	if err := r.reapRunner(context.Background(), stale); err != nil {
		t.Fatalf("reapRunner: %v", err)
	}
	if err := c.Get(context.Background(), key, &corev1.Pod{}); !apierrors.IsNotFound(err) {
		t.Errorf("idle runner survived a heartbeat write: err = %v", err)
	}
	if got := len(rec.all()); got != 1 {
		t.Errorf("got %d stopped reports, want 1", got)
	}
}

func TestReapRunner_NoSessionsClientStillReaps(t *testing.T) {
	pod := runnerPodWithTerminated("tuist-pod-unwired", time.Now(), corev1.PodSucceeded)

	scheme := mustScheme(t)
	c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(pod).Build()
	r := &RunnerPoolReconciler{Client: c, Scheme: scheme}

	if err := r.reapRunner(context.Background(), pod); err != nil {
		t.Fatalf("reapRunner: %v", err)
	}

	remaining := &corev1.Pod{}
	if err := c.Get(context.Background(), nn("tuist-runners", "tuist-pod-unwired"), remaining); !apierrors.IsNotFound(err) {
		t.Errorf("Pod still present after reap: err = %v", err)
	}
}

// The heartbeat is the only thing that separates a warm macOS runner from
// one whose guest stopped polling: tart-kubelet synthesizes Running and
// Ready from "the VM process is alive and has an IP", so a dead poller
// reads healthy for the rest of the VM's life.
func TestGuestPolling(t *testing.T) {
	now := time.Now()
	withBeat := func(state string, at string) *corev1.Pod {
		p := newRunnerPod("p-beat", "img", corev1.PodRunning, "p")
		p.Annotations = map[string]string{guestHeartbeatStateAnnotation: state}
		if at != "" {
			p.Annotations[guestHeartbeatAtAnnotation] = at
		}
		return p
	}
	stamp := func(d time.Duration) string { return now.Add(d).Format(time.RFC3339) }

	cases := []struct {
		name string
		pod  *corev1.Pod
		want bool
	}{
		// Absence is "this host cannot speak for the guest", not "the
		// guest is dead": a pool with no status share and a runner image
		// from before the beat existed both land here, and condemning
		// them would empty warm capacity fleet-wide.
		{"no annotations at all", newRunnerPod("p-none", "img", corev1.PodRunning, "p"), true},
		{"empty state annotation", withBeat("", stamp(-4*time.Hour)), true},
		{"fresh polling beat", withBeat(guestHeartbeatStatePolling, stamp(-30*time.Second)), true},
		{"beat just inside the window", withBeat(guestHeartbeatStatePolling, stamp(-guestHeartbeatStaleAfter+time.Minute)), true},
		{"stale polling beat", withBeat(guestHeartbeatStatePolling, stamp(-guestHeartbeatStaleAfter-time.Minute)), false},
		// `claimed` is beaten once and then the guest blocks running the
		// job, so it is never fresh and must not be aged.
		{"claimed, recent", withBeat("claimed", stamp(-30*time.Second)), false},
		{"claimed, long stale", withBeat("claimed", stamp(-4*time.Hour)), false},
		// A state we do not model is not a licence to reap.
		{"unknown state", withBeat("wedged", stamp(-30*time.Second)), false},
		{"polling with no timestamp", withBeat(guestHeartbeatStatePolling, ""), true},
		{"polling with unparseable timestamp", withBeat(guestHeartbeatStatePolling, "not-a-time"), true},
		// A host clock stepped backwards leaves a beat dated ahead; that
		// is skew, not evidence of death.
		{"polling beat in the future", withBeat(guestHeartbeatStatePolling, stamp(time.Hour)), true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := guestPolling(tc.pod, now); got != tc.want {
				t.Fatalf("guestPolling = %v, want %v", got, tc.want)
			}
		})
	}
}

// A Pod whose guest stopped beating is not capacity, however healthy its
// phase looks. Counting it produces the dispatch-starvation fingerprint
// (queued jobs alongside idle Pods) out of what is really a dead runner.
func TestIdleReplicasExcludesDarwinPodWithStaleHeartbeat(t *testing.T) {
	const poolName = "p"

	metrics.ClearRunnerPool(poolName)
	t.Cleanup(func() { metrics.ClearRunnerPool(poolName) })

	scheme := mustScheme(t)
	pool := newPool(poolName, "img", 3)
	pool.Spec.OS = "darwin"

	beating := newRunnerPod(poolName+"-runner-a", "img", corev1.PodRunning, poolName)
	beating.Annotations = map[string]string{
		guestHeartbeatStateAnnotation: guestHeartbeatStatePolling,
		guestHeartbeatAtAnnotation:    time.Now().Add(-30 * time.Second).Format(time.RFC3339),
	}
	// Running, Ready, unclaimed — and wedged. This is what the 2026-08-31
	// macos-26-3 Pod looked like for over two hours.
	wedged := newRunnerPod(poolName+"-runner-b", "img", corev1.PodRunning, poolName)
	wedged.Annotations = map[string]string{
		guestHeartbeatStateAnnotation: guestHeartbeatStatePolling,
		guestHeartbeatAtAnnotation:    time.Now().Add(-2 * time.Hour).Format(time.RFC3339),
	}
	// No beat published at all: an older runner image, still capacity.
	silent := newRunnerPod(poolName+"-runner-c", "img", corev1.PodRunning, poolName)

	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, beating, wedged, silent).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()

	r := &RunnerPoolReconciler{
		Client:      c,
		Scheme:      scheme,
		DispatchURL: "http://dispatch",
	}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	if got := idleReplicasGauge(t, poolName); got != 2 {
		t.Fatalf("idle replicas = %v, want 2 (the wedged Pod is not capacity; the silent one still is)", got)
	}
}

// A kata sandbox whose shim never tears the VM down leaves the Pod deleting
// with its containers still running. Nothing else in the controller can see it
// (isAlive excludes a deleting Pod), so it holds its node's CPU and memory
// against the scheduler indefinitely while the pool reads as having a gap.
//
// This one is pinned by a finalizer whose owning node is gone, which a force
// delete alone cannot clear: grace period 0 does not bypass a finalizer, so the
// Delete succeeds as a no-op and the object stays. Observed in production as a
// Pod deleting for nine days while the reap retried six times a minute.
func TestReconcileForceReapsFinalizerPinnedPodWhoseNodeIsGone(t *testing.T) {
	now := time.Unix(10_000, 0)
	scheme := mustScheme(t)
	pool := newLinuxKataPool("linux", 1, 4)
	node := readyLinuxRunnerNode("runner-node", pool.Spec.FleetSelector)
	pod := linuxPod("linux-runner-zombie", pool.Name, nil)
	pod.Spec.NodeName = "node-that-no-longer-exists"
	pod.Finalizers = []string{"tart-kubelet.tuist.dev/vm-cleanup"}
	deletion := metav1.NewTime(now.Add(-4 * time.Hour))
	pod.DeletionTimestamp = &deletion
	pod.DeletionGracePeriodSeconds = ptr.To[int64](30)
	sa := &corev1.ServiceAccount{ObjectMeta: metav1.ObjectMeta{Name: pod.Name, Namespace: pod.Namespace}}
	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, node, pod, sa).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()
	recorder := record.NewFakeRecorder(2)
	r := &RunnerPoolReconciler{
		Client:      c,
		Scheme:      scheme,
		DispatchURL: "http://dispatch",
		DindImage:   "docker:dind",
		Now:         func() time.Time { return now },
		Recorder:    recorder,
	}

	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	if err := c.Get(context.Background(), nn(sa.Namespace, sa.Name), &corev1.ServiceAccount{}); !apierrors.IsNotFound(err) {
		t.Fatalf("stuck Pod's ServiceAccount get error = %v, want NotFound", err)
	}
	select {
	case event := <-recorder.Events:
		if !strings.Contains(event, "RunnerPodTerminationStuck") {
			t.Fatalf("event = %q, want RunnerPodTerminationStuck", event)
		}
	default:
		t.Fatal("expected RunnerPodTerminationStuck event")
	}
}

// A finalizer whose owner still exists may be doing real cleanup (tart-kubelet
// tears the guest VM down under tart-kubelet.tuist.dev/vm-cleanup). Stripping it
// would leak whatever it was releasing, and force-deleting around it cannot work
// anyway, so the Pod is left alone rather than retried every reconcile.
func TestReconcileLeavesFinalizerPinnedPodOnLiveNodeAlone(t *testing.T) {
	now := time.Unix(10_000, 0)
	scheme := mustScheme(t)
	pool := newLinuxKataPool("linux", 1, 4)
	node := readyLinuxRunnerNode("runner-node", pool.Spec.FleetSelector)
	pod := linuxPod("linux-runner-pinned", pool.Name, nil)
	pod.Spec.NodeName = node.Name
	pod.Finalizers = []string{"tart-kubelet.tuist.dev/vm-cleanup"}
	deletion := metav1.NewTime(now.Add(-4 * time.Hour))
	pod.DeletionTimestamp = &deletion
	pod.DeletionGracePeriodSeconds = ptr.To[int64](30)
	sa := &corev1.ServiceAccount{ObjectMeta: metav1.ObjectMeta{Name: pod.Name, Namespace: pod.Namespace}}
	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, node, pod, sa).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()
	recorder := record.NewFakeRecorder(2)
	r := &RunnerPoolReconciler{
		Client:      c,
		Scheme:      scheme,
		DispatchURL: "http://dispatch",
		DindImage:   "docker:dind",
		Now:         func() time.Time { return now },
		Recorder:    recorder,
	}

	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	if err := c.Get(context.Background(), nn(sa.Namespace, sa.Name), &corev1.ServiceAccount{}); err != nil {
		t.Fatalf("finalizer-pinned Pod on a live node was reaped: %v", err)
	}
	select {
	case event := <-recorder.Events:
		t.Fatalf("unexpected event for a Pod left to its finalizer owner: %q", event)
	default:
	}
}

// A Pod that is merely shutting down is still making progress; force-deleting
// it would cut a graceful drain short.
func TestReconcileLeavesRecentlyDeletedPodAlone(t *testing.T) {
	now := time.Unix(10_000, 0)
	scheme := mustScheme(t)
	pool := newLinuxKataPool("linux", 1, 4)
	node := readyLinuxRunnerNode("runner-node", pool.Spec.FleetSelector)
	pod := linuxPod("linux-runner-draining", pool.Name, nil)
	pod.Spec.NodeName = node.Name
	pod.Finalizers = []string{"tuist.dev/test-hold"}
	deletion := metav1.NewTime(now.Add(-time.Minute))
	pod.DeletionTimestamp = &deletion
	pod.DeletionGracePeriodSeconds = ptr.To[int64](30)
	sa := &corev1.ServiceAccount{ObjectMeta: metav1.ObjectMeta{Name: pod.Name, Namespace: pod.Namespace}}
	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool, node, pod, sa).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		Build()
	r := &RunnerPoolReconciler{
		Client:      c,
		Scheme:      scheme,
		DispatchURL: "http://dispatch",
		DindImage:   "docker:dind",
		Now:         func() time.Time { return now },
		Recorder:    record.NewFakeRecorder(2),
	}

	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	if err := c.Get(context.Background(), nn(sa.Namespace, sa.Name), &corev1.ServiceAccount{}); err != nil {
		t.Fatalf("draining Pod's ServiceAccount was reaped early: %v", err)
	}
}

// TestReconcile_FinalizerWriteDoesNotClaimSpec guards the field-manager
// ownership of `spec.autoscaling.minWarmPoolFloor`.
//
// The finalizer used to be persisted with a full-object `Update`, which
// sends every field the controller decoded — including the warm floor
// the API server had just filled in from the CRD's `default: 1` because
// helm had not rendered one. That write both pinned the floor at 1 and
// moved the field's manager from `helm` to `manager`, after which helm
// could no longer set it: production 2026-09-11 had six Linux pools at
// floor 1 against a chart that says 0, five of them serving zero jobs
// in seven days while holding 24,250m and 74.5 GiB of a 186,000m /
// 703 GiB fleet.
//
// A patch sends only the diff, so the finalizer no longer drags spec
// along with it.
func TestReconcile_FinalizerWriteDoesNotClaimSpec(t *testing.T) {
	scheme := mustScheme(t)
	pool := newPool("p", "ghcr.io/tuist/tuist-runner@sha256:new", 1)

	var poolUpdates int
	c := fake.NewClientBuilder().
		WithScheme(scheme).
		WithObjects(pool).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		WithInterceptorFuncs(interceptor.Funcs{
			Update: func(ctx context.Context, cl client.WithWatch, obj client.Object, opts ...client.UpdateOption) error {
				if _, ok := obj.(*tuistv1.RunnerPool); ok {
					poolUpdates++
				}
				return cl.Update(ctx, obj, opts...)
			},
		}).
		Build()

	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch"}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{
		NamespacedName: nn(pool.Namespace, pool.Name),
	}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}

	stored := &tuistv1.RunnerPool{}
	if err := c.Get(context.Background(), nn(pool.Namespace, pool.Name), stored); err != nil {
		t.Fatalf("get pool: %v", err)
	}
	if !controllerutil.ContainsFinalizer(stored, runnerPoolFinalizer) {
		t.Fatalf("expected the drain finalizer to be added, finalizers = %v", stored.Finalizers)
	}
	if poolUpdates != 0 {
		t.Fatalf("RunnerPool spec written back via %d full Update(s); the finalizer must be patched so helm keeps ownership of spec.autoscaling.minWarmPoolFloor", poolUpdates)
	}
}

func TestReconcile_CacheMountRollPreservesClaimedPods(t *testing.T) {
	scheme := mustScheme(t)
	pool := newLinuxKataPool("p", 2, 4)
	pool.Spec.CacheVolumeRoot = "/var/lib/cache"
	pool.Spec.CacheVolumeURL = "http://agent:8090"
	node := readyLinuxRunnerNode("runner-node", pool.Spec.FleetSelector)
	node.Labels["tuist.dev/linux-cache-volumes"] = "local-images-v1"
	idle := warmLinuxRunnerPod("p-runner-idle", pool.Spec.Image, pool.Name, "")
	busy := warmLinuxRunnerPod("p-runner-busy", pool.Spec.Image, pool.Name, "")
	busy.Labels["tuist.dev/runner-pool-owner"] = "account"
	c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(pool, node, idle, busy).WithStatusSubresource(&tuistv1.RunnerPool{}).Build()
	r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch", DindImage: "docker:dind"}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatal(err)
	}
	if err := c.Get(context.Background(), client.ObjectKeyFromObject(busy), &corev1.Pod{}); err != nil {
		t.Fatalf("claimed Pod was disrupted: %v", err)
	}
	if err := c.Get(context.Background(), client.ObjectKeyFromObject(idle), &corev1.Pod{}); !apierrors.IsNotFound(err) {
		t.Fatalf("idle Pod not rolled: %v", err)
	}
	pods := &corev1.PodList{}
	if err := c.List(context.Background(), pods); err != nil {
		t.Fatal(err)
	}
	if len(pods.Items) != 2 {
		t.Fatalf("wanted replacement and claimed Pod, got %d", len(pods.Items))
	}
	for _, pod := range pods.Items {
		if pod.Name != busy.Name {
			if pod.Annotations["tuist.dev/cache-volume-revision"] != podtemplate.CacheVolumeRevision(pool) {
				t.Fatal("replacement did not get desired cache configuration")
			}
		}
	}
}

func TestRunnerTerminationOutcome(t *testing.T) {
	// A macOS guest that never reported its exit code publishes
	// TartRunExited with code 0; counting that as clean would hide exactly
	// the runner deaths an image rollout is watched for.
	for _, tc := range []struct {
		name string
		in   *corev1.ContainerStateTerminated
		want string
	}{
		{"no terminated state", nil, "unreported"},
		{"macOS guest without a report", &corev1.ContainerStateTerminated{ExitCode: 0, Reason: "TartRunExited"}, "unreported"},
		{"macOS guest reported 0", &corev1.ContainerStateTerminated{ExitCode: 0, Reason: "Completed"}, "clean"},
		{"macOS guest reported a failure", &corev1.ContainerStateTerminated{ExitCode: 2, Reason: "Error"}, "error"},
		{"macOS wedged logd", &corev1.ContainerStateTerminated{ExitCode: 1, Reason: "LogdWedged"}, "logd_wedged"},
		{"macOS tart run failed", &corev1.ContainerStateTerminated{ExitCode: 1, Reason: "TartRunFailed"}, "tart_failed"},
		{"Linux clean exit", &corev1.ContainerStateTerminated{ExitCode: 0, Reason: "Completed"}, "clean"},
		{"Linux cgroup OOM", &corev1.ContainerStateTerminated{ExitCode: 137, Reason: "OOMKilled"}, "oom_killed"},
		{"Linux killed by signal", &corev1.ContainerStateTerminated{ExitCode: 137, Signal: 9, Reason: "Error"}, "signal"},
		{"Linux crash", &corev1.ContainerStateTerminated{ExitCode: 1, Reason: "Error"}, "error"},
	} {
		if got := runnerTerminationOutcome(tc.in); got != tc.want {
			t.Errorf("%s: got %q, want %q", tc.name, got, tc.want)
		}
	}
}

// A darwin runner takes one of its host's two VM slots, the same slot a
// macOS sandbox reservation takes, so the scheduler cannot bind a runner
// into a seat a sandbox holds. Linux runners are not Tart VMs.
func TestCreateRunner_RequestsAMacosVMSlotForDarwinPools(t *testing.T) {
	for _, tc := range []struct {
		name string
		pool *tuistv1.RunnerPool
		want int64
	}{
		{"darwin", func() *tuistv1.RunnerPool { p := newPool("macos-vm-darwin", "img", 1); p.Spec.OS = "darwin"; return p }(), 1},
		{"linux", newLinuxKataPool("macos-vm-linux", 1, 6), 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			scheme := mustScheme(t)
			c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(tc.pool).WithStatusSubresource(&tuistv1.RunnerPool{}).Build()
			r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch", DindImage: "dind", MacosVMResource: true}
			if _, err := r.createRunner(context.Background(), tc.pool, 0, ""); err != nil {
				t.Fatalf("createRunner: %v", err)
			}
			var pods corev1.PodList
			if err := c.List(context.Background(), &pods); err != nil || len(pods.Items) != 1 {
				t.Fatalf("pods = %d, err %v; want 1", len(pods.Items), err)
			}
			res := pods.Items[0].Spec.Containers[0].Resources
			if got := res.Requests[podtemplate.MacosVMResource]; got.Value() != tc.want {
				t.Errorf("request = %s VM slots, want %d", got.String(), tc.want)
			}
			if got := res.Limits[podtemplate.MacosVMResource]; got.Value() != tc.want {
				t.Errorf("limit = %s VM slots, want %d", got.String(), tc.want)
			}
		})
	}
}

// TestReconcile_RollsIdlePodsOntoTheDispatchTLSURL guards the move of warm
// Linux Pods' sidecars to and from the internal API's TLS URL: the switch
// going on, and internal-tls-cap rewriting the URL to plaintext, must
// replace idle Pods, so none polls a TLS listener the server then stops.
func TestReconcile_RollsIdlePodsOntoTheDispatchTLSURL(t *testing.T) {
	const tlsURL = "https://server.tuist.svc.cluster.local/api/internal/runners/dispatch"
	const capped = "http://server.tuist.svc.cluster.local:80/api/internal/runners/dispatch"
	const ca = "tuist-tuist-server-internal-ca"
	cases := []struct {
		name               string
		builtWith, current string
		wantRolled         bool
	}{
		{"switch off, Pod without TLS", "", "", false},
		{"switch on, Pod without TLS", "", tlsURL, true},
		{"switch on, Pod on TLS", tlsURL, tlsURL, false},
		{"capped to plaintext, Pod on TLS", tlsURL, capped, true},
		{"switch off again, Pod on TLS", tlsURL, "", true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			scheme := mustScheme(t)
			pool := newLinuxKataPool("p", 1, 1)
			pod, err := podtemplate.Build(pool, "p-runner-old", "p-runner-old", "http://dispatch", "http://internal-dispatch", "", "", "", "", "", "")
			if err != nil {
				t.Fatalf("build: %v", err)
			}
			podtemplate.WithDispatchTLS(pod, tc.builtWith, ca)
			pod.Status.Phase = corev1.PodPending
			pod.Status.InitContainerStatuses = []corev1.ContainerStatus{{Name: "poller", State: corev1.ContainerState{Running: &corev1.ContainerStateRunning{}}}}
			c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(pool, pod).WithStatusSubresource(&tuistv1.RunnerPool{}).Build()
			r := &RunnerPoolReconciler{Client: c, Scheme: scheme, DispatchURL: "http://dispatch", DispatchInternalURL: "http://internal-dispatch"}
			if tc.current != "" {
				r.DispatchTLSURL, r.DispatchCAConfigMap = tc.current, ca
			}
			if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
				t.Fatalf("reconcile: %v", err)
			}
			pods := &corev1.PodList{}
			if err := c.List(context.Background(), pods); err != nil {
				t.Fatalf("list pods: %v", err)
			}
			rolled := true
			for _, p := range pods.Items {
				if p.Name == "p-runner-old" {
					rolled = false
				} else if got := p.Annotations[podtemplate.DispatchTLSAnnotation]; got != tc.current {
					t.Errorf("replacement %s dispatch TLS URL = %q, want %q", p.Name, got, tc.current)
				}
			}
			if rolled != tc.wantRolled {
				t.Fatalf("idle Pod rolled = %v, want %v (pods %v)", rolled, tc.wantRolled, podNames(pods.Items))
			}
		})
	}
}
