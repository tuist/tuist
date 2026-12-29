package podagent

import (
	"context"
	"errors"
	"reflect"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/labels"
	"sigs.k8s.io/controller-runtime/pkg/client"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/hostdisk"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
)

const (
	img266 = "ghcr.io/tuist/tuist-runner@sha256:266"
	img270 = "ghcr.io/tuist/tuist-runner@sha256:270"
	img261 = "ghcr.io/tuist/tuist-runner@sha256:261"
)

func runnerPool(name, image, fleet string, replicas, floor int64) unstructured.Unstructured {
	spec := map[string]any{
		"image":         image,
		"os":            "darwin",
		"fleetSelector": fleet,
		"replicas":      replicas,
	}
	if floor >= 0 {
		spec["autoscaling"] = map[string]any{"enabled": true, "minWarmPoolFloor": floor, "maxReplicas": int64(18)}
	}
	u := unstructured.Unstructured{Object: map[string]any{
		"apiVersion": "tuist.dev/v1alpha1",
		"kind":       "RunnerPool",
		"spec":       spec,
	}}
	u.SetName(name)
	return u
}

type poolLister struct {
	pools []unstructured.Unstructured
	err   error
	// upcoming is the data of the upcoming runner images ConfigMap.
	upcoming    map[string]string
	upcomingErr error
	// budgets is the data of the golden budgets ConfigMap, keyed by fleet.
	budgets map[string]string
	bases   map[string]string
	// pods are the Pods on this host.
	pods []corev1.Pod
}

func (l *poolLister) Get(context.Context, client.ObjectKey, client.Object, ...client.GetOption) error {
	return errors.New("unexpected Get")
}

func (l *poolLister) List(_ context.Context, list client.ObjectList, opts ...client.ListOption) error {
	if l.err != nil {
		return l.err
	}
	if cms, ok := list.(*corev1.ConfigMapList); ok {
		selector := (&client.ListOptions{}).ApplyOptions(opts).LabelSelector
		if selector != nil && selector.Matches(labels.Set{upcomingBasesLabel: "true"}) {
			if l.bases != nil {
				cm := corev1.ConfigMap{Data: l.bases}
				cm.SetName("tuist-upcoming-runner-bases")
				cms.Items = append(cms.Items, cm)
			}
			return nil
		}
		if selector != nil && selector.Matches(labels.Set{goldenBudgetsLabel: "true"}) {
			if l.budgets != nil {
				cms.Items = append(cms.Items, corev1.ConfigMap{Data: l.budgets})
			}
			return nil
		}
		return l.listUpcoming(cms)
	}
	if pods, ok := list.(*corev1.PodList); ok {
		pods.Items = append(pods.Items, l.pods...)
		return nil
	}
	ul, ok := list.(*unstructured.UnstructuredList)
	if !ok {
		return errors.New("prewarmer must list RunnerPools as unstructured")
	}
	if gvk := ul.GroupVersionKind(); gvk != runnerPoolListGVK {
		return errors.New("unexpected kind " + gvk.String())
	}
	ul.Items = append(ul.Items, l.pools...)
	return nil
}

type recordingGoldens struct {
	pulled []string
	bases  []string
	// order is every pull, runner images and bases, in the order it ran.
	order  []string
	cached map[string]bool
	err    map[string]error
	// held names the goldens on disk, and awaiting whether a Pod waits on
	// a pull.
	held     map[string]struct{}
	awaiting bool
	// background records, per pull, whether it ran at background priority.
	background []bool
	// onPull runs after each pull, standing in for the disk it consumes.
	onPull func()
}

func (g *recordingGoldens) ensureGolden(ctx context.Context, image string) (string, bool, error) {
	g.pulled = append(g.pulled, image)
	g.order = append(g.order, image)
	g.background = append(g.background, tart.IsInBackground(ctx))
	if g.onPull != nil {
		g.onPull()
	}
	if err := g.err[image]; err != nil {
		return "", false, err
	}
	return goldenVMName(image), true, nil
}

func (g *recordingGoldens) heldGoldens(context.Context) (map[string]struct{}, error) {
	return g.held, nil
}

func (g *recordingGoldens) prewarmBase(ctx context.Context, image string) error {
	g.bases = append(g.bases, image)
	g.order = append(g.order, image)
	g.background = append(g.background, tart.IsInBackground(ctx))
	return g.err[image]
}

