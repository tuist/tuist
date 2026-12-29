package template

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/registry"
	"github.com/tuist/tuist/infra/sandboxd/internal/safepath"
)

// installFiles are the files a template image carries under /template that
// an install copies; anything else in its layers is ignored.
var installFiles = map[string]bool{
	KernelFile: true, "vmlinux.config": true, InitrdFile: true, ToolsFile: true, RootfsFile: true, MetadataFile: true,
}

// maxInstallFileBytes bounds one file of a template image (the rootfs, dense
// in its layer), so a bad image cannot fill the node's disk.
const maxInstallFileBytes = 64 << 30

// Installer installs template tags from their template image on demand, the
// way install-template.sh does from the installer DaemonSet: the files land
// in a staging directory, the rootfs is grown sparse to the requested size,
// metadata.json gets the tag and rootfs_bytes, and the directory is renamed
// into place whole before the template's current file names the tag.
type Installer struct {
	Store *Store
	// StagingDir must be on the Store's filesystem.
	StagingDir string
	HTTP       *http.Client
	// Repository is the only image repository ("host/path") installs pull
	// from: the server names the image, the node decides what it trusts.
	Repository string
	// Names are the only templates image installs may write.
	Names map[string]bool
	// AccountImages allows EnsureArtifact, which writes only templates named
	// with AccountImagePrefix.
	AccountImages bool
	// Grow resizes an installed rootfs to size bytes; tests replace it.
	Grow func(ctx context.Context, path string, size int64) error
	// Installed runs after a tag is installed, before Ensure returns, so the
	// daemon reports its templates (with the tag's rootfs_bytes) to the
	// server ahead of the create that needs it.
	Installed func()

	// scheme overrides https for tests that serve plain HTTP.
	scheme string

	mu      sync.Mutex
	running map[string]*install
}

type install struct {
	done chan struct{}
	err  error
}

// Installing reports whether an install of name/tag is in flight, so tag
// pruning never removes a tag between its rename and its current file.
func (i *Installer) Installing(name, tag string) bool {
	i.mu.Lock()
	defer i.mu.Unlock()
	_, ok := i.running[name+"/"+tag]
	return ok
}

// Ensure installs name/tag from image unless the node has it, sharing one
// install among concurrent callers. rootfsBytes is the size the rootfs is
// grown to (at least its content's size).
func (i *Installer) Ensure(ctx context.Context, name, tag, image string, rootfsBytes int64) (Template, bool, error) {
	if _, err := safepath.Segment(name); err != nil {
		return Template{}, false, fmt.Errorf("template name: %w", err)
	}
	if _, err := safepath.Segment(tag); err != nil {
		return Template{}, false, fmt.Errorf("template tag: %w", err)
	}
	if !i.Names[name] {
		return Template{}, false, fmt.Errorf("template %q is not one this node installs on demand", name)
	}
	if t, err := i.Store.Get(name, tag); err == nil {
		return t, false, nil
	}
	ref, err := registry.ParseRef(image)
	if err != nil {
		return Template{}, false, err
	}
	if i.Repository == "" || ref.Host+"/"+ref.Repository != i.Repository {
		return Template{}, false, fmt.Errorf("template image %s is not in %q, the repository this node installs from", image, i.Repository)
	}
	return i.ensure(ctx, name, tag, func(ctx context.Context) error {
		return i.install(ctx, name, tag, ref, rootfsBytes)
	})
}

// ensure runs one install of name/tag at a time and waits for it, sharing it
// among concurrent callers.
func (i *Installer) ensure(ctx context.Context, name, tag string, run func(context.Context) error) (Template, bool, error) {
	key := name + "/" + tag
	i.mu.Lock()
	if i.running == nil {
		i.running = map[string]*install{}
	}
	in, ok := i.running[key]
	if !ok {
		in = &install{done: make(chan struct{})}
		i.running[key] = in
		// Detached: a caller that gives up must not leave a half-installed
		// tag for the next one to wait on.
		go func() {
			in.err = run(context.WithoutCancel(ctx))
			i.mu.Lock()
			delete(i.running, key)
			i.mu.Unlock()
			close(in.done)
		}()
	}
	i.mu.Unlock()
	select {
	case <-ctx.Done():
		return Template{}, false, ctx.Err()
	case <-in.done:
	}
	if in.err != nil {
		return Template{}, false, in.err
	}
	t, err := i.Store.Get(name, tag)
	if err == nil && !ok && i.Installed != nil {
		i.Installed()
	}
	return t, !ok, err
}

