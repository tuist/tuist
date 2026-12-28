package template

import (
	"archive/tar"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/safepath"
	"github.com/tuist/tuist/infra/sandboxd/internal/vm"
)

// AccountImagePrefix starts the name of every template installed from an
// account image artifact, so those never collide with the templates the
// node's own images carry.
const AccountImagePrefix = "img-"

// maxArtifactMetadataBytes bounds an artifact's metadata.json.
const maxArtifactMetadataBytes = 1 << 20

// artifactFiles are the only entries an artifact may hold.
var artifactFiles = map[string]int64{RootfsFile: maxInstallFileBytes, MetadataFile: maxArtifactMetadataBytes}

// bootFileNames are the files an account image boots with from a template
// the node already has: sbx-imagebuild converts only the rootfs.
var bootFileNames = []string{KernelFile, "vmlinux.config", InitrdFile, ToolsFile}

var sha256Hex = regexp.MustCompile(`^[0-9a-f]{64}$`)

// Artifact is a converted account image (Tuist.Images.Builds): a tar.gz of
// rootfs.ext4 and metadata.json behind a presigned GET URL, and its SHA-256.
type Artifact struct {
	URL    string
	SHA256 string
}

// EnsureArtifact installs name/tag from an account image artifact unless the
// node has it, sharing one install among concurrent callers. The name is
// AccountImagePrefix and the artifact's SHA-256, and the tag that SHA-256's
// first 12 hex digits: a node that already holds the name holds those bytes,
// whichever account asked for them first.
// The rootfs is grown to rootfsBytes and boots with boot's kernel, initramfs
// and tools drive, whose guest binaries bind over the image's own copies.
func (i *Installer) EnsureArtifact(ctx context.Context, name, tag string, artifact Artifact, boot Template, rootfsBytes int64) (Template, bool, error) {
	if !i.AccountImages {
		return Template{}, false, errors.New("this node does not install account images")
	}
	if !sha256Hex.MatchString(artifact.SHA256) {
		return Template{}, false, errors.New("artifact sha256 must be 64 lowercase hex digits")
	}
	if name != AccountImagePrefix+artifact.SHA256 {
		return Template{}, false, fmt.Errorf("account image template %q must be %q and the artifact's sha256", name, AccountImagePrefix)
	}
	if tag != artifact.SHA256[:12] {
		return Template{}, false, fmt.Errorf("account image tag %q must be the artifact's sha256 prefix %q", tag, artifact.SHA256[:12])
	}
	if t, err := i.Store.Get(name, tag); err == nil {
		return t, false, nil
	}
	u, err := url.Parse(artifact.URL)
	scheme := "https"
	if i.scheme != "" {
		scheme = i.scheme
	}
	if err != nil || u.Scheme != scheme || u.Host == "" {
		return Template{}, false, fmt.Errorf("artifact URL must be an absolute %s URL", scheme)
	}
	if !vm.Exists(boot.Kernel()) {
		return Template{}, false, fmt.Errorf("boot template %s/%s has no kernel", boot.Name, boot.Tag)
	}
	return i.ensure(ctx, name, tag, func(ctx context.Context) error {
		return i.installArtifact(ctx, name, tag, artifact, boot, rootfsBytes)
	})
}

func (i *Installer) installArtifact(ctx context.Context, name, tag string, artifact Artifact, boot Template, rootfsBytes int64) error {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Minute)
	defer cancel()
	staging := filepath.Join(i.StagingDir, "artifact-"+name+"-"+tag)
	if err := os.RemoveAll(staging); err != nil {
		return err
	}
	if err := os.MkdirAll(staging, 0o755); err != nil {
		return err
	}
	defer os.RemoveAll(staging)
	if err := i.fetchArtifact(ctx, artifact, staging); err != nil {
		return fmt.Errorf("artifact %s: %w", artifact.SHA256[:12], err)
	}
	for f := range artifactFiles {
		if _, err := os.Lstat(filepath.Join(staging, f)); err != nil {
			return fmt.Errorf("artifact %s carries no %s", artifact.SHA256[:12], f)
		}
	}
	// Links, not copies: the files never change once their tag is in place,
	// and a link outlives the boot tag's pruning.
	for _, f := range bootFileNames {
		src := filepath.Join(boot.Dir, f)
		if !vm.Exists(src) {
			continue
		}
		if err := vm.HardLink(src, filepath.Join(staging, f)); err != nil {
			return err
		}
	}
	return i.place(ctx, name, tag, staging, rootfsBytes, map[string]any{
		"boot_template": boot.Name, "boot_tag": boot.Tag, "artifact_sha256": artifact.SHA256,
	})
}

