package podagent

import (
	"context"
	"encoding/json"
	"errors"
	"sort"
	"strconv"
	"time"

	corev1 "k8s.io/api/core/v1"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/log"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/hostdisk"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
)

// upcomingImagesLabel marks the ConfigMap a runner image release writes into
// each cluster before a deploy moves the RunnerPools to its images
// (`.github/workflows/runner-image-release.yml`). Its keys are
// `<xcode>.<variant>` and its values the image a pool of that Xcode and
// variant will run.
const upcomingImagesLabel = "tuist.dev/upcoming-runner-images"

// xcodeVersionLabel and runnerImageVariantLabel are the RunnerPool labels the
// chart renders on a pool that follows the catalog's image for its Xcode:
// `standalone` or `stacked`. A pool that pins its own image has no variant.
// A pool of an Xcode bundle (one image holding several Xcodes) carries
// xcodeBundleLabel, the bundle's name, in place of xcodeVersionLabel; the
// release keys its images by that name.
const (
	xcodeVersionLabel       = "tuist.dev/xcode-version"
	xcodeBundleLabel        = "tuist.dev/xcode-bundle"
	runnerImageVariantLabel = "tuist.dev/runner-image-variant"
)

// catalogLine is the catalog line the pool follows: its Xcode, or its
// bundle's name, and "" for a pool that pins its own image.
func (p runnerPoolSpec) catalogLine() string {
	if xcode := p.Metadata.Labels[xcodeVersionLabel]; xcode != "" {
		return xcode
	}
	return p.Metadata.Labels[xcodeBundleLabel]
}

// runnerPoolOwnerLabel is the account the Tuist server stamps on a runner Pod
// when the Pod claims a job.
const runnerPoolOwnerLabel = "tuist.dev/runner-pool-owner"

// stageJobWaitCap bounds how long staging waits for the host's jobs to
// finish before it pulls beside them, so a host that is never without a job
// does not hold a release until the staging gate gives up on it.
const stageJobWaitCap = 20 * time.Minute

// upcomingImages maps `<xcode>.<variant>` to the image the next release gives
// pools of that Xcode and variant.
type upcomingImages map[string]string

// heldLinesAnnotation is where the Tuist server (`Tuist.Runners.LineHolds`)
// names the lines an operator holds, as JSON
// `{"<xcode>.<variant>": {"image": "<image>", "reason": "..."}}`. A held line
// stages the image the hold names, whatever the release wrote under its
// data key: on 2026-12-17 release 0.91.4's announce step, checked out before
// the holds existed, rewrote bundle-26's key from the rollback's image to
// the one it ran, and hosts holding the rollback's image fell from 20 to 10
// of 38. No release write touches this annotation.
const heldLinesAnnotation = "tuist.dev/runner-image-held-lines"

func listUpcomingImages(ctx context.Context, k8s client.Reader, namespace string) (upcomingImages, error) {
	items, err := listAnnouncements(ctx, k8s, namespace, upcomingImagesLabel)
	if err != nil {
		return nil, err
	}
	return upcomingFrom(items), nil
}

// upcomingFrom merges the announcements' data keys, then puts each held
// line's image over its key. An annotation that does not parse, or an
// entry without an image, changes nothing.
func upcomingFrom(items []corev1.ConfigMap) upcomingImages {
	out := imagesFrom(items)
	for _, cm := range items {
		held := map[string]struct {
			Image string `json:"image"`
		}{}
		raw, ok := cm.Annotations[heldLinesAnnotation]
		if !ok || json.Unmarshal([]byte(raw), &held) != nil {
			continue
		}
		for line, hold := range held {
			if hold.Image != "" {
				out[line] = hold.Image
			}
		}
	}
	return out
}

// announcementNames are the one ConfigMap each announcement label may mark.
// The writers' admission policy (tuist-ci-runner-announcements in
// infra/k8s/mgmt/ci-deployers.yaml) pins them to these names, so a ConfigMap
// that merely carries the label is someone else's and names no image.
var announcementNames = map[string]string{
	upcomingImagesLabel: "tuist-upcoming-runner-images",
	upcomingBasesLabel:  "tuist-upcoming-runner-bases",
}

