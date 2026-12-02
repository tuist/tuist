package podagent

import (
	"context"
	"reflect"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"

	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/hostdisk"
)

const (
	rackFleet   = "tuist-tuist-rack-fleet"
	img266Next  = "ghcr.io/tuist/tuist-runner@sha256:266next"
	img270Next  = "ghcr.io/tuist/tuist-runner@sha256:270next"
	stackedNext = "ghcr.io/tuist/tuist-runner@sha256:266stackednext"
)

// catalogPool is a RunnerPool that follows the catalog's image for xcode, as
// the chart renders it.
func catalogPool(name, image, xcode, variant string, replicas, floor int64) unstructured.Unstructured {
	pool := runnerPool(name, image, rackFleet, replicas, floor)
	pool.SetLabels(map[string]string{xcodeVersionLabel: xcode, runnerImageVariantLabel: variant})
	return pool
}

func heldGoldensOf(images ...string) map[string]struct{} {
	held := map[string]struct{}{}
	for _, image := range images {
		held[goldenVMName(image)] = struct{}{}
	}
	return held
}

func stagingPrewarmer(pools *poolLister, goldens *recordingGoldens) *Prewarmer {
	return &Prewarmer{K8s: pools, Goldens: goldens, Fleet: rackFleet, Disk: plentyOfDisk}
}

// On 2026-10-21 ber1-runner-b04 and b08 pulled a new runner image from
// ghcr.io for 532 s and 562 s while its first Pod waited. A release names its
// images before a deploy moves the pools to them, so a host that serves a
// pool pulls the pool's next image while it still runs the current one, and
// leaves alone the pools it does not serve.
func TestStagePullsTheNextImageOfThePoolsTheHostServes(t *testing.T) {
	pools := &poolLister{
		pools: []unstructured.Unstructured{
			catalogPool("macos-ber1-26-6-6vcpu", img266, "26.6", "stacked", 1, 1),
			catalogPool("macos-ber1-26-6-12vcpu", img266, "26.6", "stacked", 0, 0),
			catalogPool("macos-ber1-27-0-6vcpu", img270, "27.0", "stacked", 3, 0),
		},
		upcoming: map[string]string{
			"26.6.stacked":    stackedNext,
			"26.6.standalone": img266Next,
			"27.0.stacked":    img270Next,
		},
	}
	goldens := &recordingGoldens{held: heldGoldensOf(img266)}

	stagingPrewarmer(pools, goldens).stage(context.Background())

	if want := []string{stackedNext}; !reflect.DeepEqual(goldens.pulled, want) {
		t.Fatalf("staged %v, want %v: only the next image of the variant the served pools run", goldens.pulled, want)
	}
}

// After a deploy moves a pool, following it to the new image is the GC's
// (follow.go): staging pulls only what a pool moves to next.
func TestStageLeavesAPoolTheDeployAlreadyMoved(t *testing.T) {
	pools := &poolLister{
		pools:    []unstructured.Unstructured{catalogPool("macos-ber1-26-6-6vcpu", stackedNext, "26.6", "stacked", 0, 0)},
		upcoming: map[string]string{"26.6.stacked": stackedNext},
	}
	goldens := &recordingGoldens{held: heldGoldensOf(img266)}

	stagingPrewarmer(pools, goldens).stage(context.Background())

	if len(goldens.pulled) != 0 {
		t.Fatalf("staged %v for a pool already on its next image", goldens.pulled)
	}
}

// The host runs one golden pull at a time, and a Pod's pull is for a job
// that is waiting. Staging starts none while a Pod waits on one.
func TestStageYieldsToAPodsGoldenPull(t *testing.T) {
	pools := &poolLister{
		pools:    []unstructured.Unstructured{catalogPool("macos-ber1-26-6-6vcpu", img266, "26.6", "stacked", 0, 0)},
		upcoming: map[string]string{"26.6.stacked": stackedNext},
	}
	goldens := &recordingGoldens{held: heldGoldensOf(img266), awaiting: true}

	stagingPrewarmer(pools, goldens).stage(context.Background())

	if len(goldens.pulled) != 0 {
		t.Fatalf("staged %v while a Pod waited on a pull", goldens.pulled)
	}
}

