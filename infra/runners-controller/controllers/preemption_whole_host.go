package controllers

import (
	"context"
	"fmt"
	"sort"
	"time"

	corev1 "k8s.io/api/core/v1"
	"sigs.k8s.io/controller-runtime/pkg/client"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
)

// wholeHostPlan is what `pool` gives up when every starved sibling needs a
// whole host.
type wholeHostPlan struct {
	chosen  []*corev1.Pod
	starved []string
}

// wholeHostPreemption plans preemption for starved pools whose shape seats at
// most once on every host of a macOS fleet (the 16 vCPU guests), or returns
// nil to leave the plan to planPreemption.
//
// planPreemption counts demand in bytes and retires the oldest warm runners
// anywhere, which for such a shape frees half-hosts nothing can use. On
// 2026-12-03 09:43 a 6-job N26 fan-out on bundle-27's 16 vCPU pool made
// bundle-27 retire three 8 vCPU runners on three different hosts, none of
// which seated a 16 vCPU runner. Those retirements also used up bundle-27's
// surplus, so the fast reservation, which may only retire surplus runners,
// was refused for the next two jobs; they waited out the 30 s grace and
// started after 67 and 77 s while bundle-27 rebooted the runners it had lost.
//
// Here the victims empty whole hosts instead: hosts whose every occupant is a
// preemptible idle runner of a pool with surplus to give, one host per starved
// Pod. No running job, sandbox execution, seat in flight or Pod of a starved
// pool may be on it, and no pool gives up more than its surplus. A host a
// sibling already started emptying goes first, then hosts holding a starved
// pool's image, then hosts with fewer runners to retire,
// then by name, so every sibling's reconcile picks the same hosts. Each frees
// one seat for a starved Pod within seconds, in parallel, rather than one
// reservation at a time. Unbound idle Pods within the victim's remaining
// surplus go too, since an 8 vCPU Pod binding to the emptied host would take
// half of it back.
//
// When no host can be emptied this way the plan is empty and the reservation,
// which waits out running jobs, is left to free a host. Mixed starvation
// (a whole-host pool and a smaller one) keeps planPreemption.
func (r *AutoscalerReconciler) wholeHostPreemption(
	ctx context.Context,
	pool *tuistv1.RunnerPool,
	fleet *fleetAllocation,
	inputs []*preemptionPool,
	pods []corev1.Pod,
	warm map[string]bool,
	now time.Time,
) (*wholeHostPlan, error) {
	if pool.Spec.OS != "darwin" {
		return nil, nil
	}
	var starvedPools []*preemptionPool
	for _, input := range inputs {
		if input.starvedNeed() > 0 {
			starvedPools = append(starvedPools, input)
		}
	}
	if len(starvedPools) == 0 {
		return nil, nil
	}

	var nodeList corev1.NodeList
	if err := r.List(ctx, &nodeList, fleetNodeSelector(pool)); err != nil {
		return nil, fmt.Errorf("list fleet nodes: %w", err)
	}
	var eligible []*corev1.Node
	for i := range nodeList.Items {
		if nodeFilterReason(&nodeList.Items[i]) == "" {
			eligible = append(eligible, &nodeList.Items[i])
		}
	}
	if len(eligible) == 0 {
		return nil, nil
	}
	for _, input := range starvedPools {
		if !shapeSeatsOncePerHost(eligible, podShapeOf(fleet.members[input.name].pool)) {
			return nil, nil
		}
	}

	var sandboxes []corev1.Pod
	if r.SandboxesNamespace != "" {
		var reader client.Reader = r.Client
		if r.APIReader != nil {
			reader = r.APIReader
		}
		var list corev1.PodList
		if err := reader.List(ctx, &list, client.InNamespace(r.SandboxesNamespace), client.MatchingLabels{macosSandboxRole: "execution"}); err != nil {
			return nil, fmt.Errorf("list macOS sandbox executions: %w", err)
		}
		sandboxes = list.Items
	}

	plan := planWholeHostPreemption(pool.Name, eligible, inputs, pods, sandboxes, warm, now)
	return &plan, nil
}

// shapeSeatsOncePerHost reports whether no eligible host seats two Pods of
// `shape`, and at least one seats one.
func shapeSeatsOncePerHost(nodes []*corev1.Node, shape podShape) bool {
	if shape.cpuMilli <= 0 || shape.memoryMB <= 0 {
		return false
	}
	var most int32
	for _, node := range nodes {
		most = max(most, nodeSeatsForShape(node, shape))
	}
	return most == 1
}