func listImageAnnouncements(ctx context.Context, k8s client.Reader, namespace, label string) (upcomingImages, error) {
	items, err := listAnnouncements(ctx, k8s, namespace, label)
	if err != nil {
		return nil, err
	}
	return imagesFrom(items), nil
}

// listAnnouncements returns the announcement the label marks, by its name.
func listAnnouncements(ctx context.Context, k8s client.Reader, namespace, label string) ([]corev1.ConfigMap, error) {
	list := &corev1.ConfigMapList{}
	if err := k8s.List(ctx, list, client.InNamespace(namespace), client.MatchingLabels{label: "true"}); err != nil {
		return nil, err
	}
	var items []corev1.ConfigMap
	for _, cm := range list.Items {
		if cm.Name == announcementNames[label] {
			items = append(items, cm)
		}
	}
	return items, nil
}

func imagesFrom(items []corev1.ConfigMap) upcomingImages {
	out := upcomingImages{}
	for _, cm := range items {
		for key, image := range cm.Data {
			out[key] = image
		}
	}
	return out
}

// forPool returns the image pool moves to next, or "" when it stays on its
// image, pins its own or would leave its repository.
func (u upcomingImages) forPool(pool runnerPoolSpec) string {
	xcode := pool.catalogLine()
	variant := pool.Metadata.Labels[runnerImageVariantLabel]
	if xcode == "" || variant == "" {
		return ""
	}
	image := u[xcode+"."+variant]
	if image == "" || image == pool.Spec.Image || ociRepository(image) != ociRepository(pool.Spec.Image) {
		return ""
	}
	return image
}

// StagingPullLabel is on the Node while a staging pull runs. The operator
// holds a host config push, which restarts tart-kubelet and cancels the pull,
// until it is gone (cluster-api-provider-tuist's stagingDefersPush). On
// release 0.86.5 the restarts of a deploy cancelled every rack host's pull of
// the new base, and hosts then took another hour to stage the release.
const StagingPullLabel = "tuist.dev/staging-pull"

// StagingNodeLabels returns StagingPullLabel while a staging pull runs.
func (p *Prewarmer) StagingNodeLabels(context.Context) (map[string]string, error) {
	if p.staging.Load() {
		return map[string]string{StagingPullLabel: "true"}, nil
	}
	return map[string]string{}, nil
}

func (p *Prewarmer) stageEvery(ctx context.Context, interval time.Duration) {
	t := time.NewTicker(interval)
	defer t.Stop()
	for {
		p.stage(ctx)
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
	}
}

