package controllers

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"math/big"
	"reflect"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/go-logr/logr/funcr"
	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	networkingv1 "k8s.io/api/networking/v1"
	policyv1 "k8s.io/api/policy/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	clientgoscheme "k8s.io/client-go/kubernetes/scheme"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
	"sigs.k8s.io/controller-runtime/pkg/client/interceptor"
	"sigs.k8s.io/controller-runtime/pkg/event"
	"sigs.k8s.io/controller-runtime/pkg/log"

	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
)

func TestKuraInstanceReconcileDeletionStopsPodsOnTeardownGrace(t *testing.T) {
	ctx := context.Background()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	replicas := int32(2)
	now := metav1.Now()
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{
			Name:              "kura-tuist-eu-1",
			Namespace:         "kura",
			Finalizers:        []string{KuraInstanceFinalizer},
			DeletionTimestamp: &now,
		},
		Spec: kurav1alpha1.KuraInstanceSpec{
			AccountHandle: "tuist",
			TenantID:      "tuist",
			Region:        "eu",
			Image:         "ghcr.io/tuist/kura:0.5.3",
			Replicas:      &replicas,
			StorageSize:   "20Gi",
		},
	}
	sibling := instance.DeepCopy()
	sibling.Name = "kura-tuist-eu-2"
	statefulSet := &appsv1.StatefulSet{ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace}}
	pod := func(owner *kurav1alpha1.KuraInstance, ordinal int) *corev1.Pod {
		return &corev1.Pod{ObjectMeta: metav1.ObjectMeta{
			Name:      fmt.Sprintf("%s-%d", owner.Name, ordinal),
			Namespace: owner.Namespace,
			Labels:    selectorLabels(owner),
		}}
	}

	graces := map[string]int64{}
	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().
			WithScheme(scheme).
			WithObjects(instance, statefulSet, pod(instance, 0), pod(instance, 1), pod(sibling, 0)).
			WithStatusSubresource(instance).
			WithInterceptorFuncs(interceptor.Funcs{
				Delete: func(ctx context.Context, c client.WithWatch, obj client.Object, opts ...client.DeleteOption) error {
					if _, ok := obj.(*corev1.Pod); ok {
						options := &client.DeleteOptions{}
						options.ApplyOptions(opts)
						if options.GracePeriodSeconds == nil {
							t.Fatalf("pod %s deleted without a grace period", obj.GetName())
						}
						graces[obj.GetName()] = *options.GracePeriodSeconds
					}
					return c.Delete(ctx, obj, opts...)
				},
			}).
			Build(),
		Scheme: scheme,
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	if err := reconciler.Get(ctx, client.ObjectKeyFromObject(statefulSet), &appsv1.StatefulSet{}); !apierrors.IsNotFound(err) {
		t.Fatalf("expected the StatefulSet to be deleted before its pods, got %v", err)
	}
	want := map[string]int64{
		"kura-tuist-eu-1-0": teardownTerminationGraceSeconds,
		"kura-tuist-eu-1-1": teardownTerminationGraceSeconds,
	}
	if !reflect.DeepEqual(graces, want) {
		t.Fatalf("expected only the deleted instance's pods on the teardown grace, got %v", graces)
	}
	if err := reconciler.Get(ctx, client.ObjectKeyFromObject(pod(sibling, 0)), &corev1.Pod{}); err != nil {
		t.Fatalf("expected the sibling instance's pod to survive, got %v", err)
	}
}

func TestKuraInstanceDesiredStateChangedPredicate(t *testing.T) {
	p := kuraInstanceDesiredStateChangedPredicate()
	oldInstance := &kurav1alpha1.KuraInstance{ObjectMeta: metav1.ObjectMeta{Generation: 4}}

	statusOnly := oldInstance.DeepCopy()
	statusOnly.Status.Phase = "Ready"
	if p.Update(event.UpdateEvent{ObjectOld: oldInstance, ObjectNew: statusOnly}) {
		t.Fatal("status-only updates must not trigger an immediate reconcile")
	}

	specChanged := oldInstance.DeepCopy()
	specChanged.Generation++
	if !p.Update(event.UpdateEvent{ObjectOld: oldInstance, ObjectNew: specChanged}) {
		t.Fatal("specification changes must trigger an immediate reconcile")
	}

	deleting := oldInstance.DeepCopy()
	now := metav1.Now()
	deleting.DeletionTimestamp = &now
	if !p.Update(event.UpdateEvent{ObjectOld: oldInstance, ObjectNew: deleting}) {
		t.Fatal("deletion must trigger an immediate reconcile even when generation is unchanged")
	}
}

func TestReplaceUnreadyPodsForImageChange(t *testing.T) {
	ctx := context.Background()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{
			Name:      "kura-tuist-eu-1",
			Namespace: "kura",
			Annotations: map[string]string{
				unreadyPodsReplacedForImageAnnotation: "ghcr.io/tuist/kura:0.5.2",
			},
		},
		Spec: kurav1alpha1.KuraInstanceSpec{
			AccountHandle: "tuist",
			Region:        "eu",
			Image:         "ghcr.io/tuist/kura:0.5.3",
		},
	}
	podLabels := selectorLabels(instance)
	oldUnready := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Name: instance.Name + "-0", Namespace: instance.Namespace, Labels: podLabels},
		Spec: corev1.PodSpec{Containers: []corev1.Container{{
			Name:  "kura",
			Image: "ghcr.io/tuist/kura:0.5.2",
		}}},
	}
	oldReady := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Name: instance.Name + "-1", Namespace: instance.Namespace, Labels: podLabels},
		Spec: corev1.PodSpec{Containers: []corev1.Container{{
			Name:  "kura",
			Image: "ghcr.io/tuist/kura:0.5.2",
		}}},
		Status: corev1.PodStatus{Conditions: []corev1.PodCondition{{
			Type:   corev1.PodReady,
			Status: corev1.ConditionTrue,
		}}},
	}
	newUnready := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Name: instance.Name + "-2", Namespace: instance.Namespace, Labels: podLabels},
		Spec: corev1.PodSpec{Containers: []corev1.Container{{
			Name:  "kura",
			Image: "ghcr.io/tuist/kura:0.5.3",
		}}},
	}
	sts := probeTestStatefulSet(instance, 2)
	sts.Spec.Template.Spec.Containers = []corev1.Container{{Name: "kura", Image: instance.Spec.Image}}

	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().
			WithScheme(scheme).
			WithObjects(instance, sts, oldUnready, oldReady, newUnready).
			Build(),
		Scheme: scheme,
	}

	if err := reconciler.replaceUnreadyPodsForImageChange(ctx, instance); err != nil {
		t.Fatal(err)
	}

	deleted := &corev1.Pod{}
	err := reconciler.Get(ctx, types.NamespacedName{Name: oldUnready.Name, Namespace: oldUnready.Namespace}, deleted)
	if !apierrors.IsNotFound(err) {
		t.Fatalf("expected unready pod on the previous image to be deleted, got %v", err)
	}
	for _, pod := range []*corev1.Pod{oldReady, newUnready} {
		got := &corev1.Pod{}
		if err := reconciler.Get(ctx, types.NamespacedName{Name: pod.Name, Namespace: pod.Namespace}, got); err != nil {
			t.Fatalf("expected pod %s to remain: %v", pod.Name, err)
		}
	}

	gotInstance := &kurav1alpha1.KuraInstance{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, gotInstance); err != nil {
		t.Fatal(err)
	}
	if got := gotInstance.Annotations[unreadyPodsReplacedForImageAnnotation]; got != instance.Spec.Image {
		t.Fatalf("expected handled image annotation %q, got %q", instance.Spec.Image, got)
	}
}

// Adding a key to kura-shared-secrets has to reach running pods. envFrom is
// resolved at pod start, so a Secret edit alone would leave every existing node
// on its old environment indefinitely. The pod template carries the Secret's
// resourceVersion, so editing it changes the template and the StatefulSet rolls;
// the Secret watch in SetupWithManager is what schedules the reconcile that
// recomputes it.
func TestSharedSecretChangeRollsKuraPods(t *testing.T) {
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
			AccountHandle:    "tuist",
			TenantID:         "tuist",
			Region:           "eu",
			Image:            "ghcr.io/tuist/kura:0.5.2",
			PublicHost:       "tuist-eu-1.kura.tuist.dev",
			IngressClassName: "kura-eu-west",
			StorageClassName: "hcloud-volumes",
		},
	}
	sharedSecret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: sharedSecretsName, Namespace: instance.Namespace, ResourceVersion: "12345"},
	}

	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).
			WithObjects(instance, sharedSecret).WithStatusSubresource(instance).Build(),
		Scheme:            scheme,
		GRPCClusterIssuer: "letsencrypt-prod",
		Environment:       "canary",
	}
	request := ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}

	if _, err := reconciler.Reconcile(ctx, request); err != nil {
		t.Fatal(err)
	}
	before := &appsv1.StatefulSet{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, before); err != nil {
		t.Fatal(err)
	}
	if got := before.Spec.Template.Annotations[sharedSecretsRVAnnotation]; got != "12345" {
		t.Fatalf("expected the pod template to carry the shared secret resource version, got %q", got)
	}

	// What ESO does when the cache-token public key lands in the Secret.
	stored := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: sharedSecretsName, Namespace: instance.Namespace}, stored); err != nil {
		t.Fatal(err)
	}
	stored.StringData = map[string]string{"KURA_AUTH_JWT_PUBLIC_KEY": "-----BEGIN PUBLIC KEY-----"}
	if err := reconciler.Update(ctx, stored); err != nil {
		t.Fatal(err)
	}

	if _, err := reconciler.Reconcile(ctx, request); err != nil {
		t.Fatal(err)
	}
	after := &appsv1.StatefulSet{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, after); err != nil {
		t.Fatal(err)
	}

	if after.Spec.Template.Annotations[sharedSecretsRVAnnotation] == before.Spec.Template.Annotations[sharedSecretsRVAnnotation] {
		t.Fatal("expected the pod template to change so the StatefulSet rolls and pods pick up the new environment")
	}

	// And the Secret watch is what makes that reconcile happen at all.
	requests := reconciler.kuraInstancesForSharedSecret(ctx, stored)
	if len(requests) != 1 || requests[0].NamespacedName != request.NamespacedName {
		t.Fatalf("expected the shared secret to enqueue its instances, got %v", requests)
	}
}

func TestKuraInstanceReconcileCreatesWorkloadResources(t *testing.T) {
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
			AccountHandle:    "tuist",
			TenantID:         "tuist",
			Region:           "eu",
			Image:            "ghcr.io/tuist/kura:0.5.2",
			PublicHost:       "tuist-eu-1.kura.tuist.dev",
			IngressClassName: "kura-eu-west",
			StorageClassName: "hcloud-volumes",
		},
	}
	legacyIngress := &networkingv1.Ingress{ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace}}
	sharedSecret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: sharedSecretsName, Namespace: instance.Namespace, ResourceVersion: "12345"},
	}

	reconciler := &KuraInstanceReconciler{
		Client:             fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance, legacyIngress, sharedSecret).WithStatusSubresource(instance).Build(),
		Scheme:             scheme,
		GRPCClusterIssuer:  "letsencrypt-prod",
		OTLPTracesEndpoint: "http://k8s-monitoring-alloy-receiver.observability.svc.cluster.local.:4318/v1/traces",
		Environment:        "canary",
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	service := &corev1.Service{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, service); err != nil {
		t.Fatal(err)
	}
	if service.Spec.Type != corev1.ServiceTypeClusterIP {
		t.Fatalf("expected public service to be a ClusterIP backend for regional Kura ingress, got %q", service.Spec.Type)
	}
	if service.Spec.ExternalTrafficPolicy != "" {
		t.Fatalf("expected no external traffic policy on ClusterIP backend, got %q", service.Spec.ExternalTrafficPolicy)
	}
	if got := len(service.Spec.Ports); got != 3 {
		t.Fatalf("expected backend service to expose the co-hosted cache, peer and gateway gRPC ports, got %d", got)
	}
	if got := service.Spec.Ports[0].TargetPort.StrVal; got != "http" {
		t.Fatalf("expected public ingress backend service to target the co-hosted cache port, got %q", got)
	}
	if got := service.Spec.Ports[1].TargetPort.StrVal; got != "peer" {
		t.Fatalf("expected backend service to expose peer, got %q", got)
	}
	if got := service.Spec.Ports[2]; got.Name != "grpc" || got.Port != gatewayGRPCPort || got.TargetPort.StrVal != "grpc" {
		t.Fatalf("expected backend service to expose the gateway gRPC port, got %#v", got)
	}
	if len(service.Annotations) != 0 {
		t.Fatalf("expected no per-customer LoadBalancer annotations on backend service, got %v", service.Annotations)
	}

	publicCert := &unstructured.Unstructured{}
	publicCert.SetGroupVersionKind(certificateGVK())
	if err := reconciler.Get(ctx, types.NamespacedName{Name: publicTLSSecretName(instance), Namespace: instance.Namespace}, publicCert); err != nil {
		t.Fatalf("expected cert-manager Certificate for the public host to be created: %v", err)
	}
	if got, _, _ := unstructured.NestedString(publicCert.Object, "spec", "issuerRef", "name"); got != "letsencrypt-prod" {
		t.Fatalf("expected public Certificate ClusterIssuer ref, got %q", got)
	}
	if got, _, _ := unstructured.NestedStringSlice(publicCert.Object, "spec", "dnsNames"); len(got) != 1 || got[0] != "tuist-eu-1.kura.tuist.dev" {
		t.Fatalf("expected public Certificate dnsNames to include the regional public host, got %v", got)
	}

	ingress := &networkingv1.Ingress{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, ingress); err != nil {
		t.Fatalf("expected public regional Kura ingress to be created: %v", err)
	}
	if ingress.Spec.IngressClassName == nil || *ingress.Spec.IngressClassName != "kura-eu-west" {
		t.Fatalf("expected public ingress class kura-eu-west, got %v", ingress.Spec.IngressClassName)
	}
	if got := ingress.Spec.TLS[0].SecretName; got != publicTLSSecretName(instance) {
		t.Fatalf("expected public ingress to terminate with cert-manager Secret, got %q", got)
	}
	if got := ingress.Spec.Rules[0].Host; got != "tuist-eu-1.kura.tuist.dev" {
		t.Fatalf("expected public ingress host, got %q", got)
	}
	backend := ingress.Spec.Rules[0].HTTP.Paths[0].Backend.Service
	if backend == nil || backend.Name != instance.Name || backend.Port.Name != "http" {
		t.Fatalf("expected public ingress to route to %s:http, got %#v", instance.Name, backend)
	}
	if got := ingress.Annotations["nginx.ingress.kubernetes.io/proxy-request-buffering"]; got != "off" {
		t.Fatalf("expected request buffering disabled for streaming uploads, got %q", got)
	}
	if got := ingress.Annotations["nginx.ingress.kubernetes.io/proxy-body-size"]; got != "0" {
		t.Fatalf("expected unlimited public ingress body size, got %q", got)
	}

	pdb := &policyv1.PodDisruptionBudget{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, pdb); err != nil {
		t.Fatal(err)
	}
	if got := pdb.Spec.MinAvailable.IntVal; got != 2 {
		t.Fatalf("expected PDB minAvailable 2, got %d", got)
	}
	if got := pdb.Spec.Selector.MatchLabels["app.kubernetes.io/instance"]; got != instance.Name {
		t.Fatalf("expected PDB selector to match instance, got %q", got)
	}

	// The controller used to render a script into a ConfigMap and mount it.
	configMap := &corev1.ConfigMap{}
	configMapErr := reconciler.Get(ctx, types.NamespacedName{Name: "kura-tuist-eu-1-extension", Namespace: instance.Namespace}, configMap)
	if !apierrors.IsNotFound(configMapErr) {
		t.Fatalf("expected no extension ConfigMap, got %v", configMapErr)
	}

	sts := &appsv1.StatefulSet{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, sts); err != nil {
		t.Fatal(err)
	}
	if got := *sts.Spec.Replicas; got != 3 {
		t.Fatalf("expected default replicas, got %d", got)
	}
	container := sts.Spec.Template.Spec.Containers[0]
	env := map[string]string{}
	for _, envVar := range container.Env {
		env[envVar.Name] = envVar.Value
	}
	// Kura authorizes natively and is configured through the instance's
	// extraEnv, so the controller injects nothing for it of its own.
	if _, ok := env["KURA_EXTENSION_ENABLED"]; ok {
		t.Fatal("expected no extension env because Kura authorizes natively")
	}
	if _, ok := env["KURA_EXTENSION_SCRIPT_PATH"]; ok {
		t.Fatal("expected no extension script path because Kura authorizes natively")
	}
	if _, ok := env["KURA_PUBLIC_TLS_CERT_PATH"]; ok {
		t.Fatal("expected public TLS cert env to be absent because regional Kura ingress terminates TLS")
	}
	if _, ok := env["KURA_PUBLIC_TLS_KEY_PATH"]; ok {
		t.Fatal("expected public TLS key env to be absent because regional Kura ingress terminates TLS")
	}
	if _, ok := env["KURA_HTTPS_PORT"]; ok {
		t.Fatal("expected KURA_HTTPS_PORT to be absent because Kura no longer exposes a public TLS port")
	}
	if got := env["KURA_NODE_URL"]; got != "https://$(POD_NAME).kura-tuist-eu-1-headless.$(POD_NAMESPACE).svc.cluster.local:7443" {
		t.Fatalf("expected peer node URL to use mTLS, got %q", got)
	}
	if env["KURA_INTERNAL_TLS_CA_CERT_PATH"] == "" ||
		env["KURA_INTERNAL_TLS_CERT_PATH"] == "" ||
		env["KURA_INTERNAL_TLS_KEY_PATH"] == "" {
		t.Fatal("expected internal peer mTLS env paths to be configured")
	}
	if got := env[otlpTracesEndpointEnvVar]; got != "http://k8s-monitoring-alloy-receiver.observability.svc.cluster.local.:4318/v1/traces" {
		t.Fatalf("expected default OTLP traces endpoint, got %q", got)
	}
	if got := env[environmentEnvVar]; got != "canary" {
		t.Fatalf("expected deployment environment, got %q", got)
	}
	for name, expected := range map[string]string{
		snapshotCacheMaxBytesEnvVar:       "67108864",
		manifestCacheMaxBytesEnvVar:       "33554432",
		metadataStoreReadCacheBytesEnvVar: "33554432",
	} {
		if got := env[name]; got != expected {
			t.Fatalf("expected managed cache default %s=%s, got %q", name, expected, got)
		}
	}
	// The write-buffer pool must stay unset so the process derives it from the
	// pod's memory limit. Pinning it to 32 MiB is what let a single write burst
	// saturate a pool built with allow_stall=true and block every writer inside
	// RocksDB (#12556).
	if _, pinned := env["KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES"]; pinned {
		t.Fatal("expected the metadata-store write-buffer pool to be left auto-derived")
	}
	peerMountFound := false
	for _, mount := range container.VolumeMounts {
		if mount.Name == "public-tls" {
			t.Fatal("expected public TLS secret not to be mounted into the kura container")
		}
		if mount.Name == peerTLSVolumeName && mount.ReadOnly {
			peerMountFound = true
		}
	}
	if !peerMountFound {
		t.Fatal("expected peer mTLS secret to be mounted into the kura container")
	}
	peerSecret := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: peerTLSSecretName(instance), Namespace: instance.Namespace}, peerSecret); err != nil {
		t.Fatalf("expected per-instance peer mTLS Secret to be created: %v", err)
	}
	if !peerTLSSecretDataValid(peerSecret.Data, instance, nil) {
		t.Fatal("expected generated peer mTLS Secret to contain a valid CA, certificate, and key")
	}
	block, _ := pem.Decode(peerSecret.Data[peerTLSCertFile])
	if block == nil {
		t.Fatal("expected peer certificate PEM")
	}
	peerCert, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		t.Fatalf("expected peer certificate to parse: %v", err)
	}
	if got := peerCert.DNSNames[0]; got != "*.kura-tuist-eu-1-headless.kura.svc.cluster.local" {
		t.Fatalf("expected peer certificate to cover StatefulSet pod DNS names, got %q", got)
	}
	publicPortFound := false
	for _, port := range container.Ports {
		if port.Name == "https" {
			publicPortFound = true
			break
		}
	}
	if publicPortFound {
		t.Fatal("expected https container port to stay absent because regional Kura ingress terminates TLS")
	}
	for _, name := range []string{
		"KURA_FILE_DESCRIPTOR_POOL_SIZE",
		"KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS",
		"KURA_SEGMENT_HANDLE_CACHE_SIZE",
		"KURA_MEMORY_SOFT_LIMIT_BYTES",
		"KURA_MEMORY_HARD_LIMIT_BYTES",
		"KURA_MAX_KEYVALUE_BYTES",
		"KURA_METADATA_STORE_MAX_OPEN_FILES",
		"KURA_METADATA_STORE_MAX_BACKGROUND_JOBS",
	} {
		if _, ok := env[name]; ok {
			t.Fatalf("expected %s to be derived from the runtime cgroup, but the controller set it explicitly", name)
		}
	}
	if container.Lifecycle == nil || container.Lifecycle.PreStop == nil || container.Lifecycle.PreStop.Exec == nil {
		t.Fatal("expected preStop exec hook to be configured")
	}
	if grace := sts.Spec.Template.Spec.TerminationGracePeriodSeconds; grace == nil || *grace < drainCompletionTimeoutMs/1000+preStopDelaySeconds {
		t.Fatalf("expected terminationGracePeriodSeconds to cover the drain budget, got %v", grace)
	}
	if grace := container.LivenessProbe.TerminationGracePeriodSeconds; grace == nil || *grace != livenessTerminationGraceSeconds {
		t.Fatalf("expected liveness probe grace to be %d seconds, got %v", livenessTerminationGraceSeconds, grace)
	}
	if serviceLinks := sts.Spec.Template.Spec.EnableServiceLinks; serviceLinks == nil || *serviceLinks {
		t.Fatal("expected service-link environment injection to be disabled")
	}
	if len(container.EnvFrom) == 0 || container.EnvFrom[0].SecretRef == nil || container.EnvFrom[0].SecretRef.Name != sharedSecretsName {
		t.Fatalf("expected envFrom to reference %q Secret", sharedSecretsName)
	}
	if container.EnvFrom[0].SecretRef.Optional == nil || !*container.EnvFrom[0].SecretRef.Optional {
		t.Fatal("expected shared secret envFrom to be optional so a missing Secret does not crash the pod")
	}
	if got := container.Resources.Requests.Cpu().String(); got != "100m" {
		t.Fatalf("expected cold-start CPU request, got %q", got)
	}
	if got := container.Resources.Requests.Memory().String(); got != "2Gi" {
		t.Fatalf("expected default memory request, got %q", got)
	}
	if got := container.Resources.Limits.Memory().String(); got != "4Gi" {
		t.Fatalf("expected default memory limit, got %q", got)
	}
	// Kura sizes its anonymous-memory admission budget from the floor, so the
	// floor has to reach the container: requests.memory is not otherwise visible
	// inside a pod. A resourceFieldRef naming a container the pod does not have
	// fails admission, and a divisor other than 1 would silently round the value,
	// so both are pinned.
	var memoryFloor *corev1.EnvVar
	for i := range container.Env {
		if container.Env[i].Name == "KURA_MEMORY_FLOOR_BYTES" {
			memoryFloor = &container.Env[i]
		}
	}
	if memoryFloor == nil || memoryFloor.ValueFrom == nil || memoryFloor.ValueFrom.ResourceFieldRef == nil {
		t.Fatal("expected KURA_MEMORY_FLOOR_BYTES from a resourceFieldRef; without it Kura sizes its anon budget from the ceiling")
	}
	if ref := memoryFloor.ValueFrom.ResourceFieldRef; ref.ContainerName != kuraContainerName ||
		ref.Resource != "requests.memory" || ref.Divisor.String() != "1" {
		t.Fatalf("expected requests.memory of %q with divisor 1, got %q/%q divisor %q",
			kuraContainerName, ref.ContainerName, ref.Resource, ref.Divisor.String())
	}
	if _, ok := sts.Spec.Template.Annotations["kubernetes.io/ingress-bandwidth"]; ok {
		t.Fatal("expected no default ingress bandwidth annotation")
	}
	if got := sts.Spec.Template.Annotations["prometheus.io/scrape"]; got != "true" {
		t.Fatalf("expected Prometheus scrape annotation, got %q", got)
	}
	if got := sts.Spec.Template.Annotations["prometheus.io/port-name"]; got != "http" {
		t.Fatalf("expected Prometheus port-name annotation, got %q", got)
	}
	if got := sts.Spec.Template.Annotations["prometheus.io/path"]; got != "/metrics" {
		t.Fatalf("expected Prometheus path annotation, got %q", got)
	}
	if got := sts.Spec.Template.Annotations[sharedSecretsRVAnnotation]; got != "12345" {
		t.Fatalf("expected shared secrets resource version annotation, got %q", got)
	}
	if got := sts.Spec.Template.Spec.NodeSelector["node.cluster.x-k8s.io/pool"]; got != "kura" {
		t.Fatalf("expected kura node pool selector, got %q", got)
	}
	// An account's pods co-locate on one box (preferred pod-affinity), not spread.
	if sts.Spec.Template.Spec.TopologySpreadConstraints != nil {
		t.Fatalf("instance pods must co-locate on one box, not carry a spread constraint")
	}
	pref := sts.Spec.Template.Spec.Affinity.PodAffinity.PreferredDuringSchedulingIgnoredDuringExecution
	if got := len(pref); got != 1 {
		t.Fatalf("expected one preferred pod-affinity term to co-locate the instance's pods, got %d", got)
	}
	if got := pref[0].PodAffinityTerm.TopologyKey; got != "kubernetes.io/hostname" {
		t.Fatalf("expected hostname co-location topology, got %q", got)
	}
	if got := pref[0].PodAffinityTerm.LabelSelector.MatchLabels["app.kubernetes.io/instance"]; got != sts.Name {
		t.Fatalf("expected the affinity to select the instance's own pods (%q), got %q", sts.Name, got)
	}
	if got := sts.Spec.Template.Labels["tuist.dev/account"]; got != "tuist" {
		t.Fatalf("expected pod template account label, got %q", got)
	}
	if got := sts.Spec.Template.Labels["tuist.dev/region"]; got != "eu" {
		t.Fatalf("expected pod template region label, got %q", got)
	}
	if got := env["KURA_TMP_DIR"]; got != "/var/cache/kura/tmp" {
		t.Fatalf("expected KURA_TMP_DIR to use the persistent data volume, got %q", got)
	}
	for _, mount := range container.VolumeMounts {
		if mount.Name == "tmp" || mount.MountPath == "/tmp/kura" {
			t.Fatalf("expected no tmp emptyDir mount, got %v", mount)
		}
	}
	for i := range sts.Spec.Template.Spec.Volumes {
		if sts.Spec.Template.Spec.Volumes[i].Name == "tmp" {
			t.Fatal("expected no tmp emptyDir volume")
		}
	}
	retention := sts.Spec.PersistentVolumeClaimRetentionPolicy
	if retention == nil {
		t.Fatal("expected PVC retention policy to be set")
	}
	if retention.WhenDeleted != appsv1.DeletePersistentVolumeClaimRetentionPolicyType {
		t.Fatalf("expected whenDeleted=Delete (clean up on destroy), got %q", retention.WhenDeleted)
	}
	if retention.WhenScaled != appsv1.RetainPersistentVolumeClaimRetentionPolicyType {
		t.Fatalf("expected whenScaled=Retain (preserve cache on scale-down), got %q", retention.WhenScaled)
	}
	if got := sts.Spec.VolumeClaimTemplates[0].Labels["tuist.dev/account"]; got != "tuist" {
		t.Fatalf("expected PVC account label, got %q", got)
	}
	if got := sts.Spec.VolumeClaimTemplates[0].Labels["tuist.dev/region"]; got != "eu" {
		t.Fatalf("expected PVC region label, got %q", got)
	}
	if got := *sts.Spec.VolumeClaimTemplates[0].Spec.StorageClassName; got != "hcloud-volumes" {
		t.Fatalf("expected storage class, got %q", got)
	}
	if got := sts.Spec.VolumeClaimTemplates[0].Spec.Resources.Requests.Storage().String(); got != "200Gi" {
		t.Fatalf("expected PVC size, got %q", got)
	}

	policy := &networkingv1.NetworkPolicy{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, policy); err != nil {
		t.Fatalf("expected NetworkPolicy to be created: %v", err)
	}
	if got := policy.Spec.PodSelector.MatchLabels["app.kubernetes.io/instance"]; got != instance.Name {
		t.Fatalf("expected NetworkPolicy to select this instance's pods, got %q", got)
	}
	if len(policy.Spec.Ingress) != 3 {
		t.Fatalf("expected NetworkPolicy to have 3 ingress rules, got %d", len(policy.Spec.Ingress))
	}
	peerPorts := policy.Spec.Ingress[1].Ports
	if got := peerPorts[0].Port.StrVal; got != "peer" {
		t.Fatalf("expected same-account NetworkPolicy rule to expose peer, got %q", got)
	}
	if got := policy.Spec.Ingress[1].From[0].PodSelector.MatchLabels["tuist.dev/account"]; got != "tuist" {
		t.Fatalf("expected same-account NetworkPolicy peer selector, got %q", got)
	}
	ingressPorts := policy.Spec.Ingress[2].Ports
	if len(policy.Spec.Ingress[2].From) != 1 || policy.Spec.Ingress[2].From[0].NamespaceSelector == nil {
		t.Fatalf("expected regional Kura ingress NetworkPolicy rule to allow cluster namespaces, got %v", policy.Spec.Ingress[2].From)
	}
	if len(ingressPorts) != 2 {
		t.Fatalf("expected regional Kura ingress NetworkPolicy rule to expose the co-hosted cache and gateway gRPC ports, got %d ports", len(ingressPorts))
	}
	if got := ingressPorts[0].Port.StrVal; got != "http" {
		t.Fatalf("expected regional Kura ingress NetworkPolicy rule to expose http, got %q", got)
	}
	if got := ingressPorts[1].Port.StrVal; got != "grpc" {
		t.Fatalf("expected regional Kura ingress NetworkPolicy rule to expose grpc, got %q", got)
	}
}

