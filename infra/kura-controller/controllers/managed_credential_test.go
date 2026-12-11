package controllers

import (
	"context"
	"testing"

	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	clientgoscheme "k8s.io/client-go/kubernetes/scheme"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
)

// The same vector is asserted by the server's ManagedCredentialsTest; it was
// computed independently with Python's hmac module.
const managedCredentialVector = "iYcWrdsCz-L-ocTis0UtmEKhz5obfBMgGNRAbskcHyA"

// HMAC-SHA256("fleet-analytics", "tuist.kura.analytics-signing-key.v1:acme"),
// also computed with Python's hmac module and asserted by the server's
// KuraAnalyticsSigningTest.
const analyticsSigningKeyVector = "623G7QGjTFN3z_qAzSMaaNX6ZfZlbRuh3DQs34oFCsI"

func TestManagedCredentialReplacesTheFleetCredentialInThePod(t *testing.T) {
	ctx := context.Background()
	scheme := runtime.NewScheme()
	_ = clientgoscheme.AddToScheme(scheme)
	_ = kurav1alpha1.AddToScheme(scheme)
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: "kura-acme-eu-west", Namespace: "kura", UID: "uid"},
		Spec: kurav1alpha1.KuraInstanceSpec{
			TenantID: "acme",
			Image:    "kura:1",
			ExtraEnv: []corev1.EnvVar{{Name: controlPlaneClientIDKey, Value: "fleet-client"}},
		},
	}
	shared := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: sharedSecretsName, Namespace: "kura"},
		Data:       map[string][]byte{controlPlaneClientIDKey: []byte("fleet-client"), controlPlaneClientSecretKey: []byte("fleet-secret"), analyticsSigningKey: []byte("fleet-analytics"), "KURA_AUTH_JWT_PUBLIC_KEY": []byte("public-pem")},
	}
	c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance, shared).Build()
	r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

	enabled, err := r.reconcileManagedCredentials(ctx, instance)
	if err != nil {
		t.Fatal(err)
	}
	secret := &corev1.Secret{}
	if err := c.Get(ctx, types.NamespacedName{Name: "kura-acme-eu-west-credentials", Namespace: "kura"}, secret); err != nil {
		t.Fatal(err)
	}
	if got := string(secret.Data[controlPlaneClientIDKey]); got != "managed_acme" {
		t.Fatalf("client id = %q", got)
	}
	if got := string(secret.Data[controlPlaneClientSecretKey]); got != managedCredentialVector {
		t.Fatalf("client secret = %q", got)
	}
	if got := string(secret.Data[analyticsSigningKey]); got != analyticsSigningKeyVector {
		t.Fatalf("analytics signing key = %q", got)
	}
	if got := string(secret.Data["KURA_AUTH_JWT_PUBLIC_KEY"]); got != "public-pem" {
		t.Fatalf("shared key not carried over: %q", got)
	}
	for key, value := range secret.Data {
		if string(value) == "fleet-secret" || string(value) == "fleet-analytics" {
			t.Fatalf("instance Secret holds the fleet root under %s", key)
		}
	}
	if len(secret.OwnerReferences) != 1 || secret.OwnerReferences[0].UID != "uid" {
		t.Fatalf("owner = %+v", secret.OwnerReferences)
	}

	template := podTemplate(instance, "", "production", "", false, false, false)
	applyManagedCredentials(&template, instance, enabled)
	container := template.Spec.Containers[0]
	// The kubelet may read every Secret a pod references, so the pod must
	// reference no Secret that holds the root.
	if len(container.EnvFrom) != 1 || container.EnvFrom[0].SecretRef == nil || container.EnvFrom[0].SecretRef.Name != "kura-acme-eu-west-credentials" {
		t.Fatalf("envFrom = %+v", container.EnvFrom)
	}
	for _, variable := range container.Env {
		if variable.Name == controlPlaneClientIDKey || variable.Name == controlPlaneClientSecretKey {
			t.Fatalf("explicit %s would shadow the derived credential: %+v", variable.Name, variable)
		}
		if ref := variable.ValueFrom; ref != nil && ref.SecretKeyRef != nil && ref.SecretKeyRef.Name == sharedSecretsName {
			t.Fatalf("%s still reads %s", variable.Name, sharedSecretsName)
		}
	}
}

func TestManagedCredentialLeavesThePodAloneWithoutATenant(t *testing.T) {
	if data := managedCredentialData(map[string][]byte{controlPlaneClientSecretKey: []byte("x")}, &kurav1alpha1.KuraInstance{}); data != nil {
		t.Fatalf("derived without a tenant: %v", data)
	}
	instance := &kurav1alpha1.KuraInstance{Spec: kurav1alpha1.KuraInstanceSpec{Image: "kura:1"}}
	template := podTemplate(instance, "", "", "", false, false, false)
	applyManagedCredentials(&template, instance, false)
	if from := template.Spec.Containers[0].EnvFrom; len(from) != 1 || from[0].SecretRef.Name != sharedSecretsName {
		t.Fatalf("envFrom changed without an instance Secret: %+v", from)
	}
}
