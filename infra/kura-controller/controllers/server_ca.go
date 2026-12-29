package controllers

import (
	"net/url"
	"strings"

	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
	corev1 "k8s.io/api/core/v1"
)

const (
	serverCAVolume    = "server-internal-ca"
	serverCADirectory = "/etc/tuist/server-internal-ca"
	// The image's system bundle. Naming it keeps the public roots: once either
	// variable is set, Kura's native trust (rustls-native-certs) reads only the
	// paths they name.
	systemCertFile = "/etc/ssl/certs/ca-certificates.crt"
)

// configureServerCA lets an instance trust the server's internal CA
// (server.internalTLS in the tuist chart) when, and only when, the server hands
// it an https in-cluster control-plane URL. An instance on the plaintext URL
// renders exactly what it did before, so setting the flag rolls nothing; the
// server's move to the TLS URL (and its revert) is a single template change,
// rolled behind the primary handoff like any other.
func (r *KuraInstanceReconciler) configureServerCA(instance *kurav1alpha1.KuraInstance, template *corev1.PodTemplateSpec) {
	if r.ServerCAConfigMap == "" || !usesInternalTLSControlPlane(instance.Spec.ExtraEnv) {
		return
	}
	for i := range template.Spec.Containers {
		container := &template.Spec.Containers[i]
		if container.Name != kuraContainerName {
			continue
		}
		for _, env := range []corev1.EnvVar{{Name: "SSL_CERT_FILE", Value: systemCertFile}, {Name: "SSL_CERT_DIR", Value: serverCADirectory}} {
			if !hasEnvVar(container.Env, env.Name) {
				container.Env = append(container.Env, env)
			}
		}
		container.VolumeMounts = append(container.VolumeMounts, corev1.VolumeMount{Name: serverCAVolume, MountPath: serverCADirectory, ReadOnly: true})
	}
	template.Spec.Volumes = append(template.Spec.Volumes, corev1.Volume{
		Name: serverCAVolume,
		VolumeSource: corev1.VolumeSource{ConfigMap: &corev1.ConfigMapVolumeSource{
			LocalObjectReference: corev1.LocalObjectReference{Name: r.ServerCAConfigMap},
			Items:                []corev1.KeyToPath{{Key: "ca.crt", Path: "ca.crt"}},
		}},
	})
}

// usesInternalTLSControlPlane reports whether the server points the instance
// at a Service in the cluster over https. A public https URL (self-hosted or
// local regions) is verified with public roots and needs no internal CA.
func usesInternalTLSControlPlane(env []corev1.EnvVar) bool {
	for _, envVar := range env {
		if envVar.Name != "KURA_CONTROL_PLANE_URL" && envVar.Name != "KURA_AUTH_TUIST_URL" {
			continue
		}
		parsed, err := url.Parse(envVar.Value)
		if err != nil || parsed.Scheme != "https" {
			continue
		}
		host := strings.TrimSuffix(parsed.Hostname(), ".")
		if strings.HasSuffix(host, ".svc") || strings.HasSuffix(host, ".svc.cluster.local") {
			return true
		}
	}
	return false
}
