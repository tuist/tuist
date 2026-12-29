package controllers

import (
	"testing"

	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
	corev1 "k8s.io/api/core/v1"
)

func peerDialTemplate(image string, env ...corev1.EnvVar) *corev1.PodTemplateSpec {
	return &corev1.PodTemplateSpec{Spec: corev1.PodSpec{Containers: []corev1.Container{{Name: kuraContainerName, Image: image, Env: env}}}}
}

// The policy rides on image changes so that turning it on, or moving it from
// audit to enforce, never rolls every Kura pod by itself.
func TestPeerDialPolicyIsAdoptedOnlyWithAnImageChange(t *testing.T) {
	audit := corev1.EnvVar{Name: peerDialPolicyEnv, Value: "audit"}
	cases := []struct {
		name     string
		policy   string
		instance kurav1alpha1.KuraInstanceSpec
		previous *corev1.PodTemplateSpec
		want     string
	}{
		{"new StatefulSet adopts it", "audit", kurav1alpha1.KuraInstanceSpec{Image: "kura:2"}, &corev1.PodTemplateSpec{}, "audit"},
		{"an image change adopts the current value", "enforce", kurav1alpha1.KuraInstanceSpec{Image: "kura:2"}, peerDialTemplate("kura:1", audit), "enforce"},
		{"the same image without it stays without it", "audit", kurav1alpha1.KuraInstanceSpec{Image: "kura:1"}, peerDialTemplate("kura:1"), ""},
		{"the same image keeps its value", "enforce", kurav1alpha1.KuraInstanceSpec{Image: "kura:1"}, peerDialTemplate("kura:1", audit), "audit"},
		{"turning it off waits for an image change", "", kurav1alpha1.KuraInstanceSpec{Image: "kura:1"}, peerDialTemplate("kura:1", audit), "audit"},
		{"node-local pods get none", "audit", kurav1alpha1.KuraInstanceSpec{Image: "kura:2", NodeLocalNetwork: &kurav1alpha1.NodeLocalNetwork{}}, peerDialTemplate("kura:1"), ""},
		{"an ExtraEnv override wins", "audit", kurav1alpha1.KuraInstanceSpec{Image: "kura:2", ExtraEnv: []corev1.EnvVar{{Name: peerDialPolicyEnv, Value: "enforce"}}}, peerDialTemplate("kura:1"), ""},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			r := &KuraInstanceReconciler{PeerDialPolicy: tc.policy}
			instance := &kurav1alpha1.KuraInstance{Spec: tc.instance}
			template := peerDialTemplate(tc.instance.Image)
			r.configurePeerDialPolicy(instance, template, tc.previous)
			got, _ := envValue(template.Spec.Containers[0].Env, peerDialPolicyEnv)
			if got != tc.want {
				t.Fatalf("%s = %q, want %q", peerDialPolicyEnv, got, tc.want)
			}
		})
	}
}
