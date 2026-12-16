package controllers

import (
	"context"
	"errors"
	"testing"
	"time"

	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	clientgoscheme "k8s.io/client-go/kubernetes/scheme"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
)

func runtimeObservationFixture(t *testing.T) (client.Client, *kurav1alpha1.KuraInstance, map[string]runtimeStatus) {
	t.Helper()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	instance := &kurav1alpha1.KuraInstance{ObjectMeta: metav1.ObjectMeta{Name: "test", Namespace: "test"}, Spec: kurav1alpha1.KuraInstanceSpec{Replicas: ptr(int32(2))}}
	objects := []client.Object{instance}
	statuses := map[string]runtimeStatus{}
	for _, name := range []string{"test-0", "test-1"} {
		pod := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "test", UID: types.UID(name), Labels: selectorLabels(instance)}, Spec: corev1.PodSpec{NodeName: "host-" + name}, Status: corev1.PodStatus{Phase: corev1.PodRunning, Conditions: []corev1.PodCondition{{Type: corev1.PodReady, Status: corev1.ConditionTrue}}}}
		objects = append(objects, pod)
		statuses[name] = runtimeStatus{Ready: true, State: "serving", WriterLockOwned: true, BackfillInitialCycle: backfillCycleComplete}
	}
	return fake.NewClientBuilder().WithScheme(scheme).WithStatusSubresource(instance).WithObjects(objects...).Build(), instance, statuses
}

func TestInvalidRuntimeObservationDoesNotResetCounters(t *testing.T) {
	c, instance, statuses := runtimeObservationFixture(t)
	pod := &corev1.Pod{}
	if err := c.Get(context.Background(), types.NamespacedName{Name: "test-0", Namespace: "test"}, pod); err != nil {
		t.Fatal(err)
	}
	status := statuses[pod.Name]
	status.FDTimeoutCount, status.PeerConnectionFailureCount = 7, 11
	statuses[pod.Name] = status
	workload := &KuraInstanceReconciler{Client: c, Scheme: c.Scheme(), RuntimeStatusClient: fakeRuntimeStatusClient{statuses: statuses}}
	workload.sampleRuntimeStatuses(context.Background(), instance, []corev1.Pod{*pod})
	key := types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}
	sample := workload.podSamples[key][pod.Name]
	sampledAt := sample.sampledAt
	workload.RuntimeStatusClient = fakeRuntimeStatusClient{err: &runtimeStatusResponseError{cause: errors.New("HTTP 503")}}
	workload.sampleRuntimeStatuses(context.Background(), instance, []corev1.Pod{*pod})
	if !sample.sampledAt.Equal(sampledAt) {
		t.Fatal("invalid response refreshed last successful sample")
	}
	workload.RuntimeStatusClient = fakeRuntimeStatusClient{statuses: statuses}
	workload.sampleRuntimeStatuses(context.Background(), instance, []corev1.Pod{*pod})
	if sample.clampedFDTimeouts() != 7 || sample.clampedPeerFailures() != 11 {
		t.Fatalf("inflated counters: %+v", sample)
	}
}

func TestInvalidRuntimeObservationPreservesLegacyReadinessFallback(t *testing.T) {
	c, instance, _ := runtimeObservationFixture(t)
	pod := &corev1.Pod{}
	if err := c.Get(context.Background(), types.NamespacedName{Name: "test-0", Namespace: "test"}, pod); err != nil {
		t.Fatal(err)
	}
	pod.CreationTimestamp = metav1.NewTime(time.Now().Add(-time.Hour))
	workload := &KuraInstanceReconciler{Client: c, RuntimeStatusClient: fakeRuntimeStatusClient{err: &runtimeStatusResponseError{cause: errors.New("HTTP 503")}}}
	pods := []corev1.Pod{*pod}
	fresh := workload.sampleRuntimeStatuses(context.Background(), instance, pods)
	healthy, caughtUp := primaryPodHealthFromSamples(instance, pods, fresh, time.Now())
	if !healthy[pod.Name] || caughtUp[pod.Name] {
		t.Fatal("invalid response changed legacy readiness fallback", healthy, caughtUp)
	}
}