func TestKuraInstanceReconcilePeerTLSSecretCreatesValidMaterial(t *testing.T) {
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
			AccountHandle: "tuist",
			TenantID:      "tuist",
			Region:        "eu",
			Image:         "ghcr.io/tuist/kura:0.5.2",
		},
	}
	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance).Build(),
		Scheme: scheme,
	}

	if err := reconciler.reconcilePeerTLSSecret(ctx, instance); err != nil {
		t.Fatal(err)
	}

	secret := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: peerTLSSecretName(instance), Namespace: instance.Namespace}, secret); err != nil {
		t.Fatalf("expected peer TLS Secret to be created: %v", err)
	}
	if secret.Type != corev1.SecretTypeOpaque {
		t.Fatalf("expected opaque Secret, got %q", secret.Type)
	}
	if !peerTLSSecretDataValid(secret.Data, instance, nil) {
		t.Fatal("expected generated peer TLS data to validate")
	}
	if got := secret.Labels["tuist.dev/account"]; got != "tuist" {
		t.Fatalf("expected account label, got %q", got)
	}
	if len(secret.OwnerReferences) != 1 || secret.OwnerReferences[0].Name != instance.Name {
		t.Fatalf("expected Secret to be owned by KuraInstance, got %v", secret.OwnerReferences)
	}

	block, _ := pem.Decode(secret.Data[peerTLSCertFile])
	if block == nil {
		t.Fatal("expected peer certificate PEM")
	}
	cert, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		t.Fatalf("expected peer certificate to parse: %v", err)
	}
	if !containsString(cert.DNSNames, "*.kura-tuist-eu-1-headless.kura.svc.cluster.local") {
		t.Fatalf("expected peer certificate SANs to cover StatefulSet pod DNS names, got %v", cert.DNSNames)
	}
	if !containsExtKeyUsage(cert.ExtKeyUsage, x509.ExtKeyUsageServerAuth) ||
		!containsExtKeyUsage(cert.ExtKeyUsage, x509.ExtKeyUsageClientAuth) {
		t.Fatalf("expected peer certificate to support server and client auth, got %v", cert.ExtKeyUsage)
	}
}

func TestKuraInstanceReconcilePeerTLSSecretPreservesValidMaterial(t *testing.T) {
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
			AccountHandle: "tuist",
			TenantID:      "tuist",
			Region:        "eu",
			Image:         "ghcr.io/tuist/kura:0.5.2",
		},
	}
	validData, err := generateSelfSignedPeerTLSSecretData(instance)
	if err != nil {
		t.Fatal(err)
	}
	secret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: peerTLSSecretName(instance), Namespace: instance.Namespace},
		Data:       cloneSecretData(validData),
	}
	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance, secret).Build(),
		Scheme: scheme,
	}

	if err := reconciler.reconcilePeerTLSSecret(ctx, instance); err != nil {
		t.Fatal(err)
	}

	updated := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: peerTLSSecretName(instance), Namespace: instance.Namespace}, updated); err != nil {
		t.Fatal(err)
	}
	if !secretDataEqual(validData, updated.Data) {
		t.Fatal("expected existing valid peer TLS material to be preserved")
	}
}

func TestKuraInstanceReconcilePeerTLSSecretRegeneratesInvalidMaterial(t *testing.T) {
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
			AccountHandle: "tuist",
			TenantID:      "tuist",
			Region:        "eu",
			Image:         "ghcr.io/tuist/kura:0.5.2",
		},
	}
	invalidData := map[string][]byte{
		peerTLSCAFile:   []byte("not a ca"),
		peerTLSCertFile: []byte("not a cert"),
		peerTLSKeyFile:  []byte("not a key"),
	}
	secret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: peerTLSSecretName(instance), Namespace: instance.Namespace},
		Data:       cloneSecretData(invalidData),
	}
	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance, secret).Build(),
		Scheme: scheme,
	}

	if err := reconciler.reconcilePeerTLSSecret(ctx, instance); err != nil {
		t.Fatal(err)
	}

	updated := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: peerTLSSecretName(instance), Namespace: instance.Namespace}, updated); err != nil {
		t.Fatal(err)
	}
	if !peerTLSSecretDataValid(updated.Data, instance, nil) {
		t.Fatal("expected invalid peer TLS material to be regenerated")
	}
	if secretDataEqual(invalidData, updated.Data) {
		t.Fatal("expected regenerated peer TLS material to differ from invalid input")
	}
}

func meshInstance(name, account string) *kurav1alpha1.KuraInstance {
	return &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "kura"},
		Spec: kurav1alpha1.KuraInstanceSpec{
			AccountHandle: account,
			TenantID:      account,
			Region:        "eu",
			Image:         "ghcr.io/tuist/kura:0.5.2",
			Mesh:          true,
		},
	}
}

func meshTestScheme(t *testing.T) *runtime.Scheme {
	t.Helper()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	return scheme
}

func TestKuraInstanceReconcilePeerTLSSecretMeshSignsLeafWithAccountCA(t *testing.T) {
	ctx := context.Background()
	scheme := meshTestScheme(t)

	instance := meshInstance("kura-tuist-eu-1", "tuist")
	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance).Build(),
		Scheme: scheme,
	}
	if err := reconciler.reconcilePeerTLSSecret(ctx, instance); err != nil {
		t.Fatal(err)
	}

	caSecret := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: accountPeerCASecretName(instance), Namespace: instance.Namespace}, caSecret); err != nil {
		t.Fatalf("expected per-account CA Secret to be created: %v", err)
	}
	if len(caSecret.Data[peerCACertFile]) == 0 || len(caSecret.Data[peerCAKeyFile]) == 0 {
		t.Fatal("expected per-account CA Secret to hold a CA cert and key")
	}

	leaf := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: peerTLSSecretName(instance), Namespace: instance.Namespace}, leaf); err != nil {
		t.Fatalf("expected peer leaf Secret to be created: %v", err)
	}
	if !peerTLSSecretDataValid(leaf.Data, instance, caSecret.Data[peerCACertFile]) {
		t.Fatal("expected mesh leaf to validate against the account CA")
	}
	if string(leaf.Data[peerTLSCAFile]) != string(caSecret.Data[peerCACertFile]) {
		t.Fatal("expected leaf Secret to embed the account CA cert")
	}
	block, _ := pem.Decode(leaf.Data[peerTLSCertFile])
	if block == nil {
		t.Fatal("expected leaf certificate PEM")
	}
	cert, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		t.Fatalf("parse leaf certificate: %v", err)
	}
	if !containsString(cert.DNSNames, accountPeerServiceDNSName(instance)) {
		t.Fatalf("expected leaf SANs to cover the account peer Service, got %v", cert.DNSNames)
	}
}

func TestKuraInstanceReconcilePeerTLSSecretMeshSharesAccountCA(t *testing.T) {
	ctx := context.Background()
	scheme := meshTestScheme(t)

	eu := meshInstance("kura-tuist-eu-1", "tuist")
	scw := meshInstance("kura-tuist-scw-1", "tuist")
	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(eu, scw).Build(),
		Scheme: scheme,
	}
	if err := reconciler.reconcilePeerTLSSecret(ctx, eu); err != nil {
		t.Fatal(err)
	}
	if err := reconciler.reconcilePeerTLSSecret(ctx, scw); err != nil {
		t.Fatal(err)
	}

	euLeaf := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: peerTLSSecretName(eu), Namespace: eu.Namespace}, euLeaf); err != nil {
		t.Fatal(err)
	}
	scwLeaf := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: peerTLSSecretName(scw), Namespace: scw.Namespace}, scwLeaf); err != nil {
		t.Fatal(err)
	}
	if string(euLeaf.Data[peerTLSCAFile]) != string(scwLeaf.Data[peerTLSCAFile]) {
		t.Fatal("expected both instances of the account to share one peer CA")
	}

	caSecret := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: accountPeerCASecretName(eu), Namespace: eu.Namespace}, caSecret); err != nil {
		t.Fatal(err)
	}
	// A leaf issued for one instance validates against the shared account
	// CA the other instance also trusts — that is what lets them peer.
	if !peerTLSSecretDataValid(scwLeaf.Data, scw, caSecret.Data[peerCACertFile]) {
		t.Fatal("expected the second instance's leaf to validate against the shared account CA")
	}
}

func TestKuraInstanceReconcilePeerTLSSecretMeshIsolatesAccounts(t *testing.T) {
	ctx := context.Background()
	scheme := meshTestScheme(t)

	alpha := meshInstance("kura-alpha-eu-1", "alpha")
	bravo := meshInstance("kura-bravo-eu-1", "bravo")
	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(alpha, bravo).Build(),
		Scheme: scheme,
	}
	if err := reconciler.reconcilePeerTLSSecret(ctx, alpha); err != nil {
		t.Fatal(err)
	}
	if err := reconciler.reconcilePeerTLSSecret(ctx, bravo); err != nil {
		t.Fatal(err)
	}

	alphaLeaf := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: peerTLSSecretName(alpha), Namespace: alpha.Namespace}, alphaLeaf); err != nil {
		t.Fatal(err)
	}
	bravoCA := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: accountPeerCASecretName(bravo), Namespace: bravo.Namespace}, bravoCA); err != nil {
		t.Fatal(err)
	}
	if string(alphaLeaf.Data[peerTLSCAFile]) == string(bravoCA.Data[peerCACertFile]) {
		t.Fatal("expected different accounts to get different peer CAs")
	}
	// Account alpha's leaf must not chain to account bravo's CA: that is
	// the TLS-layer wall that keeps one account out of another's mesh.
	if peerTLSSecretDataValid(alphaLeaf.Data, alpha, bravoCA.Data[peerCACertFile]) {
		t.Fatal("expected account alpha's leaf to be rejected under account bravo's CA")
	}
	roots := x509.NewCertPool()
	if !roots.AppendCertsFromPEM(bravoCA.Data[peerCACertFile]) {
		t.Fatal("expected bravo CA to parse")
	}
	block, _ := pem.Decode(alphaLeaf.Data[peerTLSCertFile])
	if block == nil {
		t.Fatal("expected alpha leaf PEM")
	}
	cert, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		t.Fatalf("parse alpha leaf: %v", err)
	}
	if _, err := cert.Verify(x509.VerifyOptions{Roots: roots, KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}); err == nil {
		t.Fatal("expected alpha leaf verification under bravo CA to fail")
	}
}

func TestKuraInstanceReconcileCrossRegionAccountPeerService(t *testing.T) {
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
			AccountHandle:     "tuist",
			TenantID:          "tuist",
			Region:            "eu",
			Image:             "ghcr.io/tuist/kura:0.5.2",
			PeerTLSSecretName: "kura-cross-region-peer-tls",
		},
	}
	peerSecret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: "kura-cross-region-peer-tls", Namespace: instance.Namespace},
	}
	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance, peerSecret).WithStatusSubresource(instance).Build(),
		Scheme: scheme,
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	peerService := &corev1.Service{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: accountPeerServiceName(instance), Namespace: instance.Namespace}, peerService); err != nil {
		t.Fatalf("expected account peer headless Service to be created: %v", err)
	}
	if peerService.Spec.ClusterIP != corev1.ClusterIPNone {
		t.Fatalf("expected account peer service to be headless, got %q", peerService.Spec.ClusterIP)
	}
	if got := peerService.Spec.Selector["tuist.dev/account"]; got != "tuist" {
		t.Fatalf("expected account peer service to select all account pods, got %q", got)
	}
	if _, ok := peerService.Spec.Selector[podNameLabel]; ok {
		t.Fatal("expected account peer service not to pin to the public primary pod")
	}
	if got := peerService.Spec.Ports[0].TargetPort.StrVal; got != "peer" {
		t.Fatalf("expected peer service to target the peer port, got %q", got)
	}
	legacyPeerService := &corev1.Service{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: peerServiceName(instance), Namespace: instance.Namespace}, legacyPeerService); !apierrors.IsNotFound(err) {
		t.Fatalf("expected legacy peer LoadBalancer Service to be absent, got %v", err)
	}

	sts := &appsv1.StatefulSet{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, sts); err != nil {
		t.Fatal(err)
	}
	env := map[string]string{}
	for _, envVar := range sts.Spec.Template.Spec.Containers[0].Env {
		env[envVar.Name] = envVar.Value
	}
	if got, ok := env["KURA_PEER_GATEWAY_URL"]; ok {
		t.Fatalf("expected no peer gateway URL env, got %q", got)
	}
	if got, ok := env["KURA_GLOBAL_DISCOVERY_DNS_NAME"]; ok {
		t.Fatalf("expected no global discovery DNS env (in-cluster peers use Local-scope direct dial), got %q", got)
	}
	if got := env["KURA_DISCOVERY_DNS_NAME"]; got != "kura-tuist-peers.kura.svc.cluster.local" {
		t.Fatalf("expected Local discovery to be the account peer Service for a mesh instance, got %q", got)
	}
	peerTLSVolume := volumeByName(sts.Spec.Template.Spec.Volumes, peerTLSVolumeName)
	if peerTLSVolume == nil || peerTLSVolume.Secret == nil {
		t.Fatal("expected peer TLS Secret volume")
	}
	if got := peerTLSVolume.Secret.SecretName; got != "kura-cross-region-peer-tls" {
		t.Fatalf("expected shared peer TLS Secret to be mounted, got %q", got)
	}

	generatedSecret := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name + "-peer-tls", Namespace: instance.Namespace}, generatedSecret); !apierrors.IsNotFound(err) {
		t.Fatalf("expected no generated per-instance peer TLS Secret when a shared Secret is configured, got %v", err)
	}

	policy := &networkingv1.NetworkPolicy{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, policy); err != nil {
		t.Fatal(err)
	}
	// 4 rules: own-pods, same-account peer (podSelector), in-cluster http, and
	// the open peer port for SNATed cross-region peers (this instance peers
	// cross-region, so crossRegionRuntimeEnabled adds it).
	if len(policy.Spec.Ingress) != 4 {
		t.Fatalf("expected NetworkPolicy to include same-account peer rule, got %d rules", len(policy.Spec.Ingress))
	}
	if got := policy.Spec.Ingress[1].Ports[0].Port.StrVal; got != "peer" {
		t.Fatalf("expected same-account NetworkPolicy rule to expose peer port, got %q", got)
	}
	if got := policy.Spec.Ingress[1].From[0].PodSelector.MatchLabels["tuist.dev/account"]; got != "tuist" {
		t.Fatalf("expected same-account NetworkPolicy peer selector, got %q", got)
	}
	if !peerPortOpenFromAnyIP(policy) {
		t.Fatal("expected a cross-region peer instance to allow the peer port from any IP (SNATed peers)")
	}
}

func TestPeerTLSDNSNamesIncludesMeshPublicPeerHost(t *testing.T) {
	instance := meshInstance("kura-tuist-eu-1", "tuist")
	if containsString(peerTLSDNSNames(instance), "peer.tuist.kura.tuist.dev") {
		t.Fatal("did not expect the public peer host in SANs before it is set")
	}

	instance.Spec.MeshPublicPeerHost = "peer.tuist.kura.tuist.dev"
	if !containsString(peerTLSDNSNames(instance), "peer.tuist.kura.tuist.dev") {
		t.Fatalf("expected peer SANs to cover the public peer host, got %v", peerTLSDNSNames(instance))
	}
}

func TestKuraInstanceReconcileMeshPublicPeerExposure(t *testing.T) {
	ctx := context.Background()
	scheme := meshTestScheme(t)

	instance := meshInstance("kura-tuist-eu-1", "tuist")
	instance.Spec.MeshPublicPeerHost = "peer.tuist-eu-west-1.kura.tuist.dev"
	instance.Spec.MeshExternalPeers = []string{"https://kura.acme.example:7443"}
	instance.Spec.MeshPublicPeerLoadBalancerAnnotations = map[string]string{
		"load-balancer.hetzner.cloud/location":      "fsn1",
		"load-balancer.hetzner.cloud/node-selector": "node.cluster.x-k8s.io/pool=kura",
	}
	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance).WithStatusSubresource(instance).Build(),
		Scheme: scheme,
	}
	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	lb := &corev1.Service{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instancePublicPeerServiceName(instance), Namespace: instance.Namespace}, lb); err != nil {
		t.Fatalf("expected public peer Service to be created: %v", err)
	}
	if lb.Spec.Type != corev1.ServiceTypeLoadBalancer {
		t.Fatalf("expected public peer Service to be a LoadBalancer, got %q", lb.Spec.Type)
	}
	if got := lb.Annotations["external-dns.alpha.kubernetes.io/hostname"]; got != instance.Spec.MeshPublicPeerHost {
		t.Fatalf("expected external-dns hostname annotation, got %q", got)
	}
	if got := lb.Annotations["load-balancer.hetzner.cloud/node-selector"]; got != "node.cluster.x-k8s.io/pool=kura" {
		t.Fatalf("expected node-selector annotation to restrict LB targets, got %q", got)
	}
	if got := lb.Annotations["load-balancer.hetzner.cloud/location"]; got != "fsn1" {
		t.Fatalf("expected hcloud location annotation, got %q", got)
	}
	if got := lb.Spec.Selector["app.kubernetes.io/instance"]; got != instance.Name {
		t.Fatalf("expected public peer Service to select only this region's pods, got %q", got)
	}
	if _, ok := lb.Spec.Selector["tuist.dev/account"]; ok {
		t.Fatalf("expected a per-region selector, not an account-wide one")
	}
	if len(lb.OwnerReferences) == 0 || lb.OwnerReferences[0].Name != instance.Name {
		t.Fatalf("expected public peer Service to be owner-referenced to the instance, got %v", lb.OwnerReferences)
	}
	if got := lb.Spec.Ports[0].TargetPort.StrVal; got != "peer" {
		t.Fatalf("expected public peer Service to target the peer port, got %q", got)
	}

	sts := &appsv1.StatefulSet{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, sts); err != nil {
		t.Fatal(err)
	}
	env := map[string]string{}
	for _, envVar := range sts.Spec.Template.Spec.Containers[0].Env {
		env[envVar.Name] = envVar.Value
	}
	if got := env["KURA_PEERS"]; got != "https://kura.acme.example:7443" {
		t.Fatalf("expected KURA_PEERS to seed the self-hosted peer, got %q", got)
	}
	if got := env["KURA_PEER_GATEWAY_URL"]; got != "https://peer.tuist-eu-west-1.kura.tuist.dev:7443" {
		t.Fatalf("expected KURA_PEER_GATEWAY_URL to advertise the public gateway for global discovery, got %q", got)
	}

	policy := &networkingv1.NetworkPolicy{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, policy); err != nil {
		t.Fatal(err)
	}
	publicPeerAllowed := false
	for _, rule := range policy.Spec.Ingress {
		for _, from := range rule.From {
			if from.IPBlock != nil && from.IPBlock.CIDR == "0.0.0.0/0" {
				for _, p := range rule.Ports {
					if p.Port != nil && p.Port.StrVal == "peer" {
						publicPeerAllowed = true
					}
				}
			}
		}
	}
	if !publicPeerAllowed {
		t.Fatal("expected NetworkPolicy to allow the peer port from off-cluster (public peer plane)")
	}

	caSecret := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: accountPeerCASecretName(instance), Namespace: instance.Namespace}, caSecret); err != nil {
		t.Fatal(err)
	}
	leaf := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: peerTLSSecretName(instance), Namespace: instance.Namespace}, leaf); err != nil {
		t.Fatal(err)
	}
	if !peerTLSSecretDataValid(leaf.Data, instance, caSecret.Data[peerCACertFile]) {
		t.Fatal("expected the mesh leaf to validate, including the public peer host SAN")
	}
	block, _ := pem.Decode(leaf.Data[peerTLSCertFile])
	if block == nil {
		t.Fatal("expected leaf certificate PEM")
	}
	cert, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		t.Fatalf("parse leaf certificate: %v", err)
	}
	if !containsString(cert.DNSNames, instance.Spec.MeshPublicPeerHost) {
		t.Fatalf("expected leaf SANs to cover the public peer host, got %v", cert.DNSNames)
	}

	// A non-mesh instance of the SAME account (e.g. a private runner-cache
	// region) must not delete the account-level public peer Service its
	// mesh-enabled sibling owns — otherwise they churn it every reconcile.
	sibling := meshInstance("kura-tuist-scw-1", "tuist")
	sibling.Spec.Mesh = false
	if err := reconciler.Create(ctx, sibling); err != nil {
		t.Fatal(err)
	}
	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: sibling.Name, Namespace: sibling.Namespace}}); err != nil {
		t.Fatal(err)
	}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instancePublicPeerServiceName(instance), Namespace: instance.Namespace}, lb); err != nil {
		t.Fatalf("expected public peer Service to survive a non-mesh sibling's reconcile, got %v", err)
	}
}

func peerPortOpenFromAnyIP(policy *networkingv1.NetworkPolicy) bool {
	for _, rule := range policy.Spec.Ingress {
		for _, from := range rule.From {
			if from.IPBlock == nil || from.IPBlock.CIDR != "0.0.0.0/0" {
				continue
			}
			for _, p := range rule.Ports {
				if p.Port != nil && p.Port.StrVal == "peer" {
					return true
				}
			}
		}
	}
	return false
}

// A mesh region without a public peer host (e.g. a NodePort runner-cache node
// that peers cross-region purely in-cluster) must still open the peer port to
// SNATed traffic: a same-account peer in another region reaches it via
// cross-provider in-cluster pod-to-pod traffic that is SNATed to a node IP, so
// no pod/namespace selector matches. Regression for the wedge where such a node
// silently rejected cross-provider peers on :7443 and never finished bootstrap.
func TestMeshPeerNetworkPolicyOpensPeerPortWithoutPublicHost(t *testing.T) {
	ctx := context.Background()
	scheme := meshTestScheme(t)

	instance := meshInstance("kura-tuist-scw-fr-par", "tuist")
	instance.Spec.MeshPublicPeerHost = "" // NodePort runner-cache node: no public peer LB
	instance.Spec.ExposeNodePort = true
	instance.Spec.ClientCIDRs = []string{"172.16.0.0/22"}

	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance).WithStatusSubresource(instance).Build(),
		Scheme: scheme,
	}
	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	policy := &networkingv1.NetworkPolicy{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, policy); err != nil {
		t.Fatal(err)
	}
	if !peerPortOpenFromAnyIP(policy) {
		t.Fatal("expected a mesh region without a public peer host to still allow the peer port from any IP (cross-provider in-cluster peers arrive SNATed)")
	}
}

func TestMeshPublicPeerServiceIsPerRegion(t *testing.T) {
	ctx := context.Background()
	scheme := meshTestScheme(t)

	eu := meshInstance("kura-tuist-eu-1", "tuist")
	eu.Spec.MeshPublicPeerHost = "peer.tuist-eu-west-1.kura.tuist.dev"
	us := meshInstance("kura-tuist-us-1", "tuist")
	us.Spec.MeshPublicPeerHost = "peer.tuist-us-east-1.kura.tuist.dev"

	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(eu, us).WithStatusSubresource(eu, us).Build(),
		Scheme: scheme,
	}
	for _, in := range []*kurav1alpha1.KuraInstance{eu, us} {
		if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: in.Name, Namespace: in.Namespace}}); err != nil {
			t.Fatal(err)
		}
	}

	// Each region gets its own Service, with its own host and a selector pinned
	// to that region's pods. A shared account-scoped Service would churn the
	// external-dns hostname between regions and cross-route traffic and cert.
	for _, in := range []*kurav1alpha1.KuraInstance{eu, us} {
		lb := &corev1.Service{}
		if err := reconciler.Get(ctx, types.NamespacedName{Name: instancePublicPeerServiceName(in), Namespace: in.Namespace}, lb); err != nil {
			t.Fatalf("expected per-region public peer Service for %s: %v", in.Name, err)
		}
		if got := lb.Annotations["external-dns.alpha.kubernetes.io/hostname"]; got != in.Spec.MeshPublicPeerHost {
			t.Fatalf("expected %s host %q, got %q", in.Name, in.Spec.MeshPublicPeerHost, got)
		}
		if got := lb.Spec.Selector["app.kubernetes.io/instance"]; got != in.Name {
			t.Fatalf("expected %s Service to select its own pods, got %q", in.Name, got)
		}
		// With no pod routable the primary defaults to ordinal 0, and with no
		// eligible standby the primary is the gateway.
		if got := lb.Spec.Selector[podNameLabel]; got != in.Name+"-0" {
			t.Fatalf("expected %s Service to be pinned to the gateway pod, got %q", in.Name, got)
		}
	}

	if instancePublicPeerServiceName(eu) == instancePublicPeerServiceName(us) {
		t.Fatalf("expected distinct per-region Service names")
	}
}

func TestMeshPublicPeerServiceIsTornDownWhenHostCleared(t *testing.T) {
	ctx := context.Background()
	scheme := meshTestScheme(t)

	instance := meshInstance("kura-tuist-eu-1", "tuist")
	instance.Spec.MeshPublicPeerHost = "peer.tuist-eu-west-1.kura.tuist.dev"

	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance).WithStatusSubresource(instance).Build(),
		Scheme: scheme,
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	lb := &corev1.Service{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instancePublicPeerServiceName(instance), Namespace: instance.Namespace}, lb); err != nil {
		t.Fatalf("expected public peer Service after enabling the mesh: %v", err)
	}

	// Clearing the host (e.g. the account stops bridging) must tear the
	// internet-facing LoadBalancer down rather than leaving it stranded.
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, instance); err != nil {
		t.Fatal(err)
	}
	instance.Spec.MeshPublicPeerHost = ""
	if err := reconciler.Update(ctx, instance); err != nil {
		t.Fatal(err)
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	if err := reconciler.Get(ctx, types.NamespacedName{Name: instancePublicPeerServiceName(instance), Namespace: instance.Namespace}, lb); !apierrors.IsNotFound(err) {
		t.Fatalf("expected public peer Service to be deleted after clearing the host, got %v", err)
	}
}

func TestKuraInstanceReconcileWithoutSharedTLSDoesNotEnableGlobalDiscovery(t *testing.T) {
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
			AccountHandle: "tuist",
			TenantID:      "tuist",
			Region:        "eu",
			Image:         "ghcr.io/tuist/kura:0.5.2",
		},
	}
	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance).WithStatusSubresource(instance).Build(),
		Scheme: scheme,
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	peerService := &corev1.Service{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: accountPeerServiceName(instance), Namespace: instance.Namespace}, peerService); !apierrors.IsNotFound(err) {
		t.Fatalf("expected account peer service to stay absent until shared peer TLS is configured, got %v", err)
	}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: peerServiceName(instance), Namespace: instance.Namespace}, peerService); !apierrors.IsNotFound(err) {
		t.Fatalf("expected legacy peer LoadBalancer Service to stay absent, got %v", err)
	}

	sts := &appsv1.StatefulSet{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, sts); err != nil {
		t.Fatal(err)
	}
	env := map[string]string{}
	for _, envVar := range sts.Spec.Template.Spec.Containers[0].Env {
		env[envVar.Name] = envVar.Value
	}
	if _, ok := env["KURA_PEER_GATEWAY_URL"]; ok {
		t.Fatal("expected peer gateway URL to stay disabled until shared peer TLS is configured")
	}
	if _, ok := env["KURA_GLOBAL_DISCOVERY_DNS_NAME"]; ok {
		t.Fatal("expected global discovery to stay disabled; in-cluster peers use Local-scope direct dial")
	}
	if got := env["KURA_DISCOVERY_DNS_NAME"]; got != "kura-tuist-eu-1-headless.$(POD_NAMESPACE).svc.cluster.local" {
		t.Fatalf("expected Local discovery to be the per-region headless for a non-mesh instance, got %q", got)
	}

	generatedSecret := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name + "-peer-tls", Namespace: instance.Namespace}, generatedSecret); err != nil {
		t.Fatalf("expected generated per-instance peer TLS Secret to remain in use: %v", err)
	}
}

