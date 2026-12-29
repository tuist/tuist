package controllers

import (
	"context"
	"sort"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/internal/podtemplate"
	"github.com/tuist/tuist/infra/runners-controller/internal/scaling"
)

const (
	imageA = "ghcr.io/acme/a@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	imageB = "ghcr.io/acme/b@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
)

var imagePoolNow = time.Date(2026, 12, 7, 12, 0, 0, 0, time.UTC)

func newImagePool(replicas int32) *tuistv1.RunnerPool {
	pool := newPool("linux-4vcpu-16gb-images", "ghcr.io/tuist/tuist-linux-runner:test", replicas)
	pool.Spec.OS = "linux"
	pool.Spec.ImagePool = true
	pool.Spec.AgentImage = "ghcr.io/tuist/tuist-linux-runner:test-agent"
	return pool
}

func idleImagePod(name, image, pool string, age time.Duration) *corev1.Pod {
	pod := newRunnerPod(name, image, corev1.PodPending, pool)
	pod.CreationTimestamp = metav1.NewTime(imagePoolNow.Add(-age))
	pod.Annotations = map[string]string{podtemplate.AgentImageAnnotation: "ghcr.io/tuist/tuist-linux-runner:test-agent"}
	return pod
}

func reconcileImagePool(t *testing.T, pool *tuistv1.RunnerPool, signals scaling.Signals, pods ...*corev1.Pod) []string {
	t.Helper()
	scheme := mustScheme(t)
	builder := fake.NewClientBuilder().WithScheme(scheme).WithObjects(pool).WithStatusSubresource(&tuistv1.RunnerPool{})
	for _, pod := range pods {
		builder = builder.WithObjects(pod)
	}
	c := builder.Build()
	r := &RunnerPoolReconciler{
		Client: c, Scheme: scheme, DispatchURL: "http://dispatch",
		SidecarImage:  "ghcr.io/tuist/tuist-linux-runner:test-sidecar",
		SignalsClient: signalsClientServing(t, signals),
		Now:           func() time.Time { return imagePoolNow },
	}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: nn(pool.Namespace, pool.Name)}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}
	list := &corev1.PodList{}
	if err := c.List(context.Background(), list); err != nil {
		t.Fatalf("list pods: %v", err)
	}
	var images []string
	for _, p := range list.Items {
		images = append(images, p.Name+"="+p.Spec.Containers[0].Image)
	}
	sort.Strings(images)
	return images
}

func imagesOf(entries []string) map[string]int {
	counts := map[string]int{}
	for _, e := range entries {
		for i := len(e) - 1; i >= 0; i-- {
			if e[i] == '=' {
				counts[e[i+1:]]++
				break
			}
		}
	}
	return counts
}

func TestReconcile_ImagePoolCreatesOnePodPerQueuedJobImage(t *testing.T) {
	pool := newImagePool(4)
	signals := scaling.Signals{Fleet: pool.Name, Queued: 4, Images: []scaling.ImageDemand{
		{Image: imageA, Queued: 2},
		{Image: imageB, Queued: 1},
		// A tag can change under the controller, so it never runs one.
		{Image: "ghcr.io/acme/c:latest", Queued: 1},
	}}
	existing := idleImagePod("p-runner-a", imageA, pool.Name, 10*time.Second)

	got := imagesOf(reconcileImagePool(t, pool, signals, existing))

	if got[imageA] != 2 || got[imageB] != 1 || len(got) != 2 {
		t.Fatalf("pods by image = %v, want 2 of a (one existing) and 1 of b", got)
	}
}

func TestCreateRunner_AccountImagePodsNameTheRegistryPullSecret(t *testing.T) {
	pool := newImagePool(1)
	scheme := mustScheme(t)
	c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(pool).Build()
	r := &RunnerPoolReconciler{
		Client: c, Scheme: scheme, DispatchURL: "http://dispatch",
		SidecarImage:           "ghcr.io/tuist/tuist-linux-runner:test-sidecar",
		AccountImagePullSecret: "tuist-account-image-registry-pull",
	}

	// A warm Pod with the agent bundle can be switched to an account image
	// later, when the Secret can no longer be added; one without cannot.
	switchable := newImagePool(1)
	switchable.Name, switchable.Spec.ImagePool = "warm", false
	plain := switchable.DeepCopy()
	plain.Name, plain.Spec.AgentImage = "plain", ""

	withImage, err := r.createRunner(context.Background(), pool, 0, imageA)
	if err != nil {
		t.Fatal(err)
	}
	warm, err := r.createRunner(context.Background(), switchable, 0, "")
	if err != nil {
		t.Fatal(err)
	}
	withoutAgent, err := r.createRunner(context.Background(), plain, 0, "")
	if err != nil {
		t.Fatal(err)
	}

	for name, want := range map[string]int{withImage: 1, warm: 1, withoutAgent: 0} {
		pod := &corev1.Pod{}
		if err := c.Get(context.Background(), nn(pool.Namespace, name), pod); err != nil {
			t.Fatal(err)
		}
		if got := len(pod.Spec.ImagePullSecrets); got != want ||
			(want == 1 && pod.Spec.ImagePullSecrets[0].Name != "tuist-account-image-registry-pull") {
			t.Fatalf("%s imagePullSecrets = %v, want %d naming the registry pull Secret", name, pod.Spec.ImagePullSecrets, want)
		}
	}
}

