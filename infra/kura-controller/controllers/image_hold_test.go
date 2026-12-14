package controllers

import (
	"testing"

	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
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