func TestKuraInstanceReconcileExposesGRPCWhenHostSet(t *testing.T) {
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
			AccountHandle:    "tuist",
			TenantID:         "tuist",
			Region:           "eu",
			Image:            "ghcr.io/tuist/kura:0.5.2",
			PublicHost:       "tuist-eu-1.kura.tuist.dev",
			GRPCPublicHost:   "grpc.tuist-eu-1.kura.tuist.dev",
			IngressClassName: "kura-eu-west",
			StorageClassName: "hcloud-volumes",
		},
	}

	// Pre-seed the legacy dedicated gRPC Certificate and its Secret so the
	// retirement path is actually exercised (not just vacuously absent).
	legacyGRPCCert := &unstructured.Unstructured{}
	legacyGRPCCert.SetGroupVersionKind(certificateGVK())
	legacyGRPCCert.SetName(grpcTLSSecretName(instance))
	legacyGRPCCert.SetNamespace(instance.Namespace)
	legacyGRPCSecret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: grpcTLSSecretName(instance), Namespace: instance.Namespace},
	}

	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).
			WithObjects(instance, legacyGRPCCert, legacyGRPCSecret).WithStatusSubresource(instance).Build(),
		Scheme:            scheme,
		GRPCClusterIssuer: "letsencrypt-prod",
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	grpcService := &corev1.Service{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: grpcServiceName(instance), Namespace: instance.Namespace}, grpcService); !apierrors.IsNotFound(err) {
		t.Fatalf("expected legacy gRPC LoadBalancer Service to be absent, got %v", err)
	}

	grpcIngress := &networkingv1.Ingress{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: grpcServiceName(instance), Namespace: instance.Namespace}, grpcIngress); err != nil {
		t.Fatalf("expected gRPC regional Kura ingress to be created: %v", err)
	}
	if grpcIngress.Spec.IngressClassName == nil || *grpcIngress.Spec.IngressClassName != "kura-eu-west" {
		t.Fatalf("expected gRPC ingress class kura-eu-west, got %v", grpcIngress.Spec.IngressClassName)
	}
	// gRPC co-hosts on the public host: it declares no TLS of its own and
	// relies on the public Ingress's certificate for the shared host.
	if len(grpcIngress.Spec.TLS) != 0 {
		t.Fatalf("expected gRPC ingress to declare no TLS (public ingress covers the host), got %v", grpcIngress.Spec.TLS)
	}
	if got := grpcIngress.Spec.Rules[0].Host; got != "tuist-eu-1.kura.tuist.dev" {
		t.Fatalf("expected gRPC ingress to co-host on the public host, got %q", got)
	}
	gotPaths := []string{}
	for _, p := range grpcIngress.Spec.Rules[0].HTTP.Paths {
		gotPaths = append(gotPaths, p.Path)
		if p.PathType == nil || *p.PathType != networkingv1.PathTypeImplementationSpecific {
			t.Fatalf("expected gRPC ingress paths to be ImplementationSpecific, got %v", p.PathType)
		}
		backend := p.Backend.Service
		if backend == nil || backend.Name != instance.Name || backend.Port.Name != "http" {
			t.Fatalf("expected gRPC ingress path to route to the co-hosted cache port %s:http, got %#v", instance.Name, backend)
		}
	}
	wantPaths := []string{`/build\.bazel\.remote\.asset\.v1\.`, `/build\.bazel\.remote\.execution\.v2\.`, `/google\.bytestream\.`, `/google\.devtools\.build\.v1\.`}
	if len(gotPaths) != len(wantPaths) {
		t.Fatalf("expected gRPC ingress to expose the REAPI/ByteStream prefixes, got %v", gotPaths)
	}
	for i, want := range wantPaths {
		if gotPaths[i] != want {
			t.Fatalf("expected gRPC ingress path %d to be %q, got %q", i, want, gotPaths[i])
		}
	}
	if got := grpcIngress.Annotations["nginx.ingress.kubernetes.io/backend-protocol"]; got != "GRPC" {
		t.Fatalf("expected gRPC ingress backend protocol, got %q", got)
	}
	if got := grpcIngress.Annotations["nginx.ingress.kubernetes.io/use-regex"]; got != "true" {
		t.Fatalf("expected gRPC ingress to enable regex path matching, got %q", got)
	}

	// The pre-seeded dedicated gRPC certificate and its Secret are retired;
	// the public certificate covers the shared host.
	cert := &unstructured.Unstructured{}
	cert.SetGroupVersionKind(certificateGVK())
	if err := reconciler.Get(ctx, types.NamespacedName{Name: grpcTLSSecretName(instance), Namespace: instance.Namespace}, cert); !apierrors.IsNotFound(err) {
		t.Fatalf("expected the dedicated gRPC Certificate to be deleted, got %v", err)
	}
	grpcSecret := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: grpcTLSSecretName(instance), Namespace: instance.Namespace}, grpcSecret); !apierrors.IsNotFound(err) {
		t.Fatalf("expected the dedicated gRPC TLS Secret to be deleted, got %v", err)
	}

	sts := &appsv1.StatefulSet{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, sts); err != nil {
		t.Fatal(err)
	}
	container := sts.Spec.Template.Spec.Containers[0]
	env := map[string]string{}
	for _, envVar := range container.Env {
		env[envVar.Name] = envVar.Value
	}
	if _, ok := env["KURA_GRPC_TLS_CERT_PATH"]; ok {
		t.Fatal("expected gRPC TLS cert env to be absent because regional Kura ingress terminates TLS")
	}
	if _, ok := env["KURA_GRPC_TLS_KEY_PATH"]; ok {
		t.Fatal("expected gRPC TLS key env to be absent because regional Kura ingress terminates TLS")
	}
	for _, mount := range container.VolumeMounts {
		if mount.Name == "grpc-tls" {
			t.Fatal("expected gRPC TLS secret not to be mounted into the kura container")
		}
	}

	updated := &kurav1alpha1.KuraInstance{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, updated); err != nil {
		t.Fatal(err)
	}
	if got := updated.Status.GRPCPublicURL; got != "grpcs://tuist-eu-1.kura.tuist.dev" {
		t.Fatalf("expected gRPC public URL in status to co-host on the public host, got %q", got)
	}
}

func TestKuraInstanceReconcilePreservesExplicitOTLPTracesEndpoint(t *testing.T) {
	ctx := context.Background()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: "kura-tuist-us-east-1", Namespace: "kura"},
		Spec: kurav1alpha1.KuraInstanceSpec{
			AccountHandle: "tuist",
			TenantID:      "tuist",
			Region:        "us-east",
			Image:         "ghcr.io/tuist/kura:0.5.2",
			ExtraEnv: []corev1.EnvVar{{
				Name:  otlpTracesEndpointEnvVar,
				Value: "http://custom-collector.observability.svc.cluster.local:4318/v1/traces",
			}},
		},
	}

	reconciler := &KuraInstanceReconciler{
		Client:             fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance).WithStatusSubresource(instance).Build(),
		Scheme:             scheme,
		OTLPTracesEndpoint: "http://k8s-monitoring-alloy-receiver.observability.svc.cluster.local.:4318/v1/traces",
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	sts := &appsv1.StatefulSet{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, sts); err != nil {
		t.Fatal(err)
	}

	container := sts.Spec.Template.Spec.Containers[0]
	otlpEnvCount := 0
	for _, envVar := range container.Env {
		if envVar.Name != otlpTracesEndpointEnvVar {
			continue
		}
		otlpEnvCount++
		if envVar.Value != "http://custom-collector.observability.svc.cluster.local:4318/v1/traces" {
			t.Fatalf("expected explicit OTLP traces endpoint to be preserved, got %q", envVar.Value)
		}
	}
	if otlpEnvCount != 1 {
		t.Fatalf("expected exactly one %s env var, got %d", otlpTracesEndpointEnvVar, otlpEnvCount)
	}
}

func TestKuraInstanceReconcileExposesGRPCWhenGRPCPublicHostUnset(t *testing.T) {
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
			AccountHandle: "tuist",
			TenantID:      "tuist",
			Region:        "eu",
			Image:         "ghcr.io/tuist/kura:0.5.2",
			PublicHost:    "tuist-eu-1.kura.tuist.dev",
		},
	}

	reconciler := &KuraInstanceReconciler{
		Client:            fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance).WithStatusSubresource(instance).Build(),
		Scheme:            scheme,
		GRPCClusterIssuer: "letsencrypt-prod",
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	grpcService := &corev1.Service{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: grpcServiceName(instance), Namespace: instance.Namespace}, grpcService); !apierrors.IsNotFound(err) {
		t.Fatalf("expected no legacy gRPC LoadBalancer Service when grpcPublicHost is unset, got %v", err)
	}
	grpcIngress := &networkingv1.Ingress{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: grpcServiceName(instance), Namespace: instance.Namespace}, grpcIngress); err != nil {
		t.Fatalf("expected gRPC Ingress when publicHost is set: %v", err)
	}
	if got := grpcIngress.Spec.Rules[0].Host; got != "tuist-eu-1.kura.tuist.dev" {
		t.Fatalf("expected gRPC ingress to co-host on the public host, got %q", got)
	}

	updated := &kurav1alpha1.KuraInstance{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, updated); err != nil {
		t.Fatal(err)
	}
	if got := updated.Status.GRPCPublicURL; got != "grpcs://tuist-eu-1.kura.tuist.dev" {
		t.Fatalf("expected gRPC public URL from publicHost, got %q", got)
	}
}

func TestKuraInstanceReconcileSkipsPublicResourcesWhenPrivate(t *testing.T) {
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
			AccountHandle:  "tuist",
			TenantID:       "tuist",
			Region:         "eu",
			Image:          "ghcr.io/tuist/kura:0.5.2",
			PublicHost:     "tuist-eu-1.kura.tuist.dev",
			GRPCPublicHost: "grpc.tuist-eu-1.kura.tuist.dev",
			Private:        true,
		},
	}

	reconciler := &KuraInstanceReconciler{
		Client:            fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance).WithStatusSubresource(instance).Build(),
		Scheme:            scheme,
		GRPCClusterIssuer: "letsencrypt-prod",
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	ingress := &networkingv1.Ingress{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, ingress); !apierrors.IsNotFound(err) {
		t.Fatalf("expected no public Ingress for private instance, got %v", err)
	}

	grpcIngress := &networkingv1.Ingress{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: grpcServiceName(instance), Namespace: instance.Namespace}, grpcIngress); !apierrors.IsNotFound(err) {
		t.Fatalf("expected no gRPC Ingress for private instance, got %v", err)
	}

	publicCert := &unstructured.Unstructured{}
	publicCert.SetGroupVersionKind(certificateGVK())
	if err := reconciler.Get(ctx, types.NamespacedName{Name: publicTLSSecretName(instance), Namespace: instance.Namespace}, publicCert); !apierrors.IsNotFound(err) {
		t.Fatalf("expected no public Certificate for private instance, got %v", err)
	}

	grpcCert := &unstructured.Unstructured{}
	grpcCert.SetGroupVersionKind(certificateGVK())
	if err := reconciler.Get(ctx, types.NamespacedName{Name: grpcTLSSecretName(instance), Namespace: instance.Namespace}, grpcCert); !apierrors.IsNotFound(err) {
		t.Fatalf("expected no gRPC Certificate for private instance, got %v", err)
	}

	sts := &appsv1.StatefulSet{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, sts); err != nil {
		t.Fatalf("expected private instance StatefulSet to be created: %v", err)
	}
}

func TestKuraInstanceReconcileSkipsGRPCWhenPublicHostUnset(t *testing.T) {
	ctx := context.Background()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	// Degenerate state guarded by the gate: grpcPublicHost set but
	// publicHost empty. gRPC has no public host to co-host on, so the
	// Ingress and the status URL must be skipped rather than built on an
	// empty host.
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: "kura-tuist-eu-1", Namespace: "kura"},
		Spec: kurav1alpha1.KuraInstanceSpec{
			AccountHandle:  "tuist",
			TenantID:       "tuist",
			Region:         "eu",
			Image:          "ghcr.io/tuist/kura:0.5.2",
			GRPCPublicHost: "grpc.tuist-eu-1.kura.tuist.dev",
		},
	}

	reconciler := &KuraInstanceReconciler{
		Client:            fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance).WithStatusSubresource(instance).Build(),
		Scheme:            scheme,
		GRPCClusterIssuer: "letsencrypt-prod",
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	grpcIngress := &networkingv1.Ingress{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: grpcServiceName(instance), Namespace: instance.Namespace}, grpcIngress); !apierrors.IsNotFound(err) {
		t.Fatalf("expected no gRPC Ingress when the public host is unset, got %v", err)
	}

	updated := &kurav1alpha1.KuraInstance{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, updated); err != nil {
		t.Fatal(err)
	}
	if got := updated.Status.GRPCPublicURL; got != "" {
		t.Fatalf("expected empty gRPC public URL when the public host is unset, got %q", got)
	}
}

func TestKuraInstanceReconcileFlipToPrivateDeletesPublicResources(t *testing.T) {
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
			AccountHandle:    "tuist",
			TenantID:         "tuist",
			Region:           "eu",
			Image:            "ghcr.io/tuist/kura:0.5.2",
			PublicHost:       "tuist-eu-1.kura.tuist.dev",
			GRPCPublicHost:   "grpc.tuist-eu-1.kura.tuist.dev",
			IngressClassName: "kura-eu-west",
			StorageClassName: "hcloud-volumes",
		},
	}
	reconciler := &KuraInstanceReconciler{
		Client:            fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance).WithStatusSubresource(instance).Build(),
		Scheme:            scheme,
		GRPCClusterIssuer: "letsencrypt-prod",
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, &networkingv1.Ingress{}); err != nil {
		t.Fatalf("expected public Ingress to be created during public phase: %v", err)
	}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: grpcServiceName(instance), Namespace: instance.Namespace}, &networkingv1.Ingress{}); err != nil {
		t.Fatalf("expected gRPC Ingress to be created during public phase: %v", err)
	}
	publicCert := &unstructured.Unstructured{}
	publicCert.SetGroupVersionKind(certificateGVK())
	if err := reconciler.Get(ctx, types.NamespacedName{Name: publicTLSSecretName(instance), Namespace: instance.Namespace}, publicCert); err != nil {
		t.Fatalf("expected public Certificate to be created during public phase: %v", err)
	}

	flipped := &kurav1alpha1.KuraInstance{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, flipped); err != nil {
		t.Fatal(err)
	}
	flipped.Spec.Private = true
	if err := reconciler.Update(ctx, flipped); err != nil {
		t.Fatal(err)
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, &networkingv1.Ingress{}); !apierrors.IsNotFound(err) {
		t.Fatalf("expected public Ingress to be deleted after flipping to private, got %v", err)
	}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: grpcServiceName(instance), Namespace: instance.Namespace}, &networkingv1.Ingress{}); !apierrors.IsNotFound(err) {
		t.Fatalf("expected gRPC Ingress to be deleted after flipping to private, got %v", err)
	}
	publicCertAfter := &unstructured.Unstructured{}
	publicCertAfter.SetGroupVersionKind(certificateGVK())
	if err := reconciler.Get(ctx, types.NamespacedName{Name: publicTLSSecretName(instance), Namespace: instance.Namespace}, publicCertAfter); !apierrors.IsNotFound(err) {
		t.Fatalf("expected public Certificate to be deleted after flipping to private (else cert-manager keeps rotating the leaf Secret), got %v", err)
	}
}

func TestKuraInstanceReconcileConvertsLegacyGRPCIngressToSingleHost(t *testing.T) {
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
			AccountHandle:    "tuist",
			TenantID:         "tuist",
			Region:           "eu",
			Image:            "ghcr.io/tuist/kura:0.5.2",
			PublicHost:       "tuist-eu-1.kura.tuist.dev",
			GRPCPublicHost:   "grpc.tuist-eu-1.kura.tuist.dev",
			IngressClassName: "kura-eu-west",
			StorageClassName: "hcloud-volumes",
		},
	}

	// The realistic mid-migration cluster shape: a pre-existing gRPC Ingress
	// in the old split-host shape (host grpc.<host>, a single "/" path, and
	// its own TLS) alongside the dedicated gRPC Certificate and its Secret.
	// The reconcile must convert the Ingress in place to the single-host
	// shape (not leave the legacy host or create a second object) and retire
	// the dedicated cert + secret.
	legacyGRPCIngress := &networkingv1.Ingress{
		ObjectMeta: metav1.ObjectMeta{Name: grpcServiceName(instance), Namespace: instance.Namespace},
		Spec: networkingv1.IngressSpec{
			IngressClassName: ptr("kura-eu-west"),
			TLS: []networkingv1.IngressTLS{{
				Hosts:      []string{"grpc.tuist-eu-1.kura.tuist.dev"},
				SecretName: grpcTLSSecretName(instance),
			}},
			Rules: []networkingv1.IngressRule{{
				Host: "grpc.tuist-eu-1.kura.tuist.dev",
				IngressRuleValue: networkingv1.IngressRuleValue{HTTP: &networkingv1.HTTPIngressRuleValue{
					Paths: []networkingv1.HTTPIngressPath{{
						Path:     "/",
						PathType: ptr(networkingv1.PathTypePrefix),
						Backend:  ingressBackend(instance.Name, "grpc"),
					}},
				}},
			}},
		},
	}
	legacyGRPCCert := &unstructured.Unstructured{}
	legacyGRPCCert.SetGroupVersionKind(certificateGVK())
	legacyGRPCCert.SetName(grpcTLSSecretName(instance))
	legacyGRPCCert.SetNamespace(instance.Namespace)
	legacyGRPCSecret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: grpcTLSSecretName(instance), Namespace: instance.Namespace},
	}

	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).
			WithObjects(instance, legacyGRPCIngress, legacyGRPCCert, legacyGRPCSecret).WithStatusSubresource(instance).Build(),
		Scheme:            scheme,
		GRPCClusterIssuer: "letsencrypt-prod",
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	grpcIngress := &networkingv1.Ingress{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: grpcServiceName(instance), Namespace: instance.Namespace}, grpcIngress); err != nil {
		t.Fatalf("expected the gRPC ingress to remain after conversion: %v", err)
	}
	if got := grpcIngress.Spec.Rules[0].Host; got != "tuist-eu-1.kura.tuist.dev" {
		t.Fatalf("expected the legacy grpc.<host> ingress to be rehosted on the public host, got %q", got)
	}
	if len(grpcIngress.Spec.TLS) != 0 {
		t.Fatalf("expected the converted gRPC ingress to drop its own TLS, got %v", grpcIngress.Spec.TLS)
	}
	gotPaths := []string{}
	for _, p := range grpcIngress.Spec.Rules[0].HTTP.Paths {
		gotPaths = append(gotPaths, p.Path)
		if p.PathType == nil || *p.PathType != networkingv1.PathTypeImplementationSpecific {
			t.Fatalf("expected converted gRPC ingress paths to be ImplementationSpecific, got %v", p.PathType)
		}
	}
	wantPaths := []string{`/build\.bazel\.remote\.asset\.v1\.`, `/build\.bazel\.remote\.execution\.v2\.`, `/google\.bytestream\.`, `/google\.devtools\.build\.v1\.`}
	if len(gotPaths) != len(wantPaths) {
		t.Fatalf("expected converted gRPC ingress to expose the REAPI/ByteStream prefixes, got %v", gotPaths)
	}
	for i, want := range wantPaths {
		if gotPaths[i] != want {
			t.Fatalf("expected converted gRPC ingress path %d to be %q, got %q", i, want, gotPaths[i])
		}
	}
	if got := grpcIngress.Annotations["nginx.ingress.kubernetes.io/use-regex"]; got != "true" {
		t.Fatalf("expected converted gRPC ingress to enable regex matching, got %q", got)
	}

	// The dedicated gRPC Certificate and its Secret are retired as part of
	// the conversion.
	cert := &unstructured.Unstructured{}
	cert.SetGroupVersionKind(certificateGVK())
	if err := reconciler.Get(ctx, types.NamespacedName{Name: grpcTLSSecretName(instance), Namespace: instance.Namespace}, cert); !apierrors.IsNotFound(err) {
		t.Fatalf("expected the dedicated gRPC Certificate to be deleted, got %v", err)
	}
	secret := &corev1.Secret{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: grpcTLSSecretName(instance), Namespace: instance.Namespace}, secret); !apierrors.IsNotFound(err) {
		t.Fatalf("expected the dedicated gRPC TLS Secret to be deleted, got %v", err)
	}
}

func TestKuraInstanceReconcileLeavesStorageAloneOnImageChange(t *testing.T) {
	ctx := context.Background()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	replicas := int32(2)
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: "kura-tuist-eu-1", Namespace: "kura"},
		Spec: kurav1alpha1.KuraInstanceSpec{
			AccountHandle: "tuist",
			TenantID:      "tuist",
			Region:        "eu",
			Image:         "ghcr.io/tuist/kura:0.5.3",
			Replicas:      &replicas,
			StorageSize:   "200Gi",
		},
	}
	legacyInstance := instance.DeepCopy()
	legacyInstance.Spec.Image = "ghcr.io/tuist/kura:0.5.2"
	sts := &appsv1.StatefulSet{
		ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace},
		Spec: appsv1.StatefulSetSpec{
			Replicas:             &replicas,
			Selector:             &metav1.LabelSelector{MatchLabels: selectorLabels(instance)},
			Template:             podTemplate(legacyInstance, "", "production", "", false, false, false),
			VolumeClaimTemplates: []corev1.PersistentVolumeClaim{dataVolumeClaim(legacyInstance)},
		},
	}
	pvc0 := dataPersistentVolumeClaim(instance, 0, "200Gi")
	pvc1 := dataPersistentVolumeClaim(instance, 1, "200Gi")

	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().
			WithScheme(scheme).
			WithObjects(instance, sts, pvc0, pvc1).
			WithStatusSubresource(instance).
			Build(),
		Scheme: scheme,
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	updatedSts := &appsv1.StatefulSet{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, updatedSts); err != nil {
		t.Fatal(err)
	}
	if got := updatedSts.Spec.Template.Spec.Containers[0].Image; got != "ghcr.io/tuist/kura:0.5.3" {
		t.Fatalf("expected StatefulSet pod template to be updated, got %q", got)
	}
	if got := updatedSts.Spec.VolumeClaimTemplates[0].Spec.Resources.Requests.Storage().String(); got != "200Gi" {
		t.Fatalf("expected existing StatefulSet PVC template to be preserved, got %q", got)
	}

	// An image change touches nothing about storage: the claims already hold the
	// declared size, so no re-template and no rebuild.
	for _, name := range []string{pvc0.Name, pvc1.Name} {
		pvc := &corev1.PersistentVolumeClaim{}
		if err := reconciler.Get(ctx, types.NamespacedName{Name: name, Namespace: instance.Namespace}, pvc); err != nil {
			t.Fatal(err)
		}
		if got := pvc.Spec.Resources.Requests.Storage().String(); got != "200Gi" {
			t.Fatalf("expected PVC %s to be left at 200Gi, got %q", name, got)
		}
	}
}

