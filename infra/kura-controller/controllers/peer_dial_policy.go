package controllers

import (
	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
	corev1 "k8s.io/api/core/v1"
)

// peerDialPolicyEnv keeps a managed Kura pod from opening peer connections to
// non-public addresses outside its own deployment (TUIST-X8-06): `audit`
// counts and logs them (`kura_peer_dial_refusals_total`), `enforce` refuses
// them. See kura/crates/kura-core/src/peer_dial.rs.
const peerDialPolicyEnv = "KURA_PEER_DIAL_POLICY"

// ValidPeerDialPolicy reports whether the controller's --peer-dial-policy is
// usable: empty (off), audit or enforce.
func ValidPeerDialPolicy(policy string) bool {
	return policy == "" || policy == "audit" || policy == "enforce"
}

// configurePeerDialPolicy adopts the controller's policy only on a new
// StatefulSet or an ordinary runtime image change, and otherwise keeps the live
// template's value, so enabling the policy or moving it from audit to enforce
// never rolls every Kura pod by itself. Node-local pods resolve no cluster names,
// so they get no policy, and an instance's ExtraEnv always wins.
func (r *KuraInstanceReconciler) configurePeerDialPolicy(instance *kurav1alpha1.KuraInstance, template, previous *corev1.PodTemplateSpec) {
	if hasEnvVar(instance.Spec.ExtraEnv, peerDialPolicyEnv) {
		return
	}
	value := r.PeerDialPolicy
	if instance.Spec.NodeLocalNetwork != nil {
		value = ""
	}
	for _, container := range previous.Spec.Containers {
		if container.Name == kuraContainerName && container.Image == instance.Spec.Image {
			value, _ = envValue(container.Env, peerDialPolicyEnv)
		}
	}
	if value == "" {
		return
	}
	for i := range template.Spec.Containers {
		if template.Spec.Containers[i].Name == kuraContainerName {
			template.Spec.Containers[i].Env = append(template.Spec.Containers[i].Env, corev1.EnvVar{Name: peerDialPolicyEnv, Value: value})
		}
	}
}

func envValue(env []corev1.EnvVar, name string) (string, bool) {
	for _, e := range env {
		if e.Name == name {
			return e.Value, true
		}
	}
	return "", false
}
