package podagent

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/hostdisk"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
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

func TestStagePrewarmsStandaloneBasesBeforeTheirRunnerPublishes(t *testing.T) {
	const base = "ghcr.io/tuist/tuist-runner@sha256:base26"
	const other = "ghcr.io/tuist/tuist-runner@sha256:base27"
	for _, tc := range []struct {
		name        string
		budget      string
		held        []string
		want        []string
		wantGoldens int
	}{
		{"budget selects the warm line even without a held golden", "1", nil, []string{base}, 1},
		{"zero budget", "0", []string{img266, img270}, nil, 0},
		{"without a budget only served lines", "", []string{img270}, []string{other}, 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			pools := &poolLister{
				pools: []unstructured.Unstructured{
					bundlePool("warm", img266, "bundle-26", "stacked", 1, 1),
					bundlePool("warm-12vcpu", img266, "bundle-26", "stacked", 0, 0),
					bundlePool("other", img270, "bundle-27", "stacked", 0, 0),
					catalogPool("standalone", img261, "26.1", "standalone", 0, 0),
				},
				bases: map[string]string{"bundle-26.stacked": base, "bundle-27.stacked": other, "26.1.standalone": base},
			}
			if tc.budget != "" {
				pools.budgets = map[string]string{rackFleet: tc.budget}
			}
			goldens := &recordingGoldens{held: heldGoldensOf(tc.held...)}
			p := stagingPrewarmer(pools, goldens)
			p.stage(context.Background())
			if !reflect.DeepEqual(goldens.bases, tc.want) || len(goldens.pulled) != tc.wantGoldens {
				t.Fatalf("prewarmed bases %v, want %v (goldens %v)", goldens.bases, tc.want, goldens.pulled)
			}
			// A cached base is not pulled again on the next staging pass.
			goldens.cached = map[string]bool{base: true, other: true}
			goldens.bases = nil
			p.stage(context.Background())
			if len(goldens.bases) != 0 {
				t.Fatalf("re-pulled cached bases %v", goldens.bases)
			}
		})
	}
}

// On release 0.86.5, hosts that pulled bundle-27's runner image before its new
// base pulled it whole in about an hour; the base first took minutes. While
// the image cache still fetches the base, the runner image waits: asking for
// it started a second download of the base's layers. A runner image whose
// base the host holds keeps its place, and the staging label is up only
// during a pull.
func TestStagePullsAMissingBaseBeforeItsRunnerImage(t *testing.T) {
	const base27 = "ghcr.io/tuist/tuist-runner@sha256:base27next"
	const bundle27Next = "ghcr.io/tuist/tuist-runner@sha256:bundle27next"
	for _, tc := range []struct {
		name string
		err  error
		want []string
	}{
		{"cached base", nil, []string{stackedNext, base27, bundle27Next}},
		{"base still fetching", errMirrorSyncing, []string{stackedNext, base27}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			pools := &poolLister{
				pools: []unstructured.Unstructured{
					catalogPool("macos-ber1-26-6-6vcpu", img266, "26.6", "stacked", 1, 1),
					bundlePool("macos-ber1-bundle-27", img270, "bundle-27", "stacked", 0, 0),
				},
				upcoming: map[string]string{"26.6.stacked": stackedNext, "bundle-27.stacked": bundle27Next},
				bases:    map[string]string{"bundle-27.stacked": base27},
			}
			goldens := &recordingGoldens{held: heldGoldensOf(img266, img270), err: map[string]error{base27: tc.err}}
			p := stagingPrewarmer(pools, goldens)
			var during []map[string]string
			goldens.onPull = func() {
				labels, _ := p.StagingNodeLabels(context.Background())
				during = append(during, labels)
			}

			p.stage(context.Background())

			if !reflect.DeepEqual(goldens.order, tc.want) {
				t.Fatalf("pulled %v, want %v", goldens.order, tc.want)
			}
			for _, labels := range during {
				if labels[StagingPullLabel] != "true" {
					t.Fatalf("Node labels during a staging pull %v, want %s", labels, StagingPullLabel)
				}
			}
			if after, _ := p.StagingNodeLabels(context.Background()); len(after) != 0 {
				t.Fatalf("Node labels after staging %v, want none", after)
			}
		})
	}
}

func TestStageBasePrewarmKeepsColdDiskAndJobSafeguards(t *testing.T) {
	const base = "ghcr.io/tuist/tuist-runner@sha256:base26"
	pool := bundlePool("warm", img266, "bundle-26", "stacked", 1, 1)
	labels := pool.GetLabels()
	labels[goldenPullGiBLabel] = "220"
	pool.SetLabels(labels)
	for _, tc := range []struct {
		name     string
		free     float64
		busy     bool
		awaiting bool
		want     bool
	}{
		{"full base does not fit though an overlay would", 25, false, false, false},
		{"full base fits", 30, false, false, true},
		{"a Pod is waiting", 30, false, true, false},
		{"a job is running", 30, true, false, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			pools := &poolLister{pools: []unstructured.Unstructured{pool}, bases: map[string]string{"bundle-26.stacked": base}}
			if tc.busy {
				pools.pods = []corev1.Pod{runnerPodOnHost("job", map[string]string{runnerPoolOwnerLabel: "tuist"}, nil)}
			}
			goldens := &recordingGoldens{held: heldGoldensOf(img266), awaiting: tc.awaiting}
			p := stagingPrewarmer(pools, goldens)
			p.Disk = func() (hostdisk.Stats, error) { return diskAt(tc.free), nil }
			p.stage(context.Background())
			if got := len(goldens.bases) == 1; got != tc.want {
				t.Fatalf("prewarmed %v, want pull=%v", goldens.bases, tc.want)
			}
			if tc.want && !reflect.DeepEqual(goldens.background, []bool{true}) {
				t.Fatal("base pull did not run in the background")
			}
		})
	}
}