// stage materializes, one at a time, the image each pool this host serves
// moves to next, so the deploy that moves the pool finds it here and holds
// the pool until it does (.github/scripts/runner-image-staging-gate.sh). A Pod
// of a new image otherwise pays the pull on each host its pool lands on.
// After a pool moves, the GC follows it (follow.go). On a fleet with a golden
// budget (budget.go), the host instead stages what the top of the catalog
// ranking runs next, whether or not it holds the current image.
//
// Staging stays out of the jobs' way. It starts no pull while a Pod waits on
// one, since the host runs one golden pull at a time, nor while a runner on
// the host is running a job, for up to stageJobWaitCap. Its pulls run at
// background priority (tart.InBackground). It skips an image whose pull
// would leave too little disk (roomToPull), and an image the rack's image
// cache is still fetching is asked for again on the next pass.
func (p *Prewarmer) stage(ctx context.Context) {
	logger := log.FromContext(ctx).WithName("stage")

	pools, err := listRunnerPools(ctx, p.K8s)
	if err != nil {
		logger.Error(err, "list runner pools; not staging runner images")
		return
	}
	upcoming, err := listUpcomingImages(ctx, p.K8s, p.RunnerNamespace)
	if err != nil {
		logger.Error(err, "list upcoming runner images; not staging runner images")
		return
	}
	held, err := p.Goldens.heldGoldens(ctx)
	if err != nil {
		logger.Error(err, "list this host's golden bases; not staging runner images")
		return
	}

	images := p.stageImages(pools, upcoming, held)
	budget, budgeted, err := goldenBudget(ctx, p.K8s, p.RunnerNamespace, p.Fleet)
	if err != nil {
		logger.Error(err, "read the golden budget; staging as without one")
	}
	if budgeted {
		lines := rankImageLines(pools, upcoming, p.Fleet, held, p.clock())
		images = budgetImages(lines, budget)
		p.recordBudget(keptLines(lines, budget))
	} else {
		p.recordBudget(nil)
	}
	// Runners go first, except that a runner image whose base this host lacks
	// comes right after that base. Prewarm the next standalone bases even
	// before their overlays publish, but only for lines this host's budget
	// would stage.
	bases, err := listImageAnnouncements(ctx, p.K8s, p.RunnerNamespace, upcomingBasesLabel)
	baseSet := map[string]struct{}{}
	var missing []string
	if err != nil {
		logger.Error(err, "list upcoming bases; not prewarming bases")
	} else {
		baseBudget := -1
		if budgeted {
			baseBudget = budget
		}
		plan := basePrewarmPlan{pools: pools, upcoming: upcoming, bases: bases, budget: baseBudget}
		missing, err = p.Goldens.uncachedBases(ctx, plan.images(p.Fleet, held, p.clock()))
		if err != nil {
			logger.Error(err, "list cached bases; not prewarming bases")
			missing = nil
		}
		for _, image := range missing {
			baseSet[image] = struct{}{}
		}
	}
	baseOf := missingBaseOf(pools, upcoming, bases, baseSet)
	images = withBasesFirst(images, missing, baseOf)
	if len(images) == 0 {
		p.jobsDeferredSince = time.Time{}
		return
	}
	// Bases the rack image cache is still fetching. Their runner images wait:
	// asking the cache for one starts a second download of the base's layers
	// beside the first. Release 0.86.5's new base took the caches 65 minutes,
	// and its runner image, asked for 45 minutes in, another 100.
	fetching := map[string]bool{}
	for _, image := range images {
		if ctx.Err() != nil {
			return
		}
		if base := baseOf[image]; fetching[base] {
			logger.Info("the rack image cache is still fetching the runner image's base", "image", image, "base", base)
			continue
		}
		if p.Goldens.podsAwaitGolden() {
			logger.Info("deferring runner image staging to a Pod's golden pull", "image", image)
			return
		}
		if p.deferForJobs(ctx) {
			logger.Info("deferring runner image staging until this host's jobs finish", "image", image, "since", p.jobsDeferredSince, "capSeconds", stageJobWaitCap.Seconds())
			return
		}
		disk, err := p.Disk()
		if err != nil {
			logger.Error(err, "measure the host disk; not staging runner images")
			return
		}
		// A later image may be an overlay that fits where this one does not.
		_, base := baseSet[image]
		overlay := !base && sharesHeldBase(pools, upcoming, held, image)
		bundle := bundlePull(pools, upcoming, image)
		if base {
			bundle = bundlePull(pools, bases, image)
		}
		if !roomToPull(disk, pullBytes(overlay, bundle), defaultGoldenReclaimFreeFloor) {
			logger.Info("not staging runner image on disk space", "freePercent", disk.FreePercent(), "overlay", overlay, "image", image)
			continue
		}
		started := time.Now()
		if base {
			p.staging.Store(true)
			err := p.Goldens.prewarmBase(tart.InBackground(ctx), image)
			p.staging.Store(false)
			switch {
			case errors.Is(err, errMirrorSyncing):
				fetching[image] = true
				logger.Info("the rack image cache is still fetching a runner base", "image", image)
			case err != nil:
				logger.Error(err, "prewarm runner base", "image", image)
			default:
				logger.Info("prewarmed runner base", "image", image, "duration", time.Since(started).String())
			}
			continue
		}
		pullCtx := tart.InBackground(ctx)
		if overlay {
			pullCtx = overlayPull(pullCtx)
		}
		p.staging.Store(true)
		name, materialized, err := p.Goldens.ensureGolden(pullCtx, image)
		p.staging.Store(false)
		switch {
		case errors.Is(err, errMirrorSyncing):
			recordGoldenStaged("syncing")
			logger.Info("the rack image cache is still fetching a runner image to stage", "image", image)
		case err != nil:
			recordGoldenStaged("error")
			logger.Error(err, "stage runner image", "image", image)
		default:
			result := "present"
			if materialized {
				result = "pulled"
			}
			recordGoldenStaged(result)
			logger.Info("staged runner image", "image", image, "golden", name, "pulled", materialized, "duration", time.Since(started).String())
		}
	}
}

