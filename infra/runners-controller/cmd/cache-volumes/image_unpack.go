package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os/exec"
	"strconv"
	"strings"

	containerd "github.com/containerd/containerd/v2/client"
	runtimeapi "k8s.io/cri-api/pkg/apis/runtime/v1"

	"github.com/tuist/tuist/infra/runners-controller/internal/podtemplate"
)

const (
	// kataThinPool is the devmapper pool cluster-api-provider-tuist creates for
	// Kata rootfs (kataDevmapperPool in controllers/linux/kata_block_rootfs.go).
	kataThinPool = "tuist-kata-pool"
	// kataPoolMinFreePercent is the free share of the thin pool below which
	// nothing is unpacked ahead. The pool is 60 to 120 GiB, holds about 4 GiB
	// per running VM and breaks every Kata container on the host when it fills,
	// and an unpacked runner image takes about 6 GiB of it. /data's free space
	// says nothing about it: its file is preallocated.
	kataPoolMinFreePercent = 40
)

// kataUnpack unpacks a pulled image into the snapshotter the kata-qemu handler
// creates its containers on, which the image's first Pod on a host otherwise
// spends 36 to 41 s on (production, 2026-12). It runs the same client code
// containerd's CRI runs then, so that Pod finds the snapshots and skips it.
// The snapshots live as long as the image: containerd's garbage collector
// reaches them from the image's config.
type kataUnpack struct {
	runtime runtimeapi.RuntimeServiceClient
	images  interface {
		GetImage(ctx context.Context, ref string) (containerd.Image, error)
	}
	poolFree func(context.Context) (float64, error)
}

// unpack returns what it decided: "unpacked", "no_pool_space", or "" when there
// is nothing to do.
func (u *kataUnpack) unpack(ctx context.Context, ref string) (string, error) {
	snapshotter, err := u.snapshotter(ctx)
	if err != nil || snapshotter == "" {
		return "", err
	}
	image, err := u.images.GetImage(ctx, ref)
	if err != nil {
		return "", err
	}
	if done, err := image.IsUnpacked(ctx, snapshotter); err != nil || done {
		return "", err
	}
	if snapshotter == "devmapper" {
		if free, err := u.poolFree(ctx); err != nil {
			return "", err
		} else if free < kataPoolMinFreePercent {
			return "no_pool_space", nil
		}
	}
	if err := image.Unpack(ctx, snapshotter); err != nil {
		return "", err
	}
	return "unpacked", nil
}

// snapshotter is the one containerd's config names for the kata-qemu handler;
// empty when the handler uses the default, which the pull already unpacked into.
func (u *kataUnpack) snapshotter(ctx context.Context) (string, error) {
	status, err := u.runtime.Status(ctx, &runtimeapi.StatusRequest{Verbose: true})
	if err != nil {
		return "", err
	}
	var config struct {
		Containerd struct {
			Runtimes map[string]struct {
				Snapshotter string `json:"snapshotter"`
			} `json:"runtimes"`
		} `json:"containerd"`
	}
	if err := json.Unmarshal([]byte(status.Info["config"]), &config); err != nil {
		return "", fmt.Errorf("parse containerd's CRI config: %w", err)
	}
	return config.Containerd.Runtimes[podtemplate.KataRuntimeHandler].Snapshotter, nil
}

func kataPoolFree(ctx context.Context) (float64, error) {
	// --noflush reads the status without committing the pool's metadata.
	out, err := exec.CommandContext(ctx, "dmsetup", "status", "--noflush", kataThinPool).CombinedOutput()
	if err != nil {
		return 0, fmt.Errorf("read the Kata thin pool: %w: %s", err, strings.TrimSpace(string(out)))
	}
	return thinPoolFreePercent(string(out))
}

// thinPoolFreePercent reads a dm thin-pool status line: start, length,
// "thin-pool", transaction id, used/total metadata blocks, used/total data
// blocks, and so on. A failed pool reports "Fail" instead of the counts.
func thinPoolFreePercent(status string) (float64, error) {
	fields := strings.Fields(status)
	if len(fields) < 6 || fields[2] != "thin-pool" {
		return 0, fmt.Errorf("unexpected thin pool status %q", status)
	}
	usedText, totalText, _ := strings.Cut(fields[5], "/")
	used, usedErr := strconv.ParseUint(usedText, 10, 64)
	total, totalErr := strconv.ParseUint(totalText, 10, 64)
	if usedErr != nil || totalErr != nil || total == 0 || used > total {
		return 0, fmt.Errorf("unexpected thin pool status %q", status)
	}
	return 100 * float64(total-used) / float64(total), nil
}
