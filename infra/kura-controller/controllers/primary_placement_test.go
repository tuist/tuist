package controllers

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	"sigs.k8s.io/controller-runtime/pkg/client"
)

func placedPod(ordinal int, node string) corev1.Pod {
	pod := handoffPod(ordinal, "new", true)
	pod.Spec.NodeName = node
	return pod
}

func loadNode(t *testing.T, name string, observed time.Time, total float64, accounts map[string]float64) *corev1.Node {
	t.Helper()
	raw, err := json.Marshal(egressLoad{ObservedAt: observed, BudgetMbps: 1000, TotalMbps: total, Accounts: accounts})
	if err != nil {
		t.Fatal(err)
	}
	node := &corev1.Node{}
	node.Name = name
	node.Annotations = map[string]string{egressLoadAnnotation: string(raw)}
	return node
}

func TestEgressPlacementScoresEachBoxWithTheAccountOnIt(t *testing.T) {
	primary := handoffInstance + "-0"
	pods := []corev1.Pod{placedPod(0, "a"), placedPod(1, "b")}
	for _, tc := range []struct {
		name  string
		loads map[string]egressLoad
		want  string
	}{
		{
			// The 2026-12-15 case: the primary's box is over budget, the
			// other has room for the account's 400 Mbps.
			name: "moves off a full box",
			loads: map[string]egressLoad{
				"a": {BudgetMbps: 1000, TotalMbps: 950, Accounts: map[string]float64{"acct": 400}},
				"b": {BudgetMbps: 1000, TotalMbps: 300},
			},
			want: handoffInstance + "-1",
		},
		{
			// b looks lighter only until the account's own 500 Mbps lands on it.
			name: "counts the account's traffic on the box it would join",
			loads: map[string]egressLoad{
				"a": {BudgetMbps: 1000, TotalMbps: 700, Accounts: map[string]float64{"acct": 500}},
				"b": {BudgetMbps: 1000, TotalMbps: 400},
			},
		},
		{
			name: "stays when the gain is under the margin",
			loads: map[string]egressLoad{
				"a": {BudgetMbps: 1000, TotalMbps: 600, Accounts: map[string]float64{"acct": 100}},
				"b": {BudgetMbps: 1000, TotalMbps: 420},
			},
		},
		{
			name: "stays without a reading for every box",
			loads: map[string]egressLoad{
				"a": {BudgetMbps: 1000, TotalMbps: 950, Accounts: map[string]float64{"acct": 400}},
			},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := egressPlacement("acct", handoffInstance, primary, pods, tc.loads); got != tc.want {
				t.Fatalf("placement = %q, want %q", got, tc.want)
			}
		})
	}

	three := []corev1.Pod{placedPod(0, "a"), placedPod(1, "b"), placedPod(2, "c")}
	tied := map[string]egressLoad{
		"a": {BudgetMbps: 1000, TotalMbps: 950, Accounts: map[string]float64{"acct": 400}},
		"b": {BudgetMbps: 1000, TotalMbps: 200},
		"c": {BudgetMbps: 1000, TotalMbps: 200},
	}
	if got := egressPlacement("acct", handoffInstance, handoffInstance+"-0", three, tied); got != handoffInstance+"-1" {
		t.Fatalf("tie went to %q, want the lower ordinal", got)
	}
}

func TestEgressLoadIgnoresStaleOrBudgetlessReadings(t *testing.T) {
	now := time.Date(2026, 12, 16, 12, 0, 0, 0, time.UTC)
	if _, ok := parseEgressLoad(loadNode(t, "a", now.Add(-time.Minute), 500, nil), now); !ok {
		t.Fatal("rejected a fresh reading")
	}
	if _, ok := parseEgressLoad(loadNode(t, "a", now.Add(-egressLoadMaxAge-time.Second), 500, nil), now); ok {
		t.Fatal("accepted a reading the agent stopped refreshing")
	}
	node := loadNode(t, "a", now, 500, nil)
	node.Annotations[egressLoadAnnotation] = `{"observedAt":"2026-12-16T12:00:00Z","budgetMbps":0,"totalMbps":500}`
	if _, ok := parseEgressLoad(node, now); ok {
		t.Fatal("accepted a reading without a budget")
	}
}