// A pull on a serving host writes an overlay when the host already holds the
// image's base (a stacked release of an Xcode it runs, about 2 GB) and the
// whole image otherwise (an Xcode's base is about 73 GB on a rack host,
// measured 2026-10-28). These bound each, with room to spare.
const (
	overlayPullBytes = 4 << 30
	imagePullBytes   = 80 << 30
	// An Xcode bundle's image holds several Xcodes on one base: bundle-27's
	// three are about 105 GB in the registry against about 60 GB for one
	// Xcode's. A bundle pool whose image is bigger says so in
	// goldenPullGiBLabel.
	bundlePullBytes = 140 << 30
)

// goldenPullGiBLabel is the chart's bound, in GiB, on what pulling a bundle
// pool's whole image writes, for bundles bigger than bundlePullBytes allows.
const goldenPullGiBLabel = "tuist.dev/golden-pull-gib"

// pullBytes bounds what a pull writes: an overlay, a bundle's whole image
// (bundle, 0 for an image no bundle runs) or one Xcode's.
func pullBytes(overlay bool, bundle uint64) uint64 {
	switch {
	case overlay:
		return overlayPullBytes
	case bundle > 0:
		return bundle
	default:
		return imagePullBytes
	}
}

// bundlePull bounds what pulling image writes when a bundle's pool runs or
// moves to it: the largest goldenPullGiBLabel of those pools, or
// bundlePullBytes. 0 when no bundle runs image.
func bundlePull(pools []runnerPoolSpec, upcoming upcomingImages, image string) uint64 {
	var bytes uint64
	for _, pool := range pools {
		if pool.Metadata.Labels[xcodeBundleLabel] == "" {
			continue
		}
		if pool.Spec.Image != image && upcoming.forPool(pool) != image {
			continue
		}
		poolBytes := uint64(bundlePullBytes)
		if gib, err := strconv.ParseUint(pool.Metadata.Labels[goldenPullGiBLabel], 10, 32); err == nil && gib > 0 {
			poolBytes = gib << 30
		}
		bytes = max(bytes, poolBytes)
	}
	return bytes
}

// roomToPull reports whether a staging or follow pull fits on disk: it must
// leave the host at or above floor, the golden reclaim floor, so the GC does
// not reclaim goldens to make room for it. A fixed floor of twice that
// (prewarmMinFreePercent) held every release on 2026-11-27: the rack disk
// plan settles hosts at 18 to 30% free, and only 8 of 23 hosts staged
// release 0.69.0's 27.2 image in 3.5 hours. Should an overlay estimate be
// wrong because the release rebuilt its base, the whole image still leaves
// a rack host near 11% free at the 15% floor, above DiskPressure's 10%.
func roomToPull(disk hostdisk.Stats, bytes uint64, floor float64) bool {
	if disk.TotalBytes == 0 {
		return true
	}
	if bytes >= disk.FreeBytes {
		return false
	}
	return 100*float64(disk.FreeBytes-bytes)/float64(disk.TotalBytes) >= floor
}

// sharesHeldBase reports whether pulling image writes only its overlay: a
// pool of stacked images moves to it from an image whose golden this host
// holds, and a stacked release of the same Xcode reuses that base.
func sharesHeldBase(pools []runnerPoolSpec, upcoming upcomingImages, held map[string]struct{}, image string) bool {
	for _, pool := range pools {
		if !pool.stacked() || upcoming.forPool(pool) != image {
			continue
		}
		if _, ok := held[goldenVMName(pool.Spec.Image)]; ok {
			return true
		}
	}
	return false
}

// stacked reports whether the pool runs the stacked variant of its Xcode's
// runner image.
func (p runnerPoolSpec) stacked() bool {
	return p.Metadata.Labels[runnerImageVariantLabel] == "stacked"
}

