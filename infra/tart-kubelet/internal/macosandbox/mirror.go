package macosandbox

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
)

// ImageMirror is a registry that serves an upstream registry's images under
// the same repository names: a rack's image cache or a VM image registry, as
// tart-kubelet's --image-mirror names it (podagent.ImageMirror, which imports
// this package).
type ImageMirror struct {
	// Upstream is the registry host image references name, such as ghcr.io.
	Upstream string
	// Host is the mirror's host[:port].
	Host string
	// Insecure pulls from it over plain HTTP.
	Insecure bool
}

// ImageMirrors are where a template image the sandbox store lacks is pulled
// from: each mirror of its registry in order, then the registry itself unless
// Only is set. Only digest-pinned images are pulled through a mirror, since
// the pulled record is renamed to the upstream's name by its digest
// (adoptMirrorPull).
type ImageMirrors struct {
	List []ImageMirror
	// Only refuses the upstream of a registry that has a mirror: its
	// packages (Xcode images) are private, and the host holds no
	// credential for them.
	Only bool
}

// errUpstreamRefused is a pull ImageMirrors.Only kept from the upstream.
var errUpstreamRefused = errors.New("no image mirror served the image, and pulls from its upstream are off (--image-mirror-only)")

type templatePull struct {
	ref      string
	insecure bool
	// mirror is the mirror's host, empty for the upstream.
	mirror string
}

// pulls returns the references to try for image, in order. Empty means none
// may be tried.
func (m ImageMirrors) pulls(image string) []templatePull {
	host, rest, ok := strings.Cut(image, "/")
	if !ok {
		return []templatePull{{ref: image}}
	}
	_, digest, pinned := strings.Cut(rest, "@")
	pinned = pinned && strings.HasPrefix(digest, "sha256:")
	var pulls []templatePull
	mirrored := false
	for _, mirror := range m.List {
		if mirror.Upstream != host {
			continue
		}
		mirrored = true
		if pinned {
			pulls = append(pulls, templatePull{ref: mirror.Host + "/" + rest, insecure: mirror.Insecure, mirror: mirror.Host})
		}
	}
	if !mirrored || !m.Only {
		pulls = append(pulls, templatePull{ref: image})
	}
	return pulls
}

// pull pulls image into c's store through the first source that serves it.
func (m ImageMirrors) pull(ctx context.Context, c *tart.Client, image string) error {
	pulls := m.pulls(image)
	if len(pulls) == 0 {
		return fmt.Errorf("%s: %w", image, errUpstreamRefused)
	}
	var errs []error
	for _, p := range pulls {
		err := c.PullFrom(ctx, p.ref, p.insecure)
		if err == nil {
			if p.mirror != "" {
				_, err = m.adoptMirrorPull(c.HomeDir, image)
			}
			if err == nil {
				return nil
			}
		}
		if ctx.Err() != nil {
			return err
		}
		errs = append(errs, fmt.Errorf("%s: %w", p.ref, err))
	}
	if pulls[len(pulls)-1].mirror != "" {
		errs = append(errs, errUpstreamRefused)
	}
	return errors.Join(errs...)
}

// adoptMirrorPull renames image's record that a pull through one of its
// mirrors left in the store under the mirror's host to the upstream's name,
// the one sandboxes clone and hasImage looks for. The record's disk files are
// in the shared content store, so the rename moves no data. It reports
// whether it found one.
func (m ImageMirrors) adoptMirrorPull(store, image string) (bool, error) {
	target, ok := cachedRecord(store, image)
	if !ok {
		return false, nil
	}
	host, rest, _ := strings.Cut(image, "/")
	for _, mirror := range m.List {
		if mirror.Upstream != host {
			continue
		}
		source, _ := cachedRecord(store, mirror.Host+"/"+rest)
		if info, err := os.Lstat(source); err != nil || !info.IsDir() {
			continue
		}
		if err := os.RemoveAll(target); err != nil {
			return false, err
		}
		if err := os.MkdirAll(filepath.Dir(target), 0o700); err != nil {
			return false, err
		}
		if err := os.Rename(source, target); err != nil {
			return false, err
		}
		return true, nil
	}
	return false, nil
}