// On 2026-11-27 hosts sat at 18 to 30% free, under the 30% floor staging
// then kept, and most never staged a release. A stacked release of an Xcode
// the host holds is an overlay of a few GB, and fits there; a whole image
// fits only while it leaves the golden reclaim floor, and refusing it does
// not hold back the overlay after it.
func TestStageSizesTheDiskCheckToThePull(t *testing.T) {
	stage := func(free float64) []string {
		pools := &poolLister{
			pools: []unstructured.Unstructured{
				catalogPool("macos-ber1-26-6-6vcpu", img266, "26.6", "standalone", 0, 0),
				catalogPool("macos-ber1-27-0-6vcpu", img270, "27.0", "stacked", 0, 0),
			},
			upcoming: map[string]string{"26.6.standalone": img266Next, "27.0.stacked": img270Next},
		}
		goldens := &recordingGoldens{held: heldGoldensOf(img266, img270)}
		p := stagingPrewarmer(pools, goldens)
		p.Disk = func() (hostdisk.Stats, error) { return diskAt(free), nil }
		p.stage(context.Background())
		return goldens.pulled
	}

	if got, want := stage(18), []string{img270Next}; !reflect.DeepEqual(got, want) {
		t.Fatalf("at 18%% free staged %v, want only the overlay %v", got, want)
	}
	if got := stage(25); len(got) != 2 {
		t.Fatalf("at 25%% free staged %v, want both images", got)
	}
	if got := stage(defaultGoldenReclaimFreeFloor); len(got) != 0 {
		t.Fatalf("at the reclaim floor staged %v, want nothing", got)
	}
}

// A pool that pins its own image, or an entry naming another repository, is
// not staged.
func TestUpcomingImagesApplyOnlyToCatalogPoolsInTheirRepository(t *testing.T) {
	upcoming := upcomingImages{
		"26.6.stacked":    stackedNext,
		"27.0.standalone": "registry.example.com/other@sha256:270",
	}
	pools, err := listRunnerPools(context.Background(), &poolLister{pools: []unstructured.Unstructured{
		catalogPool("follows", img266, "26.6", "stacked", 0, 0),
		runnerPool("pinned", img266, rackFleet, 0, 0),
		catalogPool("elsewhere", img270, "27.0", "standalone", 0, 0),
		catalogPool("current", stackedNext, "26.6", "stacked", 0, 0),
	}})
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]string{}
	for _, pool := range pools {
		got[pool.Metadata.Name] = upcoming.forPool(pool)
	}
	want := map[string]string{"follows": stackedNext, "pinned": "", "elsewhere": "", "current": ""}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("next images = %v, want %v", got, want)
	}
}

func runnerPodOnHost(name string, labels, annotations map[string]string) corev1.Pod {
	pod := corev1.Pod{}
	pod.Name = name
	pod.Namespace = "tuist-runners"
	pod.Labels = labels
	pod.Annotations = annotations
	pod.Spec.NodeName = "ber1-runner-b01"
	return pod
}

// Staging pulls beside an idle warm runner, at background priority, but not
// beside a job: a pull competes with the job for the host's network, disk and
// CPU.
func TestStageWaitsForTheHostsJobs(t *testing.T) {
	now := time.Date(2026, 10, 22, 19, 0, 0, 0, time.UTC)
	idle := runnerPodOnHost("warm", nil, map[string]string{runnerHeartbeatStateAnnotation: heartbeatStatePolling})
	pools := &poolLister{
		pools:    []unstructured.Unstructured{catalogPool("macos-ber1-26-6-6vcpu", img266, "26.6", "stacked", 0, 0)},
		upcoming: map[string]string{"26.6.stacked": stackedNext},
		pods:     []corev1.Pod{idle},
	}
	goldens := &recordingGoldens{held: heldGoldensOf(img266)}
	p := stagingPrewarmer(pools, goldens)
	p.Now = func() time.Time { return now }

	p.stage(context.Background())
	if want := []string{stackedNext}; !reflect.DeepEqual(goldens.pulled, want) {
		t.Fatalf("staged %v beside an idle warm runner, want %v", goldens.pulled, want)
	}
	if !reflect.DeepEqual(goldens.background, []bool{true}) {
		t.Fatalf("background = %v, want the staged pull at background priority", goldens.background)
	}

	for _, busy := range []corev1.Pod{
		runnerPodOnHost("claimed", map[string]string{runnerPoolOwnerLabel: "tuist"}, nil),
		runnerPodOnHost("heartbeat", nil, map[string]string{runnerHeartbeatStateAnnotation: heartbeatStateClaimed}),
	} {
		goldens := &recordingGoldens{held: heldGoldensOf(img266)}
		pools.pods = []corev1.Pod{idle, busy}
		p := stagingPrewarmer(pools, goldens)
		p.Now = func() time.Time { return now }
		p.stage(context.Background())
		if len(goldens.pulled) != 0 {
			t.Fatalf("staged %v beside %s's job", goldens.pulled, busy.Name)
		}
	}
}

