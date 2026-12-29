// CloudflareCustomCertificate reconciler: keeps one zone custom
// certificate equal to a kubernetes.io/tls Secret, so a certificate
// cert-manager renews reaches Cloudflare's edge without a person
// uploading it.
//
// Identity: status.certificateId once known; before that spec.adopt, or
// the zone's custom certificate with the same hosts and key type, or a
// new upload. Drift is judged from what Cloudflare reports (expiry,
// hosts, bundle method), so a renewal (new expiry) is re-uploaded and an
// unchanged Secret is not.
//
// Safety: the leaf's DNS names must equal spec.hosts, its key must match
// tls.key, and it must be valid for more than Cloudflare's 14-day upload
// minimum; otherwise nothing is written. read_only never writes or
// deletes. With retainOnDelete false (the default) deleting the CR
// deletes the custom certificate, which hands the hostnames back to
// Cloudflare's Universal certificate: that is the revert.
package controllers

import (
	"context"
	"crypto"
	"crypto/ecdsa"
	"crypto/ed25519"
	"crypto/rsa"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/builder"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/log"
	"sigs.k8s.io/controller-runtime/pkg/predicate"

	cfv1alpha1 "github.com/tuist/tuist/infra/cloudflare-operator/api/v1alpha1"
	"github.com/tuist/tuist/infra/cloudflare-operator/internal/cloudflare"
)

// minUploadValidity is Cloudflare's floor: it rejects custom
// certificates that expire in less than 14 days.
const minUploadValidity = 14 * 24 * time.Hour

// +kubebuilder:rbac:groups=cloudflare.tuist.dev,resources=cloudflarecustomcertificates,verbs=get;list;watch;update;patch
// +kubebuilder:rbac:groups=cloudflare.tuist.dev,resources=cloudflarecustomcertificates/status,verbs=get;update;patch
// +kubebuilder:rbac:groups=cloudflare.tuist.dev,resources=cloudflarecustomcertificates/finalizers,verbs=update

type CustomCertificateAPI interface {
	ListCustomCertificates(ctx context.Context, zoneID string) ([]cloudflare.CustomCertificate, error)
	GetCustomCertificate(ctx context.Context, zoneID, id string) (*cloudflare.CustomCertificate, error)
	CreateCustomCertificate(ctx context.Context, zoneID string, body cloudflare.CustomCertificateUpload) (*cloudflare.CustomCertificate, error)
	ReplaceCustomCertificate(ctx context.Context, zoneID, id string, body cloudflare.CustomCertificateUpload) (*cloudflare.CustomCertificate, error)
	DeleteCustomCertificate(ctx context.Context, zoneID, id string) error
}

type CloudflareCustomCertificateReconciler struct {
	client.Client
	// SecretReader reads the referenced Secret directly from the API
	// server, so the operator needs only `get` on that Secret rather than
	// a cluster-wide Secret informer.
	SecretReader   client.Reader
	Scheme         *runtime.Scheme
	CF             CustomCertificateAPI
	ResyncInterval time.Duration
	Now            func() time.Time
}

// tlsMaterial is a validated Secret, ready to upload.
type tlsMaterial struct {
	chainPEM string
	keyPEM   string
	hosts    []string
	notAfter time.Time
	ecdsa    bool
}

func (r *CloudflareCustomCertificateReconciler) now() time.Time {
	if r.Now != nil {
		return r.Now()
	}
	return time.Now()
}

func (r *CloudflareCustomCertificateReconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
	logger := log.FromContext(ctx).WithValues("cloudflarecustomcertificate", req.Name)
	cr := &cfv1alpha1.CloudflareCustomCertificate{}
	if err := r.Get(ctx, req.NamespacedName, cr); err != nil {
		return ctrl.Result{}, client.IgnoreNotFound(err)
	}
	resync := ctrl.Result{RequeueAfter: resyncOrDefault(r.ResyncInterval)}

	if cr.Spec.Paused {
		return resync, r.writeStatus(ctx, cr, nil, "paused", "", cfv1alpha1.ReasonPaused, metav1.ConditionFalse, cr.Status.ObservedGeneration)
	}
	if !cr.DeletionTimestamp.IsZero() {
		return r.reconcileDelete(ctx, cr)
	}
	if added, err := ensureFinalizer(ctx, r.Client, cr); err != nil || added {
		return ctrl.Result{}, err
	}

	material, err := r.readSecret(ctx, cr)
	if err != nil {
		_ = r.writeStatus(ctx, cr, nil, err.Error(), "", cfv1alpha1.ReasonReconcileError, metav1.ConditionFalse, cr.Status.ObservedGeneration)
		return resync, nil
	}

	live, err := r.findLive(ctx, cr, material)
	if err != nil {
		_ = r.writeStatus(ctx, cr, nil, fmt.Sprintf("read custom certificates: %v", err), "", cfv1alpha1.ReasonReconcileError, metav1.ConditionFalse, cr.Status.ObservedGeneration)
		return ctrl.Result{}, err
	}

	diffs := certificateDiffs(live, material, cr.Spec.EffectiveBundleMethod())
	if len(diffs) == 0 {
		return resync, r.writeStatus(ctx, cr, live, "in sync", "", cfv1alpha1.ReasonReconciled, metav1.ConditionTrue, cr.Generation)
	}
	summary := strings.Join(diffs, "; ")

	if cr.Spec.EffectiveMode() == cfv1alpha1.ReconcileModeReadOnly {
		logger.Info("read_only: would upload custom certificate", "diff", summary)
		return resync, r.writeStatus(ctx, cr, live, "read_only: would upload", summary, cfv1alpha1.ReasonReadOnly, metav1.ConditionFalse, cr.Status.ObservedGeneration)
	}

	upload := cloudflare.CustomCertificateUpload{
		Certificate:  material.chainPEM,
		PrivateKey:   material.keyPEM,
		BundleMethod: cr.Spec.EffectiveBundleMethod(),
		Type:         "sni_custom",
	}
	var result *cloudflare.CustomCertificate
	if live == nil {
		result, err = r.CF.CreateCustomCertificate(ctx, cr.Spec.ZoneID, upload)
	} else {
		result, err = r.CF.ReplaceCustomCertificate(ctx, cr.Spec.ZoneID, live.ID, upload)
	}
	if err != nil {
		_ = r.writeStatus(ctx, cr, live, fmt.Sprintf("upload custom certificate: %v", err), summary, cfv1alpha1.ReasonReconcileError, metav1.ConditionFalse, cr.Status.ObservedGeneration)
		return ctrl.Result{}, fmt.Errorf("upload custom certificate: %w", err)
	}
	logger.Info("uploaded custom certificate", "id", result.ID, "diff", summary)
	return resync, r.writeStatus(ctx, cr, result, "reconciled: "+summary, "", cfv1alpha1.ReasonReconciled, metav1.ConditionTrue, cr.Generation)
}

func (r *CloudflareCustomCertificateReconciler) reconcileDelete(ctx context.Context, cr *cfv1alpha1.CloudflareCustomCertificate) (ctrl.Result, error) {
	zone := cr.Status.ManagedZoneID
	if zone == "" {
		zone = cr.Spec.ZoneID
	}
	if !cr.Spec.RetainOnDelete && cr.Spec.EffectiveMode() == cfv1alpha1.ReconcileModeActive && cr.Status.CertificateID != "" {
		// Cloudflare refuses to delete a pack's primary certificate while
		// another certificate is in the pack; the error requeues this CR
		// until its sibling is gone.
		if err := r.CF.DeleteCustomCertificate(ctx, zone, cr.Status.CertificateID); err != nil && r.stillListed(ctx, zone, cr.Status.CertificateID) {
			_ = r.writeStatus(ctx, cr, nil, fmt.Sprintf("delete custom certificate: %v", err), "", cfv1alpha1.ReasonReconcileError, metav1.ConditionFalse, cr.Status.ObservedGeneration)
			return ctrl.Result{RequeueAfter: dependencyRequeue}, nil
		}
		log.FromContext(ctx).Info("deleted custom certificate", "id", cr.Status.CertificateID)
	}
	return ctrl.Result{}, removeFinalizerAndPersist(ctx, r.Client, cr)
}

// stillListed reports whether the zone still holds certificate id after a
// failed delete. For a certificate that has already left its pack,
// Cloudflare answers 400 "Invalid certificate", not 404 (staging,
// 2026-12-12), so only the zone's list tells a refusal from a certificate
// that is already gone. A failed list counts as still listed.
func (r *CloudflareCustomCertificateReconciler) stillListed(ctx context.Context, zone, id string) bool {
	all, err := r.CF.ListCustomCertificates(ctx, zone)
	if err != nil {
		return true
	}
	for i := range all {
		if all[i].ID == id {
			return true
		}
	}
	return false
}

