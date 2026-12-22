package main

import (
	"context"
	"errors"
	"testing"

	containerd "github.com/containerd/containerd/v2/client"
	"google.golang.org/grpc"
	runtimeapi "k8s.io/cri-api/pkg/apis/runtime/v1"
)

type fakeUnpack struct {
	runtimeapi.RuntimeServiceClient
	containerd.Image
	config   string
	unpacked map[string]bool
}

func (f *fakeUnpack) Status(_ context.Context, r *runtimeapi.StatusRequest, _ ...grpc.CallOption) (*runtimeapi.StatusResponse, error) {
	if !r.Verbose {
		return &runtimeapi.StatusResponse{}, nil
	}
	return &runtimeapi.StatusResponse{Info: map[string]string{"config": f.config}}, nil
}

func (f *fakeUnpack) GetImage(context.Context, string) (containerd.Image, error) { return f, nil }

func (f *fakeUnpack) IsUnpacked(_ context.Context, snapshotter string) (bool, error) {
	return f.unpacked[snapshotter], nil
}

func (f *fakeUnpack) Unpack(_ context.Context, snapshotter string, _ ...containerd.UnpackOpt) error {
	f.unpacked[snapshotter] = true
	return nil
}

func TestKataUnpack(t *testing.T) {
	const block = `{"containerd":{"runtimes":{"runc":{"snapshotter":""},"kata-qemu":{"snapshotter":"devmapper"}}}}`
	const shared = `{"containerd":{"runtimes":{"runc":{"snapshotter":""},"kata-qemu":{"snapshotter":""}}}}`
	for name, tc := range map[string]struct {
		config   string
		already  bool
		free     float64
		poolErr  error
		decision string
		unpacked bool
	}{
		"room in the pool":             {config: block, free: 40, decision: "unpacked", unpacked: true},
		"pool running low":             {config: block, free: 39.9, decision: "no_pool_space"},
		"pool unreadable":              {config: block, free: 100, poolErr: errors.New("no pool")},
		"already unpacked":             {config: block, already: true, free: 10, unpacked: true},
		"handler on the default store": {config: shared, free: 100},
	} {
		t.Run(name, func(t *testing.T) {
			f := &fakeUnpack{config: tc.config, unpacked: map[string]bool{"devmapper": tc.already}}
			u := &kataUnpack{runtime: f, images: f, poolFree: func(context.Context) (float64, error) { return tc.free, tc.poolErr }}
			decision, err := u.unpack(context.Background(), listedA)
			if decision != tc.decision || !errors.Is(err, tc.poolErr) {
				t.Errorf("unpack = %q, %v, want %q, %v", decision, err, tc.decision, tc.poolErr)
			}
			if f.unpacked["devmapper"] != tc.unpacked || len(f.unpacked) != 1 {
				t.Errorf("unpacked into %v, want devmapper = %v only", f.unpacked, tc.unpacked)
			}
		})
	}
}

func TestThinPoolFreePercent(t *testing.T) {
	// The first count is metadata, the second data.
	free, err := thinPoolFreePercent("0 251658240 thin-pool 812 9000/524288 1474560/1966080 - rw no_discard_passdown queue_if_no_space - 1024\n")
	if err != nil || free != 25 {
		t.Errorf("free = %v, %v, want 25", free, err)
	}
	for _, status := range []string{"", "0 251658240 thin-pool Fail", "0 8 linear 7:0 0 extra"} {
		if free, err := thinPoolFreePercent(status); err == nil {
			t.Errorf("status %q read as %v%% free, want an error", status, free)
		}
	}
}
