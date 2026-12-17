// Package imagebuild turns a linux/amd64 OCI image into a sandbox template
// rootfs without running anything from the image. It flattens the layers in
// memory (paths only; content is streamed), applies the guest contract as file
// edits, adds the guest binaries, writes the result as one tar and formats it
// with `mkfs.ext4 -d`. See infra/sandbox-image/AGENTS.md, "Image builder".
package imagebuild

import (
	"archive/tar"
	"bufio"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"time"
)

// Limits bound what an image may make the builder hold or write.
type Limits struct {
	ContentBytes  int64 // regular file bytes in the flattened image
	Entries       int   // paths in the flattened image
	ExpandedBytes int64 // total layer bytes per pass, including discarded content
}

// GuestFile is a Tuist-owned file added to every template, such as sbx-init.
type GuestFile struct {
	Path string // in the guest, e.g. /sbin/sbx-init
	From string // on the builder's host
	Mode int64
}

type Options struct {
	Layout       string // OCI image layout directory
	OutDir       string // receives rootfs.ext4 and metadata.json
	TemplateName string
	Kernel       string // recorded in metadata.json, e.g. 6.1.155
	// RootfsSource names what the rootfs is built from apart from the
	// guest binaries the tools drive shadows (the publisher passes the last
	// commit that changed it). Recorded in metadata.json when set.
	RootfsSource     string
	GuestFiles       []GuestFile
	EmbeddedExecutor bool
	Mkfs             string // mkfs.ext4 built with libarchive (e2fsprogs 1.47.1+)
	Limits           Limits
	Now              time.Time
	Log              io.Writer
	Context          context.Context
}

type Metadata struct {
	Name        string `json:"name"`
	Kernel      string `json:"kernel"`
	BuiltAt     string `json:"built_at"`
	RunnerUID   int    `json:"runner_uid"`
	RunnerGID   int    `json:"runner_gid"`
	ImageDigest string `json:"image_digest"`
	// RootfsSource: a sandbox booted through the tools drive may move a
	// disk snapshot of this rootfs to any template with the same source.
	RootfsSource string `json:"rootfs_source,omitempty"`
}

