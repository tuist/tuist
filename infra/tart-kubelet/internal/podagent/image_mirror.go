package podagent

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"
)

// ImageMirror is a registry that serves the images of an upstream registry
// under the same repository names: a rack's image cache, which syncs the
// upstream's images and holds them on the rack's storage node. Tart has no
// mirror configuration of its own, so a pull through one names the mirror in
// the reference and the host decides which reference to hand Tart.
type ImageMirror struct {
	// Upstream is the registry host the mirror serves, as image references
	// name it (`ghcr.io`).
	Upstream string
	// Endpoint is the mirror's base URL. An `http` endpoint is pulled with
	// `tart pull --insecure`.
	Endpoint *url.URL
}

// ParseImageMirror reads `<upstream>=<endpoint>`, as `--image-mirror` takes it.
func ParseImageMirror(raw string) (ImageMirror, error) {
	upstream, endpoint, ok := strings.Cut(raw, "=")
	if !ok || upstream == "" || endpoint == "" {
		return ImageMirror{}, fmt.Errorf("image mirror %q is not <upstream>=<endpoint>", raw)
	}
	u, err := url.Parse(endpoint)
	if err != nil {
		return ImageMirror{}, fmt.Errorf("image mirror %q: %w", raw, err)
	}
	if (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" || strings.Trim(u.Path, "/") != "" || u.RawQuery != "" {
		return ImageMirror{}, fmt.Errorf("image mirror %q: the endpoint must be http(s)://host[:port]", raw)
	}
	return ImageMirror{Upstream: upstream, Endpoint: &url.URL{Scheme: u.Scheme, Host: u.Host}}, nil
}

func (m ImageMirror) String() string { return m.Upstream + "=" + m.Endpoint.String() }

// insecure reports whether Tart has to reach the mirror over plain HTTP.
func (m ImageMirror) insecure() bool { return m.Endpoint.Scheme == "http" }

// ImageSources picks where a golden base's image is pulled from: the first of
// its mirrors that holds the image, else the upstream itself. Never failing to
// fall back is the point: a mirror that is down, does not answer, holds
// something else or fails the pull costs a slower pull from the upstream, and
// never a VM. MirrorOnly turns that off.
type ImageSources struct {
	Mirrors []ImageMirror
	// MirrorOnly refuses the upstream of a registry that has a mirror, so a
	// pull no mirror serves fails and is retried. The upstream's private
	// packages (Xcode images) are then never pulled, and the host holds no
	// credential for them.
	MirrorOnly bool
	// HTTP is the client mirror probes use. Nil means a client with
	// mirrorProbeTimeout as its timeout.
	HTTP *http.Client
	// SyncTimeout bounds how long a mirror that is still syncing an image is
	// waited for before the host pulls from the upstream instead. Zero means
	// defaultMirrorSyncTimeout.
	SyncTimeout time.Duration

	now     func() time.Time
	mu      sync.Mutex
	syncing map[string]time.Time
}

const (
	// Bounds each request to a mirror. A mirror on the rack's own segment
	// answers its ping in milliseconds and a manifest it holds as quickly, so
	// a request that takes longer is either a mirror that is down or one that
	// is fetching the image from the upstream.
	mirrorProbeTimeout = 15 * time.Second
	// A cold 60 GB image takes the cache about as long to fetch as it takes
	// one mini today. Past this the host stops waiting and pulls from the
	// upstream itself.
	defaultMirrorSyncTimeout = 30 * time.Minute
	// An overlay pull (overlayPull) waits this long instead. The host already
	// holds the base, so the upstream pull is about 2 GB, a minute or two,
	// while the cache can hold an image back far longer: it fetches two
	// images at a time, and on 2026-12-08 hosts waited the full 30 minutes on
	// overlays queued behind a new 100 GB base, then pulled them upstream in
	// about 5 minutes (p90). A healthy cache fetches an overlay in about a
	// minute (release 0.86.0), well inside this.
	overlayMirrorSyncTimeout = 5 * time.Minute
	ociManifestMediaType     = "application/vnd.oci.image.manifest.v1+json"
	maxManifestBytes         = 4 << 20
)

// errMirrorSyncing reports that a mirror is up but still fetching the image.
// The Pod is requeued rather than the reconcile blocked: one reconcile worker
// serves every Pod on the host. The mirror keeps syncing after the probe's
// request is gone, and later probes join that same sync, so the image crosses
// the WAN once however many hosts wait for it.
var errMirrorSyncing = errors.New("the rack image cache is fetching the image; retrying")

