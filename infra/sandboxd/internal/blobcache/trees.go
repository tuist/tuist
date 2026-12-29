package blobcache

import (
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	repb "github.com/bazelbuild/remote-apis/build/bazel/remote/execution/v2"
	"golang.org/x/sys/unix"
	"google.golang.org/protobuf/proto"
)

// An inputs image also holds materialized input trees: InputDirsDir/<hash>-<size>
// is the complete tree of a Directory digest its scope's actions walked at
// least hotRequests times. The guest executor renames such a tree into the
// action root instead of reading the directory and its descendants from the
// CAS and linking every file (reapi.Worker.takeTree), so an incremental action
// reads only the directories on the path to what changed. The trees are built
// only from the scope's own verified cache entries: each Directory message and
// file blob was downloaded with the scope's credential and checked against its
// digest. Files are hard links to the image's InputsDir blobs, so a tree adds
// no file bytes.
const (
	// InputDirsDir is the image's directory of trees, relative to the
	// workspace. It is root's alone (0700), like InputsDir.
	InputDirsDir = ".sbx-dirs"
	// maxTreeEntries bounds the entries all of an image's trees create.
	// Every tree is complete, so a file appears once per directory above it.
	maxTreeEntries = 400_000
	maxTreeDepth   = 64
	// treeOwner owns a tree's directories: the template's builder account,
	// which runs REAPI commands (sandbox-image's executor.actionUID), as the
	// guest's mkdir makes them.
	treeOwner = 2000
	// TreeEntriesXattr, on a tree's top directory, holds how many entries
	// the guest counts for it: the directory and everything below it. With
	// the directories already the builder's, the guest takes a tree with a
	// rename and this read instead of walking it, which cost about 140 µs a
	// directory on a VM's cold image clone (2026-12-15).
	TreeEntriesXattr = "user.sbx.entries"
)

var errTree = errors.New("tree cannot be materialized")

type treeBuilder struct {
	inputs  string            // the staging InputsDir
	ready   map[string]*entry // the scope's ready entries by <hash>-<size>
	linked  map[string]bool   // blobs in inputs
	modes   map[string]os.FileMode
	failed  map[string]bool
	used    map[string]bool
	bytes   int64
	entries int
	// unowned records that the current tree has a directory treeOwner does
	// not own, so the guest must walk it.
	unowned bool
}

// writeTrees materializes the hot Directory entries under staging and returns
// how many trees it built. A tree needs every descendant Directory message and
// file blob ready in the scope's cache, no symlinks (the guest checks those
// against the action root, which a tree does not know), and one mode per file
// blob, since its paths share the image blob's inode. A tree that does not
// qualify is left out; the guest then reads that directory as before.
func (c *Cache) writeTrees(ns, staging string, hot []*entry, linked []string, linkedBytes int64) (int, error) {
	prefix := ns + "/"
	b := &treeBuilder{inputs: filepath.Join(staging, InputsDir), ready: map[string]*entry{}, linked: map[string]bool{}, modes: map[string]os.FileMode{}, failed: map[string]bool{}, used: map[string]bool{}, bytes: linkedBytes}
	type hotDir struct {
		name string
		hits int
	}
	var hotDirs []hotDir
	c.mu.Lock()
	for key, e := range c.entries {
		if strings.HasPrefix(key, prefix) && e.elem != nil {
			b.ready[strings.TrimPrefix(key, prefix)] = e
		}
	}
	for _, e := range hot {
		if e.dir {
			hotDirs = append(hotDirs, hotDir{filepath.Base(e.path), e.hits})
		}
	}
	c.mu.Unlock()
	// The entry budget goes to the most requested directories first. In name
	// order it ran out a third of the way through the hash space, so a
	// scope's newer trees were never built (2026-12-15).
	slices.SortStableFunc(hotDirs, func(a, b hotDir) int { return b.hits - a.hits })
	dirs := make([]string, len(hotDirs))
	for i, d := range hotDirs {
		dirs[i] = d.name
	}
	if len(dirs) == 0 {
		return 0, nil
	}
	for _, key := range linked {
		b.linked[strings.TrimPrefix(key, prefix)] = true
	}
	trees := filepath.Join(staging, InputDirsDir)
	if err := os.Mkdir(trees, 0o700); err != nil {
		return 0, err
	}
	built := 0
	for _, name := range dirs {
		dst := filepath.Join(trees, name)
		entries := b.entries
		b.unowned = false
		if err := b.build(dst, name, 0); err != nil {
			// What was removed no longer counts against the budget.
			b.entries = entries
			b.failed[name] = true
			if err := os.RemoveAll(dst); err != nil {
				return built, err
			}
			continue
		}
		if !b.unowned {
			// Without the attribute the guest walks the tree, as before.
			_ = unix.Setxattr(dst, TreeEntriesXattr, []byte(strconv.Itoa(1+b.entries-entries)), 0)
		}
		built++
	}
	// Keep what the trees use as warm as the hot entries: the guest stops
	// listing a taken tree's descendants.
	c.mu.Lock()
	for name := range b.used {
		if e := c.entries[prefix+name]; e != nil && e.elem != nil {
			c.lru.MoveToBack(e.elem)
		}
	}
	c.mu.Unlock()
	return built, nil
}