// deferForJobs reports whether staging waits for the host's jobs: true while
// a runner on the host runs a job, until stageJobWaitCap after staging first
// waited for them. A Pod list that fails counts as a running job.
func (p *Prewarmer) deferForJobs(ctx context.Context) bool {
	busy, err := p.runsJob(ctx)
	if err != nil {
		log.FromContext(ctx).WithName("stage").Error(err, "list this host's runner Pods; treating a job as running")
		busy = true
	}
	if !busy {
		p.jobsDeferredSince = time.Time{}
		return false
	}
	now := p.clock()
	if p.jobsDeferredSince.IsZero() {
		p.jobsDeferredSince = now
	}
	return now.Sub(p.jobsDeferredSince) < stageJobWaitCap
}

// runsJob reports whether a runner Pod on this host has claimed a job: the
// server stamped its owner, or its guest reports `claimed`. An idle warm
// runner has neither.
func (p *Prewarmer) runsJob(ctx context.Context) (bool, error) {
	pods := &corev1.PodList{}
	if err := p.K8s.List(ctx, pods, client.MatchingFields{"spec.nodeName": p.NodeName}); err != nil {
		return false, err
	}
	for i := range pods.Items {
		pod := &pods.Items[i]
		if pod.DeletionTimestamp != nil {
			continue
		}
		if claimsJob(pod) {
			return true, nil
		}
	}
	return false, nil
}

// claimsJob reports whether a runner Pod has claimed a job: the server stamped
// its owner, or its guest reports `claimed`. An idle warm runner has neither.
func claimsJob(pod *corev1.Pod) bool {
	return pod.Labels[runnerPoolOwnerLabel] != "" || pod.Annotations[runnerHeartbeatStateAnnotation] == heartbeatStateClaimed
}

func (p *Prewarmer) clock() time.Time {
	if p.Now != nil {
		return p.Now()
	}
	return time.Now()
}

// stageImages returns the images to stage, given the goldens the host holds:
// the next image of each pool of the fleet whose current image the host holds,
// when it lacks the next one. Warm floors go first, then demand, as for
// prewarming.
func (p *Prewarmer) stageImages(pools []runnerPoolSpec, upcoming upcomingImages, held map[string]struct{}) []string {
	type candidate struct {
		image    string
		floor    int32
		replicas int32
	}
	best := map[string]candidate{}
	for _, pool := range pools {
		if !pool.runsOn(p.Fleet) {
			continue
		}
		if _, serves := held[goldenVMName(pool.Spec.Image)]; !serves {
			continue
		}
		next := upcoming.forPool(pool)
		if next == "" {
			continue
		}
		if _, ok := held[goldenVMName(next)]; ok {
			continue
		}
		c := best[next]
		c.image = next
		c.floor += pool.warmFloor()
		c.replicas += pool.Spec.Replicas
		best[next] = c
	}

	ordered := make([]candidate, 0, len(best))
	for _, c := range best {
		ordered = append(ordered, c)
	}
	sort.Slice(ordered, func(i, j int) bool {
		a, b := ordered[i], ordered[j]
		if (a.floor > 0) != (b.floor > 0) {
			return a.floor > 0
		}
		if a.replicas != b.replicas {
			return a.replicas > b.replicas
		}
		return a.image < b.image
	})
	images := make([]string, len(ordered))
	for i, c := range ordered {
		images[i] = c.image
	}
	return images
}

// heldGoldens names the golden bases on this host's disk.
func (r *Reconciler) heldGoldens(ctx context.Context) (map[string]struct{}, error) {
	vms, err := r.Tart.ListLocal(ctx)
	if err != nil {
		return nil, err
	}
	held := map[string]struct{}{}
	for _, vm := range vms {
		if vm.Source == "local" && isGoldenVMName(vm.Name) {
			held[vm.Name] = struct{}{}
		}
	}
	return held, nil
}

// podsAwaitGolden reports whether a Pod on this host waits on a golden pull.
func (r *Reconciler) podsAwaitGolden() bool {
	r.goldenMu.Lock()
	defer r.goldenMu.Unlock()
	return len(r.goldenWaiters) > 0
}