func TestReconcileDataStorageResize(t *testing.T) {
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	const (
		instanceName = "kura-acme-scw-fr-par"
		namespace    = "kura"
	)

	instance := func(storage string) *kurav1alpha1.KuraInstance {
		return &kurav1alpha1.KuraInstance{
			ObjectMeta: metav1.ObjectMeta{Name: instanceName, Namespace: namespace},
			Spec:       kurav1alpha1.KuraInstanceSpec{Replicas: ptr(int32(2)), StorageSize: storage},
		}
	}
	sts := func(storage string) *appsv1.StatefulSet {
		return &appsv1.StatefulSet{
			ObjectMeta: metav1.ObjectMeta{Name: instanceName, Namespace: namespace},
			Spec: appsv1.StatefulSetSpec{
				VolumeClaimTemplates: []corev1.PersistentVolumeClaim{{
					ObjectMeta: metav1.ObjectMeta{Name: "data"},
					Spec: corev1.PersistentVolumeClaimSpec{Resources: corev1.VolumeResourceRequirements{
						Requests: corev1.ResourceList{corev1.ResourceStorage: resource.MustParse(storage)},
					}},
				}},
			},
		}
	}
	claim := func(ordinal int, storage string) *corev1.PersistentVolumeClaim {
		return &corev1.PersistentVolumeClaim{
			ObjectMeta: metav1.ObjectMeta{
				Name:      fmt.Sprintf("data-%s-%d", instanceName, ordinal),
				Namespace: namespace,
				Labels:    selectorLabels(instance("40Gi")),
			},
			Spec: corev1.PersistentVolumeClaimSpec{Resources: corev1.VolumeResourceRequirements{
				Requests: corev1.ResourceList{corev1.ResourceStorage: resource.MustParse(storage)},
			}},
		}
	}
	pod := func(ordinal int, ready bool) *corev1.Pod {
		status := corev1.ConditionFalse
		if ready {
			status = corev1.ConditionTrue
		}
		return &corev1.Pod{
			ObjectMeta: metav1.ObjectMeta{
				Name:      fmt.Sprintf("%s-%d", instanceName, ordinal),
				Namespace: namespace,
				Labels:    selectorLabels(instance("40Gi")),
			},
			Status: corev1.PodStatus{Conditions: []corev1.PodCondition{{Type: corev1.PodReady, Status: status}}},
		}
	}
	// backfill reports each pod's initial catch-up on /status/rollout, in
	// ordinal order.
	backfill := func(cycles ...string) fakeRuntimeStatusClient {
		statuses := map[string]runtimeStatus{}
		for ordinal, cycle := range cycles {
			statuses[fmt.Sprintf("%s-%d", instanceName, ordinal)] = runtimeStatus{Ready: true, State: "serving", BackfillInitialCycle: cycle}
		}
		return fakeRuntimeStatusClient{statuses: statuses}
	}
	exists := func(t *testing.T, c client.Client, obj client.Object) bool {
		t.Helper()
		err := c.Get(context.Background(), types.NamespacedName{Name: obj.GetName(), Namespace: obj.GetNamespace()}, obj)
		if err == nil {
			return true
		}
		if apierrors.IsNotFound(err) {
			return false
		}
		t.Fatalf("unexpected get error: %v", err)
		return false
	}

	// The template is what the next PVC is created from, and it cannot be edited
	// on a live StatefulSet. Replacing the object with Orphan propagation is what
	// lets the claim move without the pods that are serving from it going away.
	t.Run("re-templates without disturbing the running pods", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			instance("40Gi"), sts("20Gi"), claim(0, "20Gi"), claim(1, "20Gi"), pod(0, true), pod(1, true),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), instance("40Gi"))
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected the resize to report in flight")
		}
		if exists(t, c, &appsv1.StatefulSet{ObjectMeta: metav1.ObjectMeta{Name: instanceName, Namespace: namespace}}) {
			t.Fatal("expected the StatefulSet to be replaced")
		}
		// The point of the whole exercise: nothing serving was taken down.
		for ordinal := 0; ordinal < 2; ordinal++ {
			if !exists(t, c, pod(ordinal, true)) {
				t.Fatalf("pod %d must keep serving through the re-template", ordinal)
			}
			if !exists(t, c, claim(ordinal, "20Gi")) {
				t.Fatalf("claim %d must survive the re-template", ordinal)
			}
		}
	})

	// One ordinal at a time, lowest first, and only the one.
	t.Run("rebuilds a single replica at a time", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			instance("40Gi"), sts("40Gi"), claim(0, "20Gi"), claim(1, "20Gi"), pod(0, true), pod(1, true),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme, RuntimeStatusClient: backfill(backfillCycleComplete, backfillCycleComplete)}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), instance("40Gi"))
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected the resize to report in flight")
		}
		if exists(t, c, claim(0, "20Gi")) || exists(t, c, pod(0, true)) {
			t.Fatal("expected ordinal 0 to be taken for rebuild")
		}
		if !exists(t, c, claim(1, "20Gi")) || !exists(t, c, pod(1, true)) {
			t.Fatal("ordinal 1 must keep serving while ordinal 0 rebuilds")
		}
	})

	// The standby is the whole safety argument, so a rebuild waits for it rather
	// than joining it in being down.
	t.Run("waits while a sibling is not serving", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			instance("40Gi"), sts("40Gi"), claim(0, "20Gi"), claim(1, "40Gi"), pod(0, true), pod(1, false),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), instance("40Gi"))
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected the resize to keep requeuing while it waits")
		}
		if !exists(t, c, claim(0, "20Gi")) || !exists(t, c, pod(0, true)) {
			t.Fatal("expected ordinal 0 to be left alone while its sibling is down")
		}
	})

	// A replica that is not serving can be stuck on the volume being replaced: a
	// pod recreated at the grown ephemeral-storage request is pinned by its old
	// local PV to a box that cannot fit it. Only rebuilding that volume unpins
	// it, and it takes nothing out of service, so it goes first.
	t.Run("rebuilds a replica that is not serving before one that is", func(t *testing.T) {
		pinned := pod(1, false)
		pinned.Status.Phase = corev1.PodPending
		pinned.Status.Conditions = append(pinned.Status.Conditions, corev1.PodCondition{
			Type:    corev1.PodScheduled,
			Status:  corev1.ConditionFalse,
			Reason:  corev1.PodReasonUnschedulable,
			Message: "0/2 nodes are available: 1 Insufficient ephemeral-storage, 1 node(s) didn't match PersistentVolume's node affinity.",
		})
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			instance("40Gi"), sts("40Gi"), claim(0, "20Gi"), claim(1, "20Gi"), pod(0, true), pinned,
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), instance("40Gi"))
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected the resize to report in flight")
		}
		if exists(t, c, claim(1, "20Gi")) || exists(t, c, pod(1, false)) {
			t.Fatal("expected the replica that is not serving to be taken for rebuild")
		}
		if !exists(t, c, claim(0, "20Gi")) || !exists(t, c, pod(0, true)) {
			t.Fatal("ordinal 0 must keep serving while ordinal 1 rebuilds")
		}
	})

	t.Run("rebuilds the serving replica once the rebuilt one has caught up", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			instance("40Gi"), sts("40Gi"), claim(0, "20Gi"), claim(1, "40Gi"), pod(0, true), pod(1, true),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme, RuntimeStatusClient: backfill(backfillCycleComplete, backfillCycleComplete)}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), instance("40Gi"))
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected the resize to report in flight")
		}
		if exists(t, c, claim(0, "20Gi")) || exists(t, c, pod(0, true)) {
			t.Fatal("expected ordinal 0 to be taken for rebuild")
		}
		if !exists(t, c, claim(1, "40Gi")) || !exists(t, c, pod(1, true)) {
			t.Fatal("the rebuilt ordinal 1 must be left serving")
		}
	})

	// A rebuilt replica turns Ready at a ring-fullness threshold, a fifth of its
	// new ring by default, long before its pull from the sibling settles.
	// Rebuilding the sibling then discards the only warm copy, and both replicas
	// serve from that fifth.
	t.Run("keeps the last warm replica while the rebuilt one catches up", func(t *testing.T) {
		for name, statuses := range map[string]fakeRuntimeStatusClient{
			"pending":    backfill(backfillCycleComplete, "pending"),
			"degraded":   backfill(backfillCycleComplete, backfillCycleDegraded),
			"unreadable": {err: fmt.Errorf("status endpoint unreachable")},
		} {
			t.Run(name, func(t *testing.T) {
				c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
					instance("40Gi"), sts("40Gi"), claim(0, "20Gi"), claim(1, "40Gi"), pod(0, true), pod(1, true),
				).Build()
				r := &KuraInstanceReconciler{Client: c, Scheme: scheme, RuntimeStatusClient: statuses}

				inProgress, err := r.reconcileDataStorageResize(context.Background(), instance("40Gi"))
				if err != nil {
					t.Fatal(err)
				}
				if !inProgress {
					t.Fatal("expected the resize to keep requeuing while it waits")
				}
				if !exists(t, c, claim(0, "20Gi")) || !exists(t, c, pod(0, true)) {
					t.Fatal("ordinal 0 must keep serving until the rebuilt ordinal 1 has caught up")
				}
			})
		}
	})

	// With nothing serving, rebuilding a second volume while the first is still
	// coming back would discard the copy that could have recovered first.
	t.Run("rebuilds one replica that is not serving at a time", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			instance("40Gi"), sts("40Gi"), claim(0, "40Gi"), claim(1, "20Gi"), pod(0, false), pod(1, false),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), instance("40Gi"))
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected the resize to keep requeuing while it waits")
		}
		if !exists(t, c, claim(1, "20Gi")) || !exists(t, c, pod(1, false)) {
			t.Fatal("expected ordinal 1 to wait for the rebuilt ordinal 0")
		}
	})

	// The re-template orphans the pods and claims and the next pass recreates
	// the StatefulSet. Until it exists again the old claims are still below the
	// claim, so the resize is in flight rather than finished.
	t.Run("stays in flight while the re-templated StatefulSet is absent", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			instance("40Gi"), claim(0, "20Gi"), claim(1, "20Gi"), pod(0, true), pod(1, true),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), instance("40Gi"))
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected the resize to report in flight")
		}
		if !exists(t, c, claim(0, "20Gi")) || !exists(t, c, claim(1, "20Gi")) {
			t.Fatal("no volume is rebuilt before the StatefulSet exists again")
		}
	})

	t.Run("is not in flight for a new instance", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance("40Gi")).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), instance("40Gi"))
		if err != nil {
			t.Fatal(err)
		}
		if inProgress {
			t.Fatal("a new instance has nothing to resize")
		}
	})

	t.Run("leaves a volume larger than the claim alone", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			instance("20Gi"), sts("20Gi"), claim(0, "40Gi"), claim(1, "40Gi"), pod(0, true), pod(1, true),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), instance("20Gi"))
		if err != nil {
			t.Fatal(err)
		}
		if inProgress {
			t.Fatal("a volume larger than the claim needs no resize")
		}
		if !exists(t, c, claim(0, "40Gi")) {
			t.Fatal("an oversized volume must not be rebuilt")
		}
	})

	t.Run("does nothing once every volume holds the claim", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			instance("40Gi"), sts("40Gi"), claim(0, "40Gi"), claim(1, "40Gi"), pod(0, true), pod(1, true),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), instance("40Gi"))
		if err != nil {
			t.Fatal(err)
		}
		if inProgress {
			t.Fatal("expected the resize to be finished")
		}
	})

	onClass := func(class string, instance *kurav1alpha1.KuraInstance) *kurav1alpha1.KuraInstance {
		instance.Spec.StorageClassName = class
		return instance
	}
	stsOnClass := func(class, storage string) *appsv1.StatefulSet {
		s := sts(storage)
		s.Spec.VolumeClaimTemplates[0].Spec.StorageClassName = ptr(class)
		return s
	}
	claimOnClass := func(class string, ordinal int, storage string) *corev1.PersistentVolumeClaim {
		c := claim(ordinal, storage)
		c.Spec.StorageClassName = ptr(class)
		return c
	}
	encrypted := func() *kurav1alpha1.KuraInstance {
		return onClass(encryptedLocalStorageClass, instance("40Gi"))
	}

	t.Run("re-templates for a changed storage class", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			encrypted(), stsOnClass(localPathStorageClass, "40Gi"),
			claimOnClass(localPathStorageClass, 0, "40Gi"), claimOnClass(localPathStorageClass, 1, "40Gi"),
			pod(0, true), pod(1, true),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), encrypted())
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected the class move to report in flight")
		}
		if exists(t, c, &appsv1.StatefulSet{ObjectMeta: metav1.ObjectMeta{Name: instanceName, Namespace: namespace}}) {
			t.Fatal("expected the StatefulSet to be replaced")
		}
		for ordinal := 0; ordinal < 2; ordinal++ {
			if !exists(t, c, pod(ordinal, true)) || !exists(t, c, claim(ordinal, "40Gi")) {
				t.Fatalf("ordinal %d must keep serving through the re-template", ordinal)
			}
		}
		reason, err := r.staleDataStorageReason(context.Background(), encrypted())
		if err != nil {
			t.Fatal(err)
		}
		if reason != "" {
			t.Fatalf("a class move must not read as stale storage, got %q", reason)
		}
	})

	t.Run("stays in flight for claims on the old class while the StatefulSet is absent", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			encrypted(),
			claimOnClass(localPathStorageClass, 0, "40Gi"), claimOnClass(localPathStorageClass, 1, "40Gi"),
			pod(0, true), pod(1, true),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), encrypted())
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected the class move to stay in flight until the StatefulSet is back")
		}
		if !exists(t, c, claim(0, "40Gi")) || !exists(t, c, claim(1, "40Gi")) {
			t.Fatal("no volume is rebuilt before the StatefulSet exists again")
		}
		reason, err := r.staleDataStorageReason(context.Background(), encrypted())
		if err != nil {
			t.Fatal(err)
		}
		if reason != "" {
			t.Fatalf("an absent StatefulSet during a class move is not stale storage, got %q", reason)
		}
	})

	t.Run("moves one replica at a time to the declared class", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			encrypted(), stsOnClass(encryptedLocalStorageClass, "40Gi"),
			claimOnClass(localPathStorageClass, 0, "40Gi"), claimOnClass(localPathStorageClass, 1, "40Gi"),
			pod(0, true), pod(1, true),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme, RuntimeStatusClient: backfill(backfillCycleComplete, backfillCycleComplete)}

		if _, err := r.reconcileDataStorageResize(context.Background(), encrypted()); err != nil {
			t.Fatal(err)
		}
		if exists(t, c, claim(0, "40Gi")) || exists(t, c, pod(0, true)) {
			t.Fatal("expected ordinal 0 to be taken for rebuild")
		}
		if !exists(t, c, claim(1, "40Gi")) || !exists(t, c, pod(1, true)) {
			t.Fatal("ordinal 1 must keep serving while ordinal 0 rebuilds")
		}

		// The StatefulSet brings ordinal 0 back on the declared class; until it
		// serves, ordinal 1 is the only replica that does and stays untouched.
		if err := c.Create(context.Background(), claimOnClass(encryptedLocalStorageClass, 0, "40Gi")); err != nil {
			t.Fatal(err)
		}
		if err := c.Create(context.Background(), pod(0, false)); err != nil {
			t.Fatal(err)
		}
		inProgress, err := r.reconcileDataStorageResize(context.Background(), encrypted())
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected the class move to keep requeuing while ordinal 0 comes back")
		}
		moved := &corev1.PersistentVolumeClaim{}
		if err := c.Get(context.Background(), types.NamespacedName{Name: claim(0, "40Gi").Name, Namespace: namespace}, moved); err != nil {
			t.Fatal(err)
		}
		if pvcStorageClassName(moved) != encryptedLocalStorageClass {
			t.Fatal("the rebuilt ordinal 0 must be left alone")
		}
		if !exists(t, c, claim(1, "40Gi")) || !exists(t, c, pod(1, true)) {
			t.Fatal("ordinal 1 must not be taken while ordinal 0 is not serving")
		}

		ready := pod(0, true)
		current := &corev1.Pod{}
		if err := c.Get(context.Background(), types.NamespacedName{Name: ready.Name, Namespace: namespace}, current); err != nil {
			t.Fatal(err)
		}
		current.Status = ready.Status
		if err := c.Status().Update(context.Background(), current); err != nil {
			t.Fatal(err)
		}
		if _, err := r.reconcileDataStorageResize(context.Background(), encrypted()); err != nil {
			t.Fatal(err)
		}
		if exists(t, c, claim(1, "40Gi")) || exists(t, c, pod(1, true)) {
			t.Fatal("expected ordinal 1 to be taken once ordinal 0 serves")
		}
		if !exists(t, c, claim(0, "40Gi")) || !exists(t, c, pod(0, true)) {
			t.Fatal("ordinal 0 must keep serving while ordinal 1 rebuilds")
		}
	})

	t.Run("does nothing once every volume is on the declared class", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			encrypted(), stsOnClass(encryptedLocalStorageClass, "40Gi"),
			claimOnClass(encryptedLocalStorageClass, 0, "40Gi"), claimOnClass(encryptedLocalStorageClass, 1, "40Gi"),
			pod(0, true), pod(1, true),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), encrypted())
		if err != nil {
			t.Fatal(err)
		}
		if inProgress {
			t.Fatal("expected the class move to be finished")
		}
	})

	// Re-templating under a claim that is still terminating would leave it
	// terminating with no StatefulSet, which the stale path reads as its own
	// teardown.
	t.Run("waits for a terminating claim before re-templating", func(t *testing.T) {
		terminating := claimOnClass(localPathStorageClass, 0, "40Gi")
		terminating.DeletionTimestamp = ptr(metav1.NewTime(time.Now().Add(-time.Minute)))
		terminating.Finalizers = []string{"kubernetes.io/pvc-protection"}
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			encrypted(), stsOnClass(localPathStorageClass, "40Gi"),
			terminating, claimOnClass(localPathStorageClass, 1, "40Gi"), pod(1, true),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), encrypted())
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected the resize to keep requeuing while a claim terminates")
		}
		if !exists(t, c, &appsv1.StatefulSet{ObjectMeta: metav1.ObjectMeta{Name: instanceName, Namespace: namespace}}) {
			t.Fatal("the StatefulSet must not be replaced while a claim terminates")
		}
	})

	t.Run("leaves a fenced instance's class change to the stale path", func(t *testing.T) {
		fenced := func() *kurav1alpha1.KuraInstance {
			instance := encrypted()
			instance.Spec.ServingMode = servingMode
			return instance
		}
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			fenced(), stsOnClass(localPathStorageClass, "40Gi"),
			claimOnClass(localPathStorageClass, 0, "40Gi"), claimOnClass(localPathStorageClass, 1, "40Gi"),
			pod(0, true), pod(1, true),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), fenced())
		if err != nil {
			t.Fatal(err)
		}
		if inProgress {
			t.Fatal("a fenced instance's storage is not replaced by the resize path")
		}
		held, err := r.reconcileStaleDataStorage(context.Background(), fenced())
		if err != nil {
			t.Fatal(err)
		}
		if !held {
			t.Fatal("expected the stale path to hold a fenced class change")
		}
		if !exists(t, c, &appsv1.StatefulSet{ObjectMeta: metav1.ObjectMeta{Name: instanceName, Namespace: namespace}}) {
			t.Fatal("expected StatefulSet retained")
		}
		for ordinal := 0; ordinal < 2; ordinal++ {
			if !exists(t, c, claim(ordinal, "40Gi")) || !exists(t, c, pod(ordinal, true)) {
				t.Fatalf("ordinal %d must be retained for explicit recovery", ordinal)
			}
		}
	})

	// Requiring spread on an instance whose volumes share a host cannot move a
	// bound local volume, so the standby's volume is rebuilt elsewhere and the
	// primary keeps serving from its own. The primary here is ordinal 1, so a
	// rebuild that picks by ordinal alone takes the serving copy down.
	spread := func() *kurav1alpha1.KuraInstance {
		instance := instance("40Gi")
		instance.Spec.ReplicaSpreadTopologyKey = corev1.LabelHostname
		instance.Spec.NodeSelector = map[string]string{"node.cluster.x-k8s.io/pool": "kura-test"}
		return instance
	}
	boundOn := func(ordinal int, host string) []client.Object {
		bound := claim(ordinal, "40Gi")
		bound.Spec.VolumeName = fmt.Sprintf("pv-%d", ordinal)
		bound.Status.Phase = corev1.ClaimBound
		volume := &corev1.PersistentVolume{
			ObjectMeta: metav1.ObjectMeta{Name: bound.Spec.VolumeName},
			Spec: corev1.PersistentVolumeSpec{NodeAffinity: &corev1.VolumeNodeAffinity{Required: &corev1.NodeSelector{
				NodeSelectorTerms: []corev1.NodeSelectorTerm{{MatchExpressions: []corev1.NodeSelectorRequirement{{
					Key: corev1.LabelHostname, Operator: corev1.NodeSelectorOpIn, Values: []string{host},
				}}}},
			}}},
		}
		return []client.Object{bound, volume}
	}
	primaryService := func(ordinal int) *corev1.Service {
		return &corev1.Service{
			ObjectMeta: metav1.ObjectMeta{Name: instanceName, Namespace: namespace},
			Spec:       corev1.ServiceSpec{Selector: primaryServiceSelector(spread(), fmt.Sprintf("%s-%d", instanceName, ordinal))},
		}
	}
	box := func(name string, schedulable bool) *corev1.Node {
		return &corev1.Node{
			ObjectMeta: metav1.ObjectMeta{Name: name, Labels: map[string]string{corev1.LabelHostname: name, "node.cluster.x-k8s.io/pool": "kura-test"}},
			Spec:       corev1.NodeSpec{Unschedulable: !schedulable},
			Status:     corev1.NodeStatus{Conditions: []corev1.NodeCondition{{Type: corev1.NodeReady, Status: corev1.ConditionTrue}}},
		}
	}
	nodes := []client.Object{box("box-a", true), box("box-b", true)}
	spreadFixtureOn := func(instance *kurav1alpha1.KuraInstance, hosts [2]string, nodes []client.Object) client.Client {
		objects := append([]client.Object{instance, sts("40Gi"), pod(0, true), pod(1, true), primaryService(1)}, nodes...)
		objects = append(objects, boundOn(0, hosts[0])...)
		objects = append(objects, boundOn(1, hosts[1])...)
		return fake.NewClientBuilder().WithScheme(scheme).WithObjects(objects...).WithStatusSubresource(&corev1.PersistentVolumeClaim{}).Build()
	}
	spreadFixture := func(instance *kurav1alpha1.KuraInstance, hosts [2]string) client.Client {
		return spreadFixtureOn(instance, hosts, nodes)
	}

	// A region with one usable host cannot hold two spread replicas. Emptying
	// the standby there only leaves its replacement Pending beside the
	// primary's volume, and so would rolling either pod onto a template that
	// requires spreading. The pair keeps serving, held, until a host can take
	// the standby.
	t.Run("holds colocated replicas while no other host can take the standby", func(t *testing.T) {
		c := spreadFixtureOn(spread(), [2]string{"box-a", "box-a"}, []client.Object{box("box-a", true), box("box-b", false)})
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme, RuntimeStatusClient: backfill(backfillCycleComplete, backfillCycleComplete)}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), spread())
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("a colocated pair with nowhere to move the standby must stay held, or the required spread rolls a pod into Pending")
		}
		for ordinal := 0; ordinal < 2; ordinal++ {
			if !exists(t, c, claim(ordinal, "40Gi")) || !exists(t, c, pod(ordinal, true)) {
				t.Fatalf("ordinal %d must keep its volume and keep serving", ordinal)
			}
		}
	})

	// A held move keeps the resize in flight, so a requested image never reaches
	// the pods. The control plane's rollout gate must see that as an operator
	// hold, not a failing image, or it pauses the whole fleet at the wave
	// deadline (production eu-west, 2026-11-30). A move that can proceed is not
	// a hold, and the hold clears once it can.
	t.Run("publishes a held move as an image hold while the image waits on it", func(t *testing.T) {
		build := func(boxB bool) (client.Client, *kurav1alpha1.KuraInstance) {
			instance := spread()
			instance.Spec.Image = "ghcr.io/tuist/kura:new"
			instance.Status.ObservedImage = "ghcr.io/tuist/kura:old"
			objects := []client.Object{instance, sts("40Gi"), pod(0, true), pod(1, true), primaryService(1), box("box-a", true), box("box-b", boxB)}
			objects = append(objects, boundOn(0, "box-a")...)
			objects = append(objects, boundOn(1, "box-a")...)
			c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(objects...).
				WithStatusSubresource(&corev1.PersistentVolumeClaim{}, &kurav1alpha1.KuraInstance{}).Build()
			return c, instance
		}
		publish := func(c client.Client, r *KuraInstanceReconciler) *kurav1alpha1.KuraInstance {
			live := &kurav1alpha1.KuraInstance{}
			if err := c.Get(context.Background(), types.NamespacedName{Name: instanceName, Namespace: namespace}, live); err != nil {
				t.Fatal(err)
			}
			if _, err := r.reconcileDataStorageResize(context.Background(), live); err != nil {
				t.Fatal(err)
			}
			if err := r.publishResizeStatus(context.Background(), live, nil, "", ""); err != nil {
				t.Fatal(err)
			}
			if err := c.Get(context.Background(), types.NamespacedName{Name: instanceName, Namespace: namespace}, live); err != nil {
				t.Fatal(err)
			}
			return live
		}

		c, _ := build(false)
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme, RuntimeStatusClient: backfill(backfillCycleComplete, backfillCycleComplete)}
		if got := publish(c, r).Status.ImageHold; got != imageHoldReplicaMoveHeld {
			t.Fatalf("expected %q while the standby has nowhere to move, got %q", imageHoldReplicaMoveHeld, got)
		}

		// The same instance once a host can take the standby: the move runs,
		// so nothing is held and the previous hold is withdrawn.
		movable, _ := build(true)
		live := &kurav1alpha1.KuraInstance{}
		if err := movable.Get(context.Background(), types.NamespacedName{Name: instanceName, Namespace: namespace}, live); err != nil {
			t.Fatal(err)
		}
		live.Status.ImageHold = imageHoldReplicaMoveHeld
		if err := movable.Status().Update(context.Background(), live); err != nil {
			t.Fatal(err)
		}
		r.Client = movable
		if got := publish(movable, r).Status.ImageHold; got != "" {
			t.Fatalf("expected the hold withdrawn once the standby can move, got %q", got)
		}

		// Another hold the controller already published wins.
		other, _ := build(false)
		live = &kurav1alpha1.KuraInstance{}
		if err := other.Get(context.Background(), types.NamespacedName{Name: instanceName, Namespace: namespace}, live); err != nil {
			t.Fatal(err)
		}
		live.Status.ImageHold = imageHoldRecoveryRollout
		if err := other.Status().Update(context.Background(), live); err != nil {
			t.Fatal(err)
		}
		r.Client = other
		if got := publish(other, r).Status.ImageHold; got != imageHoldRecoveryRollout {
			t.Fatalf("expected the recovery hold kept, got %q", got)
		}
	})

	// A hold can last as long as a region has one host, and the instance is
	// reconciled every few seconds, so the hold is reported when it starts,
	// not on every pass.
	t.Run("reports a held rebuild once while it stays held", func(t *testing.T) {
		c := spreadFixtureOn(spread(), [2]string{"box-a", "box-a"}, []client.Object{box("box-a", true), box("box-b", false)})
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme, RuntimeStatusClient: backfill(backfillCycleComplete, backfillCycleComplete)}
		var messages []string
		ctx := log.IntoContext(context.Background(), funcr.New(func(prefix, args string) { messages = append(messages, args) }, funcr.Options{}))

		holds := func() int {
			count := 0
			for _, message := range messages {
				if strings.Contains(message, "holding a Kura data volume rebuild") {
					count++
				}
			}
			return count
		}
		for range 3 {
			if _, err := r.reconcileDataStorageResize(ctx, spread()); err != nil {
				t.Fatal(err)
			}
		}
		if got := holds(); got != 1 {
			t.Fatalf("expected the hold to be reported once over three passes, got %d", got)
		}

		// Once the hold ends, a later hold is news again.
		r.Client = spreadFixture(spread(), [2]string{"box-a", "box-b"})
		if _, err := r.reconcileDataStorageResize(ctx, spread()); err != nil {
			t.Fatal(err)
		}
		r.Client = c
		if _, err := r.reconcileDataStorageResize(ctx, spread()); err != nil {
			t.Fatal(err)
		}
		if got := holds(); got != 2 {
			t.Fatalf("expected a hold that ended and came back to be reported again, got %d reports", got)
		}
	})

	// A Ready host is not a landing spot if its disk is already reserved: the
	// standby's replacement would sit Pending for want of tuist.dev/kura-disk
	// while its warm volume is already gone. Only kura pods request that
	// resource, so the instance's namespace holds every reservation.
	t.Run("holds the standby while no other host has disk for it", func(t *testing.T) {
		lvm := func() *kurav1alpha1.KuraInstance {
			instance := spread()
			instance.Spec.DiskResource = string(kuraDiskResource)
			return instance
		}
		withDisk := func(name, allocatable string) *corev1.Node {
			node := box(name, true)
			node.Status.Allocatable = corev1.ResourceList{kuraDiskResource: resource.MustParse(allocatable)}
			return node
		}
		tenant := &corev1.Pod{
			ObjectMeta: metav1.ObjectMeta{Name: "kura-other-0", Namespace: namespace},
			Spec: corev1.PodSpec{NodeName: "box-b", Containers: []corev1.Container{{
				Name:      kuraContainerName,
				Resources: corev1.ResourceRequirements{Requests: corev1.ResourceList{kuraDiskResource: resource.MustParse("80Gi")}},
			}}},
		}
		for _, tc := range []struct {
			name       string
			boxB       string
			expectHeld bool
		}{
			{name: "full", boxB: "100Gi", expectHeld: true},
			{name: "room", boxB: "200Gi", expectHeld: false},
		} {
			t.Run(tc.name, func(t *testing.T) {
				c := spreadFixtureOn(lvm(), [2]string{"box-a", "box-a"}, []client.Object{withDisk("box-a", "500Gi"), withDisk("box-b", tc.boxB), tenant})
				r := &KuraInstanceReconciler{Client: c, Scheme: scheme, RuntimeStatusClient: backfill(backfillCycleComplete, backfillCycleComplete)}
				volumes, err := r.colocatedVolumes(context.Background(), lvm())
				if err != nil {
					t.Fatal(err)
				}
				if len(volumes) != 1 || volumes[0].held != tc.expectHeld {
					t.Fatalf("expected one colocated standby with held=%v, got %+v", tc.expectHeld, volumes)
				}
				if _, err := r.reconcileDataStorageResize(context.Background(), lvm()); err != nil {
					t.Fatal(err)
				}
				if tc.expectHeld && (!exists(t, c, claim(0, "40Gi")) || !exists(t, c, pod(0, true))) {
					t.Fatal("the standby must keep its volume while no host has disk for its replacement")
				}
			})
		}
	})

	t.Run("rebuilds the standby's volume off the primary's host when spread is required", func(t *testing.T) {
		c := spreadFixture(spread(), [2]string{"box-a", "box-a"})
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme, RuntimeStatusClient: backfill(backfillCycleComplete, backfillCycleComplete)}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), spread())
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected the colocated standby to be rebuilt")
		}
		if exists(t, c, claim(0, "40Gi")) || exists(t, c, pod(0, true)) {
			t.Fatal("expected the standby, ordinal 0, to be taken for rebuild")
		}
		if !exists(t, c, claim(1, "40Gi")) || !exists(t, c, pod(1, true)) {
			t.Fatal("the primary, ordinal 1, must keep its volume and keep serving")
		}
	})

	t.Run("leaves replicas already on separate hosts alone", func(t *testing.T) {
		c := spreadFixture(spread(), [2]string{"box-a", "box-b"})
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme, RuntimeStatusClient: backfill(backfillCycleComplete, backfillCycleComplete)}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), spread())
		if err != nil {
			t.Fatal(err)
		}
		if inProgress {
			t.Fatal("replicas on separate hosts need no rebuild")
		}
	})

	t.Run("leaves colocated replicas alone without a spread requirement", func(t *testing.T) {
		c := spreadFixture(instance("40Gi"), [2]string{"box-a", "box-a"})
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme, RuntimeStatusClient: backfill(backfillCycleComplete, backfillCycleComplete)}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), instance("40Gi"))
		if err != nil {
			t.Fatal(err)
		}
		if inProgress {
			t.Fatal("co-location is the default placement and needs no rebuild")
		}
	})

	// A bound local volume on a host the selector no longer matches, after a
	// region's pool changes or a host leaves it, strands its next pod Pending:
	// the pod must land beside the volume and the selector forbids it. The
	// standby there is rebuilt on a selected host; the primary keeps serving.
	selected := func() *kurav1alpha1.KuraInstance {
		instance := instance("40Gi")
		instance.Spec.NodeSelector = map[string]string{"node.cluster.x-k8s.io/pool": "kura-test"}
		return instance
	}
	outside := func(name string) *corev1.Node {
		node := box(name, true)
		node.Labels["node.cluster.x-k8s.io/pool"] = "kura-other"
		return node
	}

	t.Run("rebuilds a volume left on a host outside the node selector", func(t *testing.T) {
		c := spreadFixtureOn(selected(), [2]string{"box-old", "box-a"}, []client.Object{box("box-a", true), outside("box-old")})
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme, RuntimeStatusClient: backfill(backfillCycleComplete, backfillCycleComplete)}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), selected())
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected the unselected volume to be rebuilt")
		}
		if exists(t, c, claim(0, "40Gi")) || exists(t, c, pod(0, true)) {
			t.Fatal("expected ordinal 0, on the unselected host, to be taken for rebuild")
		}
		if !exists(t, c, claim(1, "40Gi")) || !exists(t, c, pod(1, true)) {
			t.Fatal("the primary, on a selected host, must keep its volume and keep serving")
		}
	})

	t.Run("holds a volume outside the node selector while no selected host can take it", func(t *testing.T) {
		c := spreadFixtureOn(selected(), [2]string{"box-old", "box-a"}, []client.Object{box("box-a", false), outside("box-old")})
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme, RuntimeStatusClient: backfill(backfillCycleComplete, backfillCycleComplete)}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), selected())
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("an unselected volume with nowhere to go must keep the rollout held")
		}
		for ordinal := 0; ordinal < 2; ordinal++ {
			if !exists(t, c, claim(ordinal, "40Gi")) || !exists(t, c, pod(ordinal, true)) {
				t.Fatalf("ordinal %d must keep its volume and keep serving", ordinal)
			}
		}
	})

	t.Run("leaves volumes on selected hosts alone", func(t *testing.T) {
		c := spreadFixtureOn(selected(), [2]string{"box-a", "box-b"}, []client.Object{box("box-a", true), box("box-b", true), outside("box-old")})
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme, RuntimeStatusClient: backfill(backfillCycleComplete, backfillCycleComplete)}

		inProgress, err := r.reconcileDataStorageResize(context.Background(), selected())
		if err != nil {
			t.Fatal(err)
		}
		if inProgress {
			t.Fatal("volumes on selected hosts need no rebuild")
		}
	})
}

func TestKuraInstanceReconcileDeletionReclaimsDataVolumes(t *testing.T) {
	ctx := context.Background()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	replicas := int32(1)
	now := metav1.Now()
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{
			Name:              "kura-tuist-eu-1",
			Namespace:         "kura",
			Finalizers:        []string{KuraInstanceFinalizer},
			DeletionTimestamp: &now,
		},
		Spec: kurav1alpha1.KuraInstanceSpec{
			AccountHandle: "tuist",
			TenantID:      "tuist",
			Region:        "eu",
			Image:         "ghcr.io/tuist/kura:0.5.3",
			Replicas:      &replicas,
			StorageSize:   "20Gi",
		},
	}
	pvc := dataPersistentVolumeClaim(instance, 0, "20Gi")
	pvc.Spec.VolumeName = "pvc-hcloud-retain"
	pvc.Status.Phase = corev1.ClaimBound
	pv := &corev1.PersistentVolume{
		ObjectMeta: metav1.ObjectMeta{Name: "pvc-hcloud-retain"},
		Spec: corev1.PersistentVolumeSpec{
			PersistentVolumeReclaimPolicy: corev1.PersistentVolumeReclaimRetain,
		},
	}

	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().
			WithScheme(scheme).
			WithObjects(instance, pvc, pv).
			WithStatusSubresource(instance).
			Build(),
		Scheme: scheme,
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	updatedPV := &corev1.PersistentVolume{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: pv.Name}, updatedPV); err != nil {
		t.Fatal(err)
	}
	if got := updatedPV.Spec.PersistentVolumeReclaimPolicy; got != corev1.PersistentVolumeReclaimDelete {
		t.Fatalf("expected data PV to be reclaimed with Delete on instance deletion, got %q", got)
	}
}

func TestKuraInstanceReconcileDeletionRemovesMatchingOwnerlessLegacyPeerService(t *testing.T) {
	ctx := context.Background()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	now := metav1.Now()
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{
			Name:              "kura-tuist-eu-1",
			Namespace:         "kura",
			Finalizers:        []string{KuraInstanceFinalizer},
			DeletionTimestamp: &now,
		},
		Spec: kurav1alpha1.KuraInstanceSpec{
			AccountHandle:      "tuist",
			Region:             "eu",
			MeshPublicPeerHost: "peer.eu.kura.tuist.dev",
		},
	}
	legacy := legacyPeerServiceForTest(instance, "peer.eu.kura.tuist.dev")
	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance, legacy).WithStatusSubresource(instance).Build(),
		Scheme: scheme,
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: client.ObjectKeyFromObject(instance)}); err != nil {
		t.Fatal(err)
	}
	if err := reconciler.Get(ctx, client.ObjectKeyFromObject(legacy), &corev1.Service{}); !apierrors.IsNotFound(err) {
		t.Fatalf("expected matching ownerless legacy peer Service to be deleted, got %v", err)
	}
}

func TestKuraInstanceDeletionKeepsLegacyPeerServiceForSurvivingSibling(t *testing.T) {
	ctx := context.Background()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	now := metav1.Now()
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{
			Name:              "kura-tuist-eu-1",
			Namespace:         "kura",
			Finalizers:        []string{KuraInstanceFinalizer},
			DeletionTimestamp: &now,
		},
		Spec: kurav1alpha1.KuraInstanceSpec{
			AccountHandle:      "tuist",
			Region:             "eu",
			MeshPublicPeerHost: "peer.eu.kura.tuist.dev",
		},
	}
	sibling := instance.DeepCopy()
	sibling.Name = "kura-tuist-eu-1-m"
	sibling.DeletionTimestamp = nil
	legacy := legacyPeerServiceForTest(instance, "peer.eu.kura.tuist.dev")
	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance, sibling, legacy).Build(),
		Scheme: scheme,
	}

	if err := reconciler.cleanupLegacyAccountPublicPeerService(ctx, instance); err != nil {
		t.Fatal(err)
	}
	if err := reconciler.Get(ctx, client.ObjectKeyFromObject(legacy), &corev1.Service{}); err != nil {
		t.Fatalf("expected surviving sibling to retain the legacy peer Service: %v", err)
	}
}

func TestKuraInstanceDeletionRemovesAccountPeerServiceWithLastInstance(t *testing.T) {
	for _, tc := range []struct {
		name        string
		withSibling bool
		wantDeleted bool
	}{
		{name: "last instance of the account", wantDeleted: true},
		{name: "another region of the account survives", withSibling: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx := context.Background()
			scheme := runtime.NewScheme()
			if err := clientgoscheme.AddToScheme(scheme); err != nil {
				t.Fatal(err)
			}
			if err := kurav1alpha1.AddToScheme(scheme); err != nil {
				t.Fatal(err)
			}

			now := metav1.Now()
			instance := &kurav1alpha1.KuraInstance{
				ObjectMeta: metav1.ObjectMeta{
					Name:              "kura-acme-eu-1",
					Namespace:         "kura",
					Finalizers:        []string{KuraInstanceFinalizer},
					DeletionTimestamp: &now,
				},
				Spec: kurav1alpha1.KuraInstanceSpec{AccountHandle: "acme", Region: "eu", Mesh: true},
			}
			peers := &corev1.Service{ObjectMeta: metav1.ObjectMeta{
				Name:      accountPeerServiceName(instance),
				Namespace: "kura",
				Labels: map[string]string{
					"app.kubernetes.io/name":       "kura",
					"app.kubernetes.io/managed-by": "kura-controller",
					"tuist.dev/account":            "acme",
				},
			}}
			objects := []client.Object{instance, peers}
			if tc.withSibling {
				sibling := instance.DeepCopy()
				sibling.Name = "kura-acme-us-1"
				sibling.Spec.Region = "us"
				sibling.DeletionTimestamp = nil
				sibling.Finalizers = nil
				objects = append(objects, sibling)
			}
			reconciler := &KuraInstanceReconciler{
				Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(objects...).Build(),
				Scheme: scheme,
			}

			if err := reconciler.cleanupAccountPeerService(ctx, instance); err != nil {
				t.Fatal(err)
			}
			err := reconciler.Get(ctx, client.ObjectKeyFromObject(peers), &corev1.Service{})
			if tc.wantDeleted && !apierrors.IsNotFound(err) {
				t.Fatalf("expected the account peer Service to be deleted, got %v", err)
			}
			if !tc.wantDeleted && err != nil {
				t.Fatalf("expected the account peer Service to survive for the sibling: %v", err)
			}
		})
	}
}