func (g *recordingGoldens) uncachedBases(_ context.Context, bases []string) ([]string, error) {
	var missing []string
	for _, base := range bases {
		if !g.cached[base] {
			missing = append(missing, base)
		}
	}
	return missing, nil
}

func (g *recordingGoldens) podsAwaitGolden() bool { return g.awaiting }

type fakeGate struct {
	held     bool
	err      error
	released bool
}

func (g *fakeGate) Wait(context.Context) (bool, error) { return g.held, g.err }
func (g *fakeGate) Release()                           { g.released = true }

// rackDiskBytes is a rack host's root volume (a 2 TB Mac mini, as APFS
// reports it).
const rackDiskBytes = 1858 << 30

// diskAt is a rack host's root volume at percent free.
func diskAt(percent float64) hostdisk.Stats {
	return hostdisk.Stats{TotalBytes: rackDiskBytes, FreeBytes: uint64(percent / 100 * rackDiskBytes)}
}

func plentyOfDisk() (hostdisk.Stats, error) { return diskAt(80), nil }

// The rack catalog on 2026-10-14: 26.6 keeps a warm runner, 27.0 is in
// demand, 26.1 wants nothing, and other fleets' pools are not this host's.
func rackCatalog() []unstructured.Unstructured {
	return []unstructured.Unstructured{
		runnerPool("macos-ber1-26-1-6vcpu", img261, "tuist-tuist-rack-fleet", 0, 0),
		runnerPool("macos-ber1-27-0-6vcpu", img270, "tuist-tuist-rack-fleet", 3, 0),
		runnerPool("macos-ber1-26-6-6vcpu", img266, "tuist-tuist-rack-fleet", 1, 1),
		runnerPool("macos-ber1-26-6-12vcpu", img266, "tuist-tuist-rack-fleet", 0, 0),
		runnerPool("ber1", img266, "tuist-tuist-rack-fleet", 0, 0),
		runnerPool("macos-26-6-rented", "ghcr.io/tuist/tuist-runner@sha256:rented", "tuist-tuist-runners-fleet", 4, 2),
	}
}

func TestPrewarmerPullsWarmFloorsThenDemandBeforeReleasing(t *testing.T) {
	goldens := &recordingGoldens{}
	gate := &fakeGate{held: true}
	p := &Prewarmer{
		K8s:     &poolLister{pools: rackCatalog()},
		Goldens: goldens,
		Gate:    gate,
		Fleet:   "tuist-tuist-rack-fleet",
		Disk:    plentyOfDisk,
	}

	if err := p.Start(context.Background()); err != nil {
		t.Fatalf("Start: %v", err)
	}
	if want := []string{img266, img270}; !reflect.DeepEqual(goldens.pulled, want) {
		t.Fatalf("pulled %v, want %v", goldens.pulled, want)
	}
	if !gate.released {
		t.Fatal("the gate was not released after the prewarm")
	}
}

// A registered host is serving already; pulling every in-demand image on
// every host at once is what golden affinity exists to avoid.
func TestPrewarmerLeavesAnAlreadyRegisteredHostAlone(t *testing.T) {
	goldens := &recordingGoldens{}
	gate := &fakeGate{held: false}
	p := &Prewarmer{K8s: &poolLister{pools: rackCatalog()}, Goldens: goldens, Gate: gate, Fleet: "tuist-tuist-rack-fleet", Disk: plentyOfDisk}

	_ = p.Start(context.Background())

	if len(goldens.pulled) != 0 {
		t.Fatalf("pulled %v on a host that was already registered", goldens.pulled)
	}
	if !gate.released {
		t.Fatal("gate not released")
	}
}

func TestPrewarmerStopsAtTheDiskFloor(t *testing.T) {
	free := 80.0
	goldens := &recordingGoldens{onPull: func() { free = prewarmMinFreePercent - 1 }}
	gate := &fakeGate{held: true}
	p := &Prewarmer{
		K8s:     &poolLister{pools: rackCatalog()},
		Goldens: goldens,
		Gate:    gate,
		Fleet:   "tuist-tuist-rack-fleet",
		Disk:    func() (hostdisk.Stats, error) { return diskAt(free), nil },
	}

	_ = p.Start(context.Background())

	if want := []string{img266}; !reflect.DeepEqual(goldens.pulled, want) {
		t.Fatalf("pulled %v, want only %v before the disk floor", goldens.pulled, want)
	}
	if !gate.released {
		t.Fatal("stopping on disk must still release the gate")
	}
}