// imagePull is one place to pull an image from.
type imagePull struct {
	ref      string
	insecure bool
	// mirror is the endpoint pulled from, empty for the upstream.
	mirror string
}

// sources returns the mirror pulls to try for image, in order. The upstream
// is not among them; the caller falls back to it. When no mirror holds the
// image but one is still fetching it within the sync timeout, the call
// returns errMirrorSyncing, so no host pulls the image from the upstream
// beside it. A mirror that holds the image is used even while another is
// still fetching it.
func (s *ImageSources) sources(ctx context.Context, image string) ([]imagePull, error) {
	if s == nil || len(s.Mirrors) == 0 {
		return nil, nil
	}
	registry, repository, reference, ok := splitImageRef(image)
	if !ok {
		return nil, nil
	}
	var pulls []imagePull
	var syncing []ImageMirror
	for _, mirror := range s.Mirrors {
		if mirror.Upstream != registry {
			continue
		}
		digest, err := s.probe(ctx, mirror, repository, reference)
		switch {
		case err == nil:
			s.doneSyncing(mirror, image)
			recordImageMirrorProbe("ok")
			pulls = append(pulls, imagePull{
				ref:      mirror.Endpoint.Host + "/" + repository + "@" + digest,
				insecure: mirror.insecure(),
				mirror:   mirror.Endpoint.String(),
			})
		case errors.Is(err, errMirrorSyncing):
			syncing = append(syncing, mirror)
		default:
			s.doneSyncing(mirror, image)
			recordImageMirrorProbe(mirrorProbeResult(err))
		}
	}
	if len(pulls) > 0 {
		for range syncing {
			recordImageMirrorProbe("syncing_bypassed")
		}
		return pulls, nil
	}
	// Every syncing mirror's wait starts on the same probe, so two mirrors
	// fetching the image cost one sync timeout, not one each.
	var waiting []string
	for _, mirror := range syncing {
		if s.waitedTooLong(mirror, image, isOverlayPull(ctx)) {
			recordImageMirrorProbe("sync_timeout")
			continue
		}
		recordImageMirrorProbe("syncing")
		waiting = append(waiting, mirror.Endpoint.String())
	}
	if len(waiting) > 0 {
		return nil, fmt.Errorf("%s from %s: %w", image, strings.Join(waiting, ", "), errMirrorSyncing)
	}
	return nil, nil
}

// errUpstreamRefused is a pull MirrorOnly kept from the upstream.
var errUpstreamRefused = errors.New("no image mirror served the image, and pulls from its upstream are off (--image-mirror-only)")

// upstreamAllowed reports whether image may be pulled from its own registry.
func (s *ImageSources) upstreamAllowed(image string) bool {
	if s == nil || !s.MirrorOnly {
		return true
	}
	registry, _, _, ok := splitImageRef(image)
	if !ok {
		return true
	}
	for _, mirror := range s.Mirrors {
		if mirror.Upstream == registry {
			return false
		}
	}
	return true
}

var (
	errMirrorUnavailable = errors.New("mirror unavailable")
	errMirrorAbsent      = errors.New("mirror does not hold the image")
)

func mirrorProbeResult(err error) string {
	switch {
	case errors.Is(err, errMirrorUnavailable):
		return "unavailable"
	case errors.Is(err, errMirrorAbsent):
		return "absent"
	default:
		return "error"
	}
}