// End to end: the release records a placement and stays held, primary
// selection moves the role once the target is caught up, and the next release
// lets the rollout go.
func TestPrimaryHandoffReleaseMovesThePrimaryToTheLighterBox(t *testing.T) {
	ctx := context.Background()
	instance := evacInstance()
	instance.Spec.AccountHandle = "acct"
	sts := handoffStatefulSet("new")
	sts.Status.UpdatedReplicas = 2
	pod0, pod1 := placedPod(0, "light"), placedPod(1, "heavy")
	now := time.Now()
	r, c := evacReconciler(t, stubRuntimeStatus{byPod: map[string]runtimeStatus{
		pod0.Name: routableStatus(backfillCycleComplete),
		pod1.Name: routableStatus(backfillCycleComplete),
	}}, instance, sts, primaryService(pod1.Name), &pod0, &pod1,
		loadNode(t, "heavy", now, 1020, map[string]float64{"acct": 450}),
		loadNode(t, "light", now, 350, nil))
	r.EgressAwarePrimary = true
	pods := []corev1.Pod{pod0, pod1}
	stored := func() *appsv1.StatefulSet {
		got := &appsv1.StatefulSet{}
		if err := c.Get(ctx, client.ObjectKeyFromObject(sts), got); err != nil {
			t.Fatal(err)
		}
		return got
	}

	inFlight, err := r.reconcilePrimaryHandoffRollout(ctx, instance, pod1.Name)
	if err != nil {
		t.Fatal(err)
	}
	if target, _, _ := parsePrimaryPlacement(stored().Annotations[primaryPlacementAnnotation]); !inFlight || target != pod0.Name || !primaryHandoffHeld(stored()) {
		t.Fatalf("inFlight=%v placement=%q held=%v, want held with the primary placed on %s", inFlight, target, primaryHandoffHeld(stored()), pod0.Name)
	}

	primary, evacuating, err := r.selectPrimaryPod(ctx, instance, pods, r.sampleRuntimeStatuses(ctx, instance, pods))
	if err != nil {
		t.Fatal(err)
	}
	if primary != pod0.Name || len(evacuating) != 0 {
		t.Fatalf("primary=%s evacuating=%v, want %s with the gateway left alone", primary, evacuating, pod0.Name)
	}

	inFlight, err = r.reconcilePrimaryHandoffRollout(ctx, instance, pod0.Name)
	if err != nil {
		t.Fatal(err)
	}
	got := stored()
	if _, placing := got.Annotations[primaryPlacementAnnotation]; inFlight || placing || primaryHandoffHeld(got) {
		t.Fatalf("inFlight=%v annotations=%v, want released with the placement cleared", inFlight, got.Annotations)
	}
}

// A placement whose target never takes the role gives way to the release.
func TestPrimaryPlacementTimesOut(t *testing.T) {
	ctx := context.Background()
	instance := evacInstance()
	instance.Spec.AccountHandle = "acct"
	sts := handoffStatefulSet("new")
	sts.Status.UpdatedReplicas = 2
	sts.Annotations[primaryPlacementAnnotation] = formatPrimaryPlacement(handoffInstance+"-0", time.Now().Add(-primaryPlacementTimeout-time.Minute))
	pod0, pod1 := placedPod(0, "light"), placedPod(1, "heavy")
	r, c := evacReconciler(t, stubRuntimeStatus{}, instance, sts, &pod0, &pod1)
	r.EgressAwarePrimary = true
	inFlight, err := r.reconcilePrimaryHandoffRollout(ctx, instance, pod1.Name)
	if err != nil {
		t.Fatal(err)
	}
	got := &appsv1.StatefulSet{}
	if err := c.Get(ctx, client.ObjectKeyFromObject(sts), got); err != nil {
		t.Fatal(err)
	}
	if _, placing := got.Annotations[primaryPlacementAnnotation]; inFlight || placing || primaryHandoffHeld(got) {
		t.Fatalf("inFlight=%v annotations=%v, want released after the timeout", inFlight, got.Annotations)
	}
}