func TestKuraInstanceDeletionDoesNotRemoveLegacyPeerServiceForAnotherHost(t *testing.T) {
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
			AccountHandle:      "tuist",
			Region:             "eu",
			MeshPublicPeerHost: "peer.eu.kura.tuist.dev",
		},
	}
	legacy := legacyPeerServiceForTest(instance, "peer.us.kura.tuist.dev")
	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance, legacy).Build(),
		Scheme: scheme,
	}

	if err := reconciler.cleanupLegacyAccountPublicPeerService(ctx, instance); err != nil {
		t.Fatal(err)
	}
	if err := reconciler.Get(ctx, client.ObjectKeyFromObject(legacy), &corev1.Service{}); err != nil {
		t.Fatalf("expected host mismatch to preserve the legacy peer Service: %v", err)
	}
}

func legacyPeerServiceForTest(instance *kurav1alpha1.KuraInstance, host string) *corev1.Service {
	return &corev1.Service{ObjectMeta: metav1.ObjectMeta{
		Name:      legacyAccountPublicPeerServiceName(instance),
		Namespace: instance.Namespace,
		Labels: map[string]string{
			"app.kubernetes.io/managed-by": "kura-controller",
			"tuist.dev/account":            instance.Spec.AccountHandle,
		},
		Annotations: map[string]string{externalDNSHostnameAnnotation: host},
	}}
}

func TestKuraInstanceReconcileStaleStoragePreservesOldVolume(t *testing.T) {
	ctx := context.Background()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	replicas := int32(1)
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{
			Name:       "kura-tuist-eu-1",
			Namespace:  "kura",
			Finalizers: []string{KuraInstanceFinalizer},
		},
		Spec: kurav1alpha1.KuraInstanceSpec{
			ServingMode:      servingMode,
			AccountHandle:    "tuist",
			TenantID:         "tuist",
			Region:           "eu",
			Image:            "ghcr.io/tuist/kura:0.5.3",
			Replicas:         &replicas,
			StorageSize:      "20Gi",
			StorageClassName: "scw-local-nvme",
		},
	}
	sts := &appsv1.StatefulSet{
		ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace},
		Spec: appsv1.StatefulSetSpec{
			Replicas:             &replicas,
			Selector:             &metav1.LabelSelector{MatchLabels: selectorLabels(instance)},
			Template:             podTemplate(instance, "", "production", "", false, false, false),
			VolumeClaimTemplates: []corev1.PersistentVolumeClaim{dataVolumeClaim(instance)},
		},
	}
	oldClass := "hcloud-volumes"
	pvc := dataPersistentVolumeClaim(instance, 0, "200Gi")
	pvc.Spec.StorageClassName = &oldClass
	pvc.Spec.VolumeName = "pvc-hcloud-old"
	pvc.Status.Phase = corev1.ClaimBound
	pv := &corev1.PersistentVolume{
		ObjectMeta: metav1.ObjectMeta{Name: "pvc-hcloud-old"},
		Spec: corev1.PersistentVolumeSpec{
			PersistentVolumeReclaimPolicy: corev1.PersistentVolumeReclaimRetain,
		},
	}

	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().
			WithScheme(scheme).
			WithObjects(instance, sts, pvc, pv).
			WithStatusSubresource(instance).
			Build(),
		Scheme: scheme,
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	updatedPV := &corev1.PersistentVolume{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: pv.Name}, updatedPV); err != nil {
		t.Fatal(err)
	}
	if got := updatedPV.Spec.PersistentVolumeReclaimPolicy; got != corev1.PersistentVolumeReclaimRetain {
		t.Fatalf("expected stale data PV retained, got %q", got)
	}
	leftover := &corev1.PersistentVolumeClaim{}
	err := reconciler.Get(ctx, types.NamespacedName{Name: pvc.Name, Namespace: pvc.Namespace}, leftover)
	if err != nil {
		t.Fatalf("expected stale data PVC to survive, got err=%v", err)
	}
}

func TestKuraInstanceSpecSupportsLocalWorkloadOverrides(t *testing.T) {
	replicas := int32(1)
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: "kura-tuist-local-controller", Namespace: "kura"},
		Spec: kurav1alpha1.KuraInstanceSpec{
			AccountHandle: "tuist",
			TenantID:      "tuist",
			Region:        "local-controller",
			Image:         "ghcr.io/tuist/kura:0.5.2",
			Replicas:      &replicas,
			NodeSelector:  map[string]string{"kubernetes.io/os": "linux"},
			StorageSize:   "10Gi",
		},
	}

	stsTemplate := podTemplate(instance, "", "production", "", false, false, false)
	if got := stsTemplate.Spec.NodeSelector["kubernetes.io/os"]; got != "linux" {
		t.Fatalf("expected local node selector, got %q", got)
	}
	if _, ok := stsTemplate.Spec.NodeSelector["node.cluster.x-k8s.io/pool"]; ok {
		t.Fatalf("expected custom node selector to replace managed default")
	}

	pvc := dataVolumeClaim(instance)
	if got := pvc.Spec.Resources.Requests.Storage().String(); got != "10Gi" {
		t.Fatalf("expected local PVC size, got %q", got)
	}
}

func dataPersistentVolumeClaim(instance *kurav1alpha1.KuraInstance, ordinal int, storage string) *corev1.PersistentVolumeClaim {
	return &corev1.PersistentVolumeClaim{
		ObjectMeta: metav1.ObjectMeta{
			Name:      fmt.Sprintf("data-%s-%d", instance.Name, ordinal),
			Namespace: instance.Namespace,
			Labels:    labels(instance),
		},
		Spec: corev1.PersistentVolumeClaimSpec{
			AccessModes: []corev1.PersistentVolumeAccessMode{corev1.ReadWriteOncePod},
			Resources: corev1.VolumeResourceRequirements{
				Requests: corev1.ResourceList{corev1.ResourceStorage: resource.MustParse(storage)},
			},
		},
	}
}

func TestRolloutStatusRequiresUpdatedReadyReplicas(t *testing.T) {
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: "kura-tuist-eu-west-1", Generation: 2},
		Spec: kurav1alpha1.KuraInstanceSpec{
			Image: "ghcr.io/tuist/kura:0.5.3",
		},
		Status: kurav1alpha1.KuraInstanceStatus{
			ObservedImage: "ghcr.io/tuist/kura:0.5.2",
		},
	}
	sts := &appsv1.StatefulSet{
		ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Generation: 2},
		Spec:       statefulSetSpecWithImage(instance.Spec.Image, ""),
		Status: appsv1.StatefulSetStatus{
			ObservedGeneration: 2,
			ReadyReplicas:      3,
			UpdatedReplicas:    1,
			CurrentRevision:    "kura-abc",
			UpdateRevision:     "kura-def",
		},
	}

	status := rolloutStatusFromStatefulSet(instance, sts)

	if status.phase != "Pending" {
		t.Fatalf("expected rollout to remain pending, got %q", status.phase)
	}
	if status.observedImage != "ghcr.io/tuist/kura:0.5.2" {
		t.Fatalf("expected observed image to stay on previous image, got %q", status.observedImage)
	}
}

func TestRolloutStatusMarksReadyOnlyForCurrentRevision(t *testing.T) {
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: "kura-tuist-eu-west-1", Generation: 2},
		Spec: kurav1alpha1.KuraInstanceSpec{
			Image: "ghcr.io/tuist/kura:0.5.3",
		},
		Status: kurav1alpha1.KuraInstanceStatus{
			ObservedImage: "ghcr.io/tuist/kura:0.5.2",
		},
	}
	sts := &appsv1.StatefulSet{
		ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Generation: 2},
		Spec:       statefulSetSpecWithImage(instance.Spec.Image, ""),
		Status: appsv1.StatefulSetStatus{
			ObservedGeneration: 2,
			ReadyReplicas:      3,
			UpdatedReplicas:    3,
			CurrentRevision:    "kura-def",
			UpdateRevision:     "kura-def",
		},
	}

	status := rolloutStatusFromStatefulSet(instance, sts)

	if status.phase != "Ready" {
		t.Fatalf("expected rollout to be ready, got %q", status.phase)
	}
	if status.observedImage != "ghcr.io/tuist/kura:0.5.3" {
		t.Fatalf("expected observed image to advance, got %q", status.observedImage)
	}
}

func TestRolloutStatusIgnoresStatefulSetOnPreviousTemplate(t *testing.T) {
	for _, strategy := range []appsv1.StatefulSetUpdateStrategyType{
		appsv1.RollingUpdateStatefulSetStrategyType,
		appsv1.OnDeleteStatefulSetStrategyType,
	} {
		t.Run(string(strategy), func(t *testing.T) {
			instance := &kurav1alpha1.KuraInstance{
				Spec:   kurav1alpha1.KuraInstanceSpec{Image: "ghcr.io/tuist/kura:new", Replicas: ptr(int32(2))},
				Status: kurav1alpha1.KuraInstanceStatus{ObservedImage: "ghcr.io/tuist/kura:old"},
			}
			sts := &appsv1.StatefulSet{
				ObjectMeta: metav1.ObjectMeta{Generation: 1},
				Spec:       statefulSetSpecWithImage("ghcr.io/tuist/kura:old", strategy),
				Status:     appsv1.StatefulSetStatus{ObservedGeneration: 1, Replicas: 2, ReadyReplicas: 2, UpdatedReplicas: 2, CurrentRevision: "old", UpdateRevision: "old"},
			}

			status := rolloutStatusFromStatefulSet(instance, sts)

			if status.phase != "Pending" || status.observedImage != "ghcr.io/tuist/kura:old" {
				t.Fatalf("got phase=%q image=%q; want Pending on the previous image", status.phase, status.observedImage)
			}
		})
	}
}

func statefulSetSpecWithImage(image string, strategy appsv1.StatefulSetUpdateStrategyType) appsv1.StatefulSetSpec {
	return appsv1.StatefulSetSpec{
		UpdateStrategy: appsv1.StatefulSetUpdateStrategy{Type: strategy},
		Template: corev1.PodTemplateSpec{Spec: corev1.PodSpec{Containers: []corev1.Container{
			{Name: kuraContainerName, Image: image},
		}}},
	}
}

func containsString(values []string, needle string) bool {
	for _, value := range values {
		if value == needle {
			return true
		}
	}
	return false
}

func containsExtKeyUsage(values []x509.ExtKeyUsage, needle x509.ExtKeyUsage) bool {
	for _, value := range values {
		if value == needle {
			return true
		}
	}
	return false
}

func cloneSecretData(data map[string][]byte) map[string][]byte {
	clone := make(map[string][]byte, len(data))
	for key, value := range data {
		clone[key] = bytes.Clone(value)
	}
	return clone
}

func secretDataEqual(left, right map[string][]byte) bool {
	if len(left) != len(right) {
		return false
	}
	for key, leftValue := range left {
		rightValue, ok := right[key]
		if !ok || !bytes.Equal(leftValue, rightValue) {
			return false
		}
	}
	return true
}

func kuraPod(instanceName, namespace string, ordinal int, ready bool) *corev1.Pod {
	return kuraPodCreatedAt(instanceName, namespace, ordinal, ready, time.Time{})
}

func kuraPodCreatedAt(instanceName, namespace string, ordinal int, ready bool, createdAt time.Time) *corev1.Pod {
	status := corev1.ConditionFalse
	if ready {
		status = corev1.ConditionTrue
	}
	podName := fmt.Sprintf("%s-%d", instanceName, ordinal)
	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{
			Name:      podName,
			Namespace: namespace,
			Labels: map[string]string{
				"app.kubernetes.io/name":             "kura",
				"app.kubernetes.io/instance":         instanceName,
				"statefulset.kubernetes.io/pod-name": podName,
			},
		},
		Status: corev1.PodStatus{
			Conditions: []corev1.PodCondition{{Type: corev1.PodReady, Status: status}},
		},
	}
	if !createdAt.IsZero() {
		pod.CreationTimestamp = metav1.NewTime(createdAt)
	}
	return pod
}

func TestChoosePrimaryPod(t *testing.T) {
	const name = "kura-tuist-eu-1"
	type podSpec struct {
		ordinal int
		ready   bool
	}
	cases := []struct {
		title   string
		current string
		pods    []podSpec
		want    string
	}{
		{"defaults to ordinal 0 before any pod is ready", "", nil, name + "-0"},
		{"picks the lowest ready ordinal", "", []podSpec{{0, true}, {1, true}, {2, true}}, name + "-0"},
		{"sticks to the current primary while it stays ready", name + "-1", []podSpec{{0, true}, {1, true}, {2, true}}, name + "-1"},
		{"fails over to the lowest ready pod when the current primary is unready", name + "-0", []podSpec{{0, false}, {1, true}, {2, true}}, name + "-1"},
		{"keeps the current primary when nothing is ready", name + "-1", []podSpec{{0, false}, {1, false}}, name + "-1"},
		{"orders ordinals numerically, not lexically", "", []podSpec{{2, true}, {10, true}}, name + "-2"},
	}

	for _, tc := range cases {
		t.Run(tc.title, func(t *testing.T) {
			pods := make([]corev1.Pod, 0, len(tc.pods))
			for _, spec := range tc.pods {
				pods = append(pods, *kuraPod(name, "kura", spec.ordinal, spec.ready))
			}
			if got := choosePrimaryPod(tc.current, name, pods, nil); got != tc.want {
				t.Fatalf("choosePrimaryPod(%q) = %q, want %q", tc.current, got, tc.want)
			}
		})
	}
}

func TestChoosePrimaryPodUsesRuntimeRoutability(t *testing.T) {
	const name = "kura-tuist-eu-1"
	pods := []corev1.Pod{
		*kuraPod(name, "kura", 0, true),
		*kuraPod(name, "kura", 1, true),
		*kuraPod(name, "kura", 2, true),
	}
	routable := map[string]bool{
		name + "-0": true,
		name + "-1": false,
		name + "-2": true,
	}

	if got := choosePrimaryPod(name+"-1", name, pods, routable); got != name+"-0" {
		t.Fatalf("expected runtime-unhealthy primary to fail over to lowest routable pod, got %q", got)
	}
}

func TestPrimaryPodHealthRuntimeConfirmedIgnoresAge(t *testing.T) {
	// A freshly-rolled pod the runtime confirms as Ready+serving (bootstrap
	// complete) is promotable immediately — the minPrimaryPodAge gate does NOT
	// apply on the runtime-confirmed path, so a rolling deploy can fail over to a
	// just-restarted standby without a gap.
	const name = "kura-tuist-eu-1"
	now := time.Now()
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "kura"},
		Spec:       kurav1alpha1.KuraInstanceSpec{Replicas: ptr(int32(3))},
	}
	pods := []corev1.Pod{
		*kuraPodCreatedAt(name, "kura", 0, true, now.Add(-2*time.Minute)),
		*kuraPodCreatedAt(name, "kura", 1, true, now.Add(-30*time.Minute)),
		*kuraPodCreatedAt(name, "kura", 2, true, now.Add(-30*time.Minute)),
	}
	reconciler := &KuraInstanceReconciler{
		RuntimeStatusClient: fakeRuntimeStatusClient{
			statuses: map[string]runtimeStatus{
				name + "-0": {Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 2},
				name + "-1": {Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 2},
				name + "-2": {Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 2},
			},
		},
	}

	routable, _ := reconciler.primaryPodHealth(context.Background(), instance, pods)
	if !routable[name+"-0"] {
		t.Fatal("expected a runtime-confirmed fresh pod to be routable (gapless deploy)")
	}
	if !routable[name+"-1"] || !routable[name+"-2"] {
		t.Fatalf("expected older pods to stay routable, got %v", routable)
	}
}

func TestPrimaryPodHealthAgeGatesWhenRuntimeStatusUnavailable(t *testing.T) {
	// Fallback path: when the runtime status endpoint is unreachable for every
	// pod we have no bootstrap signal, so the minPrimaryPodAge buffer still
	// excludes a freshly-restarted pod from becoming primary.
	const name = "kura-tuist-eu-1"
	now := time.Now()
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "kura"},
		Spec:       kurav1alpha1.KuraInstanceSpec{Replicas: ptr(int32(3))},
	}
	pods := []corev1.Pod{
		*kuraPodCreatedAt(name, "kura", 0, true, now.Add(-2*time.Minute)),
		*kuraPodCreatedAt(name, "kura", 1, true, now.Add(-30*time.Minute)),
		*kuraPodCreatedAt(name, "kura", 2, true, now.Add(-30*time.Minute)),
	}
	reconciler := &KuraInstanceReconciler{
		RuntimeStatusClient: fakeRuntimeStatusClient{err: fmt.Errorf("status endpoint unreachable")},
	}

	routable, _ := reconciler.primaryPodHealth(context.Background(), instance, pods)
	if routable[name+"-0"] {
		t.Fatal("expected fresh pod to be excluded when the runtime bootstrap signal is unavailable")
	}
	if !routable[name+"-1"] || !routable[name+"-2"] {
		t.Fatalf("expected older pods to stay eligible in the fallback, got %v", routable)
	}
	if got := choosePrimaryPod(name+"-0", name, pods, routable); got != name+"-1" {
		t.Fatalf("expected fresh current primary to fail over to an older eligible pod, got %q", got)
	}
}

func TestRuntimeStatusRoutable(t *testing.T) {
	routable := runtimeStatus{Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 2}
	if !runtimeStatusRoutable(routable, 3) {
		t.Fatal("expected serving pod with a peer to be routable")
	}

	isolated := runtimeStatus{Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 1}
	if runtimeStatusRoutable(isolated, 3) {
		t.Fatal("expected isolated three-replica pod to be unroutable")
	}

	singleReplica := runtimeStatus{Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 1}
	if !runtimeStatusRoutable(singleReplica, 1) {
		t.Fatal("expected single-replica pod to be routable with one ring member")
	}
}

func TestKuraInstanceReconcilePinsPublicBackendServiceToPrimaryPod(t *testing.T) {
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
			AccountHandle:    "tuist",
			TenantID:         "tuist",
			Region:           "eu",
			Image:            "ghcr.io/tuist/kura:0.5.2",
			PublicHost:       "tuist-eu-1.kura.tuist.dev",
			GRPCPublicHost:   "grpc.tuist-eu-1.kura.tuist.dev",
			StorageClassName: "hcloud-volumes",
		},
	}
	sharedSecret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: sharedSecretsName, Namespace: instance.Namespace, ResourceVersion: "1"},
	}
	client := fake.NewClientBuilder().WithScheme(scheme).WithStatusSubresource(instance, &corev1.Pod{}).WithObjects(
		instance,
		sharedSecret,
		kuraPod(instance.Name, instance.Namespace, 0, true),
		kuraPod(instance.Name, instance.Namespace, 1, true),
		kuraPod(instance.Name, instance.Namespace, 2, true),
	).Build()
	reconciler := &KuraInstanceReconciler{
		Client: client,
		Scheme: scheme,
		RuntimeStatusClient: fakeRuntimeStatusClient{
			statuses: map[string]runtimeStatus{
				instance.Name + "-0": {Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 2},
				instance.Name + "-1": {Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 2},
				instance.Name + "-2": {Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 2},
			},
		},
	}

	req := ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}
	if _, err := reconciler.Reconcile(ctx, req); err != nil {
		t.Fatal(err)
	}

	assertServiceRoutesTo(t, reconciler, instance.Name, instance.Namespace, instance.Name+"-0")

	setPodReady(t, reconciler, instance.Name+"-0", instance.Namespace, false)
	if _, err := reconciler.Reconcile(ctx, req); err != nil {
		t.Fatal(err)
	}
	assertServiceRoutesTo(t, reconciler, instance.Name, instance.Namespace, instance.Name+"-1")

	setPodReady(t, reconciler, instance.Name+"-0", instance.Namespace, true)
	if _, err := reconciler.Reconcile(ctx, req); err != nil {
		t.Fatal(err)
	}
	assertServiceRoutesTo(t, reconciler, instance.Name, instance.Namespace, instance.Name+"-1")
}

func TestKuraInstanceReconcileFailsOverFromRuntimeUnroutablePrimary(t *testing.T) {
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
			AccountHandle:    "tuist",
			TenantID:         "tuist",
			Region:           "eu",
			Image:            "ghcr.io/tuist/kura:0.5.2",
			PublicHost:       "tuist-eu-1.kura.tuist.dev",
			GRPCPublicHost:   "grpc.tuist-eu-1.kura.tuist.dev",
			StorageClassName: "hcloud-volumes",
		},
	}
	sharedSecret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: sharedSecretsName, Namespace: instance.Namespace, ResourceVersion: "1"},
	}
	publicService := &corev1.Service{
		ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace},
		Spec: corev1.ServiceSpec{
			Selector: primaryServiceSelector(instance, instance.Name+"-1"),
		},
	}
	client := fake.NewClientBuilder().WithScheme(scheme).WithStatusSubresource(instance, &corev1.Pod{}).WithObjects(
		instance,
		sharedSecret,
		publicService,
		kuraPod(instance.Name, instance.Namespace, 0, true),
		kuraPod(instance.Name, instance.Namespace, 1, true),
		kuraPod(instance.Name, instance.Namespace, 2, true),
	).Build()
	reconciler := &KuraInstanceReconciler{
		Client: client,
		Scheme: scheme,
		RuntimeStatusClient: fakeRuntimeStatusClient{
			statuses: map[string]runtimeStatus{
				instance.Name + "-0": {Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 2},
				instance.Name + "-1": {Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 1},
				instance.Name + "-2": {Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 2},
			},
		},
	}

	req := ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}
	if _, err := reconciler.Reconcile(ctx, req); err != nil {
		t.Fatal(err)
	}

	assertServiceRoutesTo(t, reconciler, instance.Name, instance.Namespace, instance.Name+"-0")
}

func assertServiceRoutesTo(t *testing.T, r *KuraInstanceReconciler, name, namespace, wantPod string) {
	t.Helper()
	service := &corev1.Service{}
	if err := r.Get(context.Background(), types.NamespacedName{Name: name, Namespace: namespace}, service); err != nil {
		t.Fatalf("get service %s: %v", name, err)
	}
	if got := service.Spec.Selector[podNameLabel]; got != wantPod {
		t.Fatalf("expected service %s to route to %q, got %q", name, wantPod, got)
	}
	if got := service.Spec.Selector["app.kubernetes.io/instance"]; got != name && service.Spec.Selector["app.kubernetes.io/name"] != "kura" {
		t.Fatalf("expected service %s to keep the instance selector labels, got %v", name, service.Spec.Selector)
	}
}

func volumeByName(volumes []corev1.Volume, name string) *corev1.Volume {
	for i := range volumes {
		if volumes[i].Name == name {
			return &volumes[i]
		}
	}
	return nil
}

func setPodReady(t *testing.T, r *KuraInstanceReconciler, name, namespace string, ready bool) {
	t.Helper()
	pod := &corev1.Pod{}
	if err := r.Get(context.Background(), types.NamespacedName{Name: name, Namespace: namespace}, pod); err != nil {
		t.Fatalf("get pod %s: %v", name, err)
	}
	status := corev1.ConditionFalse
	if ready {
		status = corev1.ConditionTrue
	}
	pod.Status.Conditions = []corev1.PodCondition{{Type: corev1.PodReady, Status: status}}
	if err := r.Status().Update(context.Background(), pod); err != nil {
		t.Fatalf("update pod %s: %v", name, err)
	}
}

type fakeRuntimeStatusClient struct {
	statuses map[string]runtimeStatus
	err      error
}

func (c fakeRuntimeStatusClient) Status(_ context.Context, pod corev1.Pod) (runtimeStatus, error) {
	if c.err != nil {
		return runtimeStatus{}, c.err
	}
	status, ok := c.statuses[pod.Name]
	if !ok {
		return runtimeStatus{}, fmt.Errorf("missing fake status for %s", pod.Name)
	}
	return status, nil
}

func TestAggregateRolloutHealthAppliesPerFieldSemantics(t *testing.T) {
	const name = "kura-tuist-eu-1"
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "kura"},
		Spec:       kurav1alpha1.KuraInstanceSpec{Replicas: ptr(int32(2))},
	}
	pods := []corev1.Pod{
		*kuraPod(name, "kura", 0, true),
		*kuraPod(name, "kura", 1, false),
	}
	reconciler := &KuraInstanceReconciler{
		RuntimeStatusClient: fakeRuntimeStatusClient{
			statuses: map[string]runtimeStatus{
				name + "-0": {
					Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 2,
					BackfillingPeers: 0, MemoryPressureState: 0,
					FDTimeoutCount: 2, PeerConnectionFailureCount: 1,
				},
				name + "-1": {
					Ready: false, State: "bootstrapping", RingMembers: 1,
					BackfillingPeers: 1, MemoryPressureState: 2,
					FDTimeoutCount: 1, PeerConnectionFailureCount: 4,
				},
			},
		},
	}

	reconciler.sampleRuntimeStatuses(context.Background(), instance, pods)
	health := reconciler.aggregateRolloutHealth(instance, pods)

	if health.Ready {
		t.Fatal("expected the sick standby to drag Ready down (conjunction)")
	}
	if health.Serving {
		t.Fatal("expected the sick standby to drag Serving down (conjunction)")
	}
	if health.RingConsistent {
		t.Fatal("expected mismatched ring-member counts to clear RingConsistent")
	}
	if health.BackfillingPeers != 1 {
		t.Fatalf("expected summed backfilling peers, got %d", health.BackfillingPeers)
	}
	if health.FDTimeoutCount != 3 {
		t.Fatalf("expected summed fd timeouts, got %d", health.FDTimeoutCount)
	}
	if health.PeerConnectionFailures != 5 {
		t.Fatalf("expected summed peer failures, got %d", health.PeerConnectionFailures)
	}
	if health.MemoryPressureState != 2 {
		t.Fatalf("expected max memory pressure, got %d", health.MemoryPressureState)
	}
	if health.SampledPods != 2 || health.ExpectedPods != 2 {
		t.Fatalf("expected 2/2 sampled pods, got %d/%d", health.SampledPods, health.ExpectedPods)
	}
	if health.SampledAt == nil {
		t.Fatal("expected a sample timestamp")
	}
}

func TestAggregateRolloutHealthHealthyConjunctions(t *testing.T) {
	const name = "kura-tuist-eu-1"
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "kura"},
		Spec:       kurav1alpha1.KuraInstanceSpec{Replicas: ptr(int32(2))},
	}
	pods := []corev1.Pod{
		*kuraPod(name, "kura", 0, true),
		*kuraPod(name, "kura", 1, true),
	}
	reconciler := &KuraInstanceReconciler{
		RuntimeStatusClient: fakeRuntimeStatusClient{
			statuses: map[string]runtimeStatus{
				// Different process-local generations are irrelevant: the
				// pods agree on the ring size, which is the comparable
				// mesh-view signal.
				name + "-0": {Ready: true, State: "serving", WriterLockOwned: true, Generation: 4, RingMembers: 2},
				name + "-1": {Ready: true, State: "serving", Generation: 9, RingMembers: 2},
			},
		},
	}

	reconciler.sampleRuntimeStatuses(context.Background(), instance, pods)
	health := reconciler.aggregateRolloutHealth(instance, pods)

	if !health.Ready || !health.Serving || !health.RingConsistent {
		t.Fatalf("expected healthy conjunctions, got %+v", health)
	}
}

func TestAggregateRolloutHealthComparesRingFingerprints(t *testing.T) {
	const name = "kura-tuist-eu-1"
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "kura"},
		Spec:       kurav1alpha1.KuraInstanceSpec{Replicas: ptr(int32(2))},
	}
	pods := []corev1.Pod{
		*kuraPod(name, "kura", 0, true),
		*kuraPod(name, "kura", 1, true),
	}
	reconciler := &KuraInstanceReconciler{
		RuntimeStatusClient: fakeRuntimeStatusClient{
			statuses: map[string]runtimeStatus{
				// Equal ring sizes but disjoint member views: size-only
				// comparison would wrongly report a consistent ring.
				name + "-0": {Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 2, RingFingerprint: "aaaa000011112222"},
				name + "-1": {Ready: true, State: "serving", RingMembers: 2, RingFingerprint: "bbbb000011112222"},
			},
		},
	}

	reconciler.sampleRuntimeStatuses(context.Background(), instance, pods)
	health := reconciler.aggregateRolloutHealth(instance, pods)

	if health.RingConsistent {
		t.Fatal("expected differing ring fingerprints to clear RingConsistent despite equal sizes")
	}
	if !health.Ready || !health.Serving {
		t.Fatalf("expected the other conjunctions to be unaffected, got %+v", health)
	}
}

func TestAggregateRolloutHealthMatchingFingerprintsStayConsistent(t *testing.T) {
	const name = "kura-tuist-eu-1"
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "kura"},
		Spec:       kurav1alpha1.KuraInstanceSpec{Replicas: ptr(int32(2))},
	}
	pods := []corev1.Pod{
		*kuraPod(name, "kura", 0, true),
		*kuraPod(name, "kura", 1, true),
	}
	reconciler := &KuraInstanceReconciler{
		RuntimeStatusClient: fakeRuntimeStatusClient{
			statuses: map[string]runtimeStatus{
				// A runtime predating the fingerprint (empty string) only
				// contributes the size comparison; the fingerprinted pod
				// cannot be declared inconsistent against it.
				name + "-0": {Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 2, RingFingerprint: "aaaa000011112222"},
				name + "-1": {Ready: true, State: "serving", RingMembers: 2},
			},
		},
	}

	reconciler.sampleRuntimeStatuses(context.Background(), instance, pods)
	health := reconciler.aggregateRolloutHealth(instance, pods)

	if !health.RingConsistent {
		t.Fatalf("expected a legacy pod without a fingerprint to fall back to size comparison, got %+v", health)
	}
}