func (i *Installer) install(ctx context.Context, name, tag string, ref registry.Ref, rootfsBytes int64) error {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Minute)
	defer cancel()
	staging := filepath.Join(i.StagingDir, "lazy-"+name+"-"+tag)
	if err := os.RemoveAll(staging); err != nil {
		return err
	}
	if err := os.MkdirAll(staging, 0o755); err != nil {
		return err
	}
	ok := false
	defer func() {
		if !ok {
			os.RemoveAll(staging)
		}
	}()
	client := registry.New(i.HTTP, ref)
	if i.scheme != "" {
		client.Scheme = i.scheme
	}
	layers, err := client.Layers(ctx)
	if err != nil {
		return err
	}
	for _, layer := range layers {
		if err := i.extract(ctx, client, layer, staging); err != nil {
			return fmt.Errorf("layer %s of %s: %w", layer.Digest, ref, err)
		}
	}
	for _, f := range []string{KernelFile, RootfsFile, MetadataFile} {
		if _, err := os.Lstat(filepath.Join(staging, f)); err != nil {
			return fmt.Errorf("%s carries no /template/%s", ref, f)
		}
	}
	if err := i.place(ctx, name, tag, staging, rootfsBytes, nil); err != nil {
		return err
	}
	ok = true
	return nil
}

// place grows the staged tag's rootfs to rootfsBytes, adds tag, rootfs_bytes
// and extra to its metadata.json, renames it into place whole and names it
// in the template's current file. The staging directory is gone afterwards
// unless it returns an error before the rename.
func (i *Installer) place(ctx context.Context, name, tag, staging string, rootfsBytes int64, extra map[string]any) error {
	rootfs := filepath.Join(staging, RootfsFile)
	grow := i.Grow
	if grow == nil {
		grow = growRootfs
	}
	if err := grow(ctx, rootfs, rootfsBytes); err != nil {
		return fmt.Errorf("growing the rootfs: %w", err)
	}
	info, err := os.Stat(rootfs)
	if err != nil {
		return err
	}
	if err := writeInstalledMetadata(filepath.Join(staging, MetadataFile), tag, info.Size(), extra); err != nil {
		return err
	}
	if err := syncDir(staging); err != nil {
		return err
	}
	dir, err := safepath.Under(i.Store.Dir, name, tag)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(dir), 0o755); err != nil {
		return err
	}
	// An interrupted earlier install may have left a directory without a
	// rootfs here (Ensure found no template).
	if err := os.RemoveAll(dir); err != nil {
		return err
	}
	if err := os.Rename(staging, dir); err != nil {
		return err
	}
	current := filepath.Join(filepath.Dir(dir), CurrentFile)
	if err := os.WriteFile(current+".tmp", []byte(tag+"\n"), 0o644); err != nil {
		return err
	}
	return os.Rename(current+".tmp", current)
}

