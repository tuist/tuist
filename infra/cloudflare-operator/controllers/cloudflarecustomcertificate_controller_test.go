package controllers

import (
	"context"
	"crypto"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"fmt"
	"math/big"
	"strings"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"

	cfv1alpha1 "github.com/tuist/tuist/infra/cloudflare-operator/api/v1alpha1"
	"github.com/tuist/tuist/infra/cloudflare-operator/internal/cloudflare"
)

var certTestNow = time.Date(2026, 12, 4, 12, 0, 0, 0, time.UTC)

// fakeCustomCerts is a scripted zone holding custom certificates.
type fakeCustomCerts struct {
	certs     map[string]*cloudflare.CustomCertificate
	nextID    int
	creates   []cloudflare.CustomCertificateUpload
	replaces  map[string]int
	deletes   []string
	deleteErr error
	// missingErr is what GET returns for an id the zone doesn't hold;
	// nil means a 404 (nil, nil).
	missingErr error
}

func newFakeCustomCerts(existing ...cloudflare.CustomCertificate) *fakeCustomCerts {
	f := &fakeCustomCerts{certs: map[string]*cloudflare.CustomCertificate{}, replaces: map[string]int{}}
	for i := range existing {
		c := existing[i]
		f.certs[c.ID] = &c
	}
	return f
}

func (f *fakeCustomCerts) ListCustomCertificates(_ context.Context, _ string) ([]cloudflare.CustomCertificate, error) {
	var out []cloudflare.CustomCertificate
	for _, c := range f.certs {
		out = append(out, *c)
	}
	return out, nil
}

func (f *fakeCustomCerts) GetCustomCertificate(_ context.Context, _, id string) (*cloudflare.CustomCertificate, error) {
	c, ok := f.certs[id]
	if !ok {
		return nil, f.missingErr
	}
	cp := *c
	return &cp, nil
}

// store mimics Cloudflare reading the uploaded leaf back.
func (f *fakeCustomCerts) store(id string, body cloudflare.CustomCertificateUpload) *cloudflare.CustomCertificate {
	block, _ := pem.Decode([]byte(body.Certificate))
	leaf, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		panic(err)
	}
	// Let's Encrypt signs ECDSA leaves with an ECDSA intermediate and RSA
	// leaves with an RSA one, so Cloudflare's signature follows the key.
	sig := "SHA256WithRSA"
	if _, ok := leaf.PublicKey.(*ecdsa.PublicKey); ok {
		sig = "ECDSAWithSHA384"
	}
	c := &cloudflare.CustomCertificate{ID: id, Hosts: leaf.DNSNames, Signature: sig, BundleMethod: body.BundleMethod, ExpiresOn: leaf.NotAfter.UTC().Format(time.RFC3339)}
	f.certs[id] = c
	cp := *c
	return &cp
}

func (f *fakeCustomCerts) CreateCustomCertificate(_ context.Context, _ string, body cloudflare.CustomCertificateUpload) (*cloudflare.CustomCertificate, error) {
	f.creates = append(f.creates, body)
	f.nextID++
	return f.store(fmt.Sprintf("new-%d", f.nextID), body), nil
}

func (f *fakeCustomCerts) ReplaceCustomCertificate(_ context.Context, _, id string, body cloudflare.CustomCertificateUpload) (*cloudflare.CustomCertificate, error) {
	f.replaces[id]++
	return f.store(id, body), nil
}

func (f *fakeCustomCerts) DeleteCustomCertificate(_ context.Context, _, id string) error {
	if f.deleteErr != nil {
		return f.deleteErr
	}
	f.deletes = append(f.deletes, id)
	delete(f.certs, id)
	return nil
}

