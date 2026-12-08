package v1alpha1

import (
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
)

// CloudflareCustomCertificateSpec uploads a kubernetes.io/tls Secret
// (typically written by cert-manager) to a zone as a Cloudflare custom
// certificate, and re-uploads it whenever the Secret holds a different
// certificate. Cloudflare serves a custom certificate ahead of the
// Universal and Advanced certificates for the same hostnames, so
// deleting the CR (with retainOnDelete false) hands those hostnames back
// to the Cloudflare-managed certificates.
//
// +kubebuilder:validation:XValidation:rule="self.zoneId == oldSelf.zoneId",message="zoneId is immutable"
type CloudflareCustomCertificateSpec struct {
	// +kubebuilder:validation:XValidation:rule="self == oldSelf",message="zoneId is immutable"
	ZoneID string `json:"zoneId"`

	// SecretRef names the Secret holding tls.crt (leaf first, then the
	// chain to send) and tls.key.
	SecretRef SecretReference `json:"secretRef"`

	// Hosts must equal the leaf's DNS names exactly. The operator refuses
	// to upload a certificate whose names differ, so a wrong Secret can't
	// take over other hostnames.
	// +kubebuilder:validation:MinItems=1
	Hosts []string `json:"hosts"`

	// BundleMethod is Cloudflare's chain handling. `force` serves the
	// chain from tls.crt as is.
	// +kubebuilder:validation:Enum=ubiquitous;optimal;force
	// +kubebuilder:default=force
	BundleMethod string `json:"bundleMethod,omitempty"`

	// +kubebuilder:default=read_only
	Mode ReconcileMode `json:"mode,omitempty"`

	// +kubebuilder:default=false
	Paused bool `json:"paused,omitempty"`

	// Adopt binds the CR to an existing custom certificate. Without it the
	// operator adopts the one whose hosts and key type match, or creates
	// one.
	// +kubebuilder:validation:XValidation:rule="!has(oldSelf) || self == oldSelf",message="adopt is immutable once set"
	Adopt *AdoptCertificate `json:"adopt,omitempty"`

	// RetainOnDelete keeps the Cloudflare certificate when the CR is
	// deleted. It defaults to false: deleting the CR is the revert.
	// +kubebuilder:default=false
	RetainOnDelete bool `json:"retainOnDelete,omitempty"`
}

type SecretReference struct {
	Namespace string `json:"namespace"`
	Name      string `json:"name"`
}

type AdoptCertificate struct {
	CertificateID string `json:"certificateId"`
}

func (s *CloudflareCustomCertificateSpec) EffectiveMode() ReconcileMode {
	if s.Mode == ReconcileModeActive {
		return ReconcileModeActive
	}
	return ReconcileModeReadOnly
}

func (s *CloudflareCustomCertificateSpec) EffectiveBundleMethod() string {
	if s.BundleMethod == "" {
		return "force"
	}
	return s.BundleMethod
}

type CloudflareCustomCertificateStatus struct {
	CertificateID      string             `json:"certificateId,omitempty"`
	ManagedZoneID      string             `json:"managedZoneId,omitempty"`
	Signature          string             `json:"signature,omitempty"`
	ExpiresOn          string             `json:"expiresOn,omitempty"`
	Mode               ReconcileMode      `json:"mode,omitempty"`
	Message            string             `json:"message,omitempty"`
	ProposedChanges    string             `json:"proposedChanges,omitempty"`
	ObservedGeneration int64              `json:"observedGeneration,omitempty"`
	LastReconciledAt   *metav1.Time       `json:"lastReconciledAt,omitempty"`
	Conditions         []metav1.Condition `json:"conditions,omitempty"`
}

// +kubebuilder:object:root=true
// +kubebuilder:subresource:status
// +kubebuilder:resource:scope=Cluster,shortName=cfcert
type CloudflareCustomCertificate struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   CloudflareCustomCertificateSpec   `json:"spec,omitempty"`
	Status CloudflareCustomCertificateStatus `json:"status,omitempty"`
}

// +kubebuilder:object:root=true
type CloudflareCustomCertificateList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []CloudflareCustomCertificate `json:"items"`
}

func init() {
	SchemeBuilder.Register(&CloudflareCustomCertificate{}, &CloudflareCustomCertificateList{})
}

func (in *CloudflareCustomCertificateSpec) DeepCopyInto(out *CloudflareCustomCertificateSpec) {
	*out = *in
	if in.Hosts != nil {
		out.Hosts = append([]string(nil), in.Hosts...)
	}
	if in.Adopt != nil {
		v := *in.Adopt
		out.Adopt = &v
	}
}

func (in *CloudflareCustomCertificateStatus) DeepCopyInto(out *CloudflareCustomCertificateStatus) {
	*out = *in
	if in.LastReconciledAt != nil {
		out.LastReconciledAt = in.LastReconciledAt.DeepCopy()
	}
	if in.Conditions != nil {
		out.Conditions = make([]metav1.Condition, len(in.Conditions))
		for i := range in.Conditions {
			in.Conditions[i].DeepCopyInto(&out.Conditions[i])
		}
	}
}

func (in *CloudflareCustomCertificate) DeepCopyInto(out *CloudflareCustomCertificate) {
	*out = *in
	out.TypeMeta = in.TypeMeta
	in.ObjectMeta.DeepCopyInto(&out.ObjectMeta)
	in.Spec.DeepCopyInto(&out.Spec)
	in.Status.DeepCopyInto(&out.Status)
}

func (in *CloudflareCustomCertificate) DeepCopy() *CloudflareCustomCertificate {
	if in == nil {
		return nil
	}
	out := new(CloudflareCustomCertificate)
	in.DeepCopyInto(out)
	return out
}

func (in *CloudflareCustomCertificate) DeepCopyObject() runtime.Object {
	if c := in.DeepCopy(); c != nil {
		return c
	}
	return nil
}

func (in *CloudflareCustomCertificateList) DeepCopyInto(out *CloudflareCustomCertificateList) {
	*out = *in
	out.TypeMeta = in.TypeMeta
	in.ListMeta.DeepCopyInto(&out.ListMeta)
	if in.Items != nil {
		out.Items = make([]CloudflareCustomCertificate, len(in.Items))
		for i := range in.Items {
			in.Items[i].DeepCopyInto(&out.Items[i])
		}
	}
}

func (in *CloudflareCustomCertificateList) DeepCopy() *CloudflareCustomCertificateList {
	if in == nil {
		return nil
	}
	out := new(CloudflareCustomCertificateList)
	in.DeepCopyInto(out)
	return out
}

func (in *CloudflareCustomCertificateList) DeepCopyObject() runtime.Object {
	if c := in.DeepCopy(); c != nil {
		return c
	}
	return nil
}