// extract applies one layer's /template entries to dir: regular files are
// written (sparse: all-zero blocks become holes), whiteouts remove them.
// Links, devices and anything outside /template are skipped.
func (i *Installer) extract(ctx context.Context, client *registry.Client, layer registry.Layer, dir string) error {
	blob, err := client.Blob(ctx, layer)
	if err != nil {
		return err
	}
	defer blob.Close()
	var r io.Reader = blob
	if layer.Gzipped() {
		gz, err := gzip.NewReader(blob)
		if err != nil {
			return err
		}
		defer gz.Close()
		r = gz
	}
	tr := tar.NewReader(r)
	for {
		hdr, err := tr.Next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return err
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
		p := path.Clean("/" + hdr.Name)
		parent, base := path.Split(p)
		if parent != "/template/" {
			continue
		}
		if base == ".wh..wh..opq" {
			entries, _ := os.ReadDir(dir)
			for _, e := range entries {
				os.Remove(filepath.Join(dir, e.Name()))
			}
			continue
		}
		if name, ok := strings.CutPrefix(base, ".wh."); ok {
			if installFiles[name] {
				os.Remove(filepath.Join(dir, name))
			}
			continue
		}
		if !installFiles[base] || hdr.Typeflag != tar.TypeReg {
			continue
		}
		if hdr.Size > maxInstallFileBytes {
			return fmt.Errorf("/template/%s is %d bytes, more than %d", base, hdr.Size, int64(maxInstallFileBytes))
		}
		if err := writeSparse(filepath.Join(dir, base), tr, hdr.Size); err != nil {
			return fmt.Errorf("/template/%s: %w", base, err)
		}
	}
	// Reads to the end so the blob's digest is checked.
	_, err = io.Copy(io.Discard, blob)
	return err
}

const sparseBlock = 64 << 10

func writeSparse(dst string, r io.Reader, size int64) error {
	os.Remove(dst)
	f, err := os.OpenFile(dst, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o644)
	if err != nil {
		return err
	}
	buf := make([]byte, sparseBlock)
	zero := make([]byte, sparseBlock)
	var written int64
	for written < size {
		n, err := io.ReadFull(r, buf[:min(int64(sparseBlock), size-written)])
		if err != nil {
			f.Close()
			return err
		}
		if bytes.Equal(buf[:n], zero[:n]) {
			_, err = f.Seek(int64(n), io.SeekCurrent)
		} else {
			_, err = f.Write(buf[:n])
		}
		if err != nil {
			f.Close()
			return err
		}
		written += int64(n)
	}
	if err := f.Truncate(size); err != nil {
		f.Close()
		return err
	}
	if err := f.Sync(); err != nil {
		f.Close()
		return err
	}
	return f.Close()
}

// growRootfs is install-template.sh's growth: extend the file sparse, check
// it, and resize the filesystem with its new inode tables zeroed as holes,
// so guests never write those zeros into their rootfs clones.
func growRootfs(ctx context.Context, rootfs string, size int64) error {
	if err := os.Truncate(rootfs, max(size, fileSize(rootfs))); err != nil {
		return err
	}
	fsck := exec.CommandContext(ctx, "e2fsck", "-fy", rootfs)
	if out, err := fsck.CombinedOutput(); err != nil {
		var exit *exec.ExitError
		// e2fsck exits 1 after correcting something.
		if !errors.As(err, &exit) || exit.ExitCode() > 1 {
			return fmt.Errorf("e2fsck: %w: %s", err, tail(out))
		}
	}
	resize := exec.CommandContext(ctx, "resize2fs", rootfs)
	resize.Env = append(os.Environ(), "RESIZE2FS_FORCE_ITABLE_INIT=1")
	if out, err := resize.CombinedOutput(); err != nil {
		return fmt.Errorf("resize2fs: %w: %s", err, tail(out))
	}
	return nil
}

func fileSize(p string) int64 {
	info, err := os.Stat(p)
	if err != nil {
		return 0
	}
	return info.Size()
}

func tail(out []byte) string {
	if len(out) > 512 {
		out = out[len(out)-512:]
	}
	return strings.TrimSpace(string(out))
}

// writeInstalledMetadata adds tag and rootfs_bytes to the image's
// metadata.json, as install-template.sh does, and extra.
func writeInstalledMetadata(p, tag string, rootfsBytes int64, extra map[string]any) error {
	data, err := os.ReadFile(p)
	if err != nil {
		return err
	}
	meta := map[string]any{}
	if err := json.Unmarshal(data, &meta); err != nil {
		return fmt.Errorf("metadata.json: %w", err)
	}
	for k, v := range extra {
		meta[k] = v
	}
	meta["tag"] = tag
	meta["rootfs_bytes"] = rootfsBytes
	out, err := json.Marshal(meta)
	if err != nil {
		return err
	}
	return os.WriteFile(p, append(out, '\n'), 0o644)
}