// issue returns a tls.crt (leaf then issuer) and tls.key for hosts,
// signed by a throwaway P-384 CA. useRSA gives the leaf an RSA key.
func issue(t *testing.T, hosts []string, notAfter time.Time, useRSA bool) (certPEM, keyPEM []byte) {
	t.Helper()
	caKey, _ := ecdsa.GenerateKey(elliptic.P384(), rand.Reader)
	caTmpl := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "test CA"}, NotBefore: certTestNow.Add(-time.Hour), NotAfter: certTestNow.AddDate(1, 0, 0), IsCA: true, BasicConstraintsValid: true, KeyUsage: x509.KeyUsageCertSign}
	caDER, err := x509.CreateCertificate(rand.Reader, caTmpl, caTmpl, caKey.Public(), caKey)
	if err != nil {
		t.Fatal(err)
	}
	ca, _ := x509.ParseCertificate(caDER)

	var leafKey crypto.Signer
	var keyBlock *pem.Block
	if useRSA {
		k, _ := rsa.GenerateKey(rand.Reader, 2048)
		leafKey = k
		keyBlock = &pem.Block{Type: "RSA PRIVATE KEY", Bytes: x509.MarshalPKCS1PrivateKey(k)}
	} else {
		k, _ := ecdsa.GenerateKey(elliptic.P384(), rand.Reader)
		der, _ := x509.MarshalECPrivateKey(k)
		leafKey = k
		keyBlock = &pem.Block{Type: "EC PRIVATE KEY", Bytes: der}
	}
	leafTmpl := &x509.Certificate{SerialNumber: big.NewInt(time.Now().UnixNano()), DNSNames: hosts, NotBefore: certTestNow.Add(-time.Hour), NotAfter: notAfter, SignatureAlgorithm: x509.ECDSAWithSHA384}
	leafDER, err := x509.CreateCertificate(rand.Reader, leafTmpl, ca, leafKey.Public(), caKey)
	if err != nil {
		t.Fatal(err)
	}
	certPEM = append(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: leafDER}), pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: caDER})...)
	return certPEM, pem.EncodeToMemory(keyBlock)
}

type certHarness struct {
	t      *testing.T
	client client.Client
	cf     *fakeCustomCerts
	r      *CloudflareCustomCertificateReconciler
}

func newCertHarness(t *testing.T, cr *cfv1alpha1.CloudflareCustomCertificate, certPEM, keyPEM []byte, cf *fakeCustomCerts) *certHarness {
	t.Helper()
	scheme := newTestScheme(t)
	if err := corev1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	secret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Namespace: "cloudflare-operator", Name: "edge-tls"},
		Type:       corev1.SecretTypeTLS,
		Data:       map[string][]byte{corev1.TLSCertKey: certPEM, corev1.TLSPrivateKeyKey: keyPEM},
	}
	cr.Finalizers = []string{finalizer}
	k := fake.NewClientBuilder().WithScheme(scheme).WithObjects(cr, secret).WithStatusSubresource(cr).Build()
	return &certHarness{t: t, client: k, cf: cf, r: &CloudflareCustomCertificateReconciler{
		Client: k, SecretReader: k, Scheme: scheme, CF: cf, Now: func() time.Time { return certTestNow },
	}}
}

func (h *certHarness) reconcile() *cfv1alpha1.CloudflareCustomCertificate {
	h.t.Helper()
	if _, err := h.r.Reconcile(context.Background(), ctrl.Request{NamespacedName: types.NamespacedName{Name: "edge"}}); err != nil {
		h.t.Fatalf("reconcile: %v", err)
	}
	got := &cfv1alpha1.CloudflareCustomCertificate{}
	if err := h.client.Get(context.Background(), types.NamespacedName{Name: "edge"}, got); err != nil {
		h.t.Fatalf("get: %v", err)
	}
	return got
}

func (h *certHarness) setSecret(certPEM, keyPEM []byte) {
	h.t.Helper()
	secret := &corev1.Secret{}
	if err := h.client.Get(context.Background(), types.NamespacedName{Namespace: "cloudflare-operator", Name: "edge-tls"}, secret); err != nil {
		h.t.Fatal(err)
	}
	secret.Data = map[string][]byte{corev1.TLSCertKey: certPEM, corev1.TLSPrivateKeyKey: keyPEM}
	if err := h.client.Update(context.Background(), secret); err != nil {
		h.t.Fatal(err)
	}
}

var stagingHosts = []string{"staging.tuist.dev"}

