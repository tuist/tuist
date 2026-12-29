package controllers

import (
	"context"
	"testing"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
)

type stubDemotedRetirer struct {
	stubConnectionRetirer
	calls *[]string
}

func (s stubDemotedRetirer) RetireDemoted(_ context.Context, pod corev1.Pod, _ string, incarnation, demotion string, _ map[string][]byte) (int, error) {
	*s.calls = append(*s.calls, pod.Name+"/"+incarnation+"/"+demotion)
	return 1, nil
}

func TestDemotedPrimaryRetiresItsConnectionsOnceTheServiceMoved(t *testing.T) {
	f := newResizeHoldFixture(600)
	instance := f.instance
	pods := []*corev1.Pod{f.servingPod(0, "600m"), f.servingPod(1, "600m")}
	for i, pod := range pods {
		pod.Status.PodIP = []string{"10.0.0.1", "10.0.0.2"}[i]
	}
	former, next := pods[1], pods[0]
	service := &corev1.Service{
		ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace},
		Spec:       corev1.ServiceSpec{Selector: primaryServiceSelector(instance, former.Name)},
	}
	endpoints := &corev1.Endpoints{
		ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace},
		Subsets:    []corev1.EndpointSubset{{Addresses: []corev1.EndpointAddress{{IP: former.Status.PodIP, TargetRef: &corev1.ObjectReference{Name: former.Name}}}}},
	}
	secret := &corev1.Secret{ObjectMeta: metav1.ObjectMeta{Name: peerTLSSecretName(instance), Namespace: instance.Namespace}}
	c := fake.NewClientBuilder().WithScheme(meshTestScheme(t)).WithObjects(former, next, service, endpoints, secret).Build()
	var calls []string
	r := &KuraInstanceReconciler{Client: c, PublicConnectionRetirer: stubDemotedRetirer{calls: &calls}}
	ctx := context.Background()
	samples := map[string]runtimeStatus{
		former.Name: {ConnectionIncarnation: "current-boot", DemotedConnectionRetirement: true},
		next.Name:   {ConnectionIncarnation: "other-boot", DemotedConnectionRetirement: true},
	}
	list := func() []corev1.Pod {
		var out []corev1.Pod
		for _, pod := range pods {
			current := &corev1.Pod{}
			if err := c.Get(ctx, client.ObjectKeyFromObject(pod), current); err != nil {
				t.Fatal(err)
			}
			out = append(out, *current)
		}
		return out
	}

	// Primary selection moves the role; the pod is marked before the Service moves.
	if err := r.markDemotedPrimary(ctx, instance, list(), next.Name); err != nil {
		t.Fatal(err)
	}
	demotion := list()[1].Annotations[demotedConnectionsAnnotation]
	if demotion == "" {
		t.Fatal("demoted primary was not marked")
	}
	// The Endpoints still lead to the former primary, so its clients would
	// reconnect to it.
	if !r.retireDemotedPrimaryConnections(ctx, instance, list(), next.Name, samples) || len(calls) != 0 {
		t.Fatalf("retired before the Service moved: %v", calls)
	}
	endpoints.Subsets[0].Addresses[0] = corev1.EndpointAddress{IP: next.Status.PodIP, TargetRef: &corev1.ObjectReference{Name: next.Name}}
	if err := c.Update(ctx, endpoints); err != nil {
		t.Fatal(err)
	}
	if r.retireDemotedPrimaryConnections(ctx, instance, list(), next.Name, samples) {
		t.Fatal("demotion still pending after retirement")
	}
	if want := former.Name + "/current-boot/" + demotion; len(calls) != 1 || calls[0] != want {
		t.Fatalf("calls %v, want %s", calls, want)
	}
	if list()[1].Annotations[demotedConnectionsAnnotation] != "" {
		t.Fatal("annotation kept after retirement")
	}
	// The Service already names the new primary, so a later pass marks nothing.
	service.Spec.Selector = primaryServiceSelector(instance, next.Name)
	if err := c.Update(ctx, service); err != nil {
		t.Fatal(err)
	}
	if err := r.markDemotedPrimary(ctx, instance, list(), next.Name); err != nil {
		t.Fatal(err)
	}
	if list()[1].Annotations[demotedConnectionsAnnotation] != "" {
		t.Fatal("marked a pod that is no longer routed")
	}
}

func TestDemotionWithoutRetirementIsDropped(t *testing.T) {
	f := newResizeHoldFixture(600)
	for _, tc := range []struct {
		name    string
		primary string
		status  runtimeStatus
	}{
		{"promoted again", "kura-acme-eu-east-1-1", runtimeStatus{ConnectionIncarnation: "current-boot", DemotedConnectionRetirement: true}},
		{"older release", "kura-acme-eu-east-1-0", runtimeStatus{ConnectionIncarnation: "current-boot"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			pod := f.servingPod(1, "600m")
			pod.Status.PodIP = "10.0.0.2"
			pod.Annotations = map[string]string{demotedConnectionsAnnotation: metav1.Now().UTC().Format("2006-01-02T15:04:05.999999999Z07:00")}
			c := fake.NewClientBuilder().WithScheme(meshTestScheme(t)).WithObjects(pod).Build()
			var calls []string
			r := &KuraInstanceReconciler{Client: c, PublicConnectionRetirer: stubDemotedRetirer{calls: &calls}}
			if r.retireDemotedPrimaryConnections(context.Background(), f.instance, []corev1.Pod{*pod}, tc.primary, map[string]runtimeStatus{pod.Name: tc.status}) {
				t.Fatal("demotion kept pending")
			}
			current := &corev1.Pod{}
			if err := c.Get(context.Background(), client.ObjectKeyFromObject(pod), current); err != nil {
				t.Fatal(err)
			}
			if len(calls) != 0 || current.Annotations[demotedConnectionsAnnotation] != "" {
				t.Fatalf("calls %v, annotations %v", calls, current.Annotations)
			}
		})
	}
}
