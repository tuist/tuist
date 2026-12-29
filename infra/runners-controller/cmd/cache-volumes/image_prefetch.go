package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"os"
	"strings"
	"time"

	imagesapi "github.com/containerd/containerd/api/services/images/v1"
	"github.com/containerd/containerd/v2/pkg/namespaces"
	"google.golang.org/protobuf/types/known/fieldmaskpb"
	runtimeapi "k8s.io/cri-api/pkg/apis/runtime/v1"

	"github.com/tuist/tuist/infra/runners-controller/internal/podtemplate"
)

// imagePrefetch keeps the account images the server lists for this node pulled
// and pinned, so an image pool's next Pod for one of them skips the multi-GB
// pull (about 64 s of a 143-174 s cold start in production, 2026-12).
//
// Pulling alone does not keep an image: the kubelet's imageMaximumGCAge (6h on
// Kata hosts) deletes an image no container has used as soon as the kubelet has
// run longer than that, on its next 5-minute pass, however recently it was
// pulled. A pass between a Pod's pull and its container's creation does the
// same, which fails the unpack with "content digest not found" and pulls the
// image again. containerd's CRI reports an
// image carrying io.cri-containerd.pinned=pinned as pinned, and the kubelet
// never collects a pinned image, so the agent pins what it pulls, marks it as
// its own, and unpins it when the list drops it or the disk runs short. Only
// images the agent marked are ever unpinned.
type imagePrefetch struct {
	cri        runtimeapi.ImageServiceClient
	containerd imagesapi.ImagesClient
	// freePercent is the free share of the filesystem the kubelet charges
	// images to (the disk guard's).
	freePercent func() (float64, error)
	// minFreePercent is the free share below which nothing is pulled; five
	// points under it every pin is released for the kubelet to reclaim. 0
	// turns the prefetch off and releases every pin.
	minFreePercent float64
	// authFile is the fleet's dockerconfigjson pull credential for the
	// account image registry, the one image pool Pods name in
	// imagePullSecrets; empty pulls anonymously.
	authFile string
	// unpack readies a pinned image for Kata Pods (kataUnpack.unpack).
	unpack func(ctx context.Context, ref string) (string, error)
	logger *slog.Logger
	budget time.Duration
}

const (
	// containerdNamespace is the namespace containerd's CRI keeps Kubernetes
	// images in.
	containerdNamespace = "k8s.io"
	// pinnedImageLabel is containerd's CRI pin (labels.PinnedImageLabelKey).
	pinnedImageLabel = "io.cri-containerd.pinned"
	pinnedImageValue = "pinned"
	// prefetchImageLabel marks the pins this agent placed, the only ones it
	// releases.
	prefetchImageLabel = "dev.tuist.runner-image-prefetch"
	// imagePrefetchReleasePoints is how far under minFreePercent every pin is
	// released.
	imagePrefetchReleasePoints = 5
)

func (p *imagePrefetch) ctx(ctx context.Context) context.Context {
	return namespaces.WithNamespace(ctx, containerdNamespace)
}

// sync pulls and pins refs, most wanted first, and releases the agent's pins
// on images refs leaves out.
func (p *imagePrefetch) sync(ctx context.Context, refs []string) {
	if p == nil {
		return
	}
	ctx = p.ctx(ctx)
	pinned, err := p.pinned(ctx)
	if err != nil {
		p.logger.Warn("image prefetch: list pinned images", "error", err.Error())
		return
	}
	if p.minFreePercent <= 0 {
		refs = nil
	}
	free, err := p.freePercent()
	if err != nil {
		p.logger.Warn("image prefetch: read free space", "error", err.Error())
		return
	}
	wanted := map[string]bool{}
	if free >= p.minFreePercent-imagePrefetchReleasePoints {
		for _, ref := range refs {
			wanted[ref] = true
		}
	}
	for _, name := range pinned {
		if !wanted[name] {
			p.decided(name, "released", p.label(ctx, name, false))
		}
	}
	for _, ref := range refs {
		if !wanted[ref] || ctx.Err() != nil {
			return
		}
		present, err := p.present(ctx, ref)
		if err != nil {
			p.decided(ref, "failed", err)
			continue
		}
		if !present {
			if free, err = p.freePercent(); err != nil || free < p.minFreePercent {
				p.decided(ref, "no_space", err)
				continue
			}
			if err := p.pull(ctx, ref); err != nil {
				p.decided(ref, "failed", err)
				continue
			}
		}
		if err := p.label(ctx, ref, true); err != nil {
			p.decided(ref, "failed", err)
			continue
		}
		p.decided(ref, map[bool]string{true: "held", false: "pulled"}[present], nil)
		// Only once pinned: the kubelet can delete an unpinned image mid-unpack.
		p.unpackPinned(ctx, ref)
	}
}