func syncDir(dir string) error {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	for _, e := range entries {
		f, err := os.Open(filepath.Join(dir, e.Name()))
		if err != nil {
			return err
		}
		err = f.Sync()
		f.Close()
		if err != nil {
			return err
		}
	}
	d, err := os.Open(dir)
	if err != nil {
		return err
	}
	defer d.Close()
	return d.Sync()
}

// Installable is a template a daemon installs on demand: its name, the suffix
// its image tag adds to the default template's tag (the installer DaemonSet's
// tagSuffix) and its rootfs size.
type Installable struct {
	Name        string
	TagSuffix   string
	RootfsBytes int64
}

// ParseInstallables parses INSTALLABLE_TEMPLATES:
// "<name>:<tag suffix>:<rootfs GiB>" entries separated by commas, such as
// "ci:-ci:16".
func ParseInstallables(csv string) ([]Installable, error) {
	var out []Installable
	for _, entry := range strings.Split(csv, ",") {
		entry = strings.TrimSpace(entry)
		if entry == "" {
			continue
		}
		parts := strings.Split(entry, ":")
		if len(parts) != 3 {
			return nil, fmt.Errorf("installable template %q: want <name>:<tag suffix>:<rootfs GiB>", entry)
		}
		name, err := safepath.Segment(parts[0])
		if err != nil {
			return nil, fmt.Errorf("installable template %q: %w", entry, err)
		}
		var gib int64
		if _, err := fmt.Sscanf(parts[2], "%d", &gib); err != nil || gib <= 0 || fmt.Sprint(gib) != parts[2] {
			return nil, fmt.Errorf("installable template %q: rootfs GiB %q is not a positive integer", entry, parts[2])
		}
		out = append(out, Installable{Name: name, TagSuffix: parts[1], RootfsBytes: gib << 30})
	}
	return out, nil
}

// ImageDigests pins the images of on-demand templates to the digests whose
// provenance the deploy verified. The chart writes them beside the daemon's
// configuration, one "<image tag> sha256:<digest>" a line; the kubelet
// refreshes the file under a running daemon, so a new template tag needs no
// restart.
type ImageDigests struct {
	Path string
	// StatePath keeps every digest seen, in the same format. Path names a new
	// tag some minutes before the node's default template moves to it, and the
	// daemon may restart in between.
	StatePath string

	mu    sync.Mutex
	known map[string]string
}

// Pin returns "repository:tag@digest", or "repository:tag" for a tag whose
// digest the file never named (an older chart, an allowlisted tag).
func (d *ImageDigests) Pin(repository, tag string) string {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.known == nil {
		d.known = map[string]string{}
		d.read(d.StatePath)
	}
	if d.read(d.Path) {
		var state strings.Builder
		for name, digest := range d.known {
			fmt.Fprintf(&state, "%s %s\n", name, digest)
		}
		// Best effort: without it a restarted daemon pulls the previous tag's
		// images by tag.
		_ = os.MkdirAll(filepath.Dir(d.StatePath), 0o755)
		if err := os.WriteFile(d.StatePath+".tmp", []byte(state.String()), 0o600); err == nil {
			_ = os.Rename(d.StatePath+".tmp", d.StatePath)
		}
	}
	if digest := d.known[tag]; digest != "" {
		return repository + ":" + tag + "@" + digest
	}
	return repository + ":" + tag
}

// read adds the digests path names and reports whether any was new.
func (d *ImageDigests) read(path string) bool {
	data, err := os.ReadFile(path)
	if err != nil {
		return false
	}
	changed := false
	for line := range strings.Lines(string(data)) {
		if name, digest, ok := strings.Cut(strings.TrimSpace(line), " "); ok && d.known[name] != digest {
			d.known[name] = digest
			changed = true
		}
	}
	return changed
}
