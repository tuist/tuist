package controllers

import (
	"context"
	"fmt"
	"testing"

	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	clientgoscheme "k8s.io/client-go/kubernetes/scheme"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
)

func TestSpreadUnplaceable(t *testing.T) {
	const pool = "node.cluster.x-k8s.io/pool"
	node := func(name, value string, mutate ...func(*corev1.Node)) corev1.Node {
		n := corev1.Node{
			ObjectMeta: metav1.ObjectMeta{Name: name, Labels: map[string]string{pool: "kura-ca-east", "kubernetes.io/hostname": name, "tuist.dev/rack-storage": value}},
			Status:     corev1.NodeStatus{Conditions: []corev1.NodeCondition{{Type: corev1.NodeReady, Status: corev1.ConditionTrue}}},
		}
		for _, m := range mutate {
			m(&n)
		}
		return n
	}
	cordoned := func(n *corev1.Node) { n.Spec.Unschedulable = true }
	notReady := func(n *corev1.Node) { n.Status.Conditions[0].Status = corev1.ConditionFalse }
	evacuating := func(n *corev1.Node) { n.Annotations = map[string]string{EvacuateNodeAnnotation: "true"} }
	otherPool := func(n *corev1.Node) { n.Labels[pool] = "general" }
	for _, tt := range []struct {
		name  string
		key   string
		nodes []corev1.Node
		want  bool
	}{
		{name: "one host for two replicas", key: "kubernetes.io/hostname", nodes: []corev1.Node{node("a", "x")}, want: true},
		{name: "two hosts", key: "kubernetes.io/hostname", nodes: []corev1.Node{node("a", "x"), node("b", "y")}},
		{name: "second host cordoned", key: "kubernetes.io/hostname", nodes: []corev1.Node{node("a", "x"), node("b", "y", cordoned)}, want: true},
		{name: "second host not ready", key: "kubernetes.io/hostname", nodes: []corev1.Node{node("a", "x"), node("b", "y", notReady)}, want: true},
		{name: "second host evacuating", key: "kubernetes.io/hostname", nodes: []corev1.Node{node("a", "x"), node("b", "y", evacuating)}, want: true},
		{name: "second host outside the pool", key: "kubernetes.io/hostname", nodes: []corev1.Node{node("a", "x"), node("b", "y", otherPool)}, want: true},
		{name: "two hosts sharing one spread value", key: "tuist.dev/rack-storage", nodes: []corev1.Node{node("a", "x"), node("b", "x")}, want: true},
		{name: "two spread values", key: "tuist.dev/rack-storage", nodes: []corev1.Node{node("a", "x"), node("b", "y")}},
		{name: "no spread required", nodes: []corev1.Node{node("a", "x")}},
	} {
		t.Run(tt.name, func(t *testing.T) {
			instance := &kurav1alpha1.KuraInstance{Spec: kurav1alpha1.KuraInstanceSpec{
				Replicas:                 ptr(int32(2)),
				NodeSelector:             map[string]string{pool: "kura-ca-east"},
				ReplicaSpreadTopologyKey: tt.key,
			}}
			if got := spreadUnplaceable(instance, tt.nodes); got != tt.want {
				t.Fatalf("spreadUnplaceable = %t, want %t", got, tt.want)
			}
		})
	}
}