// A host that is never without a job still stages, once staging has waited
// stageJobWaitCap for its jobs.
func TestStagePullsBesideJobsAfterTheWaitCap(t *testing.T) {
	now := time.Date(2026, 10, 22, 19, 0, 0, 0, time.UTC)
	pools := &poolLister{
		pools:    []unstructured.Unstructured{catalogPool("macos-ber1-26-6-6vcpu", img266, "26.6", "stacked", 0, 0)},
		upcoming: map[string]string{"26.6.stacked": stackedNext},
		pods:     []corev1.Pod{runnerPodOnHost("claimed", map[string]string{runnerPoolOwnerLabel: "tuist"}, nil)},
	}
	goldens := &recordingGoldens{held: heldGoldensOf(img266)}
	p := stagingPrewarmer(pools, goldens)
	p.Now = func() time.Time { return now }

	p.stage(context.Background())
	now = now.Add(stageJobWaitCap - time.Minute)
	p.stage(context.Background())
	if len(goldens.pulled) != 0 {
		t.Fatalf("staged %v before the wait cap", goldens.pulled)
	}

	now = now.Add(time.Minute)
	p.stage(context.Background())
	if want := []string{stackedNext}; !reflect.DeepEqual(goldens.pulled, want) {
		t.Fatalf("staged %v after the wait cap, want %v", goldens.pulled, want)
	}
}

// bundlePool is a RunnerPool of an Xcode bundle, as the chart renders it.
func bundlePool(name, image, bundle, variant string, replicas, floor int64) unstructured.Unstructured {
	pool := runnerPool(name, image, rackFleet, replicas, floor)
	pool.SetLabels(map[string]string{xcodeBundleLabel: bundle, runnerImageVariantLabel: variant})
	return pool
}

// A bundle's image holds several Xcodes and is about 105 GB in the registry,
// so staging sizes its pull to that: at 21% free one Xcode's image fits above
// the 15% floor and the bundle does not. A bundle whose pool names a bigger
// bound needs more: at 25% free bundle-27's 140 GiB fits on a 1858 GiB disk
// and 220 GiB does not.
func TestStageSizesBundlePullsToTheBundle(t *testing.T) {
	const bundleNext = "ghcr.io/tuist/tuist-runner@sha256:bundle27next"
	stageWith := func(free float64, pullGiB string) []string {
		bundle := bundlePool("macos-ber1-bundle-27", "ghcr.io/tuist/tuist-runner@sha256:bundle27", "bundle-27", "standalone", 0, 0)
		if pullGiB != "" {
			labels := bundle.GetLabels()
			labels[goldenPullGiBLabel] = pullGiB
			bundle.SetLabels(labels)
		}
		pools := &poolLister{
			pools: []unstructured.Unstructured{
				bundle,
				catalogPool("macos-ber1-26-6-6vcpu", img266, "26.6", "standalone", 0, 0),
			},
			upcoming: map[string]string{"bundle-27.standalone": bundleNext, "26.6.standalone": img266Next},
		}
		goldens := &recordingGoldens{held: heldGoldensOf(img266, "ghcr.io/tuist/tuist-runner@sha256:bundle27")}
		p := stagingPrewarmer(pools, goldens)
		p.Disk = func() (hostdisk.Stats, error) { return diskAt(free), nil }
		p.stage(context.Background())
		return goldens.pulled
	}

	if got, want := stageWith(21, ""), []string{img266Next}; !reflect.DeepEqual(got, want) {
		t.Fatalf("at 21%% free staged %v, want only %v", got, want)
	}
	if got := stageWith(30, ""); len(got) != 2 {
		t.Fatalf("at 30%% free staged %v, want the bundle too", got)
	}
	if got := stageWith(25, ""); len(got) != 2 {
		t.Fatalf("at 25%% free staged %v, want the 140 GiB bundle too", got)
	}
	if got, want := stageWith(25, "220"), []string{img266Next}; !reflect.DeepEqual(got, want) {
		t.Fatalf("at 25%% free staged %v with a 220 GiB bundle, want only %v", got, want)
	}
	if got := stageWith(30, "220"); len(got) != 2 {
		t.Fatalf("at 30%% free staged %v, want the 220 GiB bundle too", got)
	}
}
