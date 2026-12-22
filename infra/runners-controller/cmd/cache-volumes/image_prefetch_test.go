package main

import (
	"context"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"testing"
	"time"

	imagesapi "github.com/containerd/containerd/api/services/images/v1"
	"google.golang.org/grpc"
	"google.golang.org/grpc/metadata"
	runtimeapi "k8s.io/cri-api/pkg/apis/runtime/v1"
)

// fakeImages is containerd's image store and its CRI view of it in one: a
// record per name with its labels.
type fakeImages struct {
	runtimeapi.ImageServiceClient
	imagesapi.ImagesClient
	t       *testing.T
	labels  map[string]map[string]string
	pulled  []string
	handler map[string]string
	auth    map[string]string
	// unpacked maps each image handed to unpack to whether it was pinned then.
	unpacked map[string]bool
}

func (f *fakeImages) namespaced(ctx context.Context) {
	f.t.Helper()
	md, _ := metadata.FromOutgoingContext(ctx)
	if got := md.Get("containerd-namespace"); len(got) != 1 || got[0] != "k8s.io" {
		f.t.Fatalf("containerd namespace = %v, want k8s.io, where the kubelet's images live", got)
	}
}

func (f *fakeImages) ImageStatus(_ context.Context, r *runtimeapi.ImageStatusRequest, _ ...grpc.CallOption) (*runtimeapi.ImageStatusResponse, error) {
	if _, ok := f.labels[r.Image.Image]; !ok {
		return &runtimeapi.ImageStatusResponse{}, nil
	}
	return &runtimeapi.ImageStatusResponse{Image: &runtimeapi.Image{Id: r.Image.Image}}, nil
}

func (f *fakeImages) PullImage(_ context.Context, r *runtimeapi.PullImageRequest, _ ...grpc.CallOption) (*runtimeapi.PullImageResponse, error) {
	f.pulled = append(f.pulled, r.Image.Image)
	f.handler[r.Image.Image] = r.SandboxConfig.GetAnnotations()["io.containerd.cri.runtime-handler"]
	f.auth[r.Image.Image] = r.Auth.GetAuth()
	f.labels[r.Image.Image] = map[string]string{}
	return &runtimeapi.PullImageResponse{ImageRef: r.Image.Image}, nil
}

func (f *fakeImages) List(ctx context.Context, r *imagesapi.ListImagesRequest, _ ...grpc.CallOption) (*imagesapi.ListImagesResponse, error) {
	f.namespaced(ctx)
	if len(r.Filters) != 1 || r.Filters[0] != `labels."dev.tuist.runner-image-prefetch"` {
		f.t.Fatalf("filters = %q, want only the agent's mark", r.Filters)
	}
	var images []*imagesapi.Image
	for name, labels := range f.labels {
		if _, ok := labels[prefetchImageLabel]; ok {
			images = append(images, &imagesapi.Image{Name: name})
		}
	}
	return &imagesapi.ListImagesResponse{Images: images}, nil
}

func (f *fakeImages) Get(ctx context.Context, r *imagesapi.GetImageRequest, _ ...grpc.CallOption) (*imagesapi.GetImageResponse, error) {
	f.namespaced(ctx)
	labels := map[string]string{}
	for k, v := range f.labels[r.Name] {
		labels[k] = v
	}
	return &imagesapi.GetImageResponse{Image: &imagesapi.Image{Name: r.Name, Labels: labels}}, nil
}

// Update applies containerd's masked-label semantics: a masked label the
// update leaves unset is deleted, and labels outside the mask are kept.
func (f *fakeImages) Update(ctx context.Context, r *imagesapi.UpdateImageRequest, _ ...grpc.CallOption) (*imagesapi.UpdateImageResponse, error) {
	f.namespaced(ctx)
	stored := f.labels[r.Image.Name]
	for _, path := range r.UpdateMask.GetPaths() {
		key := path[len("labels."):]
		if v, ok := r.Image.Labels[key]; ok {
			stored[key] = v
		} else {
			delete(stored, key)
		}
	}
	return &imagesapi.UpdateImageResponse{}, nil
}

func (f *fakeImages) pinned(name string) bool {
	return f.labels[name][pinnedImageLabel] == pinnedImageValue
}

const (
	listedA = "ghcr.io/acme/a@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	listedB = "ghcr.io/acme/b@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	dropped = "ghcr.io/acme/old@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
	foreign = "registry.k8s.io/pause@sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
	built   = "images.tuist.dev/acme/web@sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
)

