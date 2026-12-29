package controllers

import (
	"context"
	"encoding/json"
	"strings"
	"time"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/types"
)

// Every account's client traffic leaves through one pod, its primary, so the
// box the primary sits on carries all of it. A held rollout always ends with
// the primary on the replica it updated first, whatever that box already
// carries: the 2026-12-15 us-central rollout put two large accounts'
// primaries on one box and held it over its 1000 Mbps budget for hours while
// the other box had room.
//
// With EgressAwarePrimary the release of a held rollout first compares the
// boxes. When another updated pod's box would have clearly more headroom with
// the account's traffic on it, the StatefulSet records that pod in
// primaryPlacementAnnotation and stays held; primary selection steps the role
// over through the same caught-up gate a handoff uses, and the hold releases
// once the Service follows. The decision is taken once per rollout, so the
// role never chases load between rollouts.

// egressLoadAnnotation is the reading infra/egress-tree-agent publishes on
// each Node it shapes (its internal/load package).
const egressLoadAnnotation = "tuist.dev/kura-egress-load"

// primaryPlacementAnnotation names the pod a held rollout moves the primary to
// before it releases, with when that was decided: "<pod>@<RFC3339>".
const primaryPlacementAnnotation = "kura.tuist.dev/primary-placement"

const (
	// egressLoadMaxAge drops a reading the agent stopped refreshing. It
	// publishes about once a minute.
	egressLoadMaxAge = 5 * time.Minute
	// primaryPlacementMargin is how much lighter, as a fraction of the budget,
	// another box has to be to be worth a second handoff.
	primaryPlacementMargin = 0.10
	// primaryPlacementTimeout releases a rollout whose placement target never
	// became routable and caught up.
	primaryPlacementTimeout = 10 * time.Minute
)

type egressLoad struct {
	ObservedAt time.Time          `json:"observedAt"`
	BudgetMbps int64              `json:"budgetMbps"`
	TotalMbps  float64            `json:"totalMbps"`
	Accounts   map[string]float64 `json:"accounts"`
}

func parseEgressLoad(node *corev1.Node, now time.Time) (egressLoad, bool) {
	raw, ok := node.Annotations[egressLoadAnnotation]
	if !ok {
		return egressLoad{}, false
	}
	var reading egressLoad
	if err := json.Unmarshal([]byte(raw), &reading); err != nil || reading.BudgetMbps <= 0 || now.Sub(reading.ObservedAt) > egressLoadMaxAge {
		return egressLoad{}, false
	}
	return reading, true
}

// egressPlacement returns the Ready pod the primary should move to, or "" to
// leave it where it is. Each box is scored by the share of its budget it
// would use carrying the account: its total less what the account sends from
// it now, plus the account's demand, taken as the most it sends from any of
// its boxes. Every candidate box needs a fresh reading, so a missing one
// keeps today's behaviour. Ties go to the lower ordinal.
func egressPlacement(account, instanceName, primary string, pods []corev1.Pod, loads map[string]egressLoad) string {
	demand := 0.0
	for i := range pods {
		if reading, ok := loads[pods[i].Spec.NodeName]; ok && reading.Accounts[account] > demand {
			demand = reading.Accounts[account]
		}
	}
	scores := map[string]float64{}
	for i := range pods {
		pod := &pods[i]
		if pod.DeletionTimestamp != nil || !podReady(pod) {
			continue
		}
		reading, ok := loads[pod.Spec.NodeName]
		if !ok {
			return ""
		}
		scores[pod.Name] = (reading.TotalMbps - reading.Accounts[account] + demand) / float64(reading.BudgetMbps)
	}
	current, ok := scores[primary]
	if !ok {
		return ""
	}
	best, bestOrdinal := "", -1
	for name, score := range scores {
		ordinal, ok := podOrdinal(name, instanceName)
		if !ok {
			continue
		}
		if best == "" || score < scores[best] || (score == scores[best] && ordinal < bestOrdinal) {
			best, bestOrdinal = name, ordinal
		}
	}
	if best == "" || best == primary || current-scores[best] < primaryPlacementMargin {
		return ""
	}
	return best
}

func (r *KuraInstanceReconciler) egressLoads(ctx context.Context, pods []corev1.Pod, now time.Time) (map[string]egressLoad, error) {
	loads := map[string]egressLoad{}
	for i := range pods {
		name := pods[i].Spec.NodeName
		if name == "" {
			continue
		}
		if _, seen := loads[name]; seen {
			continue
		}
		node := &corev1.Node{}
		if err := r.Get(ctx, types.NamespacedName{Name: name}, node); err != nil {
			if apierrors.IsNotFound(err) {
				continue
			}
			return nil, err
		}
		if reading, ok := parseEgressLoad(node, now); ok {
			loads[name] = reading
		}
	}
	return loads, nil
}

func formatPrimaryPlacement(pod string, at time.Time) string {
	return pod + "@" + at.UTC().Format(time.RFC3339)
}

func parsePrimaryPlacement(value string) (string, time.Time, bool) {
	pod, at, ok := strings.Cut(value, "@")
	if !ok || pod == "" {
		return "", time.Time{}, false
	}
	decided, err := time.Parse(time.RFC3339, at)
	if err != nil {
		return "", time.Time{}, false
	}
	return pod, decided, true
}

// primaryPlacementDemotions names the pods primary selection steps off while a
// held rollout moves the primary to its placement target: every pod but the
// target, once no pod is stale. The gateway is not told, so it settles on the
// pod the primary leaves, as after any handoff.
func primaryPlacementDemotions(sts *appsv1.StatefulSet, pods []corev1.Pod) map[string]bool {
	if sts == nil || !primaryHandoffHeld(sts) || sts.Status.UpdateRevision == "" {
		return nil
	}
	target, _, ok := parsePrimaryPlacement(sts.Annotations[primaryPlacementAnnotation])
	if !ok {
		return nil
	}
	found := false
	for i := range pods {
		if pods[i].Labels[appsv1.ControllerRevisionHashLabelKey] != sts.Status.UpdateRevision {
			return nil
		}
		found = found || pods[i].Name == target
	}
	if !found {
		return nil
	}
	others := map[string]bool{}
	for i := range pods {
		if pods[i].Name != target {
			others[pods[i].Name] = true
		}
	}
	return others
}

// placePrimaryBeforeRelease runs where a held rollout would release. It
// reports whether the release waits: on a placement just recorded, or on one
// still moving the primary within primaryPlacementTimeout. It clears a
// finished or abandoned placement on sts in memory for the release's patch.
func (r *KuraInstanceReconciler) placePrimaryBeforeRelease(ctx context.Context, account, instanceName string, sts *appsv1.StatefulSet, pods []corev1.Pod, primary string, now time.Time) (bool, error) {
	if value, recorded := sts.Annotations[primaryPlacementAnnotation]; recorded {
		target, decided, ok := parsePrimaryPlacement(value)
		if ok && target != primary && now.Sub(decided) < primaryPlacementTimeout {
			return true, nil
		}
		delete(sts.Annotations, primaryPlacementAnnotation)
		return false, nil
	}
	if !r.EgressAwarePrimary {
		return false, nil
	}
	loads, err := r.egressLoads(ctx, pods, now)
	if err != nil {
		return false, err
	}
	target := egressPlacement(account, instanceName, primary, pods, loads)
	if target == "" {
		return false, nil
	}
	sts.Annotations[primaryPlacementAnnotation] = formatPrimaryPlacement(target, now)
	return true, nil
}
