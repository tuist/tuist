package controllers

import (
	"context"
	"encoding/json"
	"testing"

	"k8s.io/apimachinery/pkg/types"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"

	cfv1alpha1 "github.com/tuist/tuist/infra/cloudflare-operator/api/v1alpha1"
	"github.com/tuist/tuist/infra/cloudflare-operator/internal/cloudflare"
)

func sampleRequestHeaderRule(uid string) *cfv1alpha1.CloudflareRequestHeaderRule {
	return &cfv1alpha1.CloudflareRequestHeaderRule{
		ObjectMeta: metaWithUID("bot-classification", uid),
		Spec: cfv1alpha1.CloudflareRequestHeaderRuleSpec{
			ZoneID:      "zone-tuist",
			Description: "Pass Cloudflare's bot classification to the origin",
			Expression:  `(http.host eq "tuist.dev")`,
			Headers: []cfv1alpha1.RequestHeaderModification{
				{Name: "X-Tuist-Bot-Category", Operation: "set", Expression: "cf.verified_bot_category"},
				{Name: "X-Tuist-Known-Bot", Operation: "set", Expression: "to_string(cf.client.bot)"},
				{Name: "X-Legacy", Operation: "remove"},
			},
			Mode:          cfv1alpha1.ReconcileModeActive,
			CreateNewRule: true,
		},
	}
}

func reconcileRequestHeaderRule(t *testing.T, cr *cfv1alpha1.CloudflareRequestHeaderRule, cf RulesetAPI) {
	t.Helper()
	cr.Finalizers = []string{finalizer}
	scheme := newTestScheme(t)
	kClient := fake.NewClientBuilder().WithScheme(scheme).WithObjects(cr).WithStatusSubresource(cr).Build()
	r := &CloudflareRequestHeaderRuleReconciler{Client: kClient, Scheme: scheme, CF: cf}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: types.NamespacedName{Name: cr.Name}}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}
}

func TestRequestHeaderRuleCreatesRewriteRuleInLateTransformPhase(t *testing.T) {
	cr := sampleRequestHeaderRule("uid-create")
	cf := &phaseRecordingCF{fakeCF: fakeCF{createRS: &cloudflare.Ruleset{ID: "transform-ruleset"}}}

	reconcileRequestHeaderRule(t, cr, cf)

	for _, phase := range cf.phases {
		if phase != cloudflare.RequestLateTransformPhase {
			t.Fatalf("touched phase %q, want only %q", phase, cloudflare.RequestLateTransformPhase)
		}
	}
	if cf.createCalls != 1 || cf.addCalls != 1 {
		t.Fatalf("create=%d add=%d, want a new ruleset and one rule", cf.createCalls, cf.addCalls)
	}
	if cf.lastAdded.Action != "rewrite" {
		t.Errorf("action = %q, want rewrite", cf.lastAdded.Action)
	}
	var got map[string]any
	if err := json.Unmarshal(cf.lastAdded.ActionParameters, &got); err != nil {
		t.Fatalf("decode action_parameters: %v", err)
	}
	want := map[string]any{"headers": map[string]any{
		"X-Tuist-Bot-Category": map[string]any{"operation": "set", "expression": "cf.verified_bot_category"},
		"X-Tuist-Known-Bot":    map[string]any{"operation": "set", "expression": "to_string(cf.client.bot)"},
		"X-Legacy":             map[string]any{"operation": "remove"},
	}}
	if b1, b2 := mustJSON(got), mustJSON(want); b1 != b2 {
		t.Errorf("action_parameters = %s, want %s", b1, b2)
	}
}

func TestRequestHeaderRuleReadOnlyDoesNotWrite(t *testing.T) {
	cr := sampleRequestHeaderRule("uid-read-only")
	cr.Spec.Mode = cfv1alpha1.ReconcileModeReadOnly
	cf := &phaseRecordingCF{fakeCF: fakeCF{createRS: &cloudflare.Ruleset{ID: "transform-ruleset"}}}

	reconcileRequestHeaderRule(t, cr, cf)

	if cf.createCalls != 0 || cf.addCalls != 0 || cf.updateCalls != 0 {
		t.Fatalf("read_only must not write: create=%d add=%d update=%d", cf.createCalls, cf.addCalls, cf.updateCalls)
	}
}

// A dashboard edit to a header expression is drift the operator
// corrects, while a rule already matching the CR is left alone.
func TestRequestHeaderRuleCorrectsHeaderDriftOnly(t *testing.T) {
	cr := sampleRequestHeaderRule("uid-drift")
	desired := renderRequestHeaderRule(cr, requestHeaderRuleRef(cr))

	inSync := desired
	inSync.ID = "rule-1"
	cf := &phaseRecordingCF{fakeCF: fakeCF{ruleset: &cloudflare.Ruleset{ID: "transform-ruleset", Rules: []cloudflare.Rule{inSync}}}}
	reconcileRequestHeaderRule(t, sampleRequestHeaderRule("uid-drift"), cf)
	if cf.updateCalls != 0 || cf.addCalls != 0 {
		t.Fatalf("in-sync rule written: update=%d add=%d", cf.updateCalls, cf.addCalls)
	}

	drifted := desired
	drifted.ID = "rule-1"
	drifted.ActionParameters = json.RawMessage(`{"headers":{"X-Tuist-Bot-Category":{"operation":"set","value":"Search Engine Crawler"}}}`)
	cf = &phaseRecordingCF{fakeCF: fakeCF{ruleset: &cloudflare.Ruleset{ID: "transform-ruleset", Rules: []cloudflare.Rule{drifted}}}}
	reconcileRequestHeaderRule(t, sampleRequestHeaderRule("uid-drift"), cf)
	if cf.updateCalls != 1 {
		t.Fatalf("update calls = %d, want 1 for header drift", cf.updateCalls)
	}
	if !actionParametersEqual(cf.lastUpdated.ActionParameters, desired.ActionParameters) {
		t.Errorf("update sent %s, want %s", cf.lastUpdated.ActionParameters, desired.ActionParameters)
	}
}