func newPrefetch(t *testing.T, free float64) (*imagePrefetch, *fakeImages) {
	f := &fakeImages{t: t, handler: map[string]string{}, auth: map[string]string{}, unpacked: map[string]bool{}, labels: map[string]map[string]string{
		// Present but unpinned, as the kubelet leaves an image a job pulled.
		listedB: {},
		// Pinned by this agent before the list dropped it.
		dropped: {pinnedImageLabel: pinnedImageValue, prefetchImageLabel: "true"},
		// Pinned by containerd itself; never the agent's to release.
		foreign: {pinnedImageLabel: pinnedImageValue},
	}}
	return &imagePrefetch{
		cri: f, containerd: f, minFreePercent: 40, budget: time.Minute,
		freePercent: func() (float64, error) { return free, nil },
		unpack: func(_ context.Context, ref string) (string, error) {
			f.unpacked[ref] = f.pinned(ref)
			return "unpacked", nil
		},
		logger: slog.New(slog.NewTextHandler(io.Discard, nil)),
	}, f
}

func TestImagePrefetchPullsIntoKataAndPinsWhatIsListed(t *testing.T) {
	p, f := newPrefetch(t, 55)
	p.sync(context.Background(), []string{listedA, listedB})

	if len(f.pulled) != 1 || f.pulled[0] != listedA {
		t.Fatalf("pulled %v, want only the absent %s", f.pulled, listedA)
	}
	if f.handler[listedA] != "kata-qemu" {
		t.Errorf("pull runtime handler = %q, want kata-qemu as the Pod's own pull names", f.handler[listedA])
	}
	for _, ref := range []string{listedA, listedB} {
		if !f.pinned(ref) || f.labels[ref][prefetchImageLabel] != "true" {
			t.Errorf("%s labels = %v, want pinned and marked so the kubelet's 6h age GC skips it", ref, f.labels[ref])
		}
	}
	// An image a job left behind may never have been unpacked for Kata, and an
	// unpinned one can be collected mid-unpack.
	if len(f.unpacked) != 2 || !f.unpacked[listedA] || !f.unpacked[listedB] {
		t.Errorf("unpacked (pinned first?) = %v, want both listed images, each already pinned", f.unpacked)
	}
	if f.pinned(dropped) || len(f.labels[dropped]) != 0 {
		t.Errorf("dropped image labels = %v, want the agent's pin released", f.labels[dropped])
	}
	if !f.pinned(foreign) {
		t.Error("released a pin the agent did not place")
	}
}

func TestImagePrefetchPullsTuistBuiltImagesWithTheFleetCredentialOnly(t *testing.T) {
	p, f := newPrefetch(t, 55)
	p.authFile = filepath.Join(t.TempDir(), ".dockerconfigjson")
	if err := os.WriteFile(p.authFile, []byte(`{"auths":{"images.tuist.dev":{"auth":"ZmxlZXQ6cHc="}}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	p.sync(context.Background(), []string{built, listedA})

	if f.auth[built] != "ZmxlZXQ6cHc=" {
		t.Errorf("registry image pulled with auth %q, want the fleet credential", f.auth[built])
	}
	if f.auth[listedA] != "" {
		t.Errorf("public image pulled with auth %q, want none sent to another registry", f.auth[listedA])
	}
	if !f.pinned(built) || !f.pinned(listedA) {
		t.Error("did not pin both pulled images")
	}
}

func TestImagePrefetchStopsPullingThenReleasesAsTheDiskFills(t *testing.T) {
	// Under the threshold but within five points: what is held stays pinned,
	// nothing new is pulled.
	p, f := newPrefetch(t, 37)
	f.labels[listedB] = map[string]string{pinnedImageLabel: pinnedImageValue, prefetchImageLabel: "true"}
	p.sync(context.Background(), []string{listedA, listedB})
	if len(f.pulled) != 0 {
		t.Fatalf("pulled %v at 37%% free, want nothing under the 40%% threshold", f.pulled)
	}
	if _, ok := f.unpacked[listedA]; ok {
		t.Error("unpacked an image it did not pull")
	}
	if !f.pinned(listedB) {
		t.Error("released a listed image within the hysteresis band")
	}

	// Five points under: every pin of the agent's goes, so the kubelet's
	// space GC can reclaim them before the disk guard holds the node.
	p.freePercent = func() (float64, error) { return 34, nil }
	p.sync(context.Background(), []string{listedA, listedB})
	if f.pinned(listedB) {
		t.Error("kept a pin at 34% free, want every agent pin released")
	}
	if !f.pinned(foreign) {
		t.Error("released a pin the agent did not place")
	}
}

func TestImagePrefetchOffReleasesItsPins(t *testing.T) {
	p, f := newPrefetch(t, 90)
	f.labels[listedB] = map[string]string{pinnedImageLabel: pinnedImageValue, prefetchImageLabel: "true"}
	p.minFreePercent = 0
	p.sync(context.Background(), []string{listedA, listedB})
	if len(f.pulled) != 0 {
		t.Fatalf("pulled %v with the threshold at 0", f.pulled)
	}
	if f.pinned(listedB) || f.pinned(dropped) {
		t.Error("kept a pin with the threshold at 0, want turning it off to release every agent pin")
	}
	if !f.pinned(foreign) {
		t.Error("released a pin the agent did not place")
	}
}