func (r *CloudflareCustomCertificateReconciler) readSecret(ctx context.Context, cr *cfv1alpha1.CloudflareCustomCertificate) (*tlsMaterial, error) {
	secret := &corev1.Secret{}
	key := types.NamespacedName{Namespace: cr.Spec.SecretRef.Namespace, Name: cr.Spec.SecretRef.Name}
	if err := r.SecretReader.Get(ctx, key, secret); err != nil {
		return nil, fmt.Errorf("secret %s: %w", key, err)
	}
	material, err := parseTLSSecret(secret.Data[corev1.TLSCertKey], secret.Data[corev1.TLSPrivateKeyKey])
	if err != nil {
		return nil, fmt.Errorf("secret %s: %w", key, err)
	}
	if !sameHosts(material.hosts, cr.Spec.Hosts) {
		return nil, fmt.Errorf("secret %s: certificate names %v do not equal spec.hosts %v", key, material.hosts, cr.Spec.Hosts)
	}
	if remaining := material.notAfter.Sub(r.now()); remaining < minUploadValidity {
		return nil, fmt.Errorf("secret %s: certificate expires %s, inside Cloudflare's 14-day upload minimum", key, material.notAfter.UTC().Format(time.RFC3339))
	}
	return material, nil
}

// findLive returns the custom certificate this CR manages, or nil when
// none exists yet.
func (r *CloudflareCustomCertificateReconciler) findLive(ctx context.Context, cr *cfv1alpha1.CloudflareCustomCertificate, material *tlsMaterial) (*cloudflare.CustomCertificate, error) {
	id := cr.Status.CertificateID
	if id == "" && cr.Spec.Adopt != nil {
		id = cr.Spec.Adopt.CertificateID
	}
	if id != "" {
		live, err := r.CF.GetCustomCertificate(ctx, cr.Spec.ZoneID, id)
		if err != nil && r.stillListed(ctx, cr.Spec.ZoneID, id) {
			return nil, err
		}
		if err == nil && live != nil {
			return live, nil
		}
		if cr.Status.CertificateID == "" {
			return nil, fmt.Errorf("adopted custom certificate %s not found", id)
		}
		// The certificate this CR uploaded is gone (deleted in the
		// dashboard, or dropped from its pack when its sibling was
		// replaced, after which Cloudflare answers 400 for its id): look
		// again by hosts, then upload a new one.
	}
	all, err := r.CF.ListCustomCertificates(ctx, cr.Spec.ZoneID)
	if err != nil {
		return nil, err
	}
	for i := range all {
		if sameHosts(all[i].Hosts, cr.Spec.Hosts) && signatureIsECDSA(all[i].Signature) == material.ecdsa {
			return &all[i], nil
		}
	}
	return nil, nil
}

// expirySlack is how far Cloudflare's reported expiry may differ from the
// Secret's before the certificate counts as renewed.
const expirySlack = time.Hour

func certificateDiffs(live *cloudflare.CustomCertificate, material *tlsMaterial, bundleMethod string) []string {
	want := material.notAfter.UTC().Format(time.RFC3339)
	if live == nil {
		return []string{fmt.Sprintf("create custom certificate for %v expiring %s", material.hosts, want)}
	}
	var diffs []string
	// Cloudflare reports one expiry for every certificate in a pack, so an
	// ECDSA and RSA pair issued seconds apart never match exactly. A
	// renewal moves the expiry by weeks; replacing one member drops the
	// other from the pack (staging and canary, 2026-12-12).
	if got, err := time.Parse(time.RFC3339, live.ExpiresOn); err != nil || got.Sub(material.notAfter).Abs() > expirySlack {
		diffs = append(diffs, fmt.Sprintf("expiresOn: %q -> %q", live.ExpiresOn, want))
	}
	if !sameHosts(live.Hosts, material.hosts) {
		diffs = append(diffs, fmt.Sprintf("hosts: %v -> %v", live.Hosts, material.hosts))
	}
	if live.BundleMethod != bundleMethod {
		diffs = append(diffs, fmt.Sprintf("bundleMethod: %q -> %q", live.BundleMethod, bundleMethod))
	}
	return diffs
}