func TestPrewarmerReleasesWhenAPullOrTheListFails(t *testing.T) {
	goldens := &recordingGoldens{err: map[string]error{img266: errors.New("tart pull: registry 503")}}
	gate := &fakeGate{held: true}
	p := &Prewarmer{K8s: &poolLister{pools: rackCatalog()}, Goldens: goldens, Gate: gate, Fleet: "tuist-tuist-rack-fleet", Disk: plentyOfDisk}
	if err := p.Start(context.Background()); err != nil {
		t.Fatalf("Start returned %v; a Runnable error would stop the whole kubelet", err)
	}
	if want := []string{img266, img270}; !reflect.DeepEqual(goldens.pulled, want) {
		t.Fatalf("pulled %v, want the next image tried after a failed pull", goldens.pulled)
	}
	if !gate.released {
		t.Fatal("gate not released after a failed pull")
	}

	gate = &fakeGate{held: true}
	p = &Prewarmer{K8s: &poolLister{err: errors.New("no matches for kind RunnerPool")}, Goldens: &recordingGoldens{}, Gate: gate, Fleet: "f", Disk: plentyOfDisk}
	if err := p.Start(context.Background()); err != nil {
		t.Fatalf("Start: %v", err)
	}
	if !gate.released {
		t.Fatal("gate not released when RunnerPools cannot be listed")
	}
}

func TestPrewarmImagesIgnoresLinuxPools(t *testing.T) {
	linux := runnerPool("linux", "ghcr.io/tuist/linux-runner:1", "tuist-tuist-rack-fleet", 4, 1)
	linux.Object["spec"].(map[string]any)["os"] = "linux"

	p := &Prewarmer{K8s: &poolLister{pools: []unstructured.Unstructured{linux}}, Fleet: "tuist-tuist-rack-fleet"}
	images, err := p.images(context.Background())
	if err != nil {
		t.Fatalf("images: %v", err)
	}
	if len(images) != 0 {
		t.Fatalf("images = %v, want none from a Linux pool", images)
	}
}

// syncingGoldens answers errMirrorSyncing for an image a set number of
// times before materialising it, the way a Reconciler does while the rack's
// image cache fetches the image.
type syncingGoldens struct {
	recordingGoldens
	syncs map[string]int
}

func (g *syncingGoldens) ensureGolden(ctx context.Context, image string) (string, bool, error) {
	if g.syncs[image] > 0 {
		g.syncs[image]--
		g.pulled = append(g.pulled, image)
		return "", false, errMirrorSyncing
	}
	return g.recordingGoldens.ensureGolden(ctx, image)
}

// An image the rack's image cache is still fetching is waited for, not
// skipped: skipping it would let Pods onto the host to wait on that fetch.
func TestPrewarmerWaitsForAnImageTheCacheIsFetching(t *testing.T) {
	goldens := &syncingGoldens{syncs: map[string]int{img266: 2}}
	gate := &fakeGate{held: true}
	p := &Prewarmer{K8s: &poolLister{pools: rackCatalog()}, Goldens: goldens, Gate: gate, Fleet: "tuist-tuist-rack-fleet", Disk: plentyOfDisk, SyncRetry: time.Millisecond}
	if err := p.Start(context.Background()); err != nil {
		t.Fatalf("Start: %v", err)
	}
	if want := []string{img266, img266, img266, img270}; !reflect.DeepEqual(goldens.pulled, want) {
		t.Fatalf("pulled %v, want 26.6 asked for until the cache had it, then 27.0", goldens.pulled)
	}
	if !gate.released {
		t.Fatal("gate not released")
	}
}

func (l *poolLister) listUpcoming(list *corev1.ConfigMapList) error {
	if l.upcomingErr != nil {
		return l.upcomingErr
	}
	if l.upcoming != nil {
		cm := corev1.ConfigMap{Data: l.upcoming}
		cm.SetName("tuist-upcoming-runner-images")
		cm.SetLabels(map[string]string{upcomingImagesLabel: "true"})
		list.Items = append(list.Items, cm)
	}
	return nil
}
