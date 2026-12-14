package imagebuild

import (
	"archive/tar"
	"errors"
	"fmt"
	"io"
	"path"
	"sort"
	"strings"
)

// entry is one path of the flattened image. Only metadata and, for the few
// files the builder edits or checks, content are kept in memory; regular file
// content is streamed from its layer when the tree is written.
type entry struct {
	hdr   *tar.Header // Name is the cleaned path, without a leading slash
	layer int         // the layer that put it here, -1 for entries the builder adds
	// src is the layer entry a regular file's content comes from: its own, or
	// for a hard link its target's. Paths sharing a src are written as links.
	src     source
	content []byte // kept for captured files and for files the builder writes
}

type source struct{ layer, ordinal int }

func (e *entry) isDir() bool     { return e.hdr.Typeflag == tar.TypeDir }
func (e *entry) isSymlink() bool { return e.hdr.Typeflag == tar.TypeSymlink }
func (e *entry) isReg() bool {
	return e.hdr.Typeflag == tar.TypeReg || e.hdr.Typeflag == tar.TypeRegA
}

// tree is the image's filesystem after its layers are applied. Paths are
// resolved inside the tree only, so a symlink can never point the builder at
// the host: nothing is extracted, and the output is one tar stream.
type tree struct {
	entries        map[string]*entry
	droppedDevices int
	// bytes is the content size of the regular files currently in the tree.
	bytes int64
}

// Captured files: the builder reads them to check and edit the guest contract.
const maxCaptureBytes = 1 << 20

func captured(name string) bool {
	switch name {
	case "etc/passwd", "etc/group", "etc/shadow", "etc/gshadow", "etc/subuid", "etc/subgid",
		"etc/sudoers", "etc/login.defs", "etc/default/useradd":
		return true
	}
	return strings.HasPrefix(name, "etc/skel/")
}

const maxSymlinkHops = 40

var errNotFound = errors.New("not found")

// cleanName turns a tar entry name into a path relative to the root, or fails
// for one that climbs out of it.
func cleanName(name string) (string, error) {
	trimmed := strings.TrimLeft(name, "/")
	for _, part := range strings.Split(trimmed, "/") {
		if part == ".." {
			return "", fmt.Errorf("entry %q climbs out of the root", name)
		}
	}
	cleaned := path.Clean("/" + trimmed)
	if cleaned == "/" {
		return "", nil
	}
	return cleaned[1:], nil
}

// resolve follows symlinks in name inside the tree and returns the path it
// names. With followLast false, a symlink in the last component is kept.
// Missing components are allowed only in the last position.
func (t *tree) resolve(name string, followLast bool) (string, error) {
	hops := 0
	var walk func(base string, rest []string) (string, error)
	walk = func(base string, rest []string) (string, error) {
		for i, part := range rest {
			if part == "" || part == "." {
				continue
			}
			if part == ".." {
				base = parentOf(base)
				continue
			}
			next := part
			if base != "" {
				next = base + "/" + part
			}
			e := t.entries[next]
			last := i == len(rest)-1
			if e == nil {
				if last {
					return next, nil
				}
				return "", fmt.Errorf("%s: %w", next, errNotFound)
			}
			if e.isSymlink() && (!last || followLast) {
				hops++
				if hops > maxSymlinkHops {
					return "", fmt.Errorf("%s: too many levels of symbolic links", name)
				}
				target := e.hdr.Linkname
				newBase := parentOf(next)
				if strings.HasPrefix(target, "/") {
					newBase = ""
				}
				resolved, err := walk(newBase, strings.Split(target, "/"))
				if err != nil {
					return "", err
				}
				base = resolved
				continue
			}
			if !last && !e.isDir() {
				return "", fmt.Errorf("%s is not a directory", next)
			}
			base = next
		}
		return base, nil
	}
	return walk("", strings.Split(name, "/"))
}

func parentOf(name string) string {
	if i := strings.LastIndexByte(name, '/'); i >= 0 {
		return name[:i]
	}
	return ""
}

// lookup returns the entry name resolves to, following symlinks.
func (t *tree) lookup(name string) *entry {
	resolved, err := t.resolve(name, true)
	if err != nil {
		return nil
	}
	return t.entries[resolved]
}