func TestAggregateRolloutHealthClampsCounterResets(t *testing.T) {
	// A pod restart resets its process-local counters; the published
	// aggregate must never go backwards because of it.
	const name = "kura-tuist-eu-1"
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "kura"},
		Spec:       kurav1alpha1.KuraInstanceSpec{Replicas: ptr(int32(1))},
	}
	pods := []corev1.Pod{*kuraPod(name, "kura", 0, true)}

	before := &KuraInstanceReconciler{
		RuntimeStatusClient: fakeRuntimeStatusClient{
			statuses: map[string]runtimeStatus{
				name + "-0": {Ready: true, State: "serving", FDTimeoutCount: 7, PeerConnectionFailureCount: 3},
			},
		},
	}
	before.sampleRuntimeStatuses(context.Background(), instance, pods)

	// Same reconciler observes the pod again after a restart reset its
	// counters to lower values.
	before.RuntimeStatusClient = fakeRuntimeStatusClient{
		statuses: map[string]runtimeStatus{
			name + "-0": {Ready: true, State: "serving", FDTimeoutCount: 1, PeerConnectionFailureCount: 0},
		},
	}
	before.sampleRuntimeStatuses(context.Background(), instance, pods)
	health := before.aggregateRolloutHealth(instance, pods)

	if health.FDTimeoutCount != 8 {
		t.Fatalf("expected reset-clamped fd timeouts 7+1=8, got %d", health.FDTimeoutCount)
	}
	if health.PeerConnectionFailures != 3 {
		t.Fatalf("expected reset-clamped peer failures 3+0=3, got %d", health.PeerConnectionFailures)
	}
}

func TestAggregateRolloutHealthKeepsLastKnownSampleForUnreachablePod(t *testing.T) {
	const name = "kura-tuist-eu-1"
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "kura"},
		Spec:       kurav1alpha1.KuraInstanceSpec{Replicas: ptr(int32(1))},
	}
	pods := []corev1.Pod{*kuraPod(name, "kura", 0, true)}

	reconciler := &KuraInstanceReconciler{
		RuntimeStatusClient: fakeRuntimeStatusClient{
			statuses: map[string]runtimeStatus{
				name + "-0": {Ready: true, State: "serving", Generation: 2},
			},
		},
	}
	reconciler.sampleRuntimeStatuses(context.Background(), instance, pods)
	first := reconciler.aggregateRolloutHealth(instance, pods)
	if first.SampledAt == nil {
		t.Fatal("expected a sample timestamp")
	}

	// The pod stops answering; the aggregate keeps the last-known report
	// with its old timestamp so the consumer sees staleness, not absence.
	reconciler.RuntimeStatusClient = fakeRuntimeStatusClient{err: fmt.Errorf("unreachable")}
	reconciler.sampleRuntimeStatuses(context.Background(), instance, pods)
	second := reconciler.aggregateRolloutHealth(instance, pods)

	if second.SampledPods != 1 {
		t.Fatalf("expected the cached sample to keep counting, got %d", second.SampledPods)
	}
	if !second.Ready {
		t.Fatal("expected the cached ready report to carry over")
	}
	if !second.SampledAt.Equal(first.SampledAt) {
		t.Fatalf("expected the stale timestamp to be preserved, got %v vs %v", second.SampledAt, first.SampledAt)
	}
}

func TestAggregateRolloutHealthUnsampledExpectedPodBlocksConjunctions(t *testing.T) {
	// One expected replica never came up (or never answered): the
	// conjunctions must fail rather than narrow to the pods that answered.
	const name = "kura-tuist-eu-1"
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "kura"},
		Spec:       kurav1alpha1.KuraInstanceSpec{Replicas: ptr(int32(2))},
	}
	pods := []corev1.Pod{*kuraPod(name, "kura", 0, true)}

	reconciler := &KuraInstanceReconciler{
		RuntimeStatusClient: fakeRuntimeStatusClient{
			statuses: map[string]runtimeStatus{
				name + "-0": {Ready: true, State: "serving", Generation: 2},
			},
		},
	}
	reconciler.sampleRuntimeStatuses(context.Background(), instance, pods)
	health := reconciler.aggregateRolloutHealth(instance, pods)

	if health.Ready || health.Serving || health.RingConsistent {
		t.Fatalf("expected a missing expected pod to fail the conjunctions, got %+v", health)
	}
	if health.SampledPods != 1 || health.ExpectedPods != 2 {
		t.Fatalf("expected 1/2 sampled, got %d/%d", health.SampledPods, health.ExpectedPods)
	}
}

func TestKuraInstanceReconcileExposesNodePortDataPlane(t *testing.T) {
	ctx := context.Background()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: "kura-tuist-scw-fr-par", Namespace: "kura"},
		Spec: kurav1alpha1.KuraInstanceSpec{
			AccountHandle:    "tuist",
			TenantID:         "tuist",
			Region:           "scw-fr-par-runners",
			Image:            "ghcr.io/tuist/kura:0.5.2",
			StorageClassName: "scw-bssd",
			Private:          true,
			ExposeNodePort:   true,
			ClientCIDRs:      []string{"172.16.0.0/22"},
			PodAnnotations:   map[string]string{"kubernetes.io/egress-bandwidth": "500M"},
			NodeSelector:     map[string]string{"node.cluster.x-k8s.io/pool": "kura-scw-fr-par"},
		},
	}
	sharedSecret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: sharedSecretsName, Namespace: instance.Namespace, ResourceVersion: "1"},
	}
	node := &corev1.Node{
		ObjectMeta: metav1.ObjectMeta{Name: "scw-node-1", Labels: map[string]string{"tuist.dev/pn-ipv4": "172.16.0.2"}},
	}
	pod := kuraPod(instance.Name, instance.Namespace, 0, true)
	pod.Spec.NodeName = node.Name

	client := fake.NewClientBuilder().WithScheme(scheme).WithStatusSubresource(instance, &corev1.Pod{}).WithObjects(
		instance,
		sharedSecret,
		node,
		pod,
	).Build()
	reconciler := &KuraInstanceReconciler{
		Client:    client,
		APIReader: client,
		Scheme:    scheme,
		RuntimeStatusClient: fakeRuntimeStatusClient{
			statuses: map[string]runtimeStatus{
				instance.Name + "-0": {Ready: true, State: "serving", WriterLockOwned: true},
			},
		},
	}

	req := ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}
	if _, err := reconciler.Reconcile(ctx, req); err != nil {
		t.Fatal(err)
	}

	service := &corev1.Service{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name + "-external", Namespace: instance.Namespace}, service); err != nil {
		t.Fatalf("get external service: %v", err)
	}
	if service.Spec.Type != corev1.ServiceTypeNodePort {
		t.Fatalf("expected NodePort service, got %q", service.Spec.Type)
	}
	if service.Spec.ExternalTrafficPolicy != corev1.ServiceExternalTrafficPolicyLocal {
		t.Fatalf("expected externalTrafficPolicy Local, got %q", service.Spec.ExternalTrafficPolicy)
	}
	if len(service.Spec.Ports) != 1 {
		t.Fatalf("expected only the co-hosted cache port on the external service, got %v", service.Spec.Ports)
	}
	if got := service.Spec.Selector[podNameLabel]; got != instance.Name+"-0" {
		t.Fatalf("expected external service pinned to primary pod, got %q", got)
	}

	// The fake client never allocates NodePorts; simulate the API
	// server so the second reconcile must preserve them.
	for i := range service.Spec.Ports {
		if service.Spec.Ports[i].Name == "http" {
			service.Spec.Ports[i].NodePort = 30080
		}
	}
	if err := reconciler.Update(ctx, service); err != nil {
		t.Fatal(err)
	}
	if _, err := reconciler.Reconcile(ctx, req); err != nil {
		t.Fatal(err)
	}

	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name + "-external", Namespace: instance.Namespace}, service); err != nil {
		t.Fatal(err)
	}
	allocated := map[string]int32{}
	for _, port := range service.Spec.Ports {
		allocated[port.Name] = port.NodePort
	}
	if allocated["http"] != 30080 {
		t.Fatalf("expected allocated NodePort preserved across reconciles, got %v", allocated)
	}

	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, instance); err != nil {
		t.Fatal(err)
	}
	if instance.Status.NodeAddress != "172.16.0.2" {
		t.Fatalf("expected status.nodeAddress from the node's pn-ipv4 label, got %q", instance.Status.NodeAddress)
	}
	if instance.Status.NodePortCache != 30080 {
		t.Fatalf("expected status NodePort 30080, got %d", instance.Status.NodePortCache)
	}

	policy := &networkingv1.NetworkPolicy{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, policy); err != nil {
		t.Fatal(err)
	}
	foundIPBlock := false
	for _, rule := range policy.Spec.Ingress {
		for _, peer := range rule.From {
			if peer.IPBlock != nil && peer.IPBlock.CIDR == "172.16.0.0/22" {
				foundIPBlock = true
			}
		}
	}
	if !foundIPBlock {
		t.Fatalf("expected NetworkPolicy ipBlock rule for client CIDR, got %+v", policy.Spec.Ingress)
	}

	sts := &appsv1.StatefulSet{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, sts); err != nil {
		t.Fatal(err)
	}
	annotations := sts.Spec.Template.Annotations
	if annotations["kubernetes.io/egress-bandwidth"] != "500M" {
		t.Fatalf("expected pod annotation passthrough, got %v", annotations)
	}
	if annotations["prometheus.io/scrape"] != "true" {
		t.Fatalf("expected controller-owned annotations preserved, got %v", annotations)
	}

	instance.Spec.ExposeNodePort = false
	if err := reconciler.Update(ctx, instance); err != nil {
		t.Fatal(err)
	}
	if _, err := reconciler.Reconcile(ctx, req); err != nil {
		t.Fatal(err)
	}
	err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name + "-external", Namespace: instance.Namespace}, &corev1.Service{})
	if !apierrors.IsNotFound(err) {
		t.Fatalf("expected external service deleted when exposure is disabled, got %v", err)
	}
}

func TestKuraInstancePodTemplateRendersTolerations(t *testing.T) {
	ctx := context.Background()
	scheme := meshTestScheme(t)

	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: "kura-tuist-scw-fr-par", Namespace: "kura"},
		Spec: kurav1alpha1.KuraInstanceSpec{
			AccountHandle: "tuist",
			TenantID:      "tuist",
			Region:        "scw-fr-par-runners",
			Image:         "ghcr.io/tuist/kura:0.5.2",
			Private:       true,
			NodeSelector:  map[string]string{"node.cluster.x-k8s.io/pool": "kura-scw-fr-par"},
			Tolerations: []corev1.Toleration{{
				Key:      "tuist.dev/runner-cache",
				Operator: corev1.TolerationOpExists,
				Effect:   corev1.TaintEffectNoSchedule,
			}},
		},
	}
	sharedSecret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: sharedSecretsName, Namespace: instance.Namespace, ResourceVersion: "12345"},
	}
	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance, sharedSecret).WithStatusSubresource(instance).Build(),
		Scheme: scheme,
	}
	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	sts := &appsv1.StatefulSet{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, sts); err != nil {
		t.Fatal(err)
	}
	found := false
	for _, tol := range sts.Spec.Template.Spec.Tolerations {
		if tol.Key == "tuist.dev/runner-cache" && tol.Effect == corev1.TaintEffectNoSchedule {
			found = true
		}
	}
	if !found {
		t.Fatalf("expected the runner-cache toleration on the pod template, got %#v", sts.Spec.Template.Spec.Tolerations)
	}
}

func TestBaseEnvKeepsTransitionalGRPCPortForPreCohostedImages(t *testing.T) {
	instance := &kurav1alpha1.KuraInstance{Spec: kurav1alpha1.KuraInstanceSpec{
		Image: "ghcr.io/tuist/kura:0.10.15",
	}}
	for _, env := range baseEnv(instance, "", "production") {
		if env.Name == "KURA_GRPC_PORT" {
			if env.Value != "50051" {
				t.Fatalf("expected the transitional KURA_GRPC_PORT to keep the old default 50051, got %q", env.Value)
			}
			return
		}
	}
	t.Fatal("expected KURA_GRPC_PORT in the pod env: pre-cohosted images hard-require it and would crash-loop without it")
}

func TestBaseEnvPreservesExplicitManagedCacheOverride(t *testing.T) {
	instance := &kurav1alpha1.KuraInstance{Spec: kurav1alpha1.KuraInstanceSpec{
		ExtraEnv: []corev1.EnvVar{{
			Name:  snapshotCacheMaxBytesEnvVar,
			Value: "16777216",
		}},
	}}
	env := append(baseEnv(instance, "", "production"), instance.Spec.ExtraEnv...)

	count := 0
	for _, envVar := range env {
		if envVar.Name == snapshotCacheMaxBytesEnvVar {
			count++
			if envVar.Value != "16777216" {
				t.Fatalf("expected explicit managed cache override to be preserved, got %q", envVar.Value)
			}
		}
	}
	if count != 1 {
		t.Fatalf("expected exactly one %s entry, got %d", snapshotCacheMaxBytesEnvVar, count)
	}
}

func TestReconcileStaleDataStorage(t *testing.T) {
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	const (
		instanceName = "kura-acme-scw-fr-par"
		namespace    = "kura"
	)
	pvcName := "data-" + instanceName + "-0"

	newInstance := func() *kurav1alpha1.KuraInstance {
		return &kurav1alpha1.KuraInstance{
			ObjectMeta: metav1.ObjectMeta{Name: instanceName, Namespace: namespace},
			Spec: kurav1alpha1.KuraInstanceSpec{
				Replicas:         ptr(int32(1)),
				StorageClassName: "scw-local-nvme",
			},
		}
	}
	newSTS := func() *appsv1.StatefulSet {
		return &appsv1.StatefulSet{ObjectMeta: metav1.ObjectMeta{Name: instanceName, Namespace: namespace}}
	}
	boundPVC := func(storageClass, volumeName string) *corev1.PersistentVolumeClaim {
		sc := storageClass
		return &corev1.PersistentVolumeClaim{
			ObjectMeta: metav1.ObjectMeta{Name: pvcName, Namespace: namespace},
			Spec:       corev1.PersistentVolumeClaimSpec{StorageClassName: &sc, VolumeName: volumeName},
			Status:     corev1.PersistentVolumeClaimStatus{Phase: corev1.ClaimBound},
		}
	}
	pvPinnedTo := func(name, hostname string) *corev1.PersistentVolume {
		return &corev1.PersistentVolume{
			ObjectMeta: metav1.ObjectMeta{Name: name},
			Spec: corev1.PersistentVolumeSpec{NodeAffinity: &corev1.VolumeNodeAffinity{Required: &corev1.NodeSelector{
				NodeSelectorTerms: []corev1.NodeSelectorTerm{{MatchExpressions: []corev1.NodeSelectorRequirement{{
					Key: corev1.LabelHostname, Operator: corev1.NodeSelectorOpIn, Values: []string{hostname},
				}}}},
			}}},
		}
	}
	node := func(name string) *corev1.Node { return &corev1.Node{ObjectMeta: metav1.ObjectMeta{Name: name}} }

	exists := func(t *testing.T, c interface {
		Get(context.Context, types.NamespacedName, client.Object, ...client.GetOption) error
	}, obj client.Object) bool {
		t.Helper()
		err := c.Get(context.Background(), types.NamespacedName{Name: obj.GetName(), Namespace: obj.GetNamespace()}, obj)
		if err == nil {
			return true
		}
		if apierrors.IsNotFound(err) {
			return false
		}
		t.Fatalf("unexpected get error: %v", err)
		return false
	}

	// A class change is the rolling path's to make, one replica at a time
	// behind the standby; recreating here would take the cache offline at once.
	t.Run("leaves storage class drift to the rolling path", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).
			WithObjects(newInstance(), newSTS(), boundPVC("scw-bssd", "pv-old")).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}
		inProgress, err := r.reconcileStaleDataStorage(context.Background(), newInstance())
		if err != nil {
			t.Fatal(err)
		}
		if inProgress {
			t.Fatal("storage-class drift must not recreate the StatefulSet")
		}
		if !exists(t, c, &appsv1.StatefulSet{ObjectMeta: metav1.ObjectMeta{Name: instanceName, Namespace: namespace}}) {
			t.Fatal("expected StatefulSet retained")
		}
		if !exists(t, c, &corev1.PersistentVolumeClaim{ObjectMeta: metav1.ObjectMeta{Name: pvcName, Namespace: namespace}}) {
			t.Fatal("expected data PVC retained")
		}
	})

	t.Run("recreates on a node-orphaned encrypted volume", func(t *testing.T) {
		pv := &corev1.PersistentVolume{
			ObjectMeta: metav1.ObjectMeta{Name: "pv-1"},
			Spec: corev1.PersistentVolumeSpec{NodeAffinity: &corev1.VolumeNodeAffinity{Required: &corev1.NodeSelector{
				NodeSelectorTerms: []corev1.NodeSelectorTerm{{MatchExpressions: []corev1.NodeSelectorRequirement{{
					Key: encryptedLocalTopologyKey, Operator: corev1.NodeSelectorOpIn, Values: []string{"dead-node"},
				}}}},
			}}},
		}
		instance := newInstance()
		instance.Spec.StorageClassName = encryptedLocalStorageClass
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			instance, newSTS(), boundPVC(encryptedLocalStorageClass, "pv-1"), pv,
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}
		inProgress, err := r.reconcileStaleDataStorage(context.Background(), instance)
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected recreate in progress for an encrypted volume pinned to a missing node")
		}
		if exists(t, c, &corev1.PersistentVolumeClaim{ObjectMeta: metav1.ObjectMeta{Name: pvcName, Namespace: namespace}}) {
			t.Fatal("expected data PVC deleted")
		}
	})

	t.Run("recreates on node-orphaned volume", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			newInstance(), newSTS(), boundPVC("scw-local-nvme", "pv-1"), pvPinnedTo("pv-1", "dead-node"),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}
		inProgress, err := r.reconcileStaleDataStorage(context.Background(), newInstance())
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected recreate in progress for a volume pinned to a missing node")
		}
		if exists(t, c, &corev1.PersistentVolumeClaim{ObjectMeta: metav1.ObjectMeta{Name: pvcName, Namespace: namespace}}) {
			t.Fatal("expected data PVC deleted")
		}
	})

	t.Run("leaves a healthy instance untouched", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			newInstance(), newSTS(), boundPVC("scw-local-nvme", "pv-1"), pvPinnedTo("pv-1", "live-node"), node("live-node"),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}
		inProgress, err := r.reconcileStaleDataStorage(context.Background(), newInstance())
		if err != nil {
			t.Fatal(err)
		}
		if inProgress {
			t.Fatal("healthy instance should not be recreated")
		}
		if !exists(t, c, &corev1.PersistentVolumeClaim{ObjectMeta: metav1.ObjectMeta{Name: pvcName, Namespace: namespace}}) {
			t.Fatal("healthy data PVC must not be deleted")
		}
		if !exists(t, c, &appsv1.StatefulSet{ObjectMeta: metav1.ObjectMeta{Name: instanceName, Namespace: namespace}}) {
			t.Fatal("healthy StatefulSet must not be deleted")
		}
	})

	t.Run("leaves a rebuild's terminating PVC alone", func(t *testing.T) {
		// The regression. Deleting a data PVC is the ordinary first step of the
		// resize path's one-replica-at-a-time replacement, and reading that as
		// evidence of a prior recreate let this path escalate a rolling rebuild
		// into a full teardown within the same second -- taking the StatefulSet
		// and the sibling's claim with it, and never deleting the pod that then
		// held that claim open forever.
		terminating := boundPVC("scw-local-nvme", "pv-1")
		terminating.DeletionTimestamp = ptr(metav1.NewTime(time.Now().Add(-time.Minute)))
		terminating.Finalizers = []string{"kubernetes.io/pvc-protection"}
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			newInstance(), newSTS(), terminating, pvPinnedTo("pv-1", "live-node"), node("live-node"),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		reason, err := r.staleDataStorageReason(context.Background(), newInstance())
		if err != nil {
			t.Fatal(err)
		}
		if reason != "" {
			t.Fatalf("a rebuild's own terminating PVC is not stale storage, got reason %q", reason)
		}

		inProgress, err := r.reconcileStaleDataStorage(context.Background(), newInstance())
		if err != nil {
			t.Fatal(err)
		}
		if inProgress {
			t.Fatal("a rolling rebuild must not be escalated into a teardown")
		}
		if !exists(t, c, &appsv1.StatefulSet{ObjectMeta: metav1.ObjectMeta{Name: instanceName, Namespace: namespace}}) {
			t.Fatal("the StatefulSet a rebuild is replacing volumes under must survive")
		}
	})

	t.Run("keeps waiting while its own teardown terminates", func(t *testing.T) {
		// The property the DeletionTimestamp check was there for: once this path
		// has deleted the StatefulSet, a PVC still terminating is cleanup it is
		// waiting on, and the recreated StatefulSet must not adopt it.
		terminating := boundPVC("scw-local-nvme", "pv-1")
		terminating.DeletionTimestamp = ptr(metav1.NewTime(time.Now().Add(-time.Minute)))
		terminating.Finalizers = []string{"kubernetes.io/pvc-protection"}
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			newInstance(), terminating, pvPinnedTo("pv-1", "live-node"), node("live-node"),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		reason, err := r.staleDataStorageReason(context.Background(), newInstance())
		if err != nil {
			t.Fatal(err)
		}
		if reason == "" {
			t.Fatal("a PVC terminating with no StatefulSet standing is cleanup this path must wait on")
		}
	})

	t.Run("reads a substantive reason through termination", func(t *testing.T) {
		// Gating on the StatefulSet is only for the ambiguous signal. A volume
		// pinned to a missing node is readable until the object is gone, so it
		// keeps returning a reason without needing the gate.
		terminating := boundPVC("scw-local-nvme", "pv-1")
		terminating.DeletionTimestamp = ptr(metav1.NewTime(time.Now().Add(-time.Minute)))
		terminating.Finalizers = []string{"kubernetes.io/pvc-protection"}
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(newInstance(), newSTS(), terminating, pvPinnedTo("pv-1", "dead-node")).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		reason, err := r.staleDataStorageReason(context.Background(), newInstance())
		if err != nil {
			t.Fatal(err)
		}
		if reason == "" {
			t.Fatal("a missing pinned node stays a reason while the PVC terminates")
		}
	})

	t.Run("deletes the pod that holds a stale PVC open", func(t *testing.T) {
		// The pvc-protection finalizer keeps a claim alive for as long as a pod
		// mounts it. A pod this StatefulSet no longer owns -- the Orphan
		// re-template strips exactly that -- is not collected by the foreground
		// delete above, so this path has to take it directly or wait forever on
		// a claim that can never finish terminating.
		pod := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Name: instanceName + "-0", Namespace: namespace}}
		c := fake.NewClientBuilder().WithScheme(scheme).
			WithObjects(newInstance(), newSTS(), boundPVC("scw-local-nvme", "pv-1"), pvPinnedTo("pv-1", "dead-node"), pod).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		inProgress, err := r.reconcileStaleDataStorage(context.Background(), newInstance())
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected recreate in progress for a volume pinned to a missing node")
		}
		if exists(t, c, &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Name: instanceName + "-0", Namespace: namespace}}) {
			t.Fatal("expected the pod holding the stale PVC to be deleted")
		}
	})

	// With replicas on separate hosts, losing one host must not take the
	// survivor's copy with it: only the lost ordinal's claim and pod go, and
	// the StatefulSet recreates that one replica, which refills from the
	// survivor. A full recreate here would turn a host loss the spread was
	// meant to survive into an empty cache.
	t.Run("replaces only the replica whose node is gone when a sibling survives", func(t *testing.T) {
		two := newInstance()
		two.Spec.Replicas = ptr(int32(2))
		claimOn := func(ordinal int, volume string) *corev1.PersistentVolumeClaim {
			claim := boundPVC("scw-local-nvme", volume)
			claim.Name = fmt.Sprintf("data-%s-%d", instanceName, ordinal)
			return claim
		}
		podNamed := func(ordinal int) *corev1.Pod {
			return &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Name: fmt.Sprintf("%s-%d", instanceName, ordinal), Namespace: namespace}}
		}
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			two, newSTS(),
			claimOn(0, "pv-0"), pvPinnedTo("pv-0", "dead-node"), podNamed(0),
			claimOn(1, "pv-1"), pvPinnedTo("pv-1", "live-node"), node("live-node"), podNamed(1),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}

		inProgress, err := r.reconcileStaleDataStorage(context.Background(), two)
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected the lost replica's replacement to be in progress")
		}
		if exists(t, c, claimOn(0, "pv-0")) || exists(t, c, podNamed(0)) {
			t.Fatal("expected the lost replica's claim and pod deleted")
		}
		if !exists(t, c, claimOn(1, "pv-1")) || !exists(t, c, podNamed(1)) {
			t.Fatal("the surviving replica's claim and pod must be kept")
		}
		if !exists(t, c, newSTS()) {
			t.Fatal("the StatefulSet must be kept so it recreates only the lost replica")
		}
	})

	t.Run("ignores an unbound PVC on the correct storage class", func(t *testing.T) {
		pending := &corev1.PersistentVolumeClaim{
			ObjectMeta: metav1.ObjectMeta{Name: pvcName, Namespace: namespace},
			Spec:       corev1.PersistentVolumeClaimSpec{StorageClassName: ptr("scw-local-nvme")},
			Status:     corev1.PersistentVolumeClaimStatus{Phase: corev1.ClaimPending},
		}
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(newInstance(), pending).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}
		reason, err := r.staleDataStorageReason(context.Background(), newInstance())
		if err != nil {
			t.Fatal(err)
		}
		if reason != "" {
			t.Fatalf("a pending PVC on the desired storage class is not stale, got reason %q", reason)
		}
	})
}

func TestReconcileFencedStaleDataStorage(t *testing.T) {
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	const (
		instanceName = "kura-acme-scw-fr-par"
		namespace    = "kura"
	)
	pvcName := "data-" + instanceName + "-0"

	newInstance := func() *kurav1alpha1.KuraInstance {
		return &kurav1alpha1.KuraInstance{
			ObjectMeta: metav1.ObjectMeta{Name: instanceName, Namespace: namespace},
			Spec: kurav1alpha1.KuraInstanceSpec{
				ServingMode:      servingMode,
				Replicas:         ptr(int32(1)),
				StorageClassName: "scw-local-nvme",
			},
		}
	}
	newSTS := func() *appsv1.StatefulSet {
		return &appsv1.StatefulSet{ObjectMeta: metav1.ObjectMeta{Name: instanceName, Namespace: namespace}}
	}
	boundPVC := func(storageClass, volumeName string) *corev1.PersistentVolumeClaim {
		sc := storageClass
		return &corev1.PersistentVolumeClaim{
			ObjectMeta: metav1.ObjectMeta{Name: pvcName, Namespace: namespace},
			Spec:       corev1.PersistentVolumeClaimSpec{StorageClassName: &sc, VolumeName: volumeName},
			Status:     corev1.PersistentVolumeClaimStatus{Phase: corev1.ClaimBound},
		}
	}
	pvPinnedTo := func(name, hostname string) *corev1.PersistentVolume {
		return &corev1.PersistentVolume{
			ObjectMeta: metav1.ObjectMeta{Name: name},
			Spec: corev1.PersistentVolumeSpec{NodeAffinity: &corev1.VolumeNodeAffinity{Required: &corev1.NodeSelector{
				NodeSelectorTerms: []corev1.NodeSelectorTerm{{MatchExpressions: []corev1.NodeSelectorRequirement{{
					Key: corev1.LabelHostname, Operator: corev1.NodeSelectorOpIn, Values: []string{hostname},
				}}}},
			}}},
		}
	}

	exists := func(t *testing.T, c interface {
		Get(context.Context, types.NamespacedName, client.Object, ...client.GetOption) error
	}, obj client.Object) bool {
		t.Helper()
		err := c.Get(context.Background(), types.NamespacedName{Name: obj.GetName(), Namespace: obj.GetNamespace()}, obj)
		if err == nil {
			return true
		}
		if apierrors.IsNotFound(err) {
			return false
		}
		t.Fatalf("unexpected get error: %v", err)
		return false
	}

	t.Run("holds on storage class drift", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).
			WithObjects(newInstance(), newSTS(), boundPVC("scw-bssd", "pv-old")).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}
		inProgress, err := r.reconcileStaleDataStorage(context.Background(), newInstance())
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected recreate in progress for storage-class drift")
		}
		if !exists(t, c, &appsv1.StatefulSet{ObjectMeta: metav1.ObjectMeta{Name: instanceName, Namespace: namespace}}) {
			t.Fatal("expected StatefulSet retained")
		}
		if !exists(t, c, &corev1.PersistentVolumeClaim{ObjectMeta: metav1.ObjectMeta{Name: pvcName, Namespace: namespace}}) {
			t.Fatal("expected data PVC retained")
		}
	})

	t.Run("holds on node-orphaned volume", func(t *testing.T) {
		c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
			newInstance(), newSTS(), boundPVC("scw-local-nvme", "pv-1"), pvPinnedTo("pv-1", "dead-node"),
		).Build()
		r := &KuraInstanceReconciler{Client: c, Scheme: scheme}
		inProgress, err := r.reconcileStaleDataStorage(context.Background(), newInstance())
		if err != nil {
			t.Fatal(err)
		}
		if !inProgress {
			t.Fatal("expected recreate in progress for a volume pinned to a missing node")
		}
		if !exists(t, c, &corev1.PersistentVolumeClaim{ObjectMeta: metav1.ObjectMeta{Name: pvcName, Namespace: namespace}}) {
			t.Fatal("expected data PVC retained")
		}
	})

}

func TestRuntimeStatusDecodesTheBackfillWireContract(t *testing.T) {
	// The runtime renamed its in-flight catch-up field when backfill
	// replaced bootstrap. Decoding the old key left the gate's in-flight
	// check reading a constant zero, so waves could complete while peers
	// were still filling.
	body := []byte(`{
		"ready": true,
		"state": "serving",
		"ring_members": 3,
		"ring_fingerprint": "aaaa000011112222",
		"writer_lock_owned": true,
		"backfill_backfilling_peers": 2,
		"memory_pressure_state": 1,
		"fd_timeout_count": 4,
		"peer_connection_failure_count": 5
	}`)

	var status runtimeStatus
	if err := json.Unmarshal(body, &status); err != nil {
		t.Fatalf("decode runtime status: %v", err)
	}

	if status.BackfillingPeers != 2 {
		t.Fatalf("expected backfilling peers from backfill_backfilling_peers, got %d", status.BackfillingPeers)
	}
	if status.RingFingerprint != "aaaa000011112222" || status.PeerConnectionFailureCount != 5 {
		t.Fatalf("expected the rest of the rollout contract to decode, got %+v", status)
	}
}

