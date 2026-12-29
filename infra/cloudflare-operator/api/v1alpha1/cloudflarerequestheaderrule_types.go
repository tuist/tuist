package v1alpha1

import (
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
)

// CloudflareRequestHeaderRuleSpec describes one rule in a zone's
// http_request_late_transform entry-point ruleset, a Transform Rule
// that modifies the request headers Cloudflare sends to the origin
// (action `rewrite`). See
// https://developers.cloudflare.com/rules/transform/request-header-modification/.
//
// +kubebuilder:validation:XValidation:rule="self.zoneId == oldSelf.zoneId",message="zoneId is immutable"
// +kubebuilder:validation:XValidation:rule="has(self.adopt) || self.createNewRule == true",message="either adopt.ruleId or createNewRule=true must be set"
type CloudflareRequestHeaderRuleSpec struct {
	// +kubebuilder:validation:XValidation:rule="self == oldSelf",message="zoneId is immutable"
	ZoneID string `json:"zoneId"`

	Description string `json:"description"`
	Expression  string `json:"expression"`

	// Headers lists the request headers the rule sets or removes.
	// +kubebuilder:validation:MinItems=1
	Headers []RequestHeaderModification `json:"headers"`

	// +kubebuilder:default=read_only
	Mode ReconcileMode `json:"mode,omitempty"`

	// +kubebuilder:default=false
	Paused bool `json:"paused,omitempty"`

	// +kubebuilder:default=true
	Enabled *bool `json:"enabled,omitempty"`

	// +kubebuilder:validation:XValidation:rule="!has(oldSelf) || self == oldSelf",message="adopt is immutable once set"
	Adopt *AdoptRule `json:"adopt,omitempty"`

	// +kubebuilder:default=false
	CreateNewRule bool `json:"createNewRule,omitempty"`

	// +kubebuilder:default=true
	RetainOnDelete bool `json:"retainOnDelete,omitempty"`
}

// RequestHeaderModification sets a header to a static Value or to the
// result of an Expression (Cloudflare's "set dynamic"), or removes it.
// `set` overwrites whatever the client sent under that name.
// +kubebuilder:validation:XValidation:rule="self.operation == 'remove' ? !has(self.value) && !has(self.expression) : has(self.value) != has(self.expression)",message="set needs exactly one of value or expression; remove takes neither"
type RequestHeaderModification struct {
	Name string `json:"name"`

	// +kubebuilder:validation:Enum=set;remove
	Operation string `json:"operation"`

	Value      string `json:"value,omitempty"`
	Expression string `json:"expression,omitempty"`
}

func (s *CloudflareRequestHeaderRuleSpec) IsEnabled() bool {
	return s.Enabled == nil || *s.Enabled
}

func (s *CloudflareRequestHeaderRuleSpec) EffectiveMode() ReconcileMode {
	if s.Mode == "" {
		return ReconcileModeReadOnly
	}
	return s.Mode
}

type CloudflareRequestHeaderRuleStatus = CloudflareCustomRuleStatus

// +kubebuilder:object:root=true
// +kubebuilder:subresource:status
// +kubebuilder:resource:scope=Cluster,shortName=cfreqhdr
// +kubebuilder:printcolumn:name="Zone",type="string",JSONPath=".spec.zoneId"
// +kubebuilder:printcolumn:name="Mode",type="string",JSONPath=".spec.mode"
// +kubebuilder:printcolumn:name="Message",type="string",JSONPath=".status.message"
// +kubebuilder:printcolumn:name="Age",type="date",JSONPath=".metadata.creationTimestamp"
type CloudflareRequestHeaderRule struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   CloudflareRequestHeaderRuleSpec   `json:"spec,omitempty"`
	Status CloudflareRequestHeaderRuleStatus `json:"status,omitempty"`
}

// +kubebuilder:object:root=true
type CloudflareRequestHeaderRuleList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []CloudflareRequestHeaderRule `json:"items"`
}

func init() {
	SchemeBuilder.Register(&CloudflareRequestHeaderRule{}, &CloudflareRequestHeaderRuleList{})
}

func (in *CloudflareRequestHeaderRuleSpec) DeepCopyInto(out *CloudflareRequestHeaderRuleSpec) {
	*out = *in
	if in.Enabled != nil {
		v := *in.Enabled
		out.Enabled = &v
	}
	if in.Adopt != nil {
		v := *in.Adopt
		out.Adopt = &v
	}
	if in.Headers != nil {
		out.Headers = make([]RequestHeaderModification, len(in.Headers))
		copy(out.Headers, in.Headers)
	}
}

func (in *CloudflareRequestHeaderRule) DeepCopyInto(out *CloudflareRequestHeaderRule) {
	*out = *in
	out.TypeMeta = in.TypeMeta
	in.ObjectMeta.DeepCopyInto(&out.ObjectMeta)
	in.Spec.DeepCopyInto(&out.Spec)
	in.Status.DeepCopyInto(&out.Status)
}

func (in *CloudflareRequestHeaderRule) DeepCopy() *CloudflareRequestHeaderRule {
	if in == nil {
		return nil
	}
	out := new(CloudflareRequestHeaderRule)
	in.DeepCopyInto(out)
	return out
}

func (in *CloudflareRequestHeaderRule) DeepCopyObject() runtime.Object {
	if c := in.DeepCopy(); c != nil {
		return c
	}
	return nil
}

func (in *CloudflareRequestHeaderRuleList) DeepCopyInto(out *CloudflareRequestHeaderRuleList) {
	*out = *in
	out.TypeMeta = in.TypeMeta
	in.ListMeta.DeepCopyInto(&out.ListMeta)
	if in.Items != nil {
		out.Items = make([]CloudflareRequestHeaderRule, len(in.Items))
		for i := range in.Items {
			in.Items[i].DeepCopyInto(&out.Items[i])
		}
	}
}

func (in *CloudflareRequestHeaderRuleList) DeepCopy() *CloudflareRequestHeaderRuleList {
	if in == nil {
		return nil
	}
	out := new(CloudflareRequestHeaderRuleList)
	in.DeepCopyInto(out)
	return out
}

func (in *CloudflareRequestHeaderRuleList) DeepCopyObject() runtime.Object {
	if c := in.DeepCopy(); c != nil {
		return c
	}
	return nil
}
