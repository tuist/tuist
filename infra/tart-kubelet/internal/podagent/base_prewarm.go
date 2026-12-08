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
