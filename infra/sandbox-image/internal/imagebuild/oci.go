package imagebuild

import (
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"hash"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

// Media types the builder reads. zstd layers are refused rather than guessed
// at: the image has to be pushed with gzip or uncompressed layers.
const (
	mediaOCIIndex      = "application/vnd.oci.image.index.v1+json"
	mediaOCIManifest   = "application/vnd.oci.image.manifest.v1+json"
	mediaDockerList    = "application/vnd.docker.distribution.manifest.list.v2+json"
	mediaDockerManifst = "application/vnd.docker.distribution.manifest.v2+json"
)

// Bounds on the JSON documents read from the layout, which an image author
// controls.
const maxJSONBytes = 4 << 20

var digestPattern = regexp.MustCompile(`^sha256:[a-f0-9]{64}$`)

type descriptor struct {
	MediaType string `json:"mediaType"`
	Digest    string `json:"digest"`
	Size      int64  `json:"size"`
	Platform  *struct {
		OS           string `json:"os"`
		Architecture string `json:"architecture"`
	} `json:"platform,omitempty"`
}

type index struct {
	MediaType string       `json:"mediaType"`
	Manifests []descriptor `json:"manifests"`
}

type manifest struct {
	MediaType string       `json:"mediaType"`
	Config    descriptor   `json:"config"`
	Layers    []descriptor `json:"layers"`
}

// imageConfig is the part of the OCI image configuration the builder uses.
type imageConfig struct {
	OS           string `json:"os"`
	Architecture string `json:"architecture"`
	Created      string `json:"created"`
	Config       struct {
		Env []string `json:"Env"`
	} `json:"config"`
}

// image is a linux/amd64 image read from an OCI image layout directory.
type image struct {
	dir                            string
	digest                         string
	config                         imageConfig
	now                            time.Time // every timestamp the build writes
	layers                         []descriptor
	ctx                            context.Context
	maxExpanded, remainingExpanded int64
}

// openLayout reads the OCI image layout at dir and picks its linux/amd64
// image, following one level of index (what `docker buildx --output type=oci`,
// `skopeo copy oci:` and `crane pull --format=oci` write).
func openLayout(dir string) (*image, error) {
	raw, err := readLimited(filepath.Join(dir, "index.json"), maxJSONBytes)
	if err != nil {
		return nil, fmt.Errorf("read OCI layout: %w", err)
	}
	var idx index
	if err := json.Unmarshal(raw, &idx); err != nil {
		return nil, fmt.Errorf("parse index.json: %w", err)
	}
	desc, err := pickManifest(dir, idx.Manifests, 0)
	if err != nil {
		return nil, err
	}
	var m manifest
	if err := readJSONBlob(dir, desc, &m); err != nil {
		return nil, err
	}
	img := &image{dir: dir, digest: desc.Digest, layers: m.Layers}
	if err := readJSONBlob(dir, m.Config, &img.config); err != nil {
		return nil, err
	}
	if img.config.OS != "linux" || img.config.Architecture != "amd64" {
		return nil, fmt.Errorf("image is %s/%s, not linux/amd64", img.config.OS, img.config.Architecture)
	}
	for _, layer := range m.Layers {
		if _, err := layerCompression(layer.MediaType); err != nil {
			return nil, err
		}
	}
	return img, nil
}

func pickManifest(dir string, descs []descriptor, depth int) (descriptor, error) {
	var candidates []descriptor
	for _, d := range descs {
		switch d.MediaType {
		case mediaOCIManifest, mediaDockerManifst:
			// Attestation manifests that buildx adds carry platform unknown/unknown.
			if d.Platform == nil || (d.Platform.OS == "linux" && d.Platform.Architecture == "amd64") {
				candidates = append(candidates, d)
			}
		case mediaOCIIndex, mediaDockerList:
			if depth > 0 {
				continue
			}
			var nested index
			if err := readJSONBlob(dir, d, &nested); err != nil {
				return descriptor{}, err
			}
			d, err := pickManifest(dir, nested.Manifests, depth+1)
			if err != nil {
				return descriptor{}, err
			}
			candidates = append(candidates, d)
		}
	}
	if len(candidates) != 1 {
		return descriptor{}, fmt.Errorf("OCI layout must hold exactly one linux/amd64 image, found %d", len(candidates))
	}
	return candidates[0], nil
}

func blobPath(dir, digest string) (string, error) {
	if !digestPattern.MatchString(digest) {
		return "", fmt.Errorf("unsupported digest %q", digest)
	}
	return filepath.Join(dir, "blobs", "sha256", strings.TrimPrefix(digest, "sha256:")), nil
}

func readJSONBlob(dir string, d descriptor, into any) error {
	if d.Size > maxJSONBytes {
		return fmt.Errorf("blob %s is %d bytes, more than %d", d.Digest, d.Size, maxJSONBytes)
	}
	r, err := openBlob(dir, d)
	if err != nil {
		return err
	}
	defer r.Close()
	raw, err := io.ReadAll(r)
	if err != nil {
		return err
	}
	if err := json.Unmarshal(raw, into); err != nil {
		return fmt.Errorf("parse %s: %w", d.Digest, err)
	}
	return nil
}

// verifiedBlob reads a blob and fails at EOF unless its size and digest match
// the descriptor, so a layout cannot substitute content for what it names.
type verifiedBlob struct {
	f      *os.File
	h      hash.Hash
	want   string
	size   int64
	read   int64
	closed bool
}

func openBlob(dir string, d descriptor) (*verifiedBlob, error) {
	path, err := blobPath(dir, d.Digest)
	if err != nil {
		return nil, err
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, fmt.Errorf("open blob %s: %w", d.Digest, err)
	}
	return &verifiedBlob{f: f, h: sha256.New(), want: strings.TrimPrefix(d.Digest, "sha256:"), size: d.Size}, nil
}

func (b *verifiedBlob) Read(p []byte) (int, error) {
	n, err := b.f.Read(p)
	b.h.Write(p[:n])
	b.read += int64(n)
	if b.read > b.size {
		return n, fmt.Errorf("blob sha256:%s is larger than its descriptor's %d bytes", b.want, b.size)
	}
	if errors.Is(err, io.EOF) {
		if b.read != b.size {
			return n, fmt.Errorf("blob sha256:%s is %d bytes, descriptor says %d", b.want, b.read, b.size)
		}
		if got := hex.EncodeToString(b.h.Sum(nil)); got != b.want {
			return n, fmt.Errorf("blob sha256:%s has digest sha256:%s", b.want, got)
		}
	}
	return n, err
}

func (b *verifiedBlob) Close() error { return b.f.Close() }

func layerCompression(mediaType string) (string, error) {
	switch mediaType {
	case "application/vnd.oci.image.layer.v1.tar",
		"application/vnd.oci.image.layer.nondistributable.v1.tar":
		return "", nil
	case "application/vnd.oci.image.layer.v1.tar+gzip",
		"application/vnd.oci.image.layer.nondistributable.v1.tar+gzip",
		"application/vnd.docker.image.rootfs.diff.tar.gzip",
		"application/vnd.docker.image.rootfs.foreign.diff.tar.gzip":
		return "gzip", nil
	}
	return "", fmt.Errorf("unsupported layer media type %q (push the image with gzip layers)", mediaType)
}

// openLayer returns the uncompressed tar stream of layer i. The caller must
// read it to EOF for the digest check to run.
type layerReader struct {
	io.Reader
	blob *verifiedBlob
	gz   *gzip.Reader
}

func (img *image) openLayer(i int) (*layerReader, error) {
	d := img.layers[i]
	blob, err := openBlob(img.dir, d)
	if err != nil {
		return nil, err
	}
	compression, _ := layerCompression(d.MediaType)
	lr := &layerReader{Reader: blob, blob: blob}
	if compression == "gzip" {
		gz, err := gzip.NewReader(blob)
		if err != nil {
			blob.Close()
			return nil, fmt.Errorf("layer %s: %w", d.Digest, err)
		}
		gz.Multistream(true)
		lr.Reader, lr.gz = gz, gz
	}
	lr.Reader = &expandedReader{Reader: lr.Reader, image: img}
	return lr, nil
}

type expandedReader struct {
	io.Reader
	image *image
}

func (r *expandedReader) Read(p []byte) (int, error) {
	if r.image.maxExpanded > 0 && r.image.remainingExpanded < 0 {
		return 0, fmt.Errorf("image exceeds expanded-layer limit")
	}
	if r.image.ctx != nil {
		if err := r.image.ctx.Err(); err != nil {
			return 0, err
		}
	}
	if r.image.maxExpanded > 0 && int64(len(p)) > r.image.remainingExpanded+1 {
		p = p[:r.image.remainingExpanded+1]
	}
	n, err := r.Reader.Read(p)
	if r.image.maxExpanded > 0 {
		r.image.remainingExpanded -= int64(n)
		if r.image.remainingExpanded < 0 {
			return n, fmt.Errorf("image exceeds expanded-layer limit")
		}
	}
	return n, err
}

// drain reads what is left of the compressed blob so its digest is checked.
func (lr *layerReader) drain() error {
	if _, err := io.Copy(io.Discard, lr.Reader); err != nil {
		return err
	}
	_, err := io.Copy(io.Discard, lr.blob)
	return err
}

func (lr *layerReader) Close() error { return lr.blob.Close() }

func readLimited(path string, limit int64) ([]byte, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	raw, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil {
		return nil, err
	}
	if int64(len(raw)) > limit {
		return nil, fmt.Errorf("%s is larger than %d bytes", path, limit)
	}
	return raw, nil
}
