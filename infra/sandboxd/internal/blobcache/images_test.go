package blobcache

import (
	"bufio"
	"context"
	"encoding/json"
	"golang.org/x/sys/unix"
	"io/fs"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	repb "github.com/bazelbuild/remote-apis/build/bazel/remote/execution/v2"
	"google.golang.org/protobuf/proto"
)

// treeRecorder stands in for mkfs.ext4: it records the tree an image would
// hold, file names to contents and modes, by image path.
type treeRecorder struct {
	mu    sync.Mutex
	trees map[string]map[string]string
	modes map[string]fs.FileMode
}

func (r *treeRecorder) mkfs(_ context.Context, image, root string) error {
	tree := map[string]string{}
	err := filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil || p == root {
			return err
		}
		rel, _ := filepath.Rel(root, p)
		info, err := d.Info()
		if err != nil {
			return err
		}
		r.mu.Lock()
		r.modes[rel] = info.Mode()
		r.mu.Unlock()
		if !d.IsDir() {
			b, err := os.ReadFile(p)
			if err != nil {
				return err
			}
			tree[rel] = string(b)
		}
		return nil
	})
	r.mu.Lock()
	r.trees[image] = tree
	r.mu.Unlock()
	return err
}

func waitImage(t *testing.T, c *Cache, s Scope, bytes int64) string {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		if p, ok := c.Image(s, bytes); ok {
			return p
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("no inputs image was built")
	return ""
}

func TestInputsImageHoldsOnlyTheScopesRepeatedBlobsReadOnly(t *testing.T) {
	c, cas, endpoint := setup(t, 1<<20)
	rec := &treeRecorder{trees: map[string]map[string]string{}, modes: map[string]fs.FileMode{}}
	c.Mkfs = rec.mkfs
	a := Scope{Endpoint: endpoint, Instance: "a", Token: "token-a"}
	b := Scope{Endpoint: endpoint, Instance: "b", Token: "token-b"}
	hot, hotSize := cas.put("toolchain library")
	once, onceSize := cas.put("read by one action")
	other, otherSize := cas.put("other project's library")
	for _, r := range []struct {
		s    Scope
		hash string
		size int64
	}{{a, hot, hotSize}, {a, hot, hotSize}, {a, once, onceSize}, {b, other, otherSize}, {b, other, otherSize}} {
		if _, err := readAll(t, c, r.s, r.hash, r.size); err != nil {
			t.Fatal(err)
		}
	}
	const workspace = 64 << 20
	imageA := waitImage(t, c, a, workspace)
	imageB := waitImage(t, c, b, workspace)
	rec.mu.Lock()
	defer rec.mu.Unlock()
	name := func(hash string, size int64) string {
		return filepath.Join(InputsDir, hash+"-"+itoa(size))
	}
	if got := rec.trees[imageA]; len(got) != 1 || got[name(hot, hotSize)] != "toolchain library" {
		t.Fatalf("scope a's image holds %v, want only its repeated blob", got)
	}
	if got := rec.trees[imageB]; len(got) != 1 || got[name(other, otherSize)] != "other project's library" {
		t.Fatalf("scope b's image holds %v, want only its own blob", got)
	}
	if m := rec.modes[InputsDir]; !m.IsDir() || m.Perm() != 0o700 {
		t.Fatalf("inputs directory mode %v, want root's alone", m)
	}
	if m := rec.modes[name(hot, hotSize)]; m.Perm() != 0o444 {
		t.Fatalf("blob mode %v, want read-only", m)
	}
	// An image is only handed out for the workspace size it was built for.
	if _, ok := c.Image(a, workspace*2); ok {
		t.Fatal("image handed out for another workspace size")
	}
}

func TestBlobFillDropsTheInputsImageWhenNoBlobIsLeftToEvict(t *testing.T) {
	const budget = 256 << 10
	c, cas, endpoint := setup(t, budget)
	// The image takes most of the budget on disk.
	c.Mkfs = func(_ context.Context, image, _ string) error {
		return os.WriteFile(image, make([]byte, 192<<10), 0o600)
	}
	s := Scope{Endpoint: endpoint, Instance: "a", Token: "token-a"}
	hot, hotSize := cas.put("toolchain library")
	for range 2 {
		if _, err := readAll(t, c, s, hot, hotSize); err != nil {
			t.Fatal(err)
		}
	}
	image := waitImage(t, c, s, 1<<20)
	large := string(make([]byte, 128<<10))
	hash, size := cas.put(large)
	got, err := readAll(t, c, s, hash, size)
	if err != nil {
		t.Fatalf("blob that fits once the image is gone: %v", err)
	}
	if got != large {
		t.Fatal("blob content differs")
	}
	if _, ok := c.Image(s, 1<<20); ok {
		t.Fatal("image still handed out after it was dropped for a blob")
	}
	if _, err := os.Stat(image); !os.IsNotExist(err) {
		t.Fatalf("dropped image still on disk: %v", err)
	}
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

func TestInputsImageAfterARestartHoldsTheRestoredBlobs(t *testing.T) {
	c, cas, endpoint := setup(t, 1<<20)
	a := Scope{Endpoint: endpoint, Instance: "a", Token: "token-a"}
	first, firstSize := cas.put("crate read once before the restart")
	second, secondSize := cas.put("toolchain read once before the restart")
	for _, h := range []struct {
		hash string
		size int64
	}{{first, firstSize}, {second, secondSize}} {
		if _, err := readAll(t, c, a, h.hash, h.size); err != nil {
			t.Fatal(err)
		}
	}

	r := restart(t, c, 1<<20)
	rec := &treeRecorder{trees: map[string]map[string]string{}, modes: map[string]fs.FileMode{}}
	r.Mkfs = rec.mkfs
	// No blob was requested since the restart, yet the first image already
	// holds what the previous daemon served.
	image := waitImage(t, r, a, 64<<20)
	rec.mu.Lock()
	defer rec.mu.Unlock()
	got := rec.trees[image]
	if len(got) != 2 || got[filepath.Join(InputsDir, first+"-"+itoa(firstSize))] != "crate read once before the restart" ||
		got[filepath.Join(InputsDir, second+"-"+itoa(secondSize))] != "toolchain read once before the restart" {
		t.Fatalf("first image after a restart holds %v, want both restored blobs", got)
	}
}

// want sends one want request on the guest's socket, as the executor does
// before it seals.
func want(t *testing.T, socket string, list string) {
	t.Helper()
	conn, err := net.Dial("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	line, _ := json.Marshal(Request{Op: "want", Length: int64(len(list))})
	conn.Write(append(append(line, '\n'), list...))
	answer, err := bufio.NewReader(conn).ReadSlice('\n')
	if err != nil || !strings.Contains(string(answer), `"ok":true`) {
		t.Fatalf("want answered %q, %v", answer, err)
	}
}

func TestInputsImageHoldsSmallInputsTwoActionsWanted(t *testing.T) {
	c, cas, endpoint := setup(t, 1<<20)
	rec := &treeRecorder{trees: map[string]map[string]string{}, modes: map[string]fs.FileMode{}}
	c.Mkfs = rec.mkfs
	a := Scope{Endpoint: endpoint, Instance: "a", Token: "token-a"}
	header, headerSize := cas.put("header read by every action")
	edited, editedSize := cas.put("source edited between actions")
	entry := func(hash string, size int64) string { return hash + " " + itoa(size) + "\n" }
	// Two actions read the header in batches; the edited source changed in
	// between, so the second action read another version. Invalid lines and
	// blobs the project cannot read are skipped.
	for _, list := range []string{
		entry(header, headerSize) + entry(edited, editedSize) + "not a digest\n",
		entry(header, headerSize) + entry(strings.Repeat("c", 64), 5),
	} {
		socket, _ := serve(t, c, a)
		want(t, socket, list)
	}
	image := waitImage(t, c, a, 64<<20)
	rec.mu.Lock()
	defer rec.mu.Unlock()
	if got := rec.trees[image]; len(got) != 1 || got[filepath.Join(InputsDir, header+"-"+itoa(headerSize))] != "header read by every action" {
		t.Fatalf("image holds %v, want only the input both actions read", got)
	}
	if n := cas.readCount("a", header); n != 1 {
		t.Fatalf("header downloaded %d times, want once", n)
	}
}

func TestInputsImageMaterializesRepeatedDirectoriesFromVerifiedBlobs(t *testing.T) {
	c, cas, endpoint := setup(t, 1<<20)
	type file struct {
		mode  fs.FileMode
		data  string
		inode uint64
	}
	var mu sync.Mutex
	trees := map[string]map[string]file{}
	c.Mkfs = func(_ context.Context, image, root string) error {
		tree := map[string]file{}
		err := filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
			if err != nil || d.IsDir() {
				return err
			}
			rel, _ := filepath.Rel(root, p)
			info, err := d.Info()
			if err != nil {
				return err
			}
			b, err := os.ReadFile(p)
			tree[rel] = file{mode: info.Mode().Perm(), data: string(b), inode: info.Sys().(*syscall.Stat_t).Ino}
			return err
		})
		mu.Lock()
		trees[image] = tree
		mu.Unlock()
		return err
	}
	s := Scope{Endpoint: endpoint, Instance: "a", Token: "token-a"}
	put := func(m proto.Message) *repb.Digest {
		b, err := proto.Marshal(m)
		if err != nil {
			t.Fatal(err)
		}
		hash, size := cas.put(string(b))
		return &repb.Digest{Hash: hash, SizeBytes: size}
	}
	blob := func(data string) *repb.Digest {
		hash, size := cas.put(data)
		return &repb.Digest{Hash: hash, SizeBytes: size}
	}
	header, source, tool := blob("header"), blob("source"), blob("tool")
	include := put(&repb.Directory{Files: []*repb.FileNode{{Name: "kura.h", Digest: header}}})
	crate := put(&repb.Directory{
		Files:       []*repb.FileNode{{Name: "build.sh", Digest: tool, IsExecutable: true}, {Name: "empty", Digest: &repb.Digest{Hash: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}}, {Name: "lib.rs", Digest: source}},
		Directories: []*repb.DirectoryNode{{Name: "include", Digest: include}},
	})
	linked := put(&repb.Directory{Symlinks: []*repb.SymlinkNode{{Name: "up", Target: "../include"}}})
	// One blob as a plain and an executable file cannot share an inode.
	mixed := put(&repb.Directory{Files: []*repb.FileNode{{Name: "a", Digest: header}, {Name: "b", Digest: header, IsExecutable: true}}})
	line := func(d *repb.Digest) string { return d.Hash + " " + itoa(d.SizeBytes) + "\n" }
	// Two actions walk the directories and read the header in batches. The
	// sources and the tool each reached the node once, so they are not hot
	// on their own.
	dirs := "dir " + line(crate) + "dir " + line(include) + "dir " + line(linked) + "dir " + line(mixed)
	for _, list := range []string{dirs + line(header) + line(source) + line(tool), dirs + line(header)} {
		socket, _ := serve(t, c, s)
		want(t, socket, list)
	}
	// Downloads finish in the background; an image built before them lacks
	// the trees, and the next waits for rebuildInterval.
	deadline := time.Now().Add(5 * time.Second)
	for _, d := range []*repb.Digest{crate, include, linked, mixed, header, source, tool} {
		key := s.Key() + "/" + d.Hash + "-" + itoa(d.SizeBytes)
		for {
			c.mu.Lock()
			e := c.entries[key]
			ready := e != nil && e.elem != nil
			c.mu.Unlock()
			if ready || time.Now().After(deadline) {
				break
			}
			time.Sleep(5 * time.Millisecond)
		}
	}
	var tree map[string]file
	for time.Now().Before(deadline) {
		image, ok := c.Image(s, 64<<20)
		mu.Lock()
		tree = trees[image]
		mu.Unlock()
		if ok && tree[filepath.Join(InputDirsDir, crate.Hash+"-"+itoa(crate.SizeBytes), "lib.rs")].data != "" {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	name := func(d *repb.Digest) string { return d.Hash + "-" + itoa(d.SizeBytes) }
	at := func(parts ...string) file { return tree[filepath.Join(parts...)] }
	crateDir := filepath.Join(InputDirsDir, name(crate))
	for _, c := range []struct {
		path string
		blob *repb.Digest
		data string
		mode fs.FileMode
	}{
		{filepath.Join(crateDir, "lib.rs"), source, "source", 0o644},
		{filepath.Join(crateDir, "build.sh"), tool, "tool", 0o755},
		{filepath.Join(crateDir, "include", "kura.h"), header, "header", 0o644},
		{filepath.Join(InputDirsDir, name(include), "kura.h"), header, "header", 0o644},
	} {
		got, image := tree[c.path], at(InputsDir, name(c.blob))
		if got.data != c.data || got.mode != c.mode || got.inode != image.inode || image.inode == 0 {
			t.Fatalf("%s: %+v, image blob %+v: want %q, mode %v, sharing the image blob's inode", c.path, got, image, c.data, c.mode)
		}
	}
	if f, ok := tree[filepath.Join(crateDir, "empty")]; !ok || f.data != "" || f.mode != 0o644 {
		t.Fatalf("empty file: %+v %v", f, ok)
	}
	for _, d := range []*repb.Digest{linked, mixed} {
		for p := range tree {
			if strings.HasPrefix(p, filepath.Join(InputDirsDir, name(d))) {
				t.Fatalf("image holds %s, a tree it cannot materialize faithfully", p)
			}
		}
	}
}

func TestInputsImageRebuildsWhenHotBlobsAreListedAsDirectories(t *testing.T) {
	c, cas, endpoint := setup(t, 1<<20)
	var mu sync.Mutex
	treesIn := map[string]int{}
	c.Mkfs = func(_ context.Context, image, root string) error {
		entries, _ := os.ReadDir(filepath.Join(root, InputDirsDir))
		mu.Lock()
		treesIn[image] = len(entries)
		mu.Unlock()
		return nil
	}
	s := Scope{Endpoint: endpoint, Instance: "a", Token: "token-a"}
	header, headerSize := cas.put("header")
	b, err := proto.Marshal(&repb.Directory{Files: []*repb.FileNode{{Name: "kura.h", Digest: &repb.Digest{Hash: header, SizeBytes: headerSize}}}})
	if err != nil {
		t.Fatal(err)
	}
	dir, dirSize := cas.put(string(b))
	line := func(hash string, size int64) string { return hash + " " + itoa(size) + "\n" }
	// As after a restart: the directory's blob is hot, but no guest has
	// listed it as a directory yet.
	for range 2 {
		socket, _ := serve(t, c, s)
		want(t, socket, line(dir, dirSize)+line(header, headerSize))
	}
	first := waitImage(t, c, s, 64<<20)
	for range 2 {
		socket, _ := serve(t, c, s)
		want(t, socket, "dir "+line(dir, dirSize)+line(header, headerSize))
	}
	ns := s.Key()
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		c.mu.Lock()
		c.images[ns].builtAt = time.Time{} // past rebuildInterval
		c.mu.Unlock()
		if image, ok := c.Image(s, 64<<20); ok && image != first {
			mu.Lock()
			n := treesIn[image]
			mu.Unlock()
			if n != 1 {
				t.Fatalf("rebuilt image holds %d trees, want 1", n)
			}
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("the image was not rebuilt once its blobs were listed as directories")
}

func TestInputsImageAfterARestartKeepsItsDirectoryTrees(t *testing.T) {
	c, cas, endpoint := setup(t, 1<<20)
	probe := filepath.Join(c.Dir(), "probe")
	if err := os.WriteFile(probe, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if unix.Setxattr(probe, dirXattr, []byte("1"), 0) != nil {
		t.Skip("the test filesystem has no user extended attributes")
	}
	os.Remove(probe)
	s := Scope{Endpoint: endpoint, Instance: "a", Token: "token-a"}
	header, headerSize := cas.put("header")
	b, err := proto.Marshal(&repb.Directory{Files: []*repb.FileNode{{Name: "kura.h", Digest: &repb.Digest{Hash: header, SizeBytes: headerSize}}}})
	if err != nil {
		t.Fatal(err)
	}
	dir, dirSize := cas.put(string(b))
	for _, h := range []struct {
		hash string
		size int64
	}{{dir, dirSize}, {header, headerSize}} {
		if _, err := readAll(t, c, s, h.hash, h.size); err != nil {
			t.Fatal(err)
		}
	}
	socket, _ := serve(t, c, s)
	want(t, socket, "dir "+dir+" "+itoa(dirSize)+"\n")

	r := restart(t, c, 1<<20)
	var mu sync.Mutex
	treesIn := map[string]int{}
	r.Mkfs = func(_ context.Context, image, root string) error {
		entries, _ := os.ReadDir(filepath.Join(root, InputDirsDir))
		mu.Lock()
		treesIn[image] = len(entries)
		mu.Unlock()
		return nil
	}
	// No guest listed the directory since the restart.
	image := waitImage(t, r, s, 64<<20)
	mu.Lock()
	defer mu.Unlock()
	if treesIn[image] != 1 {
		t.Fatalf("first image after a restart holds %d trees, want 1", treesIn[image])
	}
}

func TestARestartRanksBlobsByTheirLastRead(t *testing.T) {
	c, cas, endpoint := setup(t, 1<<20)
	s := Scope{Endpoint: endpoint, Instance: "a", Token: "token-a"}
	toolchain, toolchainSize := cas.put("toolchain downloaded long ago")
	crate, crateSize := cas.put("crate downloaded later")
	for _, h := range []struct {
		hash string
		size int64
	}{{toolchain, toolchainSize}, {crate, crateSize}} {
		if _, err := readAll(t, c, s, h.hash, h.size); err != nil {
			t.Fatal(err)
		}
	}
	path := func(hash string, size int64) string {
		return filepath.Join(c.Dir(), s.Key(), hash+"-"+itoa(size))
	}
	// As days after both downloads, the toolchain first.
	c.mu.Lock()
	for _, e := range c.entries {
		e.touched = time.Time{}
	}
	c.mu.Unlock()
	os.Chtimes(path(toolchain, toolchainSize), time.Now().Add(-2*time.Hour), time.Now().Add(-2*time.Hour))
	os.Chtimes(path(crate, crateSize), time.Now().Add(-time.Hour), time.Now().Add(-time.Hour))

	if _, err := readAll(t, c, s, toolchain, toolchainSize); err != nil {
		t.Fatal(err)
	}
	found, err := leftBlobs(c.Dir())
	if err != nil {
		t.Fatal(err)
	}
	if len(found) != 2 || found[0].path != path(toolchain, toolchainSize) {
		t.Fatalf("a restart ranks %v first, want the toolchain read last", found)
	}
}

func TestInputsImageRebuildsEarlyOnceForHotBlobsItLacks(t *testing.T) {
	c, cas, endpoint := setup(t, 1<<20)
	c.earlyRebuild = 10
	rec := &treeRecorder{trees: map[string]map[string]string{}, modes: map[string]fs.FileMode{}}
	c.Mkfs = rec.mkfs
	s := Scope{Endpoint: endpoint, Instance: "a", Token: "token-a"}
	readTwice := func(content string) string {
		hash, size := cas.put(content)
		for range 2 {
			if _, err := readAll(t, c, s, hash, size); err != nil {
				t.Fatal(err)
			}
		}
		return filepath.Join(InputsDir, hash+"-"+itoa(size))
	}
	readTwice("crate the first actions read")
	first := waitImage(t, c, s, 64<<20)
	ns := s.Key()
	// The last build took long, so the regular spacing is an hour away,
	// and rebuildInterval has passed.
	pastInterval := func() {
		c.mu.Lock()
		c.images[ns].took = 6 * time.Minute
		c.images[ns].builtAt = time.Now().Add(-rebuildInterval - time.Second)
		c.mu.Unlock()
	}
	pastInterval()
	if image, _ := c.Image(s, 64<<20); image != first {
		t.Fatal("rebuilt within the regular spacing without a missed hot blob")
	}

	toolchain := readTwice("toolchain a later action read over vsock")
	// The second read is the hot one the image lacks.
	readTwice("another crate")
	pastInterval()
	var second string
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		if image, ok := c.Image(s, 64<<20); ok && image != first {
			second = image
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	rec.mu.Lock()
	_, holds := rec.trees[second][toolchain]
	rec.mu.Unlock()
	if second == "" || !holds {
		t.Fatal("no early rebuild picked up the hot toolchain the image lacked")
	}

	// One early rebuild per regular interval.
	readTwice("a third crate")
	pastInterval()
	time.Sleep(50 * time.Millisecond)
	if image, _ := c.Image(s, 64<<20); image != second {
		t.Fatal("rebuilt early twice within one regular interval")
	}
}