// planWholeHostPreemption is wholeHostPreemption's pure planning step.
func planWholeHostPreemption(
	poolName string,
	nodes []*corev1.Node,
	inputs []*preemptionPool,
	pods []corev1.Pod,
	sandboxes []corev1.Pod,
	warm map[string]bool,
	now time.Time,
) wholeHostPlan {
	byName := map[string]*preemptionPool{}
	preemptible := map[string]bool{}
	var need int32
	var starved []string
	for _, input := range inputs {
		byName[input.name] = input
		for _, pod := range input.preemptible {
			preemptible[pod.Name] = true
		}
		if n := input.starvedNeed(); n > 0 {
			need += n
			starved = append(starved, input.name)
		}
	}
	sort.Strings(starved)

	type host struct {
		name     string
		runners  map[string][]*corev1.Pod // by pool
		count    int
		blocked  bool
		yielding int // occupants already marked or deleting
	}
	hosts := map[string]*host{}
	for _, node := range nodes {
		if isReserved(node) {
			// A reservation is already freeing this host for a starved pool.
			need--
			continue
		}
		hosts[node.Name] = &host{name: node.Name, runners: map[string][]*corev1.Pod{}}
	}

	for i := range sandboxes {
		pod := &sandboxes[i]
		if h := hosts[pod.Spec.NodeName]; h != nil && nativePodFootprint(pod).slots > 0 {
			h.blocked = true
		}
	}
	for i := range pods {
		pod := &pods[i]
		h := hosts[pod.Spec.NodeName]
		if h == nil {
			continue
		}
		name := pod.Labels["tuist.dev/runner-pool"]
		if !isAlive(pod) {
			// A runner deleted moments ago may still hold its VM.
			if !pod.DeletionTimestamp.IsZero() && now.Sub(pod.DeletionTimestamp.Time) < preemptionSettle {
				h.yielding++
			}
			continue
		}
		if _, marked := preemptionMark(pod, now); marked {
			h.yielding++
			continue
		}
		victim := byName[name]
		if victim == nil || victim.starvedNeed() > 0 || !preemptible[pod.Name] {
			h.blocked = true
			continue
		}
		h.runners[name] = append(h.runners[name], pod)
		h.count++
	}

	var candidates []*host
	for _, h := range hosts {
		if h.blocked {
			continue
		}
		if h.count == 0 {
			// Already empty, or emptying from an earlier round: a starved Pod
			// takes it without anything retired.
			if h.yielding > 0 {
				need--
			}
			continue
		}
		candidates = append(candidates, h)
	}
	sort.Slice(candidates, func(a, b int) bool {
		ha, hb := candidates[a], candidates[b]
		// A host another pool already started emptying this round goes
		// first, so the siblings' reconciles finish the same host.
		if (ha.yielding > 0) != (hb.yielding > 0) {
			return ha.yielding > 0
		}
		if warm[ha.name] != warm[hb.name] {
			return warm[ha.name]
		}
		if ha.count != hb.count {
			return ha.count < hb.count
		}
		return ha.name < hb.name
	})

	taken := map[string]int{}
	var chosen []*corev1.Pod
	for _, h := range candidates {
		if need <= 0 {
			break
		}
		fits := true
		for name, runners := range h.runners {
			if taken[name]+len(runners) > int(byName[name].surplus()) {
				fits = false
				break
			}
		}
		if !fits {
			continue
		}
		for name, runners := range h.runners {
			taken[name] += len(runners)
		}
		chosen = append(chosen, h.runners[poolName]...)
		need--
	}

	if mine := byName[poolName]; mine != nil && mine.starvedNeed() <= 0 {
		remaining := int(mine.surplus()) - taken[poolName]
		for i := 0; i < remaining && i < len(mine.unboundIdle); i++ {
			chosen = append(chosen, mine.unboundIdle[i])
		}
	}
	sort.SliceStable(chosen, func(a, b int) bool { return chosen[a].Name < chosen[b].Name })
	if len(chosen) == 0 {
		return wholeHostPlan{}
	}
	return wholeHostPlan{chosen: chosen, starved: starved}
}
