package controllers

import (
	"context"
	"fmt"
	"strings"
	"time"

	corev1 "k8s.io/api/core/v1"
	"sigs.k8s.io/controller-runtime/pkg/client"
)

// Account image builders (the server's Tuist.Images.Builds) are one-off Kata
// Pods pinned to a Linux fleet's nodes that hold no runner seat. Left out of
// the fleet budget, the allocator handed their memory to warm runners and a
// builder waited for a CI job to end (about 4 minutes on canary,
// 2026-12-07). A builder bound to the fleet, or refused there for capacity,
// is kept out of the budget like a sandbox daemon's carve-out, and a refused
// one is starved demand that idle warm runners above their allocation yield
// to (preemptForStarvedSiblings). Builders never preempt anything
// themselves: only the idle, unclaimed runners cross-pool preemption may
// already retire go.
const (
	imageBuilderComponentLabel = "app.kubernetes.io/component"
	imageBuilderComponent      = "account-image-builder"
	// imageBuildsPoolName names the builders in preemption marks and logs.
	imageBuildsPoolName = "account-image-builds"
)

// imageBuilder is one alive builder Pod's claim on a Linux fleet.
type imageBuilder struct {
	node     string
	memory   int64
	cpuMilli int64
	// waiting marks an unbound builder the scheduler refused for
	// capacity for at least preemptionWait.
	waiting bool
}

// imageBuilders lists the alive builders bound to a node in `nodes` or
// waiting for a seat on `fleetSelector`. The namespace is outside the
// manager's cache, so the read is uncached. An unbound builder the scheduler
// has not refused for capacity takes nothing yet.
func (r *AutoscalerReconciler) imageBuilders(ctx context.Context, fleetSelector string, nodes map[string]bool, now time.Time) ([]imageBuilder, error) {
	if r.ImageBuildsNamespace == "" {
		return nil, nil
	}
	var reader client.Reader = r.Client
	if r.APIReader != nil {
		reader = r.APIReader
	}
	var all []corev1.Pod
	for _, namespace := range strings.Split(r.ImageBuildsNamespace, ",") {
		if namespace = strings.TrimSpace(namespace); namespace == "" {
			continue
		}
		var pods corev1.PodList
		if err := reader.List(ctx, &pods, client.InNamespace(namespace),
			client.MatchingLabels{imageBuilderComponentLabel: imageBuilderComponent}); err != nil {
			return nil, fmt.Errorf("list image builders in %s: %w", namespace, err)
		}
		all = append(all, pods.Items...)
	}
	var builders []imageBuilder
	for i := range all {
		pod := &all[i]
		if !isAlive(pod) {
			continue
		}
		builder := imageBuilder{node: pod.Spec.NodeName}
		if builder.node == "" {
			if pod.Spec.NodeSelector[fleetNodePoolLabel] != fleetSelector || !rejectedForCapacity(pod, now, preemptionWait) {
				continue
			}
			builder.waiting = true
		} else if !nodes[builder.node] {
			continue
		}
		footprint := podFootprint(pod)
		builder.memory = footprint.Memory().Value()
		builder.cpuMilli = footprint.Cpu().MilliValue()
		builders = append(builders, builder)
	}
	return builders, nil
}

// imageBuildsPreemption is the waiting builders' share of the preemption
// planner's input: starved demand with no seats of its own to give, so it is
// never a victim. Nil without a waiting builder.
func imageBuildsPreemption(builders []imageBuilder) *preemptionPool {
	var waiting int32
	var cost int64
	for _, builder := range builders {
		if builder.waiting {
			waiting++
			cost = max(cost, builder.memory)
		}
	}
	if waiting == 0 || cost <= 0 {
		return nil
	}
	return &preemptionPool{name: imageBuildsPoolName, cost: cost, queued: waiting, rejected: waiting, rejectedLong: waiting}
}
