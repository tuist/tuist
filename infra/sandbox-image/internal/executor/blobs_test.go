package executor

import (
	"crypto/sha256"
	"encoding/hex"
	"os"
	"path/filepath"
	"strconv"
	"syscall"
	"testing"

	re "github.com/bazelbuild/remote-apis/build/bazel/remote/execution/v2"
)

func digestOf(b []byte) *re.Digest {
	h := sha256.Sum256(b)
	return &re.Digest{Hash: hex.EncodeToString(h[:]), SizeBytes: int64(len(b))}
}

func TestKeepBlobsStoresOnlyFilesMatchingTheirDigest(t *testing.T) {
	store, root := t.TempDir(), t.TempDir()
	write := func(p string, b []byte) {
		if err := os.WriteFile(filepath.Join(root, p), b, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	good := []byte("module A")
	write("good.swiftmodule", good)
	tool := []byte("#!/bin/sh\n")
	write("tool", tool)
	// The action rewrote this one after the worker hashed it: same size,
	// other bytes.
	write("changed.o", []byte("evil!"))
	changed := digestOf([]byte("clean"))
	// A link out of the root, and a FIFO no one will ever write.
	if err := os.Symlink("/etc/hosts", filepath.Join(root, "link")); err != nil {
		t.Fatal(err)
	}
	if err := syscall.Mkfifo(filepath.Join(root, "fifo"), 0o600); err != nil {
		t.Fatal(err)
	}
	files := []keptFile{
		{path: "good.swiftmodule", digest: digestOf(good)},
		{path: "good.swiftmodule", digest: digestOf(good)},
		{path: "tool", digest: digestOf(tool), executable: true},
		{path: "changed.o", digest: changed},
		{path: "link", digest: digestOf([]byte("x"))},
		{path: "fifo", digest: digestOf([]byte("y"))},
		{path: "missing", digest: digestOf([]byte("z"))},
	}

	if got := keepBlobsIn(store, root, files, 0); got != 2 {
		t.Fatalf("added %d blobs, want 2", got)
	}
	name := func(d *re.Digest) string { return filepath.Join(store, d.Hash+"-"+strconv.FormatInt(d.SizeBytes, 10)) }
	if b, err := os.ReadFile(name(digestOf(good))); err != nil || string(b) != string(good) {
		t.Fatalf("good blob = %q, %v", b, err)
	}
	if info, err := os.Stat(name(digestOf(tool))); err != nil || info.Mode().Perm() != 0o755 {
		t.Fatalf("tool blob mode = %v, %v; want 0755", info, err)
	}
	if info, _ := os.Stat(name(digestOf(good))); info.Mode().Perm() != 0o644 {
		t.Fatalf("good blob mode = %v, want 0644", info.Mode().Perm())
	}
	if _, err := os.Lstat(name(changed)); !os.IsNotExist(err) {
		t.Fatalf("a file that does not match its digest was stored: %v", err)
	}
	entries, _ := os.ReadDir(store)
	if len(entries) != 2 {
		t.Fatalf("store holds %d entries, want 2 and no temporary files", len(entries))
	}
}

func TestKeepBlobsLeavesTheFloorFree(t *testing.T) {
	store, root := t.TempDir(), t.TempDir()
	b := []byte("output")
	if err := os.WriteFile(filepath.Join(root, "out"), b, 0o600); err != nil {
		t.Fatal(err)
	}
	if got := keepBlobsIn(store, root, []keptFile{{path: "out", digest: digestOf(b)}}, freeBytes(store)); got != 0 {
		t.Fatalf("added %d blobs past the free-space floor", got)
	}
}