func edgeCR(mode cfv1alpha1.ReconcileMode) *cfv1alpha1.CloudflareCustomCertificate {
	return &cfv1alpha1.CloudflareCustomCertificate{
		ObjectMeta: metaWithUID("edge", "uid-edge"),
		Spec: cfv1alpha1.CloudflareCustomCertificateSpec{
			ZoneID:    "zone-abc",
			SecretRef: cfv1alpha1.SecretReference{Namespace: "cloudflare-operator", Name: "edge-tls"},
			Hosts:     stagingHosts,
			Mode:      mode,
		},
	}
}

func TestCustomCertificate_ReadOnly_ProposesWithoutUploading(t *testing.T) {
	certPEM, keyPEM := issue(t, stagingHosts, certTestNow.AddDate(0, 0, 90), false)
	h := newCertHarness(t, edgeCR(cfv1alpha1.ReconcileModeReadOnly), certPEM, keyPEM, newFakeCustomCerts())

	got := h.reconcile()
	if len(h.cf.creates) != 0 || len(h.cf.replaces) != 0 {
		t.Fatalf("read_only uploaded: creates=%d replaces=%v", len(h.cf.creates), h.cf.replaces)
	}
	if !strings.Contains(got.Status.ProposedChanges, "create custom certificate") {
		t.Errorf("proposedChanges = %q", got.Status.ProposedChanges)
	}
}

func TestCustomCertificate_Active_CreatesOnceThenReplacesOnRenewal(t *testing.T) {
	certPEM, keyPEM := issue(t, stagingHosts, certTestNow.AddDate(0, 0, 90), false)
	h := newCertHarness(t, edgeCR(cfv1alpha1.ReconcileModeActive), certPEM, keyPEM, newFakeCustomCerts())

	got := h.reconcile()
	if len(h.cf.creates) != 1 {
		t.Fatalf("creates = %d, want 1", len(h.cf.creates))
	}
	body := h.cf.creates[0]
	if body.BundleMethod != "force" || body.Type != "sni_custom" || !strings.Contains(body.PrivateKey, "EC PRIVATE KEY") {
		t.Errorf("upload = bundle %q type %q", body.BundleMethod, body.Type)
	}
	if strings.Count(body.Certificate, "BEGIN CERTIFICATE") != 2 {
		t.Errorf("upload must carry the whole chain from tls.crt")
	}
	id := got.Status.CertificateID
	if id == "" {
		t.Fatal("status.certificateId not recorded")
	}

	// Unchanged Secret: no further upload.
	h.reconcile()
	if len(h.cf.creates) != 1 || h.cf.replaces[id] != 0 {
		t.Fatalf("in-sync reconcile uploaded: creates=%d replaces=%v", len(h.cf.creates), h.cf.replaces)
	}

	// cert-manager renewed: same hosts, later expiry, new key.
	renewedCert, renewedKey := issue(t, stagingHosts, certTestNow.AddDate(0, 0, 150), false)
	h.setSecret(renewedCert, renewedKey)
	got = h.reconcile()
	if h.cf.replaces[id] != 1 || len(h.cf.creates) != 1 {
		t.Fatalf("renewal must replace %s in place: creates=%d replaces=%v", id, len(h.cf.creates), h.cf.replaces)
	}
	if got.Status.ExpiresOn != certTestNow.AddDate(0, 0, 150).Format(time.RFC3339) {
		t.Errorf("status.expiresOn = %q", got.Status.ExpiresOn)
	}
}

func TestCustomCertificate_AdoptsOnlyTheSameKeyType(t *testing.T) {
	rsaSibling := cloudflare.CustomCertificate{ID: "rsa-1", Hosts: stagingHosts, Signature: "SHA256WithRSA", BundleMethod: "force", ExpiresOn: "2027-01-01T00:00:00Z"}
	ecdsaOld := cloudflare.CustomCertificate{ID: "ec-1", Hosts: stagingHosts, Signature: "ECDSAWithSHA384", BundleMethod: "force", ExpiresOn: "2027-01-01T00:00:00Z"}

	certPEM, keyPEM := issue(t, stagingHosts, certTestNow.AddDate(0, 0, 90), false)
	h := newCertHarness(t, edgeCR(cfv1alpha1.ReconcileModeActive), certPEM, keyPEM, newFakeCustomCerts(rsaSibling, ecdsaOld))
	got := h.reconcile()
	if got.Status.CertificateID != "ec-1" || h.cf.replaces["ec-1"] != 1 || h.cf.replaces["rsa-1"] != 0 || len(h.cf.creates) != 0 {
		t.Fatalf("ECDSA Secret must replace the ECDSA pack member only: id=%q replaces=%v creates=%d", got.Status.CertificateID, h.cf.replaces, len(h.cf.creates))
	}

	// With only the RSA member present, an ECDSA Secret adds a new one.
	h2 := newCertHarness(t, edgeCR(cfv1alpha1.ReconcileModeActive), certPEM, keyPEM, newFakeCustomCerts(rsaSibling))
	h2.reconcile()
	if len(h2.cf.creates) != 1 || h2.cf.replaces["rsa-1"] != 0 {
		t.Fatalf("ECDSA Secret must not overwrite the RSA certificate: creates=%d replaces=%v", len(h2.cf.creates), h2.cf.replaces)
	}
}