// removeUnder deletes the entries below dir that came from layers older than
// layer (layer -1 removes them all).
func (t *tree) removeUnder(dir string, layer int) {
	prefix := dir + "/"
	if dir == "" {
		prefix = ""
	}
	for name, e := range t.entries {
		if name != dir && strings.HasPrefix(name, prefix) && (layer < 0 || e.layer < layer) {
			t.remove(name)
		}
	}
}

func (t *tree) remove(name string) {
	if e := t.entries[name]; e != nil {
		if e.isReg() {
			t.bytes -= e.hdr.Size
		}
		delete(t.entries, name)
	}
}

// put places e at name, replacing what was there the way overlay layers do:
// a directory over a directory merges, anything else replaces the old entry
// and, when the old one was a directory, everything under it.
func (t *tree) put(name string, e *entry) {
	if old := t.entries[name]; old != nil {
		if !(old.isDir() && e.isDir()) {
			t.removeUnder(name, -1)
		}
		t.remove(name)
	}
	e.hdr.Name = name
	t.entries[name] = e
	if e.isReg() {
		t.bytes += e.hdr.Size
	}
}

// ensureParents creates the missing directories above name, as a layer
// applier does for an entry whose directory no layer listed.
func (t *tree) ensureParents(name string) {
	dir := parentOf(name)
	if dir == "" || t.entries[dir] != nil {
		return
	}
	t.ensureParents(dir)
	t.entries[dir] = &entry{layer: -1, hdr: &tar.Header{
		Typeflag: tar.TypeDir, Name: dir, Mode: 0o755, Format: tar.FormatPAX,
	}}
}

// placeIn resolves the directory part of name inside the tree, so an entry
// under a symlinked directory (Ubuntu's /sbin is usr/sbin) lands where the
// link points, and returns the path the entry takes.
func (t *tree) placeIn(name string) (string, error) {
	dir, base := parentOf(name), name[strings.LastIndexByte(name, '/')+1:]
	if dir == "" {
		return name, nil
	}
	resolvedDir, err := t.resolve(dir, true)
	if err != nil {
		if errors.Is(err, errNotFound) {
			// A missing intermediate directory: created as a plain one.
			resolvedDir = dir
		} else {
			return "", err
		}
	}
	if e := t.entries[resolvedDir]; e != nil && !e.isDir() {
		return "", fmt.Errorf("%s: parent %s is not a directory", name, resolvedDir)
	}
	if resolvedDir == "" {
		return base, nil
	}
	return resolvedDir + "/" + base, nil
}