func TestAggregateRolloutHealthToleratesExtraPodsDuringScaleDown(t *testing.T) {
	// A scale-down leaves the retired ordinal answering /status/rollout for a
	// while. Requiring an exact count made every conjunction false while it
	// lingered, which the rollout gate reads as :not_ready and which resets
	// the soak clock for the whole drain window.
	const name = "kura-tuist-eu-1"
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "kura"},
		Spec:       kurav1alpha1.KuraInstanceSpec{Replicas: ptr(int32(2))},
	}
	pods := []corev1.Pod{
		*kuraPod(name, "kura", 0, true),
		*kuraPod(name, "kura", 1, true),
		*kuraPod(name, "kura", 2, true),
	}
	healthy := runtimeStatus{
		Ready: true, State: "serving", RingMembers: 3,
		RingFingerprint: "aaaa000011112222", BackfillInitialCycle: "complete",
	}
	reconciler := &KuraInstanceReconciler{
		RuntimeStatusClient: fakeRuntimeStatusClient{
			statuses: map[string]runtimeStatus{
				name + "-0": healthy,
				name + "-1": healthy,
				name + "-2": healthy,
			},
		},
	}

	reconciler.sampleRuntimeStatuses(context.Background(), instance, pods)
	health := reconciler.aggregateRolloutHealth(instance, pods)

	if !health.Ready || !health.Serving || !health.RingConsistent {
		t.Fatalf("expected healthy conjunctions with an extra pod reporting, got %+v", health)
	}
}

func TestAggregateRolloutHealthSurfacesBackfillTrouble(t *testing.T) {
	const name = "kura-tuist-eu-1"
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "kura"},
		Spec:       kurav1alpha1.KuraInstanceSpec{Replicas: ptr(int32(2))},
	}
	pods := []corev1.Pod{
		*kuraPod(name, "kura", 0, true),
		*kuraPod(name, "kura", 1, true),
	}
	reconciler := &KuraInstanceReconciler{
		RuntimeStatusClient: fakeRuntimeStatusClient{
			statuses: map[string]runtimeStatus{
				// In flight but healthy: expected work after a rollout restarts
				// a pod, and not a signal on its own.
				name + "-0": {Ready: true, State: "serving", BackfillingPeers: 2, BackfillInitialCycle: "pending"},
				// In trouble: budget exhausted through real failures.
				name + "-1": {
					Ready: true, State: "serving", BackfillInitialCycle: "degraded",
					BackfillBudgetExhaustedRealPeers: 3,
				},
			},
		},
	}

	reconciler.sampleRuntimeStatuses(context.Background(), instance, pods)
	health := reconciler.aggregateRolloutHealth(instance, pods)

	if !health.BackfillDegraded {
		t.Fatal("expected a degraded cycle on any pod to surface")
	}
	if health.BackfillBudgetExhaustedPeers != 3 {
		t.Fatalf("expected summed real budget exhaustion, got %d", health.BackfillBudgetExhaustedPeers)
	}
	if health.BackfillingPeers != 2 {
		t.Fatalf("expected in-flight peers to still be reported, got %d", health.BackfillingPeers)
	}
}

func TestChooseGatewayPod(t *testing.T) {
	const name = "kura-tuist-eu-1"
	pod := func(ordinal int) string { return fmt.Sprintf("%s-%d", name, ordinal) }
	cases := []struct {
		title    string
		current  string
		primary  string
		pods     []int
		eligible []int
		want     string
	}{
		{"two Ready pods: the complement of the primary", "", pod(0), []int{0, 1}, []int{0, 1}, pod(1)},
		{"complement holds whichever ordinal the primary has", "", pod(1), []int{0, 1}, []int{0, 1}, pod(0)},
		{"standby draining: the primary takes the role", "", pod(0), []int{0, 1}, []int{0}, pod(0)},
		{"standby unready: the primary takes the role", pod(1), pod(0), []int{0, 1}, []int{0}, pod(0)},
		{"single pod is both primary and gateway", "", pod(0), []int{0}, []int{0}, pod(0)},
		{"no eligible pod at all still names the primary", "", pod(0), nil, nil, pod(0)},
		{"sticky: a recovered lower ordinal does not take it back", pod(2), pod(0), []int{0, 1, 2}, []int{0, 1, 2}, pod(2)},
		{"not sticky on the primary: moves off it once a standby is eligible", pod(0), pod(0), []int{0, 1}, []int{0, 1}, pod(1)},
		{"primary moves onto the gateway: role falls to the lowest eligible other pod", pod(1), pod(1), []int{0, 1, 2}, []int{0, 1, 2}, pod(0)},
		{"primary moves onto the gateway with nothing else eligible: primary keeps both", pod(1), pod(1), []int{0, 1}, []int{1}, pod(1)},
		{"current holder lost eligibility: lowest eligible other pod", pod(2), pod(0), []int{0, 1, 2}, []int{0, 1}, pod(1)},
		{"orders ordinals numerically, not lexically", "", pod(0), []int{0, 2, 10}, []int{0, 2, 10}, pod(2)},
	}

	for _, tc := range cases {
		t.Run(tc.title, func(t *testing.T) {
			pods := make([]corev1.Pod, 0, len(tc.pods))
			for _, ordinal := range tc.pods {
				pods = append(pods, *kuraPod(name, "kura", ordinal, true))
			}
			eligible := map[string]bool{}
			for _, ordinal := range tc.eligible {
				eligible[pod(ordinal)] = true
			}
			if got := chooseGatewayPod(tc.current, tc.primary, pods, eligible); got != tc.want {
				t.Fatalf("chooseGatewayPod(current=%q, primary=%q) = %q, want %q", tc.current, tc.primary, got, tc.want)
			}
		})
	}
}

func TestGatewayEligibleFromSamples(t *testing.T) {
	const name = "kura-tuist-eu-1"
	pods := []corev1.Pod{
		*kuraPod(name, "kura", 0, true),
		*kuraPod(name, "kura", 1, true),
		*kuraPod(name, "kura", 2, false),
		*kuraPod(name, "kura", 3, true),
	}
	samples := map[string]runtimeStatus{
		name + "-0": {Ready: true, State: "serving"},
		name + "-1": {Ready: true, State: "draining"},
		name + "-2": {Ready: true, State: "serving"},
	}

	got := gatewayEligibleFromSamples(pods, samples, nil)
	want := map[string]bool{
		name + "-0": true, // Ready and serving
		name + "-3": true, // Ready, unsampled: readiness is the only evidence
	}
	if len(got) != len(want) {
		t.Fatalf("eligible = %v, want %v", got, want)
	}
	for pod := range want {
		if !got[pod] {
			t.Fatalf("expected %s eligible, got %v", pod, got)
		}
	}

	// A pod on a box being retired reports exactly what a healthy one does
	// right up until the pass that deletes it, so the exclusion comes from the
	// evacuation set rather than from anything in its status.
	got = gatewayEligibleFromSamples(pods, samples, map[string]bool{name + "-0": true})
	if got[name+"-0"] {
		t.Fatalf("expected the pod on an evacuating node to be ineligible, got %v", got)
	}
	if !got[name+"-3"] {
		t.Fatalf("expected the other Ready pods to stay eligible, got %v", got)
	}
}

func TestPeerRolesListsExpectedOrdinalsAndSurplusPods(t *testing.T) {
	replicas := int32(2)
	instance := meshInstance("kura-tuist-eu-1", "tuist")
	instance.Spec.Replicas = &replicas
	// Ordinal 0 is expected but absent; ordinal 2 is present but beyond the
	// expected replica count (a scale-down in flight).
	pods := []corev1.Pod{
		*kuraPod(instance.Name, instance.Namespace, 2, true),
		*kuraPod(instance.Name, instance.Namespace, 1, true),
	}

	got := peerRoles(instance, pods, instance.Name+"-0", instance.Name+"-1")
	want := []kurav1alpha1.KuraInstancePeerRole{
		{NodeURL: "https://kura-tuist-eu-1-0.kura-tuist-eu-1-headless.kura.svc.cluster.local:7443", Primary: true},
		{NodeURL: "https://kura-tuist-eu-1-1.kura-tuist-eu-1-headless.kura.svc.cluster.local:7443", Gateway: true},
		{NodeURL: "https://kura-tuist-eu-1-2.kura-tuist-eu-1-headless.kura.svc.cluster.local:7443"},
	}
	if len(got) != len(want) {
		t.Fatalf("peerRoles = %+v, want %+v", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("peerRoles[%d] = %+v, want %+v", i, got[i], want[i])
		}
	}
}

// The primary's box is what the account's customer DNS record has to target on
// a host-network region, so peerRoles carries it. Replicas can report different
// boxes: co-location is only preferred, and a cache PV pins a pod to its box for
// the volume's life, so a straddling instance is a lasting state rather than a
// move in flight.
func TestPeerRolesCarriesTheBoxEachPodRunsOn(t *testing.T) {
	replicas := int32(3)
	instance := meshInstance("kura-tuist-eu-1", "tuist")
	instance.Spec.Replicas = &replicas

	onBox := func(ordinal int, box string) corev1.Pod {
		pod := *kuraPod(instance.Name, instance.Namespace, ordinal, true)
		pod.Spec.NodeName = box
		return pod
	}
	// Ordinal 2 is expected but not scheduled yet, so it reports no box.
	pods := []corev1.Pod{onBox(0, "box-1"), onBox(1, "box-2")}

	got := peerRoles(instance, pods, instance.Name+"-1", instance.Name+"-0")
	want := []kurav1alpha1.KuraInstancePeerRole{
		{NodeURL: "https://kura-tuist-eu-1-0.kura-tuist-eu-1-headless.kura.svc.cluster.local:7443", Gateway: true, Node: "box-1"},
		{NodeURL: "https://kura-tuist-eu-1-1.kura-tuist-eu-1-headless.kura.svc.cluster.local:7443", Primary: true, Node: "box-2"},
		{NodeURL: "https://kura-tuist-eu-1-2.kura-tuist-eu-1-headless.kura.svc.cluster.local:7443"},
	}
	if len(got) != len(want) {
		t.Fatalf("peerRoles = %+v, want %+v", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("peerRoles[%d] = %+v, want %+v", i, got[i], want[i])
		}
	}
}

func TestPodNodeURLMatchesRenderedEnv(t *testing.T) {
	instance := meshInstance("kura-tuist-eu-1", "tuist")
	env := map[string]string{}
	for _, envVar := range baseEnv(instance, "", "production") {
		env[envVar.Name] = envVar.Value
	}
	// The template keeps the downward-API placeholders (a literal would roll
	// every pod); expanding them must yield exactly the URL status publishes.
	expanded := strings.NewReplacer("$(POD_NAME)", instance.Name+"-1", "$(POD_NAMESPACE)", instance.Namespace).Replace(env["KURA_NODE_URL"])
	if got := podNodeURL(instance, instance.Name+"-1"); got != expanded {
		t.Fatalf("podNodeURL = %q, rendered KURA_NODE_URL expands to %q", got, expanded)
	}
}

func TestKuraInstanceReconcilePinsPublicPeerServiceToGatewayPod(t *testing.T) {
	ctx := context.Background()
	scheme := meshTestScheme(t)

	replicas := int32(2)
	instance := meshInstance("kura-tuist-eu-1", "tuist")
	instance.Spec.Replicas = &replicas
	instance.Spec.MeshPublicPeerHost = "peer.tuist-eu-west-1.kura.tuist.dev"
	serving := func() runtimeStatus {
		return runtimeStatus{Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 2}
	}
	statuses := map[string]runtimeStatus{
		instance.Name + "-0": serving(),
		instance.Name + "-1": serving(),
	}
	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithStatusSubresource(instance, &corev1.Pod{}).WithObjects(
			instance,
			kuraPod(instance.Name, instance.Namespace, 0, true),
			kuraPod(instance.Name, instance.Namespace, 1, true),
		).Build(),
		Scheme:              scheme,
		RuntimeStatusClient: fakeRuntimeStatusClient{statuses: statuses},
	}
	req := ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}
	reconcile := func() {
		t.Helper()
		if _, err := reconciler.Reconcile(ctx, req); err != nil {
			t.Fatal(err)
		}
	}
	assertRoles := func(primary, gateway string) {
		t.Helper()
		assertServiceRoutesTo(t, reconciler, instance.Name, instance.Namespace, primary)
		assertServiceRoutesTo(t, reconciler, instancePublicPeerServiceName(instance), instance.Namespace, gateway)

		headless := &corev1.Service{}
		if err := reconciler.Get(ctx, types.NamespacedName{Name: headlessServiceName(instance), Namespace: instance.Namespace}, headless); err != nil {
			t.Fatal(err)
		}
		if _, pinned := headless.Spec.Selector[podNameLabel]; pinned {
			t.Fatalf("expected the headless Service to keep selecting every pod, got %v", headless.Spec.Selector)
		}

		got := &kurav1alpha1.KuraInstance{}
		if err := reconciler.Get(ctx, req.NamespacedName, got); err != nil {
			t.Fatal(err)
		}
		want := []kurav1alpha1.KuraInstancePeerRole{
			{NodeURL: podNodeURL(instance, instance.Name+"-0"), Gateway: gateway == instance.Name+"-0", Primary: primary == instance.Name+"-0"},
			{NodeURL: podNodeURL(instance, instance.Name+"-1"), Gateway: gateway == instance.Name+"-1", Primary: primary == instance.Name+"-1"},
		}
		if len(got.Status.PeerRoles) != len(want) {
			t.Fatalf("status.peerRoles = %+v, want %+v", got.Status.PeerRoles, want)
		}
		for i := range want {
			if got.Status.PeerRoles[i] != want[i] {
				t.Fatalf("status.peerRoles[%d] = %+v, want %+v", i, got.Status.PeerRoles[i], want[i])
			}
		}
	}

	// Two Ready pods: the primary is ordinal 0 and the gateway its complement.
	reconcile()
	assertRoles(instance.Name+"-0", instance.Name+"-1")

	// The standby drains (still Ready for the overlap): the primary takes the
	// role rather than the region losing it.
	draining := serving()
	draining.State = "draining"
	statuses[instance.Name+"-1"] = draining
	reconcile()
	assertRoles(instance.Name+"-0", instance.Name+"-0")

	// The standby is back: the role moves off the primary again.
	statuses[instance.Name+"-1"] = serving()
	reconcile()
	assertRoles(instance.Name+"-0", instance.Name+"-1")

	// The primary drains out: serving fails over onto the gateway, which then
	// carries both roles because nothing else is eligible.
	setPodReady(t, reconciler, instance.Name+"-0", instance.Namespace, false)
	statuses[instance.Name+"-0"] = draining
	reconcile()
	assertRoles(instance.Name+"-1", instance.Name+"-1")

	// Ordinal 0 recovers: the primary is sticky on ordinal 1, so ordinal 0
	// becomes the complement.
	setPodReady(t, reconciler, instance.Name+"-0", instance.Namespace, true)
	statuses[instance.Name+"-0"] = serving()
	reconcile()
	assertRoles(instance.Name+"-1", instance.Name+"-0")
}

// evacuationNode is a fleet box the reconcile-level tests schedule pods onto.
// `retiring` is the state the runbook puts a box into: annotated for evacuation
// and cordoned, so the replacement cannot land back on it.
func evacuationNode(name string, retiring bool) *corev1.Node {
	node := &corev1.Node{
		ObjectMeta: metav1.ObjectMeta{Name: name, Labels: defaultNodeSelector()},
		Spec:       corev1.NodeSpec{Unschedulable: retiring},
		Status: corev1.NodeStatus{
			Conditions: []corev1.NodeCondition{{Type: corev1.NodeReady, Status: corev1.ConditionTrue}},
		},
	}
	if retiring {
		node.Annotations = map[string]string{EvacuateNodeAnnotation: "true"}
	}
	return node
}

func podOnNode(pod *corev1.Pod, node string) *corev1.Pod {
	pod.Spec.NodeName = node
	pod.Status.PodIP = "10.0.0.1"
	return pod
}

// readyEndpoints is the fact the handovers wait on: the Service has an address
// that belongs to a pod which is staying.
func readyEndpoints(name, namespace string, pods ...string) *corev1.Endpoints {
	addresses := make([]corev1.EndpointAddress, 0, len(pods))
	for _, pod := range pods {
		addresses = append(addresses, corev1.EndpointAddress{
			IP:        "10.0.0.1",
			TargetRef: &corev1.ObjectReference{Kind: "Pod", Name: pod, Namespace: namespace},
		})
	}
	return &corev1.Endpoints{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: namespace},
		Subsets:    []corev1.EndpointSubset{{Addresses: addresses}},
	}
}

// Evacuation and the gateway derivation meet on the same pod. Primary selection
// demotes the replica on the retiring box, which under a bare complement rule
// makes it the obvious gateway — so the peer Service would be pinned to it in
// the same pass that deletes it, which is INV-5 over minutes rather than the
// seconds a drain costs (kura/docs/replication-design.md §7).
func TestKuraInstanceReconcileKeepsTheGatewayOffAnEvacuatingPod(t *testing.T) {
	ctx := context.Background()
	scheme := meshTestScheme(t)

	replicas := int32(2)
	instance := meshInstance("kura-tuist-eu-1", "tuist")
	instance.Spec.Replicas = &replicas
	instance.Spec.MeshPublicPeerHost = "peer.tuist-eu-west-1.kura.tuist.dev"
	caughtUp := runtimeStatus{
		Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 2,
		BackfillInitialCycle: backfillCycleComplete,
	}
	peerService := instancePublicPeerServiceName(instance)

	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithStatusSubresource(instance, &corev1.Pod{}).WithObjects(
			instance,
			podOnNode(kuraPod(instance.Name, instance.Namespace, 0, true), "old-box"),
			podOnNode(kuraPod(instance.Name, instance.Namespace, 1, true), "new-box"),
			evacuationNode("old-box", true),
			evacuationNode("new-box", false),
			// The client plane has already handed over to the replica that is
			// staying, which is what lets evacuation take the other one.
			readyEndpoints(instance.Name, instance.Namespace, instance.Name+"-1"),
			readyEndpoints(peerService, instance.Namespace, instance.Name+"-1"),
		).Build(),
		Scheme: scheme,
		RuntimeStatusClient: fakeRuntimeStatusClient{statuses: map[string]runtimeStatus{
			instance.Name + "-0": caughtUp,
			instance.Name + "-1": caughtUp,
		}},
	}

	req := ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}
	if _, err := reconciler.Reconcile(ctx, req); err != nil {
		t.Fatal(err)
	}

	// Both roles land on the replica that is staying: the primary because it was
	// demoted off the retiring box, the gateway because it may not be handed the
	// pod the primary just stepped off.
	assertServiceRoutesTo(t, reconciler, instance.Name, instance.Namespace, instance.Name+"-1")
	assertServiceRoutesTo(t, reconciler, peerService, instance.Namespace, instance.Name+"-1")

	got := &kurav1alpha1.KuraInstance{}
	if err := reconciler.Get(ctx, req.NamespacedName, got); err != nil {
		t.Fatal(err)
	}
	// The boxes ride along, so a status read during an evacuation says which
	// replica is still on the retiring one.
	want := []kurav1alpha1.KuraInstancePeerRole{
		{NodeURL: podNodeURL(instance, instance.Name+"-0"), Node: "old-box"},
		{NodeURL: podNodeURL(instance, instance.Name+"-1"), Gateway: true, Primary: true, Node: "new-box"},
	}
	if len(got.Status.PeerRoles) != len(want) {
		t.Fatalf("status.peerRoles = %+v, want %+v", got.Status.PeerRoles, want)
	}
	for i := range want {
		if got.Status.PeerRoles[i] != want[i] {
			t.Fatalf("status.peerRoles[%d] = %+v, want %+v", i, got.Status.PeerRoles[i], want[i])
		}
	}

	// And the pass that resolved the roles is the same one that deletes the pod,
	// so a gateway pinned to it would have been pinned to something already gone.
	evacuated := &corev1.Pod{}
	err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name + "-0", Namespace: instance.Namespace}, evacuated)
	if !apierrors.IsNotFound(err) {
		t.Fatalf("expected the pod on the retiring box to be evacuated, got %v", err)
	}
}

// A data-volume resize deletes one ordinal's pod per pass and short-circuits the
// reconcile until the replacement is serving — a full cold bootstrap each. Role
// resolution and the pins that carry it therefore run above that early return,
// or the peer Service names a deleted pod for the length of the rebuild and
// status.peerRoles reports the pre-rebuild answer to every node in the mesh.
func TestKuraInstanceReconcileMovesThePeerPinThroughADataVolumeResize(t *testing.T) {
	ctx := context.Background()
	scheme := meshTestScheme(t)

	replicas := int32(2)
	instance := meshInstance("kura-tuist-eu-1", "tuist")
	instance.Spec.Replicas = &replicas
	instance.Spec.StorageSize = "400Gi"
	instance.Spec.MeshPublicPeerHost = "peer.tuist-eu-west-1.kura.tuist.dev"
	peerService := instancePublicPeerServiceName(instance)

	claim := func(ordinal int) *corev1.PersistentVolumeClaim {
		return &corev1.PersistentVolumeClaim{
			ObjectMeta: metav1.ObjectMeta{
				Name:      fmt.Sprintf("data-%s-%d", instance.Name, ordinal),
				Namespace: instance.Namespace,
				Labels:    selectorLabels(instance),
			},
			Spec: corev1.PersistentVolumeClaimSpec{Resources: corev1.VolumeResourceRequirements{
				Requests: corev1.ResourceList{corev1.ResourceStorage: resource.MustParse("200Gi")},
			}},
		}
	}
	// Already re-templated at the grown claim, so this pass is the volume
	// replacement itself rather than the StatefulSet swap that precedes it.
	sts := &appsv1.StatefulSet{
		ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace},
		Spec: appsv1.StatefulSetSpec{
			VolumeClaimTemplates: []corev1.PersistentVolumeClaim{{
				ObjectMeta: metav1.ObjectMeta{Name: "data"},
				Spec: corev1.PersistentVolumeClaimSpec{Resources: corev1.VolumeResourceRequirements{
					Requests: corev1.ResourceList{corev1.ResourceStorage: resource.MustParse("400Gi")},
				}},
			}},
		},
	}
	serving := runtimeStatus{Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 2, BackfillInitialCycle: backfillCycleComplete}

	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithStatusSubresource(instance, &corev1.Pod{}).WithObjects(
			instance, sts, claim(0), claim(1),
			kuraPod(instance.Name, instance.Namespace, 0, true),
			kuraPod(instance.Name, instance.Namespace, 1, true),
		).Build(),
		Scheme: scheme,
		RuntimeStatusClient: fakeRuntimeStatusClient{statuses: map[string]runtimeStatus{
			instance.Name + "-0": serving,
			instance.Name + "-1": serving,
		}},
	}
	req := ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}

	result, err := reconciler.Reconcile(ctx, req)
	if err != nil {
		t.Fatal(err)
	}
	if result.RequeueAfter != 10*time.Second {
		t.Fatalf("expected the resize to keep requeuing, got %+v", result)
	}
	// The pins exist even though the pass returned early: the peer plane is
	// reconciled above the storage lifecycle, not underneath it.
	assertServiceRoutesTo(t, reconciler, instance.Name, instance.Namespace, instance.Name+"-0")
	assertServiceRoutesTo(t, reconciler, peerService, instance.Namespace, instance.Name+"-1")
	assertPeerRoles(t, reconciler, instance, instance.Name+"-0", instance.Name+"-1")

	// Ordinal 0 was taken for rebuild by this same pass.
	rebuilding := &corev1.Pod{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name + "-0", Namespace: instance.Namespace}, rebuilding); !apierrors.IsNotFound(err) {
		t.Fatalf("expected ordinal 0 to be taken for rebuild, got %v", err)
	}

	// The next pass still short-circuits in the resize, and both roles have
	// followed the surviving replica rather than freezing on the deleted one.
	result, err = reconciler.Reconcile(ctx, req)
	if err != nil {
		t.Fatal(err)
	}
	if result.RequeueAfter != 10*time.Second {
		t.Fatalf("expected the resize to still be in flight, got %+v", result)
	}
	assertServiceRoutesTo(t, reconciler, instance.Name, instance.Namespace, instance.Name+"-1")
	assertServiceRoutesTo(t, reconciler, peerService, instance.Namespace, instance.Name+"-1")
	assertPeerRoles(t, reconciler, instance, instance.Name+"-1", instance.Name+"-1")
}

// Moving an instance to the encrypted class goes through the same rolling path
// as a grown claim: the StatefulSet is re-templated with its pods and claims
// orphaned, recreated on the resize's hold, and then one volume is replaced at
// a time. The whole StatefulSet and both claims are never dropped at once.
func TestKuraInstanceReconcileMovesStorageClassOneReplicaAtATime(t *testing.T) {
	ctx := context.Background()
	scheme := meshTestScheme(t)

	replicas := int32(2)
	instance := meshInstance("kura-tuist-eu-1", "tuist")
	instance.Spec.Replicas = &replicas
	instance.Spec.StorageSize = "200Gi"
	instance.Spec.StorageClassName = encryptedLocalStorageClass

	claim := func(ordinal int) *corev1.PersistentVolumeClaim {
		return &corev1.PersistentVolumeClaim{
			ObjectMeta: metav1.ObjectMeta{
				Name:      fmt.Sprintf("data-%s-%d", instance.Name, ordinal),
				Namespace: instance.Namespace,
				Labels:    selectorLabels(instance),
			},
			Spec: corev1.PersistentVolumeClaimSpec{
				StorageClassName: ptr(localPathStorageClass),
				Resources: corev1.VolumeResourceRequirements{
					Requests: corev1.ResourceList{corev1.ResourceStorage: resource.MustParse("200Gi")},
				},
			},
		}
	}
	sts := &appsv1.StatefulSet{
		ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace},
		Spec: appsv1.StatefulSetSpec{
			VolumeClaimTemplates: []corev1.PersistentVolumeClaim{{
				ObjectMeta: metav1.ObjectMeta{Name: "data"},
				Spec: corev1.PersistentVolumeClaimSpec{
					StorageClassName: ptr(localPathStorageClass),
					Resources: corev1.VolumeResourceRequirements{
						Requests: corev1.ResourceList{corev1.ResourceStorage: resource.MustParse("200Gi")},
					},
				},
			}},
		},
	}
	serving := runtimeStatus{Ready: true, State: "serving", WriterLockOwned: true, RingMembers: 2, BackfillInitialCycle: backfillCycleComplete}
	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithStatusSubresource(instance, &corev1.Pod{}).WithObjects(
			instance, sts, claim(0), claim(1),
			kuraPod(instance.Name, instance.Namespace, 0, true),
			kuraPod(instance.Name, instance.Namespace, 1, true),
		).Build(),
		Scheme: scheme,
		RuntimeStatusClient: fakeRuntimeStatusClient{statuses: map[string]runtimeStatus{
			instance.Name + "-0": serving,
			instance.Name + "-1": serving,
		}},
	}
	req := ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}
	present := func(obj client.Object) bool {
		t.Helper()
		err := reconciler.Get(ctx, client.ObjectKeyFromObject(obj), obj)
		if err != nil && !apierrors.IsNotFound(err) {
			t.Fatal(err)
		}
		return err == nil
	}
	pod := func(ordinal int) *corev1.Pod {
		return &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Name: fmt.Sprintf("%s-%d", instance.Name, ordinal), Namespace: instance.Namespace}}
	}

	// Pass 1: the StatefulSet is replaced with an Orphan delete, which the fake
	// client completes at once, so the same pass recreates it on the declared
	// class and on the resize's hold. Both replicas keep their volumes.
	if _, err := reconciler.Reconcile(ctx, req); err != nil {
		t.Fatal(err)
	}
	recreated := &appsv1.StatefulSet{ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace}}
	if !present(recreated) {
		t.Fatal("expected the StatefulSet to be recreated")
	}
	if class, _ := templateStorageClass(recreated); class != encryptedLocalStorageClass {
		t.Fatalf("expected the recreated template on %q, got %q", encryptedLocalStorageClass, class)
	}
	if recreated.Spec.UpdateStrategy.Type != appsv1.OnDeleteStatefulSetStrategyType || recreated.Annotations[resizeRolloutHoldAnnotation] != "true" {
		t.Fatal("expected the recreated StatefulSet on the resize's hold")
	}
	for ordinal := 0; ordinal < 2; ordinal++ {
		if !present(claim(ordinal)) || !present(pod(ordinal)) {
			t.Fatalf("ordinal %d must keep serving until its own rebuild", ordinal)
		}
	}

	// Pass 2: exactly one replica is rebuilt.
	if _, err := reconciler.Reconcile(ctx, req); err != nil {
		t.Fatal(err)
	}
	if present(claim(0)) || present(pod(0)) {
		t.Fatal("expected ordinal 0 to be taken for rebuild")
	}
	if !present(claim(1)) || !present(pod(1)) {
		t.Fatal("ordinal 1 must keep serving while ordinal 0 rebuilds")
	}
	if !present(&appsv1.StatefulSet{ObjectMeta: metav1.ObjectMeta{Name: instance.Name, Namespace: instance.Namespace}}) {
		t.Fatal("the StatefulSet must survive a rolling class move")
	}
}

func assertPeerRoles(t *testing.T, r *KuraInstanceReconciler, instance *kurav1alpha1.KuraInstance, primary, gateway string) {
	t.Helper()
	got := &kurav1alpha1.KuraInstance{}
	if err := r.Get(context.Background(), types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, got); err != nil {
		t.Fatal(err)
	}
	want := make([]kurav1alpha1.KuraInstancePeerRole, 0, replicas(instance))
	for ordinal := int32(0); ordinal < replicas(instance); ordinal++ {
		name := fmt.Sprintf("%s-%d", instance.Name, ordinal)
		want = append(want, kurav1alpha1.KuraInstancePeerRole{
			NodeURL: podNodeURL(instance, name),
			Gateway: name == gateway,
			Primary: name == primary,
		})
	}
	if len(got.Status.PeerRoles) != len(want) {
		t.Fatalf("status.peerRoles = %+v, want %+v", got.Status.PeerRoles, want)
	}
	for i := range want {
		if got.Status.PeerRoles[i] != want[i] {
			t.Fatalf("status.peerRoles[%d] = %+v, want %+v", i, got.Status.PeerRoles[i], want[i])
		}
	}
}

// wildcardLeafPEM is a self-signed leaf carrying dnsName, standing in for what
// cert-manager writes into the shared wildcard Secret.
func wildcardLeafPEM(t *testing.T, dnsName string) []byte {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	template := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: dnsName},
		DNSNames:     []string{dnsName},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(24 * time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	return pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
}