func (b *treeBuilder) build(dst, name string, depth int) error {
	e := b.ready[name]
	if depth > maxTreeDepth || b.failed[name] || e == nil {
		return errTree
	}
	data, err := os.ReadFile(e.path)
	if err != nil {
		return errTree
	}
	var d repb.Directory
	if proto.Unmarshal(data, &d) != nil || len(d.Symlinks) > 0 {
		return errTree
	}
	if err := b.mkdir(dst); err != nil {
		return err
	}
	b.used[name] = true
	seen := map[string]bool{}
	entry := func(n string) error {
		b.entries++
		if b.entries > maxTreeEntries || n == "" || n == "." || n == ".." || strings.ContainsAny(n, "/\x00") || seen[n] {
			return errTree
		}
		seen[n] = true
		return nil
	}
	for _, f := range d.Files {
		if err := entry(f.Name); err != nil {
			return err
		}
		if err := b.file(filepath.Join(dst, f.Name), f); err != nil {
			return err
		}
	}
	for _, sub := range d.Directories {
		if err := entry(sub.Name); err != nil {
			return err
		}
		digest := sub.GetDigest()
		if !validHash(digest.GetHash()) || digest.GetSizeBytes() < 0 {
			return errTree
		}
		p := filepath.Join(dst, sub.Name)
		if digest.GetSizeBytes() == 0 {
			// The empty Directory has no blob to read.
			if err := b.mkdir(p); err != nil {
				return err
			}
			continue
		}
		if err := b.build(p, digest.GetHash()+"-"+strconv.FormatInt(digest.GetSizeBytes(), 10), depth+1); err != nil {
			return err
		}
	}
	return nil
}

func (b *treeBuilder) mkdir(p string) error {
	if err := os.Mkdir(p, 0o755); err != nil {
		return err
	}
	if os.Lchown(p, treeOwner, treeOwner) != nil {
		b.unowned = true
	}
	return os.Chmod(p, 0o755)
}

// file links a file node to its image blob, which then has the node's mode.
func (b *treeBuilder) file(p string, f *repb.FileNode) error {
	digest := f.GetDigest()
	size := digest.GetSizeBytes()
	if !validHash(digest.GetHash()) || size < 0 {
		return errTree
	}
	mode := os.FileMode(0o644)
	if f.IsExecutable {
		mode = 0o755
	}
	if size == 0 {
		if err := os.WriteFile(p, nil, mode); err != nil {
			return err
		}
		return os.Chmod(p, mode)
	}
	name := digest.GetHash() + "-" + strconv.FormatInt(size, 10)
	blob := filepath.Join(b.inputs, name)
	if !b.linked[name] {
		e := b.ready[name]
		if e == nil || e.size != size || b.bytes+size > maxImageBlobBytes {
			return errTree
		}
		if err := os.Link(e.path, blob); err != nil {
			return errTree
		}
		b.linked[name] = true
		b.bytes += size
	}
	if m, ok := b.modes[name]; ok && m != mode {
		return errTree
	} else if !ok {
		if err := os.Chmod(blob, mode); err != nil {
			return err
		}
		b.modes[name] = mode
	}
	b.used[name] = true
	return os.Link(blob, p)
}