// A paused StatefulSet stops the fleet rollout unless the operator also marks
// it, and a mark left behind on a set that is not paused hides nothing. The
// mark has to survive the controller's own StatefulSet writes, and a storage
// change must neither hide the hold, leave it stale, nor lift the pause.
func TestReconcilePublishesOnlyAnAnnotatedPauseAsAnImageHold(t *testing.T) {
	onDelete := appsv1.StatefulSetUpdateStrategy{Type: appsv1.OnDeleteStatefulSetStrategyType}
	partitioned := appsv1.StatefulSetUpdateStrategy{
		Type:          appsv1.RollingUpdateStatefulSetStrategyType,
		RollingUpdate: &appsv1.RollingUpdateStatefulSetStrategy{Partition: ptr(int32(2))},
	}
	hold := map[string]string{"kura.tuist.dev/operator-image-hold": "true"}
	for _, tt := range []struct {
		name        string
		strategy    appsv1.StatefulSetUpdateStrategy
		annotations map[string]string
		updated     bool
		storageSize string
		published   string
		want        string
	}{
		{name: "annotated OnDelete", strategy: onDelete, annotations: hold, want: "OperatorHold"},
		{name: "annotated partition", strategy: partitioned, annotations: hold, want: "OperatorHold"},
		{name: "OnDelete alone", strategy: onDelete},
		{name: "annotation set to false", strategy: onDelete, annotations: map[string]string{"kura.tuist.dev/operator-image-hold": "false"}},
		{name: "annotated without a pause", strategy: appsv1.StatefulSetUpdateStrategy{Type: appsv1.RollingUpdateStatefulSetStrategyType}, annotations: hold},
		{name: "every replica updated and ready", strategy: onDelete, annotations: hold, updated: true},
		{name: "annotated with the controller's own hold", strategy: onDelete, annotations: map[string]string{
			"kura.tuist.dev/operator-image-hold": "true", resizeRolloutHoldAnnotation: "true",
		}},
		{name: "annotated with claims to replace", strategy: onDelete, annotations: hold, storageSize: "80Gi", want: "OperatorHold"},
		{name: "annotated with only the claim template to change", strategy: onDelete, annotations: hold, storageSize: "36Gi", want: "OperatorHold"},
		{name: "pause lifted with claims to replace", strategy: appsv1.StatefulSetUpdateStrategy{Type: appsv1.RollingUpdateStatefulSetStrategyType}, annotations: hold, storageSize: "80Gi", published: "OperatorHold"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			ctx := context.Background()
			scheme := runtime.NewScheme()
			if err := clientgoscheme.AddToScheme(scheme); err != nil {
				t.Fatal(err)
			}
			if err := kurav1alpha1.AddToScheme(scheme); err != nil {
				t.Fatal(err)
			}
			instance := &kurav1alpha1.KuraInstance{
				ObjectMeta: metav1.ObjectMeta{Name: "kura-tuist-eu-1", Namespace: "kura"},
				Spec: kurav1alpha1.KuraInstanceSpec{
					AccountHandle: "tuist", TenantID: "tuist", Region: "eu", Image: "ghcr.io/tuist/kura:new", Replicas: ptr(int32(2)), StorageSize: "40Gi",
				},
			}
			c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance).
				WithStatusSubresource(instance, &appsv1.StatefulSet{}).Build()
			r := &KuraInstanceReconciler{Client: c, Scheme: scheme}
			key := client.ObjectKeyFromObject(instance)
			reconcile := func() {
				t.Helper()
				if _, err := r.Reconcile(ctx, ctrl.Request{NamespacedName: key}); err != nil {
					t.Fatal(err)
				}
			}
			reconcile()

			sts := &appsv1.StatefulSet{}
			if err := c.Get(ctx, key, sts); err != nil {
				t.Fatal(err)
			}
			sts.Spec.UpdateStrategy = tt.strategy
			for name, value := range tt.annotations {
				metav1.SetMetaDataAnnotation(&sts.ObjectMeta, name, value)
			}
			if err := c.Update(ctx, sts); err != nil {
				t.Fatal(err)
			}
			sts.Status = appsv1.StatefulSetStatus{
				ObservedGeneration: sts.Generation, Replicas: 2, ReadyReplicas: 1, UpdatedReplicas: 1, CurrentRevision: "old", UpdateRevision: "new",
			}
			if tt.updated {
				sts.Status.ReadyReplicas, sts.Status.UpdatedReplicas = 2, 2
			}
			if err := c.Status().Update(ctx, sts); err != nil {
				t.Fatal(err)
			}
			for ordinal := range 2 {
				claim := dataVolumeClaim(instance)
				claim.Name = fmt.Sprintf("data-%s-%d", instance.Name, ordinal)
				claim.Namespace = instance.Namespace
				claim.Labels = selectorLabels(instance)
				if err := c.Create(ctx, &claim); err != nil {
					t.Fatal(err)
				}
			}
			live := &kurav1alpha1.KuraInstance{}
			if err := c.Get(ctx, key, live); err != nil {
				t.Fatal(err)
			}
			live.Status.ImageHold = tt.published
			if err := c.Status().Update(ctx, live); err != nil {
				t.Fatal(err)
			}
			if tt.storageSize != "" {
				live.Spec.StorageSize = tt.storageSize
				if err := c.Update(ctx, live); err != nil {
					t.Fatal(err)
				}
			}
			reconcile()
			reconcile()

			if tt.want != "" {
				if err := c.Get(ctx, key, sts); err != nil {
					t.Fatal(err)
				}
				if !operatorImageHeld(sts) {
					t.Fatalf("the operator's pause was lifted: strategy %v, annotations %v", sts.Spec.UpdateStrategy, sts.Annotations)
				}
			}
			got := &kurav1alpha1.KuraInstance{}
			if err := c.Get(ctx, key, got); err != nil {
				t.Fatal(err)
			}
			if got.Status.ImageHold != tt.want {
				t.Fatalf("imageHold = %q (phase %s: %s), want %q", got.Status.ImageHold, got.Status.Phase, got.Status.Message, tt.want)
			}
			if tt.updated && got.Status.Phase != "Ready" {
				t.Fatalf("phase = %q (%s), want Ready", got.Status.Phase, got.Status.Message)
			}
		})
	}
}