func (p *imagePrefetch) unpackPinned(ctx context.Context, ref string) {
	ctx, cancel := context.WithTimeout(ctx, p.budget)
	defer cancel()
	decision, err := p.unpack(ctx, ref)
	if err != nil {
		decision = "unpack_failed"
	}
	if decision != "" {
		p.decided(ref, decision, err)
	}
}

func (p *imagePrefetch) pinned(ctx context.Context) ([]string, error) {
	listed, err := p.containerd.List(ctx, &imagesapi.ListImagesRequest{Filters: []string{fmt.Sprintf("labels.%q", prefetchImageLabel)}})
	if err != nil {
		return nil, err
	}
	names := make([]string, 0, len(listed.Images))
	for _, image := range listed.Images {
		names = append(names, image.Name)
	}
	return names, nil
}

func (p *imagePrefetch) present(ctx context.Context, ref string) (bool, error) {
	status, err := p.cri.ImageStatus(ctx, &runtimeapi.ImageStatusRequest{Image: &runtimeapi.ImageSpec{Image: ref}})
	if err != nil {
		return false, err
	}
	return status.Image != nil, nil
}

// pull pulls ref the way a Kata runner Pod's kubelet does, naming the kata-qemu
// handler. containerd 2.2 picks a pull's snapshotter from its image plugin's
// runtime_platforms, which our hosts do not set, so the image still lands in
// overlayfs and unpack puts it into devmapper.
func (p *imagePrefetch) pull(ctx context.Context, ref string) error {
	auth, err := p.auth(ref)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, p.budget)
	defer cancel()
	_, err = p.cri.PullImage(ctx, &runtimeapi.PullImageRequest{
		Image: &runtimeapi.ImageSpec{Image: ref},
		Auth:  auth,
		SandboxConfig: &runtimeapi.PodSandboxConfig{
			Annotations: map[string]string{podtemplate.CRIRuntimeHandlerAnnotation: podtemplate.KataRuntimeHandler},
		},
	})
	return err
}

// auth is the pull credential authFile holds for ref's registry host, read on
// every pull so a rotated Secret applies without a restart; nil for any other
// registry, which is pulled anonymously as a Pod would.
func (p *imagePrefetch) auth(ref string) (*runtimeapi.AuthConfig, error) {
	if p.authFile == "" {
		return nil, nil
	}
	raw, err := os.ReadFile(p.authFile)
	if os.IsNotExist(err) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var config struct {
		Auths map[string]struct {
			Auth string `json:"auth"`
		} `json:"auths"`
	}
	if err := json.Unmarshal(raw, &config); err != nil {
		return nil, fmt.Errorf("parse the registry pull credential: %w", err)
	}
	host, _, _ := strings.Cut(ref, "/")
	if entry, ok := config.Auths[host]; ok && entry.Auth != "" {
		return &runtimeapi.AuthConfig{Auth: entry.Auth}, nil
	}
	return nil, nil
}

// label sets or removes the pin and the agent's mark on ref's image record.
func (p *imagePrefetch) label(ctx context.Context, ref string, pin bool) error {
	got, err := p.containerd.Get(ctx, &imagesapi.GetImageRequest{Name: ref})
	if err != nil {
		return err
	}
	image := got.Image
	if image.Labels == nil {
		image.Labels = map[string]string{}
	}
	if pin {
		image.Labels[pinnedImageLabel] = pinnedImageValue
		image.Labels[prefetchImageLabel] = "true"
	} else {
		// containerd deletes a masked label the update leaves unset.
		delete(image.Labels, pinnedImageLabel)
		delete(image.Labels, prefetchImageLabel)
	}
	_, err = p.containerd.Update(ctx, &imagesapi.UpdateImageRequest{
		Image:      image,
		UpdateMask: &fieldmaskpb.FieldMask{Paths: []string{"labels." + pinnedImageLabel, "labels." + prefetchImageLabel}},
	})
	return err
}

func (p *imagePrefetch) decided(ref, decision string, err error) {
	attrs := []any{"decision", decision, "image", ref}
	if err != nil {
		attrs = append(attrs, "error", err.Error())
	}
	p.logger.Info("image prefetch", attrs...)
}
