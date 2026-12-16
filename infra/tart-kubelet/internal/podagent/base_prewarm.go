package podagent

import (
	"context"
	"strings"
	"time"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
)

// Base announcements are separate from runner announcements: Layer 1 publishes
// them before the runner overlay exists, without changing release readiness.
const upcomingBasesLabel = "tuist.dev/upcoming-runner-bases"

// basePrewarmPlan selects bases for the same lines staging serves. A budget of
// -1 means no fleet budget: only prewarm lines whose current golden is held.
type basePrewarmPlan struct {
	pools           []runnerPoolSpec
	upcoming, bases upcomingImages
	budget          int
}

func (p basePrewarmPlan) images(fleet string, held map[string]struct{}, now time.Time) []string {
	lines := rankImageLines(p.pools, p.upcoming, fleet, held, now)
	if p.budget >= 0 {
		lines = keptLines(lines, p.budget)
	}
	selected := map[string]struct{}{}
	for _, line := range lines {
		selected[line.next] = struct{}{}
	}
	var bases []string
	seen := map[string]struct{}{}
	for _, pool := range p.pools {
		if !pool.runsOn(fleet) || !pool.stacked() {
			continue
		}
		next := p.upcoming.forPool(pool)
		if next == "" {
			next = pool.Spec.Image
		}
		if _, ok := selected[next]; !ok {
			continue
		}
		if p.budget < 0 {
			if _, ok := held[goldenVMName(pool.Spec.Image)]; !ok {
				continue
			}
		}
		base := p.bases.forPool(pool)
		// Never pin a moving tag: GC and the later stacked pull must refer
		// to the same base even if another build publishes during the pull.
		if !strings.Contains(base, "@sha256:") {
			continue
		}
		if _, ok := seen[base]; !ok {
			bases = append(bases, base)
			seen[base] = struct{}{}
		}
	}
	return bases
}

// missingBaseOf maps each runner image a stacked pool moves to onto the base
// it is announced with, when that base is among missing.
func missingBaseOf(pools []runnerPoolSpec, upcoming, bases upcomingImages, missing map[string]struct{}) map[string]string {
	baseOf := map[string]string{}
	for _, pool := range pools {
		next := upcoming.forPool(pool)
		if next == "" || !pool.stacked() {
			continue
		}
		if base := bases.forPool(pool); base != "" {
			if _, ok := missing[base]; ok {
				baseOf[next] = base
			}
		}
	}
	return baseOf
}

// withBasesFirst puts each missing base right before the first runner image
// built on it and the other bases after the runner images. A runner image
// pulled before its base comes whole, base layers included, through the rack
// image cache: on release 0.86.5, 34 hosts did that in 57 to 67 minutes, and
// 4 that pulled the base first took 2 to 4 minutes for it and 6 to 7 for the
// runner image.
func withBasesFirst(runners, bases []string, baseOf map[string]string) []string {
	placed := map[string]bool{}
	ordered := make([]string, 0, len(runners)+len(bases))
	for _, image := range runners {
		if base := baseOf[image]; base != "" && !placed[base] {
			placed[base] = true
			ordered = append(ordered, base)
		}
		ordered = append(ordered, image)
	}
	for _, base := range bases {
		if !placed[base] {
			ordered = append(ordered, base)
		}
	}
	return ordered
}

// uncachedBases checks both upstream and mirror OCI records. Pulling a base
// explicitly keeps its content through Tart GC; unlike a runner image, it
// needs no golden VM or scheduling label. Qualified with Tart 2.41.1-tuist.3:
// actions/runs/47505976760, including stacked clone and final reclamation.
func (r *Reconciler) uncachedBases(ctx context.Context, bases []string) ([]string, error) {
	if len(bases) == 0 {
		return nil, nil
	}
	vms, err := r.Tart.List(ctx)
	if err != nil {
		return nil, err
	}
	cached := map[string]struct{}{}
	for _, vm := range vms {
		if vm.Source == "OCI" {
			cached[vm.Name] = struct{}{}
		}
	}
	var missing []string
	for _, base := range bases {
		repository := ociRepository(base)
		present := false
		for _, repo := range append([]string{repository}, r.Images.mirroredRepositories(repository)...) {
			if _, ok := cached[repo+strings.TrimPrefix(base, repository)]; ok {
				present = true
				break
			}
		}
		if !present {
			missing = append(missing, base)
		}
	}
	return missing, nil
}

func (r *Reconciler) prewarmBase(ctx context.Context, image string) error {
	// Share the host's single pull slot with Pod and golden materialization.
	r.pullMu.Lock()
	defer r.pullMu.Unlock()
	// A speculative base must never evict serving goldens to finish a pull.
	_, err := r.pullGoldenImage(tart.InBackground(ctx), image, false)
	return err
}