func TestReconcile_ImagePoolRetiresIdlePodsNoQueuedJobNeedsAfterGrace(t *testing.T) {
	pool := newImagePool(3)
	signals := scaling.Signals{Fleet: pool.Name, Queued: 1, Images: []scaling.ImageDemand{{Image: imageA, Queued: 1}}}

	got := reconcileImagePool(t, pool, signals,
		idleImagePod("p-runner-a", imageA, pool.Name, 5*time.Minute),
		idleImagePod("p-runner-b-old", imageB, pool.Name, 5*time.Minute),
		idleImagePod("p-runner-b-new", imageB, pool.Name, 10*time.Second),
	)

	want := []string{"p-runner-a=" + imageA, "p-runner-b-new=" + imageB}
	if len(got) != len(want) || got[0] != want[0] || got[1] != want[1] {
		t.Fatalf("pods = %v, want %v: the old unneeded b retired, the one in grace kept", got, want)
	}
}

func TestReconcile_ImagePoolPodsAreNeverStale(t *testing.T) {
	pool := newImagePool(1)
	signals := scaling.Signals{Fleet: pool.Name, Queued: 1, Images: []scaling.ImageDemand{{Image: imageA, Queued: 1}}}

	got := reconcileImagePool(t, pool, signals, idleImagePod("p-runner-a", imageA, pool.Name, 10*time.Second))

	if len(got) != 1 || got[0] != "p-runner-a="+imageA {
		t.Fatalf("pods = %v, want the job-image Pod kept though it differs from spec.image", got)
	}
}

// An image pool's replicas outlast its last job, but it creates a Pod only for
// a queued one, so only a queued job may keep a host reserved for it.
func TestReservation_ImagePoolReservesOnlyForQueuedJobs(t *testing.T) {
	for name, tt := range map[string]struct {
		queued int32
		want   bool
	}{
		"last job finished":                {queued: 0, want: false},
		"queued job's Pod was just reaped": {queued: 1, want: true},
	} {
		t.Run(name, func(t *testing.T) {
			pool := linuxLargePool()
			pool.Spec.ImagePool = true
			pool.Spec.Replicas = 1
			since := metav1.NewTime(reservationNow.Add(-5 * time.Minute))

			// Nothing held yet: does the pool take a host?
			fresh := pool.DeepCopy()
			fresh.Status.UnplaceableSince = &since
			r := reservationReconciler(fresh, linuxSmallPool(), ax162Node("a"), ax162Node("b"))
			r.SignalsClient = signalsClientServing(t, scaling.Signals{Fleet: pool.Name, Queued: tt.queued})
			if err := r.reconcileReservation(context.Background(), fresh, nil); err != nil {
				t.Fatal(err)
			}
			if got := isReserved(nodeByName(t, r, "a")) || isReserved(nodeByName(t, r, "b")); got != tt.want {
				t.Errorf("took a host = %v, want %v", got, tt.want)
			}

			// One already held: does the pool keep it?
			holding := pool.DeepCopy()
			holding.Status.UnplaceableSince = &since
			r = reservationReconciler(holding, linuxSmallPool(), heldLinuxNode("a", pool.Name, time.Minute), ax162Node("b"))
			r.SignalsClient = signalsClientServing(t, scaling.Signals{Fleet: pool.Name, Queued: tt.queued})
			if err := r.reconcileReservation(context.Background(), holding, nil); err != nil {
				t.Fatal(err)
			}
			if got := isReserved(nodeByName(t, r, "a")); got != tt.want {
				t.Errorf("kept its host = %v, want %v", got, tt.want)
			}
		})
	}
}