func TestStageBaseNoSpaceDoesNotReclaimServingImages(t *testing.T) {
	dir := t.TempDir()
	golden := goldenVMName(img266)
	marker := filepath.Join(dir, golden)
	if err := os.WriteFile(marker, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	bin := filepath.Join(dir, "tart")
	body := fmt.Sprintf(`#!/bin/sh
case "$1" in
  list) printf '%%s' '[{"Name":%q,"Source":"local"},{"Name":%q,"Source":"OCI"}]' ;;
  pull) echo 'No space left on device' >&2; exit 1 ;;
  delete) rm -f %q/"$2" ;;
esac
`, golden, img266, dir)
	if err := os.WriteFile(bin, []byte(body), 0o755); err != nil {
		t.Fatal(err)
	}
	pools := &poolLister{
		pools: []unstructured.Unstructured{bundlePool("warm", img266, "bundle-26", "stacked", 1, 1)},
		bases: map[string]string{"bundle-26.stacked": "ghcr.io/tuist/tuist-runner@sha256:base26"},
	}
	cli := &tart.Client{Binary: bin}
	r := &Reconciler{Tart: cli, GC: &Collector{
		K8s: pools, Tart: cli, Fleet: rackFleet, HostDisk: plentyOfDisk,
		IsRunning: func(context.Context, string) (bool, error) { return false, nil },
	}}
	p := &Prewarmer{K8s: pools, Goldens: r, Fleet: rackFleet, Disk: plentyOfDisk}
	p.stage(context.Background())
	if _, err := os.Stat(marker); err != nil {
		t.Fatalf("speculative base prewarm reclaimed the serving golden: %v", err)
	}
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

// A held line stages the image its hold names, even after a release run
// wrote another image under the line's key; a hold without an image, or an
// annotation that does not parse, leaves the key as written.
func TestHeldLineStagesTheHoldsImageOverTheReleasesKey(t *testing.T) {
	release := corev1.ConfigMap{Data: map[string]string{"26.6.stacked": img266, "27.0.standalone": img270}}
	release.SetAnnotations(map[string]string{heldLinesAnnotation: `{"26.6.stacked": {"image": "` + stackedNext + `", "reason": "rollback"}, "27.0.standalone": {"reason": "file hold"}}`})
	garbled := corev1.ConfigMap{}
	garbled.SetAnnotations(map[string]string{heldLinesAnnotation: "not json"})

	got := upcomingFrom([]corev1.ConfigMap{release, garbled})
	if want := (upcomingImages{"26.6.stacked": stackedNext, "27.0.standalone": img270}); !reflect.DeepEqual(got, want) {
		t.Fatalf("upcoming = %v, want %v", got, want)
	}
	pools, err := listRunnerPools(context.Background(), &poolLister{pools: []unstructured.Unstructured{
		catalogPool("held", img266, "26.6", "stacked", 0, 0),
	}})
	if err != nil {
		t.Fatal(err)
	}
	if next := got.forPool(pools[0]); next != stackedNext {
		t.Fatalf("held pool moves to %q next, want the hold's %q", next, stackedNext)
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

// Anyone able to create a ConfigMap in the runner namespace could otherwise
// name images by carrying an announcement label; only the writers' own
// ConfigMaps count.
func TestImageAnnouncementsReadOnlyTheAnnouncersConfigMaps(t *testing.T) {
	scheme := runtime.NewScheme()
	_ = corev1.AddToScheme(scheme)
	cm := func(name, label, key, image string) *corev1.ConfigMap {
		return &corev1.ConfigMap{
			ObjectMeta: metav1.ObjectMeta{Namespace: "tuist-runners", Name: name, Labels: map[string]string{label: "true"}},
			Data:       map[string]string{key: image},
		}
	}
	// A rogue ConfigMap could also name an image through the held-lines annotation.
	rogueHold := cm("zz-rogue", upcomingImagesLabel, "27.0.standalone", "ghcr.io/tuist/tuist-runner@sha256:rogue")
	rogueHold.Annotations = map[string]string{heldLinesAnnotation: `{"26.6.standalone": {"image": "ghcr.io/tuist/tuist-runner@sha256:rogue"}}`}
	k := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
		cm("tuist-upcoming-runner-images", upcomingImagesLabel, "26.6.standalone", "ghcr.io/tuist/tuist-runner@sha256:good"),
		rogueHold,
		cm("tuist-upcoming-runner-bases", upcomingBasesLabel, "27.0.stacked", "ghcr.io/tuist/tuist-runner@sha256:base"),
		cm("aa-rogue", upcomingBasesLabel, "26.6.stacked", "ghcr.io/tuist/tuist-runner@sha256:rogue"),
	).Build()

	images, err := listUpcomingImages(context.Background(), k, "tuist-runners")
	if err != nil {
		t.Fatal(err)
	}
	if want := (upcomingImages{"26.6.standalone": "ghcr.io/tuist/tuist-runner@sha256:good"}); !reflect.DeepEqual(images, want) {
		t.Fatalf("images %v, want %v", images, want)
	}
	bases, err := listImageAnnouncements(context.Background(), k, "tuist-runners", upcomingBasesLabel)
	if err != nil {
		t.Fatal(err)
	}
	if want := (upcomingImages{"27.0.stacked": "ghcr.io/tuist/tuist-runner@sha256:base"}); !reflect.DeepEqual(bases, want) {
		t.Fatalf("bases %v, want %v", bases, want)
	}
}
