package controllers

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"sort"

	kurav1alpha1 "github.com/tuist/tuist/infra/kura-controller/api/v1alpha1"
	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/controller/controllerutil"
)

// The deployment-wide control-plane credential in kura-shared-secrets speaks
// for every account, so a pod that held it could register endpoints, report
// usage and introspect tokens for any tenant (TUIST-X10-01). Each pod is given
// a credential derived from it and bound to its own permanent tenant instead.
// The server derives the same value (server/lib/tuist/kura/managed_credentials.ex);
// the two must change together.
const (
	controlPlaneClientIDKey     = "KURA_CONTROL_PLANE_CLIENT_ID"
	controlPlaneClientSecretKey = "KURA_CONTROL_PLANE_CLIENT_SECRET"
	managedCredentialPrefix     = "managed_"
	managedCredentialContext    = "tuist.kura.managed-credential.v1:"

	// The fleet analytics signing key signs webhook events into every
	// account's projects (TUIST-X10-06), so the pod gets one bound to its tenant
	// instead. The server derives the same value
	// (server/lib/tuist/kura/analytics_signing.ex).
	analyticsSigningKey        = "KURA_ANALYTICS_SIGNING_KEY"
	analyticsSigningKeyContext = "tuist.kura.analytics-signing-key.v1:"
)

// managedCredentialsDigestAnnotation carries a digest of the instance Secret on
// the pod template. Kura reads envFrom only at start, and the Secret changes
// without kura-shared-secrets changing when a controller release derives a new
// key (as TUIST-X10-06 did), so pods roll on the digest rather than keep the
// values they started with.
const managedCredentialsDigestAnnotation = "kura.tuist.dev/credentials-digest"

func managedCredentialsSecretName(instance *kurav1alpha1.KuraInstance) string {
	return instance.Name + "-credentials"
}

// rootKeys are kura-shared-secrets entries from which every tenant's
// credential is derived. A pod must not reference a Secret that holds them:
// the node authorizer lets a kubelet read every Secret its pods reference, so
// root on any Kura node would otherwise derive every account's credential.
var rootKeys = map[string]bool{
	controlPlaneClientSecretKey: true,
	analyticsSigningKey:         true,
}

func tenantBound(root []byte, context, tenant string) []byte {
	mac := hmac.New(sha256.New, root)
	mac.Write([]byte(context + tenant))
	return []byte(base64.RawURLEncoding.EncodeToString(mac.Sum(nil)))
}

// managedCredentialData is what an instance's pods read instead of
// kura-shared-secrets: its entries minus the roots, plus the instance's own
// derived credential. Nil without a tenant, so the pod keeps the shared Secret.
func managedCredentialData(shared map[string][]byte, instance *kurav1alpha1.KuraInstance) map[string][]byte {
	if instance.Spec.TenantID == "" {
		return nil
	}
	data := map[string][]byte{}
	for key, value := range shared {
		if !rootKeys[key] {
			data[key] = value
		}
	}
	if fleetSecret := shared[controlPlaneClientSecretKey]; len(fleetSecret) > 0 {
		data[controlPlaneClientIDKey] = []byte(managedCredentialPrefix + instance.Spec.TenantID)
		data[controlPlaneClientSecretKey] = tenantBound(fleetSecret, managedCredentialContext, instance.Spec.TenantID)
	}
	if fleetKey := shared[analyticsSigningKey]; len(fleetKey) > 0 {
		data[analyticsSigningKey] = tenantBound(fleetKey, analyticsSigningKeyContext, instance.Spec.TenantID)
	}
	return data
}

// managedCredentialsDigest is a one-way digest of the instance Secret's data,
// so the pod template records which values its pods must start with without
// holding any of them.
func managedCredentialsDigest(data map[string][]byte) string {
	keys := make([]string, 0, len(data))
	for key := range data {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	hash := sha256.New()
	for _, key := range keys {
		hash.Write([]byte(key))
		hash.Write([]byte{0})
		hash.Write(data[key])
		hash.Write([]byte{0})
	}
	return hex.EncodeToString(hash.Sum(nil))
}

// reconcileManagedCredentials writes the instance's Secret and returns the
// digest of its data, or "" when its pods keep reading kura-shared-secrets.
func (r *KuraInstanceReconciler) reconcileManagedCredentials(ctx context.Context, instance *kurav1alpha1.KuraInstance) (string, error) {
	shared := &corev1.Secret{}
	if err := r.Get(ctx, types.NamespacedName{Name: sharedSecretsName, Namespace: instance.Namespace}, shared); err != nil {
		if apierrors.IsNotFound(err) {
			return "", nil
		}
		return "", err
	}
	data := managedCredentialData(shared.Data, instance)
	if data == nil {
		return "", nil
	}
	secret := &corev1.Secret{ObjectMeta: metav1.ObjectMeta{Name: managedCredentialsSecretName(instance), Namespace: instance.Namespace}}
	if _, err := controllerutil.CreateOrUpdate(ctx, r.Client, secret, func() error {
		if err := controllerutil.SetControllerReference(instance, secret, r.Scheme); err != nil {
			return err
		}
		secret.Labels = labels(instance)
		secret.Type = corev1.SecretTypeOpaque
		secret.Data = data
		return nil
	}); err != nil {
		return "", err
	}
	return managedCredentialsDigest(data), nil
}

// adoptCredentialsDigest keeps the digest off the template of a StatefulSet
// that predates it, so shipping the annotation rolls no pod: every pod of such
// a set already started with the Secret's current values. The digest is
// recorded on the StatefulSet instead, and the template takes the annotation
// only once the Secret's data moves away from it. A new StatefulSet, or one
// whose template already carries the digest, keeps it as rendered.
func adoptCredentialsDigest(sts *appsv1.StatefulSet, previousTemplate *corev1.PodTemplateSpec) {
	digest, rendered := sts.Spec.Template.Annotations[managedCredentialsDigestAnnotation]
	if !rendered || sts.ResourceVersion == "" {
		return
	}
	if _, tracked := previousTemplate.Annotations[managedCredentialsDigestAnnotation]; tracked {
		return
	}
	if adopted := sts.Annotations[managedCredentialsDigestAnnotation]; adopted != "" && adopted != digest {
		return
	}
	if sts.Annotations == nil {
		sts.Annotations = map[string]string{}
	}
	sts.Annotations[managedCredentialsDigestAnnotation] = digest
	delete(sts.Spec.Template.Annotations, managedCredentialsDigestAnnotation)
}

// applyManagedCredentials makes the pod read the instance's Secret instead of
// kura-shared-secrets, and drops explicit env entries for the credential (the
// server renders the deployment client ID in extraEnv, and explicit env beats
// envFrom) so the derived values are the ones the process sees. The digest
// rolls the pods whenever the Secret's values change.
func applyManagedCredentials(template *corev1.PodTemplateSpec, instance *kurav1alpha1.KuraInstance, digest string) {
	if digest == "" {
		return
	}
	if template.Annotations == nil {
		template.Annotations = map[string]string{}
	}
	template.Annotations[managedCredentialsDigestAnnotation] = digest
	container := &template.Spec.Containers[0]
	container.EnvFrom = []corev1.EnvFromSource{{SecretRef: &corev1.SecretEnvSource{
		LocalObjectReference: corev1.LocalObjectReference{Name: managedCredentialsSecretName(instance)},
	}}}
	env := make([]corev1.EnvVar, 0, len(container.Env))
	for _, variable := range container.Env {
		if variable.Name != controlPlaneClientIDKey && variable.Name != controlPlaneClientSecretKey {
			env = append(env, variable)
		}
	}
	container.Env = env
}