func TestCustomCertificate_RefusesUnsafeSecrets(t *testing.T) {
	good, goodKey := issue(t, stagingHosts, certTestNow.AddDate(0, 0, 90), false)
	_, otherKey := issue(t, stagingHosts, certTestNow.AddDate(0, 0, 90), false)
	wildcard, wildcardKey := issue(t, []string{"staging.tuist.dev", "*.tuist.dev"}, certTestNow.AddDate(0, 0, 90), false)
	expiring, expiringKey := issue(t, stagingHosts, certTestNow.AddDate(0, 0, 13), false)

	cases := map[string]struct {
		cert, key []byte
		want      string
	}{
		"key does not match leaf":     {good, otherKey, "does not match"},
		"names wider than spec.hosts": {wildcard, wildcardKey, "do not equal spec.hosts"},
		"inside 14-day minimum":       {expiring, expiringKey, "14-day"},
		"no certificate":              {[]byte("garbage"), goodKey, "no certificate"},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			h := newCertHarness(t, edgeCR(cfv1alpha1.ReconcileModeActive), tc.cert, tc.key, newFakeCustomCerts())
			got := h.reconcile()
			if len(h.cf.creates) != 0 {
				t.Fatalf("uploaded an unsafe Secret")
			}
			if !strings.Contains(got.Status.Message, tc.want) {
				t.Errorf("status.message = %q, want it to mention %q", got.Status.Message, tc.want)
			}
		})
	}
}

func TestCustomCertificate_DeleteRemovesOnlyWhenActive(t *testing.T) {
	for _, mode := range []cfv1alpha1.ReconcileMode{cfv1alpha1.ReconcileModeActive, cfv1alpha1.ReconcileModeReadOnly} {
		t.Run(string(mode), func(t *testing.T) {
			certPEM, keyPEM := issue(t, stagingHosts, certTestNow.AddDate(0, 0, 90), false)
			cr := edgeCR(cfv1alpha1.ReconcileModeActive)
			h := newCertHarness(t, cr, certPEM, keyPEM, newFakeCustomCerts())
			id := h.reconcile().Status.CertificateID

			current := &cfv1alpha1.CloudflareCustomCertificate{}
			_ = h.client.Get(context.Background(), types.NamespacedName{Name: "edge"}, current)
			current.Spec.Mode = mode
			_ = h.client.Update(context.Background(), current)
			if err := h.client.Delete(context.Background(), current); err != nil {
				t.Fatal(err)
			}
			if _, err := h.r.Reconcile(context.Background(), ctrl.Request{NamespacedName: types.NamespacedName{Name: "edge"}}); err != nil {
				t.Fatal(err)
			}
			deleted := len(h.cf.deletes) == 1 && h.cf.deletes[0] == id
			if deleted != (mode == cfv1alpha1.ReconcileModeActive) {
				t.Errorf("mode %s: deletes = %v", mode, h.cf.deletes)
			}
		})
	}
}