var templateName = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]*[a-z0-9])?$`)

func Build(opts Options) (*Metadata, error) {
	if opts.Context == nil {
		opts.Context = context.Background()
	}
	if !templateName.MatchString(opts.TemplateName) {
		return nil, fmt.Errorf("invalid template name %q", opts.TemplateName)
	}
	if opts.Log == nil {
		opts.Log = io.Discard
	}
	img, t, err := prepare(opts)
	if err != nil {
		return nil, err
	}

	if err := os.MkdirAll(opts.OutDir, 0o755); err != nil {
		return nil, err
	}
	tarPath := filepath.Join(opts.OutDir, ".rootfs.tar")
	defer os.Remove(tarPath)
	if err := t.writeTar(img, tarPath); err != nil {
		return nil, err
	}

	// Sized like the Dockerfile's rootfs stage: content plus a quarter plus
	// 1 GiB, so the template travels at its used size and the node grows it.
	used := t.usedMiB()
	rootfs := filepath.Join(opts.OutDir, "rootfs.ext4")
	os.Remove(rootfs)
	f, err := os.Create(rootfs)
	if err != nil {
		return nil, err
	}
	err = f.Truncate((used + used/4 + 1024) << 20)
	f.Close()
	if err != nil {
		return nil, err
	}
	// The same image and template convert to the same bytes, so a rebuild
	// that pushes an unchanged image keeps its sandbox template (named after
	// the artifact's SHA-256) and the disks nodes already installed. mke2fs
	// otherwise picks a random UUID and hash seed and stamps the current time.
	mkfs := exec.CommandContext(opts.Context, opts.Mkfs, "-q", "-F", "-L", "rootfs", "-d", tarPath,
		"-U", derivedUUID("uuid", img.digest, opts.TemplateName),
		"-E", "lazy_itable_init=0,lazy_journal_init=0,hash_seed="+derivedUUID("hash_seed", img.digest, opts.TemplateName),
		rootfs)
	// libarchive converts every name and link target to the current locale;
	// in the C locale a non-ASCII one (the default template has some) fails.
	mkfs.Env = append(os.Environ(), "LC_ALL=C.UTF-8", fmt.Sprintf("SOURCE_DATE_EPOCH=%d", img.now.Unix()))
	if out, err := mkfs.CombinedOutput(); err != nil {
		return nil, fmt.Errorf("mkfs.ext4: %w: %s", err, out)
	}

	meta := &Metadata{
		Name: opts.TemplateName, Kernel: opts.Kernel, BuiltAt: img.now.Format(time.RFC3339),
		RunnerUID: agentUID, RunnerGID: agentUID, ImageDigest: img.digest, RootfsSource: opts.RootfsSource,
	}
	raw, _ := json.Marshal(meta)
	if err := os.WriteFile(filepath.Join(opts.OutDir, "metadata.json"), append(raw, '\n'), 0o644); err != nil {
		return nil, err
	}
	return meta, nil
}

// prepare flattens the image and applies the guest contract, the guest files
// and the rootfs seeds.
func prepare(opts Options) (*image, *tree, error) {
	if opts.Log == nil {
		opts.Log = io.Discard
	}
	img, err := openLayout(opts.Layout)
	if err != nil {
		return nil, nil, err
	}
	img.now = opts.Now
	if img.now.IsZero() {
		img.now = sourceTime(img.config.Created)
	}
	img.ctx = opts.Context
	img.maxExpanded = opts.Limits.ExpandedBytes
	img.remainingExpanded = img.maxExpanded
	t := &tree{entries: map[string]*entry{}}
	for i := range img.layers {
		lr, err := img.openLayer(i)
		if err != nil {
			return nil, nil, err
		}
		err = t.applyLayer(i, lr, opts.Limits)
		if err == nil {
			err = lr.drain()
		}
		lr.Close()
		if err != nil {
			return nil, nil, fmt.Errorf("layer %s: %w", img.layers[i].Digest, err)
		}
	}
	if t.droppedDevices > 0 {
		fmt.Fprintf(opts.Log, "dropped %d device nodes\n", t.droppedDevices)
	}

	for _, f := range opts.GuestFiles {
		content, err := os.ReadFile(f.From)
		if err != nil {
			return nil, nil, err
		}
		name, err := cleanName(f.Path)
		if err != nil {
			return nil, nil, err
		}
		if err := t.writeFile(name, content, f.Mode, img.now); err != nil {
			return nil, nil, err
		}
		// Always root-owned with the given mode, whatever the image had there.
		e := t.lookup(name)
		e.hdr.Mode, e.hdr.Uid, e.hdr.Gid, e.hdr.PAXRecords = f.Mode, 0, 0, nil
	}
	if opts.EmbeddedExecutor {
		if err := t.writeFile("etc/tuist-embedded-executor", nil, 0o644, img.now); err != nil {
			return nil, nil, err
		}
	}
	if err := t.applyContract(img.config.Config.Env, img.now); err != nil {
		return nil, nil, fmt.Errorf("sandbox guest contract: %w", err)
	}

	// The rootfs stage's seeds: sbx-init rewrites all three at boot.
	if resolv, err := t.resolve("etc/resolv.conf", false); err == nil {
		t.remove(resolv)
	}
	if err := t.writeFile("etc/hostname", []byte("sandbox\n"), 0o644, img.now); err != nil {
		return nil, nil, err
	}
	if err := t.writeFile("etc/hosts", []byte("127.0.0.1\tlocalhost\n127.0.1.1\tsandbox\n::1\tlocalhost ip6-localhost ip6-loopback\n"), 0o644, img.now); err != nil {
		return nil, nil, err
	}

	return img, t, nil
}

// writeTar writes the tree as one tar: directories, then symlinks and files
// the builder holds in memory, then layer content streamed in layer order, and
// last the further paths of hard-linked content, after the path they link to.
func (t *tree) writeTar(img *image, path string) (err error) {
	img.remainingExpanded = img.maxExpanded
	f, err := os.Create(path)
	if err != nil {
		return err
	}
	defer func() {
		if cerr := f.Close(); err == nil {
			err = cerr
		}
	}()
	bw := bufio.NewWriterSize(f, 1<<20)
	tw := tar.NewWriter(bw)
	header := func(name string, e *entry) error {
		hdr := *e.hdr
		hdr.Name = name
		if e.isDir() {
			hdr.Name += "/"
		}
		return tw.WriteHeader(&hdr)
	}

	streamed := map[source][]string{}
	for _, name := range t.sortedNames(func(*entry) bool { return true }) {
		e := t.entries[name]
		if e.isDir() {
			if err := header(name, e); err != nil {
				return err
			}
		}
	}
	for _, name := range t.sortedNames(func(e *entry) bool { return !e.isDir() }) {
		e := t.entries[name]
		if e.isReg() && e.content == nil && e.hdr.Size > 0 {
			streamed[e.src] = append(streamed[e.src], name)
			continue
		}
		if err := header(name, e); err != nil {
			return err
		}
		if e.isReg() {
			if _, err := tw.Write(e.content); err != nil {
				return err
			}
		}
	}

	var links [][2]string
	for i := range img.layers {
		lr, err := img.openLayer(i)
		if err != nil {
			return err
		}
		tr := tar.NewReader(lr)
		for ordinal := 0; ; ordinal++ {
			_, err := tr.Next()
			if errors.Is(err, io.EOF) {
				break
			}
			if err != nil {
				lr.Close()
				return err
			}
			names := streamed[source{i, ordinal}]
			if len(names) == 0 {
				continue
			}
			first := t.entries[names[0]]
			if err := header(names[0], first); err != nil {
				lr.Close()
				return err
			}
			if n, err := io.Copy(tw, tr); err != nil || n != first.hdr.Size {
				lr.Close()
				return fmt.Errorf("copy /%s: %d of %d bytes: %v", names[0], n, first.hdr.Size, err)
			}
			for _, other := range names[1:] {
				links = append(links, [2]string{other, names[0]})
			}
			delete(streamed, source{i, ordinal})
		}
		err = lr.drain()
		lr.Close()
		if err != nil {
			return err
		}
	}
	if len(streamed) > 0 {
		return fmt.Errorf("%d files lost their layer content", len(streamed))
	}
	sort.Slice(links, func(a, b int) bool { return links[a][0] < links[b][0] })
	for _, l := range links {
		e := t.entries[l[0]]
		hdr := *e.hdr
		hdr.Name, hdr.Typeflag, hdr.Linkname, hdr.Size = l[0], tar.TypeLink, l[1], 0
		if err := tw.WriteHeader(&hdr); err != nil {
			return err
		}
	}
	if err := tw.Close(); err != nil {
		return err
	}
	return bw.Flush()
}

// minSourceTime is the earliest time a build stamps. Images built with
// SOURCE_DATE_EPOCH=0 (ko, Bazel, Nix) record 1970, and a shadow entry last
// changed on day 0 must change its password, which breaks the agent's sudo.
var minSourceTime = time.Date(2025, 1, 1, 0, 0, 0, 0, time.UTC)

// sourceTime is when the image was created, so the files, accounts and
// filesystem the build writes carry the same times on every conversion.
func sourceTime(created string) time.Time {
	t, err := time.Parse(time.RFC3339Nano, created)
	if err != nil || t.Before(minSourceTime) {
		return minSourceTime
	}
	return t.UTC().Truncate(time.Second)
}

// derivedUUID is a version 4 shaped UUID derived from the image and template,
// for the mke2fs values it would otherwise pick at random.
func derivedUUID(purpose, digest, template string) string {
	sum := sha256.Sum256([]byte(purpose + "\x00" + digest + "\x00" + template))
	sum[6] = sum[6]&0x0f | 0x40
	sum[8] = sum[8]&0x3f | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", sum[0:4], sum[4:6], sum[6:8], sum[8:10], sum[10:16])
}
