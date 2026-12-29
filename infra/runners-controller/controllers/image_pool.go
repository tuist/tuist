package controllers

import (
	"context"
	"fmt"
	"sort"
	"strings"
	"time"

	corev1 "k8s.io/api/core/v1"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/internal/scaling"
)

// An image pool (`spec.imagePool`) runs account images: a runner Pod's image
// is fixed when it is created, so the pool keeps no warm runners for "any
// image" and instead creates one Pod per queued job, running that job's image
// with the agent bundle injected (`spec.agentImage`). The server hands a Pod
// only jobs of its own image (`Tuist.Runners.check_not_stale/3`).

// imagePoolSurplusGrace is how long an idle Pod of an image no queued job
// needs is kept before it is retired. The server's per-image demand is read
// through a cache a few seconds old, and a job may be enqueued just after the
// Pod's own job was taken by another Pod of its image.
const imagePoolSurplusGrace = 60 * time.Second

// imageDemand reads the server's per-image queued jobs for an image pool.
// Only digest-pinned references are kept: the server registers nothing else,
// and the controller never starts a Pod on a tag it cannot reproduce.
func (r *RunnerPoolReconciler) imageDemand(ctx context.Context, pool *tuistv1.RunnerPool) ([]scaling.ImageDemand, error) {
	if r.SignalsClient == nil {
		return nil, fmt.Errorf("image pool %q needs scaling signals", pool.Name)
	}
	signals, err := r.SignalsClient.Signals(ctx, pool.Name)
	if err != nil {
		return nil, err
	}
	demand := make([]scaling.ImageDemand, 0, len(signals.Images))
	for _, d := range signals.Images {
		if d.Queued > 0 && digestPinned(d.Image) {
			demand = append(demand, d)
		}
	}
	return demand, nil
}

func digestPinned(image string) bool {
	_, digest, ok := strings.Cut(image, "@sha256:")
	if !ok || len(digest) != 64 {
		return false
	}
	return strings.Trim(digest, "0123456789abcdef") == ""
}

func runnerImageOf(pod *corev1.Pod) string {
	if len(pod.Spec.Containers) == 0 {
		return ""
	}
	return pod.Spec.Containers[0].Image
}

// imagesToCreate lists one image per Pod to create: each image's queued jobs
// minus the idle Pods already running it, in the server's order (oldest job
// first).
func imagesToCreate(demand []scaling.ImageDemand, idle []*corev1.Pod) []string {
	supply := map[string]int32{}
	for _, p := range idle {
		supply[runnerImageOf(p)]++
	}
	var images []string
	for _, d := range demand {
		for n := supply[d.Image]; n < d.Queued; n++ {
			images = append(images, d.Image)
		}
		supply[d.Image] = max(0, supply[d.Image]-d.Queued)
	}
	return images
}

// surplusImagePods returns the idle Pods no queued job of their image needs,
// past imagePoolSurplusGrace. The oldest Pods of an image are kept, being the
// nearest to warm.
func surplusImagePods(demand []scaling.ImageDemand, idle []*corev1.Pod, now time.Time) map[*corev1.Pod]bool {
	queued := map[string]int32{}
	for _, d := range demand {
		queued[d.Image] += d.Queued
	}
	byImage := map[string][]*corev1.Pod{}
	for _, p := range idle {
		byImage[runnerImageOf(p)] = append(byImage[runnerImageOf(p)], p)
	}
	surplus := map[*corev1.Pod]bool{}
	for image, pods := range byImage {
		sort.SliceStable(pods, func(a, b int) bool {
			return pods[a].CreationTimestamp.Before(&pods[b].CreationTimestamp)
		})
		for i, p := range pods {
			if int32(i) >= queued[image] && now.Sub(p.CreationTimestamp.Time) >= imagePoolSurplusGrace {
				surplus[p] = true
			}
		}
	}
	return surplus
}