func TestCustomCertificate_DeleteRetriesWhileCloudflareRefuses(t *testing.T) {
	certPEM, keyPEM := issue(t, stagingHosts, certTestNow.AddDate(0, 0, 90), true)
	h := newCertHarness(t, edgeCR(cfv1alpha1.ReconcileModeActive), certPEM, keyPEM, newFakeCustomCerts())
	h.reconcile()
	h.cf.deleteErr = fmt.Errorf("cloudflare api 400: primary certificate cannot be deleted")

	current := &cfv1alpha1.CloudflareCustomCertificate{}
	_ = h.client.Get(context.Background(), types.NamespacedName{Name: "edge"}, current)
	_ = h.client.Delete(context.Background(), current)
	res, err := h.r.Reconcile(context.Background(), ctrl.Request{NamespacedName: types.NamespacedName{Name: "edge"}})
	if err != nil || res.RequeueAfter == 0 {
		t.Fatalf("refused delete must requeue: res=%v err=%v", res, err)
	}
	still := &cfv1alpha1.CloudflareCustomCertificate{}
	if err := h.client.Get(context.Background(), types.NamespacedName{Name: "edge"}, still); err != nil {
		t.Fatalf("finalizer dropped although Cloudflare kept the certificate: %v", err)
	}
}

func TestCustomCertificate_DeleteFinishesWhenThePackWentFirst(t *testing.T) {
	certPEM, keyPEM := issue(t, stagingHosts, certTestNow.AddDate(0, 0, 90), true)
	h := newCertHarness(t, edgeCR(cfv1alpha1.ReconcileModeActive), certPEM, keyPEM, newFakeCustomCerts())
	id := h.reconcile().Status.CertificateID
	// The primary's delete removed the whole pack; Cloudflare answers 400
	// for this member's id from then on.
	delete(h.cf.certs, id)
	h.cf.deleteErr = fmt.Errorf("cloudflare api 400: Invalid certificate")

	current := &cfv1alpha1.CloudflareCustomCertificate{}
	_ = h.client.Get(context.Background(), types.NamespacedName{Name: "edge"}, current)
	_ = h.client.Delete(context.Background(), current)
	if _, err := h.r.Reconcile(context.Background(), ctrl.Request{NamespacedName: types.NamespacedName{Name: "edge"}}); err != nil {
		t.Fatal(err)
	}
	gone := &cfv1alpha1.CloudflareCustomCertificate{}
	if err := h.client.Get(context.Background(), types.NamespacedName{Name: "edge"}, gone); err == nil {
		t.Fatalf("CR still held by its finalizer although Cloudflare no longer lists %s", id)
	}
}

func TestCustomCertificate_PackExpiryDriftDoesNotReplace(t *testing.T) {
	certPEM, keyPEM := issue(t, stagingHosts, certTestNow.AddDate(0, 0, 90), true)
	h := newCertHarness(t, edgeCR(cfv1alpha1.ReconcileModeActive), certPEM, keyPEM, newFakeCustomCerts())
	id := h.reconcile().Status.CertificateID
	// Cloudflare reports the pack's expiry: its ECDSA sibling was issued
	// four seconds later.
	h.cf.certs[id].ExpiresOn = certTestNow.AddDate(0, 0, 90).Add(4 * time.Second).UTC().Format(time.RFC3339)
	h.reconcile()
	if h.cf.replaces[id] != 0 || len(h.cf.creates) != 1 {
		t.Fatalf("a pack expiry seconds off must not re-upload: creates=%d replaces=%v", len(h.cf.creates), h.cf.replaces)
	}
}

func TestCustomCertificate_ReuploadsWhenItsIDLeftThePack(t *testing.T) {
	certPEM, keyPEM := issue(t, stagingHosts, certTestNow.AddDate(0, 0, 90), false)
	h := newCertHarness(t, edgeCR(cfv1alpha1.ReconcileModeActive), certPEM, keyPEM, newFakeCustomCerts())
	old := h.reconcile().Status.CertificateID
	// Replacing the RSA sibling dropped this certificate from the pack;
	// Cloudflare answers 400 for its id and no longer lists it.
	delete(h.cf.certs, old)
	h.cf.missingErr = fmt.Errorf("cloudflare api 400: Invalid certificate")
	got := h.reconcile()
	if len(h.cf.creates) != 2 || got.Status.CertificateID == old || got.Status.CertificateID == "" {
		t.Fatalf("must upload a new certificate: creates=%d id=%q (old %q)", len(h.cf.creates), got.Status.CertificateID, old)
	}
}
