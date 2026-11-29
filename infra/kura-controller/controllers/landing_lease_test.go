package controllers

import (
	"context"
	"fmt"
	"testing"
	"time"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	clientgoscheme "k8s.io/client-go/kubernetes/scheme"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"

	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
)

// The landing check reads free capacity without reserving it, so two colocated
// instances reconciled together can both see room for one more replica on the
// same host and both empty their standby. The scheduler then places one
// replacement and leaves the other Pending with its warm copy already gone.
// One move per pool is in flight until its replacement's volume is bound.
func TestSpreadMovesLandOneAtATimePerPool(t *testing.T) {
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	const namespace = "kura"
	pool := map[string]string{"node.cluster.x-k8s.io/pool": "kura-test"}
	spread := func(name string) *kurav1alpha1.KuraInstance {
		return &kurav1alpha1.KuraInstance{
			ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: namespace},
			Spec: kurav1alpha1.KuraInstanceSpec{
				Replicas: ptr(int32(2)), StorageSize: "40Gi",
				ReplicaSpreadTopologyKey: corev1.LabelHostname, NodeSelector: pool,
			},
		}
	}
	box := func(name string) *corev1.Node {
		labels := map[string]string{corev1.LabelHostname: name}
		for k, v := range pool {
			labels[k] = v
		}
		return &corev1.Node{
			ObjectMeta: metav1.ObjectMeta{Name: name, Labels: labels},
			Status:     corev1.NodeStatus{Conditions: []corev1.NodeCondition{{Type: corev1.NodeReady, Status: corev1.ConditionTrue}}},
		}
	}
	// colocated renders an instance with both replicas serving from box-a and
	// ordinal 1 as the primary.
	colocated := func(name string) []client.Object {
		instance := spread(name)
		objects := []client.Object{
			instance,
			&appsv1.StatefulSet{
				ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: namespace},
				Spec: appsv1.StatefulSetSpec{VolumeClaimTemplates: []corev1.PersistentVolumeClaim{{
					ObjectMeta: metav1.ObjectMeta{Name: "data"},
					Spec: corev1.PersistentVolumeClaimSpec{Resources: corev1.VolumeResourceRequirements{
						Requests: corev1.ResourceList{corev1.ResourceStorage: resource.MustParse("40Gi")},
					}},
				}}},
			},
			&corev1.Service{
				ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: namespace},
				Spec:       corev1.ServiceSpec{Selector: primaryServiceSelector(instance, name+"-1")},
			},
		}
		for ordinal := 0; ordinal < 2; ordinal++ {
			pv := fmt.Sprintf("pv-%s-%d", name, ordinal)
			objects = append(objects,
				&corev1.Pod{
					ObjectMeta: metav1.ObjectMeta{Name: fmt.Sprintf("%s-%d", name, ordinal), Namespace: namespace, Labels: selectorLabels(instance)},
					Spec:       corev1.PodSpec{NodeName: "box-a", NodeSelector: pool},
					Status:     corev1.PodStatus{Phase: corev1.PodRunning, Conditions: []corev1.PodCondition{{Type: corev1.PodReady, Status: corev1.ConditionTrue}}},
				},
				&corev1.PersistentVolumeClaim{
					ObjectMeta: metav1.ObjectMeta{Name: fmt.Sprintf("data-%s-%d", name, ordinal), Namespace: namespace, Labels: selectorLabels(instance), UID: types.UID(pv)},
					Spec: corev1.PersistentVolumeClaimSpec{VolumeName: pv, Resources: corev1.VolumeResourceRequirements{
						Requests: corev1.ResourceList{corev1.ResourceStorage: resource.MustParse("40Gi")},
					}},
					Status: corev1.PersistentVolumeClaimStatus{Phase: corev1.ClaimBound},
				},
				&corev1.PersistentVolume{
					ObjectMeta: metav1.ObjectMeta{Name: pv},
					Spec: corev1.PersistentVolumeSpec{NodeAffinity: &corev1.VolumeNodeAffinity{Required: &corev1.NodeSelector{
						NodeSelectorTerms: []corev1.NodeSelectorTerm{{MatchExpressions: []corev1.NodeSelectorRequirement{{
							Key: corev1.LabelHostname, Operator: corev1.NodeSelectorOpIn, Values: []string{"box-a"},
						}}}},
					}}},
				},
			)
		}
		return objects
	}
	statuses := fakeRuntimeStatusClient{statuses: map[string]runtimeStatus{}}
	for _, name := range []string{"kura-first", "kura-second"} {
		for ordinal := 0; ordinal < 2; ordinal++ {
			statuses.statuses[fmt.Sprintf("%s-%d", name, ordinal)] = runtimeStatus{Ready: true, State: "serving", BackfillInitialCycle: backfillCycleComplete}
		}
	}
	fixture := func(extra ...client.Object) client.Client {
		objects := append([]client.Object{box("box-a"), box("box-b")}, colocated("kura-first")...)
		objects = append(objects, colocated("kura-second")...)
		objects = append(objects, extra...)
		return fake.NewClientBuilder().WithScheme(scheme).WithObjects(objects...).WithStatusSubresource(&corev1.PersistentVolumeClaim{}).Build()
	}
	exists := func(t *testing.T, c client.Client, obj client.Object) bool {
		t.Helper()
		err := c.Get(context.Background(), types.NamespacedName{Name: obj.GetName(), Namespace: obj.GetNamespace()}, obj)
		if err != nil && !apierrors.IsNotFound(err) {
			t.Fatal(err)
		}
		return err == nil
	}
	standbyKept := func(t *testing.T, c client.Client, name string) bool {
		t.Helper()
		return exists(t, c, &corev1.PersistentVolumeClaim{ObjectMeta: metav1.ObjectMeta{Name: "data-" + name + "-0", Namespace: namespace}}) &&
			exists(t, c, &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Name: name + "-0", Namespace: namespace}})
	}

	t.Run("holds a second move until the first one lands", func(t *testing.T) {
		c := fixture()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme, RuntimeStatusClient: statuses}
		if _, err := r.reconcileDataStorageResize(context.Background(), spread("kura-first")); err != nil {
			t.Fatal(err)
		}
		if standbyKept(t, c, "kura-first") {
			t.Fatal("expected the first instance's standby to move")
		}
		if _, err := r.reconcileDataStorageResize(context.Background(), spread("kura-second")); err != nil {
			t.Fatal(err)
		}
		if !standbyKept(t, c, "kura-second") {
			t.Fatal("the second standby must wait while the first move has not landed")
		}

		// The first replacement's claim binds a new volume once the scheduler
		// places its pod, and from then on its pod counts against the host.
		landed := &corev1.PersistentVolumeClaim{
			ObjectMeta: metav1.ObjectMeta{Name: "data-kura-first-0", Namespace: namespace, UID: "landed"},
			Spec:       corev1.PersistentVolumeClaimSpec{VolumeName: "pv-landed"},
		}
		if err := c.Create(context.Background(), landed); err != nil {
			t.Fatal(err)
		}
		if _, err := r.reconcileDataStorageResize(context.Background(), spread("kura-second")); err != nil {
			t.Fatal(err)
		}
		if standbyKept(t, c, "kura-second") {
			t.Fatal("expected the second standby to move once the first one landed")
		}
	})

	// A restarted controller has no record of the move in flight. A recent
	// unscheduled replica in the same pool is that move.
	t.Run("holds behind an unscheduled replica after a restart", func(t *testing.T) {
		pending := &corev1.Pod{
			ObjectMeta: metav1.ObjectMeta{Name: "kura-other-0", Namespace: namespace, CreationTimestamp: metav1.NewTime(time.Now()), Labels: map[string]string{"app.kubernetes.io/instance": "kura-other"}},
			Spec:       corev1.PodSpec{NodeSelector: pool, Containers: []corev1.Container{{Name: kuraContainerName}}},
			Status:     corev1.PodStatus{Phase: corev1.PodPending},
		}
		c := fixture(pending)
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme, RuntimeStatusClient: statuses}
		if _, err := r.reconcileDataStorageResize(context.Background(), spread("kura-second")); err != nil {
			t.Fatal(err)
		}
		if !standbyKept(t, c, "kura-second") {
			t.Fatal("the standby must wait for another instance's unscheduled replica in its pool")
		}
	})
}