// probe asks the mirror for the image's manifest and returns its digest, so
// the pull that follows names exactly the manifest the mirror served. A
// mirror that does not hold the image yet fetches all of it before it answers
// a manifest request, which is what a request that times out against a
// mirror that answers its ping means.
func (s *ImageSources) probe(ctx context.Context, mirror ImageMirror, repository, reference string) (string, error) {
	client := s.HTTP
	if client == nil {
		client = &http.Client{Timeout: mirrorProbeTimeout}
	}
	ping, err := mirrorGet(ctx, client, mirror.Endpoint.JoinPath("v2/").String(), "")
	if err != nil {
		return "", fmt.Errorf("%w: %v", errMirrorUnavailable, err)
	}
	_ = ping.Body.Close()
	if ping.StatusCode != http.StatusOK && ping.StatusCode != http.StatusUnauthorized {
		return "", fmt.Errorf("%w: /v2/ answered %d", errMirrorUnavailable, ping.StatusCode)
	}

	resp, err := mirrorGet(ctx, client, mirror.Endpoint.JoinPath("v2", repository, "manifests", reference).String(), ociManifestMediaType)
	if err != nil {
		if isTimeout(err) {
			return "", errMirrorSyncing
		}
		return "", err
	}
	defer resp.Body.Close()
	switch resp.StatusCode {
	case http.StatusOK:
	case http.StatusNotFound:
		return "", errMirrorAbsent
	default:
		return "", fmt.Errorf("manifest answered %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxManifestBytes+1))
	if err != nil {
		if isTimeout(err) {
			return "", errMirrorSyncing
		}
		return "", err
	}
	if len(body) > maxManifestBytes {
		return "", fmt.Errorf("manifest is larger than %d bytes", maxManifestBytes)
	}
	sum := sha256.Sum256(body)
	digest := "sha256:" + hex.EncodeToString(sum[:])
	if header := resp.Header.Get("Docker-Content-Digest"); header != "" && header != digest {
		return "", fmt.Errorf("manifest digest %s does not match the %s it was served as", digest, header)
	}
	// A Pod that names its image by digest gets exactly that manifest or the
	// upstream: anything else would be materialized under the golden that
	// digest names.
	if strings.Contains(reference, ":") && reference != digest {
		return "", fmt.Errorf("manifest digest %s does not match the requested %s", digest, reference)
	}
	return digest, nil
}

func mirrorGet(ctx context.Context, client *http.Client, target, accept string) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
	if err != nil {
		return nil, err
	}
	if accept != "" {
		req.Header.Set("Accept", accept)
	}
	return client.Do(req)
}

func isTimeout(err error) bool {
	var netErr net.Error
	return errors.Is(err, context.DeadlineExceeded) || (errors.As(err, &netErr) && netErr.Timeout())
}

func (s *ImageSources) waitedTooLong(mirror ImageMirror, image string, overlay bool) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	now := time.Now()
	if s.now != nil {
		now = s.now()
	}
	if s.syncing == nil {
		s.syncing = map[string]time.Time{}
	}
	key := mirror.String() + " " + image
	since, ok := s.syncing[key]
	if !ok {
		s.syncing[key] = now
		return false
	}
	timeout := s.SyncTimeout
	if timeout <= 0 {
		timeout = defaultMirrorSyncTimeout
	}
	if overlay && timeout > overlayMirrorSyncTimeout {
		timeout = overlayMirrorSyncTimeout
	}
	return now.Sub(since) >= timeout
}

type overlayPullKey struct{}

// overlayPull marks a pull that writes only a stacked image's overlay because
// the host holds its base (sharesHeldBase), so a mirror still fetching it is
// waited for only overlayMirrorSyncTimeout.
func overlayPull(ctx context.Context) context.Context {
	return context.WithValue(ctx, overlayPullKey{}, true)
}

func isOverlayPull(ctx context.Context) bool {
	overlay, _ := ctx.Value(overlayPullKey{}).(bool)
	return overlay
}

func (s *ImageSources) doneSyncing(mirror ImageMirror, image string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.syncing, mirror.String()+" "+image)
}

// mirroredRepositories returns the repository each mirror of repository's
// registry serves it under, so the GC keeps a mirror-pulled OCI entry exactly
// as it keeps one pulled from the upstream.
func (s *ImageSources) mirroredRepositories(repository string) []string {
	if s == nil {
		return nil
	}
	registry, name, ok := strings.Cut(repository, "/")
	if !ok {
		return nil
	}
	var out []string
	for _, mirror := range s.Mirrors {
		if mirror.Upstream == registry {
			out = append(out, mirror.Endpoint.Host+"/"+name)
		}
	}
	return out
}

// splitImageRef splits a fully qualified reference into its registry,
// repository and tag or digest. A reference without a registry host, or
// without a tag or digest, is not split: only qualified references can be
// mirrored.
func splitImageRef(image string) (registry, repository, reference string, ok bool) {
	registry, rest, found := strings.Cut(image, "/")
	if !found || !strings.ContainsAny(registry, ".:") {
		return "", "", "", false
	}
	if name, digest, found := strings.Cut(rest, "@"); found {
		return registry, name, digest, name != "" && digest != ""
	}
	i := strings.LastIndexByte(rest, ':')
	if i <= 0 || strings.Contains(rest[i+1:], "/") || i == len(rest)-1 {
		return "", "", "", false
	}
	return registry, rest[:i], rest[i+1:], true
}