func sharedWildcardTLSTestInstance() *kurav1alpha1.KuraInstance {
	return &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: "kura-tuist-eu-1", Namespace: "kura"},
		Spec: kurav1alpha1.KuraInstanceSpec{
			AccountHandle:    "tuist",
			TenantID:         "tuist",
			Region:           "eu",
			Image:            "ghcr.io/tuist/kura:0.5.2",
			PublicHost:       "tuist-eu-1.kura.tuist.dev",
			IngressClassName: "kura-eu-west",
			StorageClassName: "hcloud-volumes",
		},
	}
}

func TestKuraInstanceReconcileSharedWildcardTLSRetiresPerInstanceCertificate(t *testing.T) {
	ctx := context.Background()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	instance := sharedWildcardTLSTestInstance()
	// The mid-migration shape: a tenant already holding a valid per-instance
	// certificate, alongside a wildcard cert-manager has finished issuing.
	legacyCert := &unstructured.Unstructured{}
	legacyCert.SetGroupVersionKind(certificateGVK())
	legacyCert.SetName(publicTLSSecretName(instance))
	legacyCert.SetNamespace(instance.Namespace)
	legacySecret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: publicTLSSecretName(instance), Namespace: instance.Namespace},
		Data:       map[string][]byte{corev1.TLSCertKey: []byte("per-instance-leaf")},
	}
	wildcardSecret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: "kura-public-wildcard-tls", Namespace: instance.Namespace},
		Data:       map[string][]byte{corev1.TLSCertKey: wildcardLeafPEM(t, "*.kura.tuist.dev")},
	}

	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).
			WithObjects(instance, legacyCert, legacySecret, wildcardSecret).
			WithStatusSubresource(instance).Build(),
		Scheme:              scheme,
		GRPCClusterIssuer:   "letsencrypt-cloudflare",
		PublicTLSSecretName: "kura-public-wildcard-tls",
	}

	for i := 0; i < 2; i++ {
		if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
			t.Fatal(err)
		}
	}

	ingress := &networkingv1.Ingress{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, ingress); err != nil {
		t.Fatal(err)
	}
	if got := ingress.Spec.TLS[0].SecretName; got != "kura-public-wildcard-tls" {
		t.Fatalf("expected public ingress to terminate on the shared wildcard Secret, got %q", got)
	}

	retiredCert := &unstructured.Unstructured{}
	retiredCert.SetGroupVersionKind(certificateGVK())
	if err := reconciler.Get(ctx, types.NamespacedName{Name: publicTLSSecretName(instance), Namespace: instance.Namespace}, retiredCert); !apierrors.IsNotFound(err) {
		t.Fatalf("expected the per-instance Certificate to be retired once the wildcard serves the host, got %v", err)
	}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: publicTLSSecretName(instance), Namespace: instance.Namespace}, &corev1.Secret{}); err != nil {
		t.Fatalf("expected the per-instance leaf Secret to survive the retire as the rollback path, got %v", err)
	}
}

// A newly created Ingress is not in the controller's cache on the pass that
// creates it, so the retire read-back reports the per-instance Secret. Issuance
// must not fall through to an ACME order the wildcard already covers.
func TestKuraInstanceReconcileIssuesNoCertificateWhileIngressCacheLags(t *testing.T) {
	ctx := context.Background()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	instance := sharedWildcardTLSTestInstance()
	wildcardSecret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: "kura-public-wildcard-tls", Namespace: instance.Namespace},
		Data:       map[string][]byte{corev1.TLSCertKey: wildcardLeafPEM(t, "*.kura.tuist.dev")},
	}

	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).
			WithObjects(instance, wildcardSecret).
			WithStatusSubresource(instance).
			WithInterceptorFuncs(interceptor.Funcs{
				Get: func(ctx context.Context, c client.WithWatch, key client.ObjectKey, obj client.Object, opts ...client.GetOption) error {
					if _, ok := obj.(*networkingv1.Ingress); ok && key.Name == instance.Name {
						return apierrors.NewNotFound(networkingv1.Resource("ingresses"), key.Name)
					}
					return c.Get(ctx, key, obj, opts...)
				},
			}).Build(),
		Scheme:              scheme,
		GRPCClusterIssuer:   "letsencrypt-cloudflare",
		PublicTLSSecretName: "kura-public-wildcard-tls",
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	cert := &unstructured.Unstructured{}
	cert.SetGroupVersionKind(certificateGVK())
	if err := reconciler.Get(ctx, types.NamespacedName{Name: publicTLSSecretName(instance), Namespace: instance.Namespace}, cert); !apierrors.IsNotFound(err) {
		t.Fatalf("expected no per-instance Certificate for a host the wildcard covers, got %v", err)
	}
}

func TestKuraInstanceReconcileKeepsPerInstanceCertificateUntilWildcardIssued(t *testing.T) {
	ctx := context.Background()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	instance := sharedWildcardTLSTestInstance()
	// cert-manager has created the Secret for the wildcard Order but has not
	// written a leaf into it yet.
	pendingWildcard := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: "kura-public-wildcard-tls", Namespace: instance.Namespace},
	}

	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).
			WithObjects(instance, pendingWildcard).
			WithStatusSubresource(instance).Build(),
		Scheme:              scheme,
		GRPCClusterIssuer:   "letsencrypt-cloudflare",
		PublicTLSSecretName: "kura-public-wildcard-tls",
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	ingress := &networkingv1.Ingress{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, ingress); err != nil {
		t.Fatal(err)
	}
	if got := ingress.Spec.TLS[0].SecretName; got != publicTLSSecretName(instance) {
		t.Fatalf("expected public ingress to stay on the per-instance Secret until the wildcard is issued, got %q", got)
	}

	cert := &unstructured.Unstructured{}
	cert.SetGroupVersionKind(certificateGVK())
	if err := reconciler.Get(ctx, types.NamespacedName{Name: publicTLSSecretName(instance), Namespace: instance.Namespace}, cert); err != nil {
		t.Fatalf("expected the per-instance Certificate while the wildcard is unissued: %v", err)
	}
}

func TestKuraInstanceReconcileKeepsPerInstanceCertificateForHostOutsideWildcard(t *testing.T) {
	ctx := context.Background()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	// An ACME wildcard spans exactly one label, so a two-label host under the
	// same zone is not covered by it.
	instance := sharedWildcardTLSTestInstance()
	instance.Spec.PublicHost = "peer.tuist-eu-1.kura.tuist.dev"
	wildcardSecret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: "kura-public-wildcard-tls", Namespace: instance.Namespace},
		Data:       map[string][]byte{corev1.TLSCertKey: wildcardLeafPEM(t, "*.kura.tuist.dev")},
	}

	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).
			WithObjects(instance, wildcardSecret).
			WithStatusSubresource(instance).Build(),
		Scheme:              scheme,
		GRPCClusterIssuer:   "letsencrypt-cloudflare",
		PublicTLSSecretName: "kura-public-wildcard-tls",
	}

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}); err != nil {
		t.Fatal(err)
	}

	ingress := &networkingv1.Ingress{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, ingress); err != nil {
		t.Fatal(err)
	}
	if got := ingress.Spec.TLS[0].SecretName; got != publicTLSSecretName(instance) {
		t.Fatalf("expected a host the wildcard does not span to keep its own Secret, got %q", got)
	}

	cert := &unstructured.Unstructured{}
	cert.SetGroupVersionKind(certificateGVK())
	if err := reconciler.Get(ctx, types.NamespacedName{Name: publicTLSSecretName(instance), Namespace: instance.Namespace}, cert); err != nil {
		t.Fatalf("expected the per-instance Certificate for a host outside the wildcard: %v", err)
	}
}

// Losing the wildcard after the cutover must fail back rather than leave the
// fleet pointed at a Secret that is gone. The retained per-instance leaf makes
// that automatic: the Ingress returns to it, and the recreated Certificate
// adopts the still-valid Secret instead of placing an ACME order.
func TestKuraInstanceReconcileFailsBackWhenWildcardSecretDisappears(t *testing.T) {
	ctx := context.Background()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}

	instance := sharedWildcardTLSTestInstance()
	legacySecret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: publicTLSSecretName(instance), Namespace: instance.Namespace},
		Data:       map[string][]byte{corev1.TLSCertKey: wildcardLeafPEM(t, instance.Spec.PublicHost)},
	}
	wildcardSecret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: "kura-public-wildcard-tls", Namespace: instance.Namespace},
		Data:       map[string][]byte{corev1.TLSCertKey: wildcardLeafPEM(t, "*.kura.tuist.dev")},
	}

	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).
			WithObjects(instance, legacySecret, wildcardSecret).
			WithStatusSubresource(instance).Build(),
		Scheme:              scheme,
		GRPCClusterIssuer:   "letsencrypt-cloudflare",
		PublicTLSSecretName: "kura-public-wildcard-tls",
	}

	request := ctrl.Request{NamespacedName: types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}}
	for i := 0; i < 2; i++ {
		if _, err := reconciler.Reconcile(ctx, request); err != nil {
			t.Fatal(err)
		}
	}

	ingress := &networkingv1.Ingress{}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, ingress); err != nil {
		t.Fatal(err)
	}
	if got := ingress.Spec.TLS[0].SecretName; got != "kura-public-wildcard-tls" {
		t.Fatalf("expected the cutover to have happened before the wildcard is lost, got %q", got)
	}

	if err := reconciler.Delete(ctx, wildcardSecret); err != nil {
		t.Fatal(err)
	}
	if _, err := reconciler.Reconcile(ctx, request); err != nil {
		t.Fatal(err)
	}

	if err := reconciler.Get(ctx, types.NamespacedName{Name: instance.Name, Namespace: instance.Namespace}, ingress); err != nil {
		t.Fatal(err)
	}
	if got := ingress.Spec.TLS[0].SecretName; got != publicTLSSecretName(instance) {
		t.Fatalf("expected the ingress to fail back to the retained per-instance Secret, got %q", got)
	}
	if err := reconciler.Get(ctx, types.NamespacedName{Name: publicTLSSecretName(instance), Namespace: instance.Namespace}, &corev1.Secret{}); err != nil {
		t.Fatalf("expected the retained leaf to still be serving the failback, got %v", err)
	}
	cert := &unstructured.Unstructured{}
	cert.SetGroupVersionKind(certificateGVK())
	if err := reconciler.Get(ctx, types.NamespacedName{Name: publicTLSSecretName(instance), Namespace: instance.Namespace}, cert); err != nil {
		t.Fatalf("expected the per-instance Certificate to be recreated over the retained Secret: %v", err)
	}
}

func gatewayGRPCTestPod(name string, ready bool, declaresGRPC bool) corev1.Pod {
	ports := []corev1.ContainerPort{{Name: "http", ContainerPort: httpPort}}
	if declaresGRPC {
		ports = append(ports, corev1.ContainerPort{Name: "grpc", ContainerPort: gatewayGRPCPort})
	}
	condition := corev1.ConditionFalse
	if ready {
		condition = corev1.ConditionTrue
	}
	return corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "kura"},
		Spec:       corev1.PodSpec{Containers: []corev1.Container{{Name: kuraContainerName, Ports: ports}}},
		Status: corev1.PodStatus{
			Phase:      corev1.PodRunning,
			Conditions: []corev1.PodCondition{{Type: corev1.PodReady, Status: condition}},
		},
	}
}

func TestGRPCIngressServicePortRequiresEvidenceFromServingPods(t *testing.T) {
	serving := runtimeStatus{Ready: true, State: "serving", GatewayGRPCPort: gatewayGRPCPort}
	legacy := runtimeStatus{Ready: true, State: "serving"}
	cases := []struct {
		name    string
		pods    []corev1.Pod
		samples map[string]runtimeStatus
		primary string
		want    string
	}{
		{
			name:    "every ready pod serves and declares the port",
			pods:    []corev1.Pod{gatewayGRPCTestPod("kura-0", true, true), gatewayGRPCTestPod("kura-1", true, true)},
			samples: map[string]runtimeStatus{"kura-0": serving, "kura-1": serving},
			primary: "kura-0",
			want:    "grpc",
		},
		{
			name:    "image rolled out but pods still lack the port and listener",
			pods:    []corev1.Pod{gatewayGRPCTestPod("kura-0", true, false), gatewayGRPCTestPod("kura-1", true, false)},
			samples: map[string]runtimeStatus{"kura-0": legacy, "kura-1": legacy},
			primary: "kura-0",
			want:    "http",
		},
		{
			name:    "port declared but the running process does not serve it",
			pods:    []corev1.Pod{gatewayGRPCTestPod("kura-0", true, true), gatewayGRPCTestPod("kura-1", true, true)},
			samples: map[string]runtimeStatus{"kura-0": legacy, "kura-1": legacy},
			primary: "kura-0",
			want:    "http",
		},
		{
			name:    "a ready pod mid-rollout lacks the listener",
			pods:    []corev1.Pod{gatewayGRPCTestPod("kura-0", true, true), gatewayGRPCTestPod("kura-1", true, false)},
			samples: map[string]runtimeStatus{"kura-0": serving, "kura-1": legacy},
			primary: "kura-0",
			want:    "http",
		},
		{
			name:    "an unready restarting pod does not block the switch",
			pods:    []corev1.Pod{gatewayGRPCTestPod("kura-0", true, true), gatewayGRPCTestPod("kura-1", false, false)},
			samples: map[string]runtimeStatus{"kura-0": serving},
			primary: "kura-0",
			want:    "grpc",
		},
		{
			name:    "a ready pod without the port and no report yet",
			pods:    []corev1.Pod{gatewayGRPCTestPod("kura-0", true, true), gatewayGRPCTestPod("kura-1", true, false)},
			samples: map[string]runtimeStatus{"kura-0": serving},
			primary: "kura-0",
			want:    "http",
		},
		{
			name:    "the primary was never observed in its current incarnation",
			pods:    []corev1.Pod{gatewayGRPCTestPod("kura-0", true, true), gatewayGRPCTestPod("kura-1", true, true)},
			samples: map[string]runtimeStatus{"kura-1": serving},
			primary: "kura-0",
			want:    "http",
		},
		{
			name:    "no primary",
			pods:    []corev1.Pod{gatewayGRPCTestPod("kura-0", true, true)},
			samples: map[string]runtimeStatus{"kura-0": serving},
			primary: "",
			want:    "http",
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := grpcIngressServicePort(tc.pods, tc.samples, tc.primary); got != tc.want {
				t.Fatalf("grpcIngressServicePort() = %q, want %q", got, tc.want)
			}
		})
	}
}

func TestGRPCIngressServicePortSurvivesAMissedStatusProbe(t *testing.T) {
	const name = "kura-tuist-eu-1"
	instance := &kurav1alpha1.KuraInstance{ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "kura"}}
	pods := []corev1.Pod{gatewayGRPCTestPod(name+"-0", true, true), gatewayGRPCTestPod(name+"-1", true, true)}
	pods[0].UID = "uid-0"
	pods[1].UID = "uid-1"
	serving := runtimeStatus{Ready: true, State: "serving", GatewayGRPCPort: gatewayGRPCPort}
	reconciler := &KuraInstanceReconciler{
		RuntimeStatusClient: fakeRuntimeStatusClient{statuses: map[string]runtimeStatus{name + "-0": serving, name + "-1": serving}},
	}
	ctx := context.Background()

	reconciler.sampleRuntimeStatuses(ctx, instance, pods)
	if got := grpcIngressServicePort(pods, reconciler.retainedRuntimeStatuses(instance, pods), name+"-0"); got != "grpc" {
		t.Fatalf("expected grpc once every pod reports the gateway port, got %q", got)
	}

	// Every probe fails for a pass (a stalled box): nothing contradicts the
	// earlier reports, so the Ingress must not move back to the co-hosted port.
	reconciler.RuntimeStatusClient = fakeRuntimeStatusClient{err: fmt.Errorf("status endpoint timed out")}
	if fresh := reconciler.sampleRuntimeStatuses(ctx, instance, pods); len(fresh) != 0 {
		t.Fatalf("expected no fresh samples from a failing status client, got %v", fresh)
	}
	if got := grpcIngressServicePort(pods, reconciler.retainedRuntimeStatuses(instance, pods), name+"-0"); got != "grpc" {
		t.Fatalf("expected a missed probe to keep grpc, got %q", got)
	}

	// The primary is recreated under the same name: its old report belongs to
	// a previous incarnation, so it is no evidence for the new pod.
	pods[0].UID = "uid-0-recreated"
	if got := grpcIngressServicePort(pods, reconciler.retainedRuntimeStatuses(instance, pods), name+"-0"); got != "http" {
		t.Fatalf("expected a recreated primary without a report to move gRPC back to http, got %q", got)
	}
}

func TestReconcileGRPCIngressWaitsForPodsToServeTheGatewayPort(t *testing.T) {
	ctx := context.Background()
	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	if err := kurav1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	// The runtime image rolled out before this controller, so both image fields
	// are current while the pods still run without the gateway configuration.
	instance := &kurav1alpha1.KuraInstance{
		ObjectMeta: metav1.ObjectMeta{Name: "kura-tuist-eu-1", Namespace: "kura"},
		Spec: kurav1alpha1.KuraInstanceSpec{
			AccountHandle:    "tuist",
			TenantID:         "tuist",
			Region:           "eu",
			Image:            "ghcr.io/tuist/kura:0.50.0",
			PublicHost:       "tuist-eu-1.kura.tuist.dev",
			IngressClassName: "kura-eu-west",
		},
		Status: kurav1alpha1.KuraInstanceStatus{ObservedImage: "ghcr.io/tuist/kura:0.50.0"},
	}
	reconciler := &KuraInstanceReconciler{
		Client: fake.NewClientBuilder().WithScheme(scheme).WithObjects(instance).Build(),
		Scheme: scheme,
	}
	backendPort := func() string {
		t.Helper()
		ingress := &networkingv1.Ingress{}
		if err := reconciler.Get(ctx, types.NamespacedName{Name: grpcServiceName(instance), Namespace: instance.Namespace}, ingress); err != nil {
			t.Fatal(err)
		}
		return ingress.Spec.Rules[0].HTTP.Paths[0].Backend.Service.Port.Name
	}

	legacyPods := []corev1.Pod{gatewayGRPCTestPod("kura-tuist-eu-1-0", true, false), gatewayGRPCTestPod("kura-tuist-eu-1-1", true, false)}
	legacySamples := map[string]runtimeStatus{
		"kura-tuist-eu-1-0": {Ready: true, State: "serving"},
		"kura-tuist-eu-1-1": {Ready: true, State: "serving"},
	}
	if err := reconciler.reconcileGRPCIngress(ctx, instance, legacyPods, legacySamples, "kura-tuist-eu-1-0"); err != nil {
		t.Fatal(err)
	}
	if got := backendPort(); got != "http" {
		t.Fatalf("expected gRPC Ingress to stay on the co-hosted port until pods serve the gateway port, got %q", got)
	}

	servingPods := []corev1.Pod{gatewayGRPCTestPod("kura-tuist-eu-1-0", true, true), gatewayGRPCTestPod("kura-tuist-eu-1-1", true, true)}
	servingSamples := map[string]runtimeStatus{
		"kura-tuist-eu-1-0": {Ready: true, State: "serving", GatewayGRPCPort: gatewayGRPCPort},
		"kura-tuist-eu-1-1": {Ready: true, State: "serving", GatewayGRPCPort: gatewayGRPCPort},
	}
	if err := reconciler.reconcileGRPCIngress(ctx, instance, servingPods, servingSamples, "kura-tuist-eu-1-0"); err != nil {
		t.Fatal(err)
	}
	if got := backendPort(); got != "grpc" {
		t.Fatalf("expected gRPC Ingress to move to the gateway port once every ready pod serves it, got %q", got)
	}

	if err := reconciler.reconcileGRPCIngress(ctx, instance, legacyPods, legacySamples, "kura-tuist-eu-1-0"); err != nil {
		t.Fatal(err)
	}
	if got := backendPort(); got != "http" {
		t.Fatalf("expected gRPC Ingress to return to the co-hosted port when pods stop serving the gateway port, got %q", got)
	}
}

func TestTemplateServesGatewayGRPCOnlyAlongsideARestart(t *testing.T) {
	instance := &kurav1alpha1.KuraInstance{Spec: kurav1alpha1.KuraInstanceSpec{Image: "ghcr.io/tuist/kura:0.50.0"}}
	template := func(image string, gatewayEnv bool) *corev1.PodTemplateSpec {
		container := corev1.Container{Name: kuraContainerName, Image: image}
		if gatewayEnv {
			container.Env = []corev1.EnvVar{{Name: gatewayGRPCPortEnvVar, Value: "4001"}}
		}
		return &corev1.PodTemplateSpec{Spec: corev1.PodSpec{Containers: []corev1.Container{container}}}
	}
	cases := []struct {
		name     string
		existing *corev1.PodTemplateSpec
		want     bool
	}{
		{name: "new StatefulSet", existing: &corev1.PodTemplateSpec{}, want: true},
		{name: "same image without the gateway configuration", existing: template("ghcr.io/tuist/kura:0.50.0", false), want: false},
		{name: "image change pending", existing: template("ghcr.io/tuist/kura:0.49.0", false), want: true},
		{name: "already configured", existing: template("ghcr.io/tuist/kura:0.50.0", true), want: true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := templateServesGatewayGRPC(tc.existing, instance); got != tc.want {
				t.Fatalf("templateServesGatewayGRPC() = %t, want %t", got, tc.want)
			}
		})
	}

	withGateway := podTemplate(instance, "", "production", "", false, true, false).Spec.Containers[0]
	withoutGateway := podTemplate(instance, "", "production", "", false, false, false).Spec.Containers[0]
	if !podDeclaresContainerPort(&corev1.Pod{Spec: corev1.PodSpec{Containers: []corev1.Container{withGateway}}}, "grpc", gatewayGRPCPort) {
		t.Fatal("expected a gateway template to declare the grpc container port")
	}
	if podDeclaresContainerPort(&corev1.Pod{Spec: corev1.PodSpec{Containers: []corev1.Container{withoutGateway}}}, "grpc", gatewayGRPCPort) {
		t.Fatal("expected a template without the gateway configuration to omit the grpc container port")
	}
	if !hasEnvVar(withGateway.Env, gatewayGRPCPortEnvVar) || hasEnvVar(withoutGateway.Env, gatewayGRPCPortEnvVar) {
		t.Fatal("expected KURA_GATEWAY_GRPC_PORT only on the gateway template")
	}
}

func TestRolloutStatusOnDelete(t *testing.T) {
	for _, tt := range []struct {
		name      string
		mutate    func(*appsv1.StatefulSet)
		wantReady bool
	}{
		{name: "all pods manually replaced", wantReady: true},
		{name: "matching revisions", mutate: func(s *appsv1.StatefulSet) { s.Status.CurrentRevision = "new" }, wantReady: true},
		{name: "matching revisions with extra old pod", mutate: func(s *appsv1.StatefulSet) { s.Status.CurrentRevision = "new"; s.Status.Replicas = 3 }},
		{name: "one old pod remains", mutate: func(s *appsv1.StatefulSet) { s.Status.UpdatedReplicas = 1 }},
		{name: "updated pod not ready", mutate: func(s *appsv1.StatefulSet) { s.Status.ReadyReplicas = 1 }},
		{name: "stale generation", mutate: func(s *appsv1.StatefulSet) { s.Status.ObservedGeneration = 1 }},
		{name: "missing update revision", mutate: func(s *appsv1.StatefulSet) { s.Status.UpdateRevision = "" }},
		{name: "extra old pod", mutate: func(s *appsv1.StatefulSet) { s.Status.Replicas = 3 }},
		{name: "rolling update still requires matching revisions", mutate: func(s *appsv1.StatefulSet) { s.Spec.UpdateStrategy.Type = appsv1.RollingUpdateStatefulSetStrategyType }},
	} {
		t.Run(tt.name, func(t *testing.T) {
			instance := &kurav1alpha1.KuraInstance{
				Spec:   kurav1alpha1.KuraInstanceSpec{Image: "ghcr.io/tuist/kura:new", Replicas: ptr(int32(2))},
				Status: kurav1alpha1.KuraInstanceStatus{ObservedImage: "ghcr.io/tuist/kura:old"},
			}
			sts := &appsv1.StatefulSet{
				ObjectMeta: metav1.ObjectMeta{Generation: 2},
				Spec:       statefulSetSpecWithImage(instance.Spec.Image, appsv1.OnDeleteStatefulSetStrategyType),
				Status:     appsv1.StatefulSetStatus{ObservedGeneration: 2, Replicas: 2, ReadyReplicas: 2, UpdatedReplicas: 2, CurrentRevision: "old", UpdateRevision: "new"},
			}
			if tt.mutate != nil {
				tt.mutate(sts)
			}
			before := sts.DeepCopy()
			status := rolloutStatusFromStatefulSet(instance, sts)
			wantPhase, wantImage := "Pending", instance.Status.ObservedImage
			if tt.wantReady {
				wantPhase, wantImage = "Ready", instance.Spec.Image
			}
			if status.phase != wantPhase || status.observedImage != wantImage {
				t.Fatalf("got phase=%q image=%q; want phase=%q image=%q", status.phase, status.observedImage, wantPhase, wantImage)
			}
			if tt.wantReady && status.message != "2/2 replicas ready on revision new" {
				t.Fatalf("expected the updated revision in readiness message, got %q", status.message)
			}
			if !reflect.DeepEqual(sts, before) {
				t.Fatal("rollout observation changed StatefulSet")
			}
		})
	}
}

type slowRuntimeStatusClient struct{ delay time.Duration }

func (c slowRuntimeStatusClient) Status(ctx context.Context, pod corev1.Pod) (runtimeStatus, error) {
	time.Sleep(c.delay)
	return runtimeStatus{}, fmt.Errorf("unreachable")
}

// A reconcile waits on pods, the API server, Route53 and the stable host in
// sequence, and the workers are bounded, so a slow step delays every instance.
// The completion line says where the pass spent its time.
func TestKuraInstanceReconcileReportsWhereThePassSpentItsTime(t *testing.T) {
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
			AccountHandle:    "tuist",
			TenantID:         "tuist",
			Region:           "eu",
			Image:            "ghcr.io/tuist/kura:0.5.2",
			PublicHost:       "tuist-eu-1.kura.tuist.dev",
			IngressClassName: "kura-eu-west",
			StorageClassName: "hcloud-volumes",
		},
	}
	sharedSecret := &corev1.Secret{ObjectMeta: metav1.ObjectMeta{Name: sharedSecretsName, Namespace: instance.Namespace}}
	pods := []client.Object{}
	for ordinal := 0; ordinal < 2; ordinal++ {
		pods = append(pods, &corev1.Pod{
			ObjectMeta: metav1.ObjectMeta{Name: fmt.Sprintf("%s-%d", instance.Name, ordinal), Namespace: instance.Namespace, Labels: selectorLabels(instance)},
			Status:     corev1.PodStatus{PodIP: fmt.Sprintf("10.0.0.%d", ordinal+1)},
		})
	}
	const delay = 40 * time.Millisecond
	reconciler := &KuraInstanceReconciler{
		Client:              fake.NewClientBuilder().WithScheme(scheme).WithObjects(append(pods, instance, sharedSecret)...).WithStatusSubresource(instance).Build(),
		Scheme:              scheme,
		RuntimeStatusClient: slowRuntimeStatusClient{delay: delay},
	}
	var completions []string
	ctx := log.IntoContext(context.Background(), funcr.New(func(prefix, args string) {
		if strings.Contains(args, "reconciled Kura instance") {
			completions = append(completions, args)
		}
	}, funcr.Options{}))

	if _, err := reconciler.Reconcile(ctx, ctrl.Request{NamespacedName: client.ObjectKeyFromObject(instance)}); err != nil {
		t.Fatal(err)
	}
	if len(completions) != 1 {
		t.Fatalf("expected one completion line, got %d", len(completions))
	}
	fields := map[string]float64{}
	for _, key := range []string{"totalMs", "statusPollMs", "statusPolls", "statusPollWaitMs"} {
		match := regexp.MustCompile(`"` + key + `"=([0-9.]+)`).FindStringSubmatch(completions[0])
		if match == nil {
			t.Fatalf("completion line has no %s: %s", key, completions[0])
		}
		fields[key], _ = strconv.ParseFloat(match[1], 64)
	}
	polls := fields["statusPolls"]
	if polls < 2 {
		t.Fatalf("expected both pods' status polls to be counted, got %v", polls)
	}
	if fields["statusPollMs"] < polls*float64(delay.Milliseconds()) {
		t.Fatalf("expected %v polls of %v to account for at least %vms, got %vms", polls, delay, polls*float64(delay.Milliseconds()), fields["statusPollMs"])
	}
	// The pods are polled together, so the pass waits for the slowest poll,
	// not their sum.
	if fields["statusPollWaitMs"] < float64(delay.Milliseconds()) || fields["totalMs"] < fields["statusPollWaitMs"] {
		t.Fatalf("expected the pass to wait at least %v for the polls and no longer than its total %vms, waited %vms", delay, fields["totalMs"], fields["statusPollWaitMs"])
	}
}

// rendezvousRuntimeStatusClient answers only once every expected pod's poll is
// in flight, so polls made one after another time out.
type rendezvousRuntimeStatusClient struct {
	arrived *sync.WaitGroup
}

func (c rendezvousRuntimeStatusClient) Status(ctx context.Context, pod corev1.Pod) (runtimeStatus, error) {
	c.arrived.Done()
	all := make(chan struct{})
	go func() { c.arrived.Wait(); close(all) }()
	select {
	case <-all:
		return runtimeStatus{Ready: true, State: "serving"}, nil
	case <-time.After(time.Second):
		return runtimeStatus{}, fmt.Errorf("polled alone")
	}
}

// Each status poll is a round trip to the pod's region, so an instance's pods
// are polled together rather than one after another.
func TestRuntimeStatusPollsOfAnInstanceRunTogether(t *testing.T) {
	instance := &kurav1alpha1.KuraInstance{ObjectMeta: metav1.ObjectMeta{Name: "kura-tuist-eu-1", Namespace: "kura"}}
	pods := []corev1.Pod{
		{ObjectMeta: metav1.ObjectMeta{Name: "kura-tuist-eu-1-0", Namespace: "kura"}},
		{ObjectMeta: metav1.ObjectMeta{Name: "kura-tuist-eu-1-1", Namespace: "kura"}},
	}
	arrived := &sync.WaitGroup{}
	arrived.Add(len(pods))
	r := &KuraInstanceReconciler{RuntimeStatusClient: rendezvousRuntimeStatusClient{arrived: arrived}}

	samples := r.sampleRuntimeStatuses(context.Background(), instance, pods)
	for _, pod := range pods {
		if _, ok := samples[pod.Name]; !ok {
			t.Fatalf("pod %s was not sampled while the other pod's poll was in flight", pod.Name)
		}
	}
}