// applyLayer reads one layer tar into the tree. Content of captured files is
// kept; everything else is skipped and read again when the tree is written.
func (t *tree) applyLayer(layer int, r io.Reader, limits Limits) error {
	tr := tar.NewReader(r)
	for ordinal := 0; ; ordinal++ {
		hdr, err := tr.Next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return fmt.Errorf("layer %d: %w", layer, err)
		}
		name, err := cleanName(hdr.Name)
		if err != nil {
			return fmt.Errorf("layer %d: %w", layer, err)
		}
		if name == "" {
			continue // the root's own entry
		}
		base := name[strings.LastIndexByte(name, '/')+1:]
		if base == ".wh..wh..opq" {
			dir, err := t.resolve(parentOf(name), true)
			if err == nil {
				t.removeUnder(dir, layer)
			}
			continue
		}
		if strings.HasPrefix(base, ".wh.") {
			target := parentOf(name)
			if target != "" {
				target += "/"
			}
			target += strings.TrimPrefix(base, ".wh.")
			if resolved, err := t.placeIn(target); err == nil {
				if old := t.entries[resolved]; old != nil && old.layer < layer {
					t.removeUnder(resolved, -1)
					t.remove(resolved)
				}
			}
			continue
		}
		switch hdr.Typeflag {
		case tar.TypeReg, tar.TypeRegA, tar.TypeDir, tar.TypeSymlink, tar.TypeLink, tar.TypeFifo:
		case tar.TypeChar, tar.TypeBlock:
			// sbx-init mounts devtmpfs; a device node elsewhere is dropped.
			t.droppedDevices++
			continue
		case tar.TypeXGlobalHeader:
			continue
		default:
			return fmt.Errorf("layer %d: %s has unsupported tar type %q", layer, name, hdr.Typeflag)
		}
		placed, err := t.placeIn(name)
		if err != nil {
			return fmt.Errorf("layer %d: %w", layer, err)
		}
		e := &entry{hdr: normalized(hdr), layer: layer, src: source{layer, ordinal}}
		if hdr.Typeflag == tar.TypeLink {
			// A hard link shares its target's content, whichever layer wrote
			// it, even if a later layer replaces the target's path.
			target, err := cleanName(hdr.Linkname)
			if err != nil {
				return fmt.Errorf("layer %d: hard link %s: %w", layer, name, err)
			}
			resolved, err := t.placeIn(target)
			if err != nil {
				return fmt.Errorf("layer %d: hard link %s: %w", layer, name, err)
			}
			te := t.entries[resolved]
			if te == nil || !te.isReg() {
				return fmt.Errorf("layer %d: hard link %s names %s, which is not a regular file", layer, name, target)
			}
			if captured(placed) && te.content == nil {
				return fmt.Errorf("layer %d: %s is a hard link to %s, which the builder does not read", layer, placed, target)
			}
			e.hdr.Typeflag, e.hdr.Linkname, e.hdr.Size = tar.TypeReg, "", te.hdr.Size
			e.hdr.Mode, e.hdr.Uid, e.hdr.Gid = te.hdr.Mode, te.hdr.Uid, te.hdr.Gid
			e.src, e.content = te.src, te.content
		} else if captured(placed) && e.isReg() {
			if hdr.Size > maxCaptureBytes {
				return fmt.Errorf("layer %d: %s is larger than %d bytes", layer, placed, maxCaptureBytes)
			}
			if e.content, err = io.ReadAll(tr); err != nil {
				return fmt.Errorf("layer %d: %s: %w", layer, placed, err)
			}
		}
		t.ensureParents(placed)
		t.put(placed, e)
		if limits.ContentBytes > 0 && t.bytes > limits.ContentBytes {
			return fmt.Errorf("image content exceeds %d bytes", limits.ContentBytes)
		}
		if limits.Entries > 0 && len(t.entries) > limits.Entries {
			return fmt.Errorf("image has more than %d entries", limits.Entries)
		}
	}
	return nil
}

// normalized keeps what the guest filesystem needs from a layer header: type,
// mode, owner, size, modification time, link target and extended attributes.
// User and group names are dropped so nothing looks them up on the host.
func normalized(hdr *tar.Header) *tar.Header {
	out := &tar.Header{
		Typeflag: hdr.Typeflag, Name: hdr.Name, Linkname: hdr.Linkname,
		Size: hdr.Size, Mode: hdr.Mode, Uid: hdr.Uid, Gid: hdr.Gid,
		ModTime: hdr.ModTime, Format: tar.FormatPAX,
	}
	if out.Typeflag == tar.TypeRegA {
		out.Typeflag = tar.TypeReg
	}
	if out.Typeflag != tar.TypeReg {
		out.Size = 0
	}
	for k, v := range hdr.PAXRecords {
		if strings.HasPrefix(k, "SCHILY.xattr.") {
			if out.PAXRecords == nil {
				out.PAXRecords = map[string]string{}
			}
			out.PAXRecords[k] = v
		}
	}
	return out
}

// sortedNames returns the tree's paths matching keep, in path order.
func (t *tree) sortedNames(keep func(*entry) bool) []string {
	var names []string
	for name, e := range t.entries {
		if keep(e) {
			names = append(names, name)
		}
	}
	sort.Strings(names)
	return names
}

// usedMiB estimates what `du -sxm` reports for the tree: 4 KiB blocks for
// directories and file content, hard links counted once, fast symlinks free.
func (t *tree) usedMiB() int64 {
	const block = 4096
	var total int64
	seen := map[source]bool{}
	for _, e := range t.entries {
		switch {
		case e.isDir():
			total += block
		case e.isReg() && e.layer >= 0 && seen[e.src]:
		case e.isReg():
			if e.layer >= 0 {
				seen[e.src] = true
			}
			total += (e.hdr.Size + block - 1) / block * block
		case e.isSymlink() && len(e.hdr.Linkname) >= 60:
			total += block
		}
	}
	return (total + (1<<20 - 1)) >> 20
}