// AccountImagePruner removes account image templates from the node once
// nothing on it has used them for Grace. Each one is a single tag that is
// also its current tag, so the tag pruning that keeps a template's current
// tag never removes it, and without this every image any account ever ran on
// the node stayed on its disk. A create needs the template only between the
// server's install_template and the sandbox it registers, and the server
// installs it again on a node that no longer reports it, so the grace only
// covers that window and a burst of creates.
type AccountImagePruner struct {
	Store *Store
	Grace time.Duration

	// lastUsed is when each template was last in use, or first seen: a
	// restarted daemon gives every image a full grace period.
	lastUsed map[string]time.Time
}

// Prune removes every account image template that inUse has not reported
// for Grace, and returns the names it removed.
func (p *AccountImagePruner) Prune(now time.Time, inUse func(name, tag string) bool) ([]string, error) {
	if p.lastUsed == nil {
		p.lastUsed = map[string]time.Time{}
	}
	templates, err := p.Store.List()
	if err != nil {
		return nil, err
	}
	seen := map[string]bool{}
	for _, t := range templates {
		if !strings.HasPrefix(t.Name, AccountImagePrefix) {
			continue
		}
		seen[t.Name] = true
		if inUse(t.Name, t.Tag) {
			p.lastUsed[t.Name] = now
		} else if _, ok := p.lastUsed[t.Name]; !ok {
			p.lastUsed[t.Name] = now
		}
	}
	var removed []string
	for name, last := range p.lastUsed {
		if !seen[name] {
			delete(p.lastUsed, name)
			continue
		}
		if now.Sub(last) < p.Grace {
			continue
		}
		dir, err := safepath.Under(p.Store.Dir, name)
		if err != nil {
			continue
		}
		if err := os.RemoveAll(dir); err != nil {
			return removed, err
		}
		delete(p.lastUsed, name)
		removed = append(removed, name)
	}
	return removed, nil
}

// fetchArtifact downloads the artifact without following redirects and
// writes its two files into dir, then checks the whole download against the
// artifact's SHA-256: nothing is placed from a download that does not match.
func (i *Installer) fetchArtifact(ctx context.Context, artifact Artifact, dir string) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, artifact.URL, nil)
	if err != nil {
		return err
	}
	client := http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	if i.HTTP != nil {
		client.Transport = i.HTTP.Transport
	}
	resp, err := client.Do(req)
	if err != nil {
		// The URL is a bearer credential; the error must not repeat it.
		var uerr *url.Error
		if errors.As(err, &uerr) {
			err = uerr.Err
		}
		return fmt.Errorf("downloading: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("downloading: HTTP %d", resp.StatusCode)
	}
	hash := sha256.New()
	limited := &io.LimitedReader{R: resp.Body, N: maxInstallFileBytes + 1}
	body := io.TeeReader(limited, hash)
	gz, err := gzip.NewReader(body)
	if err != nil {
		return err
	}
	defer gz.Close()
	tr := tar.NewReader(gz)
	seen := map[string]bool{}
	for {
		hdr, err := tr.Next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return err
		}
		name := strings.TrimPrefix(path.Clean(hdr.Name), "./")
		limit, ok := artifactFiles[name]
		if !ok || hdr.Typeflag != tar.TypeReg {
			return fmt.Errorf("unexpected entry %q", hdr.Name)
		}
		if seen[name] {
			return fmt.Errorf("%s appears twice", name)
		}
		seen[name] = true
		if hdr.Size > limit {
			return fmt.Errorf("%s is %d bytes, more than %d", name, hdr.Size, limit)
		}
		if err := writeSparse(filepath.Join(dir, name), tr, hdr.Size); err != nil {
			return fmt.Errorf("%s: %w", name, err)
		}
	}
	// The gzip trailer checks the stream, the rest of the body the digest.
	if _, err := io.Copy(io.Discard, gz); err != nil {
		return err
	}
	if _, err := io.Copy(io.Discard, body); err != nil {
		return err
	}
	if limited.N <= 0 {
		return fmt.Errorf("download is larger than %d bytes", int64(maxInstallFileBytes))
	}
	if got := hex.EncodeToString(hash.Sum(nil)); got != artifact.SHA256 {
		return fmt.Errorf("download has sha256 %s, not %s", got, artifact.SHA256)
	}
	return nil
}
