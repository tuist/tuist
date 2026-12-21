package controllers

import (
	"reflect"
	"testing"

	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
)

func TestServerCAMountsOnlyForAnInternalTLSControlPlane(t *testing.T) {
	render := func(configMap, url string) corev1.PodTemplateSpec {
		instance := &kurav1alpha1.KuraInstance{ObjectMeta: metav1.ObjectMeta{Name: "kura-tuist-eu-west"}}
		instance.Spec.ExtraEnv = []corev1.EnvVar{{Name: "KURA_CONTROL_PLANE_URL", Value: url}, {Name: "KURA_AUTH_TUIST_URL", Value: url}}
		template := podTemplate(instance, "", "production", "", false, false, true)
		(&KuraInstanceReconciler{ServerCAConfigMap: configMap}).configureServerCA(instance, &template)
		return template
	}
	plain := "http://tuist-tuist-server.tuist.svc.cluster.local.:80"
	internal := "https://tuist-tuist-server.tuist.svc.cluster.local"

	// Setting the flag must not roll instances still on plaintext or on a
	// public URL, and the URL alone mounts nothing without the flag.
	for _, unchanged := range []struct{ configMap, url string }{
		{"tuist-tuist-server-internal-ca", plain},
		{"tuist-tuist-server-internal-ca", "https://tuist.dev"},
		{"", internal},
	} {
		if got, want := render(unchanged.configMap, unchanged.url), render("", unchanged.url); !reflect.DeepEqual(got, want) {
			t.Fatalf("%+v changed the pod template", unchanged)
		}
	}

	template := render("tuist-tuist-server-internal-ca", internal)
	container := template.Spec.Containers[0]
	env := map[string]string{}
	for _, envVar := range container.Env {
		env[envVar.Name] = envVar.Value
	}
	// Both variables: with only SSL_CERT_DIR, Kura would drop the public roots
	// its Sentry, OTLP and remote-asset clients verify against.
	if env["SSL_CERT_FILE"] != "/etc/ssl/certs/ca-certificates.crt" || env["SSL_CERT_DIR"] != serverCADirectory {
		t.Fatalf("trust env = %q, %q", env["SSL_CERT_FILE"], env["SSL_CERT_DIR"])
	}
	mounted := false
	for _, mount := range container.VolumeMounts {
		mounted = mounted || (mount.Name == serverCAVolume && mount.MountPath == serverCADirectory && mount.ReadOnly)
	}
	sourced := false
	for _, volume := range template.Spec.Volumes {
		sourced = sourced || (volume.Name == serverCAVolume && volume.ConfigMap != nil && volume.ConfigMap.Name == "tuist-tuist-server-internal-ca")
	}
	if !mounted || !sourced {
		t.Fatalf("CA mounted=%v sourced=%v", mounted, sourced)
	}
}