// parseTLSSecret checks that tls.crt starts with a leaf whose public key
// matches tls.key, and returns the PEM to upload with the leaf's names
// and expiry.
func parseTLSSecret(certPEM, keyPEM []byte) (*tlsMaterial, error) {
	var chain []*x509.Certificate
	rest := certPEM
	for {
		var block *pem.Block
		block, rest = pem.Decode(rest)
		if block == nil {
			break
		}
		if block.Type != "CERTIFICATE" {
			continue
		}
		cert, err := x509.ParseCertificate(block.Bytes)
		if err != nil {
			return nil, fmt.Errorf("parse tls.crt: %w", err)
		}
		chain = append(chain, cert)
	}
	if len(chain) == 0 {
		return nil, errors.New("tls.crt holds no certificate")
	}
	leaf := chain[0]

	block, _ := pem.Decode(keyPEM)
	if block == nil {
		return nil, errors.New("tls.key holds no PEM block")
	}
	key, err := parsePrivateKey(block.Bytes)
	if err != nil {
		return nil, fmt.Errorf("parse tls.key: %w", err)
	}
	pub, ok := key.Public().(interface{ Equal(crypto.PublicKey) bool })
	if !ok || !pub.Equal(leaf.PublicKey) {
		return nil, errors.New("tls.key does not match the leaf certificate")
	}
	_, isECDSA := leaf.PublicKey.(*ecdsa.PublicKey)
	return &tlsMaterial{
		chainPEM: strings.TrimSpace(string(certPEM)),
		keyPEM:   strings.TrimSpace(string(pem.EncodeToMemory(block))),
		hosts:    leaf.DNSNames,
		notAfter: leaf.NotAfter,
		ecdsa:    isECDSA,
	}, nil
}

func parsePrivateKey(der []byte) (crypto.Signer, error) {
	if key, err := x509.ParsePKCS8PrivateKey(der); err == nil {
		switch k := key.(type) {
		case *rsa.PrivateKey:
			return k, nil
		case *ecdsa.PrivateKey:
			return k, nil
		case ed25519.PrivateKey:
			return nil, errors.New("Cloudflare does not accept Ed25519 keys")
		}
	}
	if key, err := x509.ParseECPrivateKey(der); err == nil {
		return key, nil
	}
	if key, err := x509.ParsePKCS1PrivateKey(der); err == nil {
		return key, nil
	}
	return nil, errors.New("unsupported private key encoding")
}

func signatureIsECDSA(signature string) bool {
	return strings.Contains(strings.ToUpper(signature), "ECDSA")
}

func sameHosts(a, b []string) bool {
	x := slices.Clone(a)
	y := slices.Clone(b)
	slices.Sort(x)
	slices.Sort(y)
	return slices.Equal(slices.Compact(x), slices.Compact(y))
}

func (r *CloudflareCustomCertificateReconciler) writeStatus(
	ctx context.Context,
	cr *cfv1alpha1.CloudflareCustomCertificate,
	live *cloudflare.CustomCertificate,
	message, proposed, reason string,
	readyStatus metav1.ConditionStatus,
	observedGeneration int64,
) error {
	patch := client.MergeFrom(cr.DeepCopy())
	if live != nil && readyStatus == metav1.ConditionTrue {
		cr.Status.CertificateID = live.ID
		cr.Status.Signature = live.Signature
		cr.Status.ExpiresOn = live.ExpiresOn
		if cr.Status.ManagedZoneID == "" {
			cr.Status.ManagedZoneID = cr.Spec.ZoneID
		}
	}
	cr.Status.Message = message
	cr.Status.ProposedChanges = proposed
	cr.Status.Mode = cr.Spec.EffectiveMode()
	cr.Status.ObservedGeneration = observedGeneration
	now := metav1Now()
	setCondition(&cr.Status.Conditions, metav1.Condition{
		Type:               cfv1alpha1.ConditionTypeReady,
		Status:             readyStatus,
		Reason:             reason,
		Message:            message,
		LastTransitionTime: now,
		ObservedGeneration: observedGeneration,
	})
	cr.Status.LastReconciledAt = &now
	return r.Status().Patch(ctx, cr, patch)
}

func (r *CloudflareCustomCertificateReconciler) SetupWithManager(mgr ctrl.Manager) error {
	return ctrl.NewControllerManagedBy(mgr).
		For(&cfv1alpha1.CloudflareCustomCertificate{}, builder.WithPredicates(predicate.Or(predicate.GenerationChangedPredicate{}, annotationOrDeletionChanged()))).
		Complete(r)
}
