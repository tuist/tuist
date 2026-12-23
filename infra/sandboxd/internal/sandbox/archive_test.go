package sandbox

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/pkg/archive"
	"github.com/tuist/tuist/infra/sandboxd/internal/fakevm"
	"github.com/tuist/tuist/infra/sandboxd/internal/template"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
	"github.com/tuist/tuist/infra/sandboxd/internal/vm"
	"github.com/tuist/tuist/infra/sandboxd/internal/vsock"
)

// objectStore stands in for presigned multipart uploads and downloads.
type objectStore struct {
	mu    sync.Mutex
	parts map[int][]byte
	// gate, when set, holds every part upload until it is closed.
	gate chan struct{}
	// gets records each download's Range header.
	gets []string
	// slowRanges, when set, delays every ranged download that does not
	// reach the object's end: the memory and disk chunks, not the tail.
	slowRanges time.Duration
	// failBefore, when set, fails every ranged download that starts before
	// it: with an archive's TailOffset, its memory chunks.
	failBefore int64
	// getGate, when set, holds every download until it is closed.
	getGate chan struct{}
}

func newObjectStore(t *testing.T) (*objectStore, *httptest.Server) {
	store := &objectStore{parts: map[int][]byte{}}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case http.MethodPut:
			if store.gate != nil {
				select {
				case <-store.gate:
				case <-r.Context().Done():
					return
				}
			}
			number, _ := strconv.Atoi(r.URL.Query().Get("partNumber"))
			data, _ := io.ReadAll(r.Body)
			store.mu.Lock()
			store.parts[number] = data
			store.mu.Unlock()
			w.Header().Set("ETag", fmt.Sprintf(`"etag-%d"`, number))
		case http.MethodGet:
			store.mu.Lock()
			store.gets = append(store.gets, r.Header.Get("Range"))
			slow, getGate, failBefore := store.slowRanges, store.getGate, store.failBefore
			store.mu.Unlock()
			var from int64
			if _, err := fmt.Sscanf(r.Header.Get("Range"), "bytes=%d-", &from); err == nil && from < failBefore {
				http.Error(w, "unavailable", http.StatusServiceUnavailable)
				return
			}
			if getGate != nil {
				select {
				case <-getGate:
				case <-r.Context().Done():
					return
				}
			}
			end := fmt.Sprintf("-%d", len(store.object())-1)
			if rng := r.Header.Get("Range"); slow > 0 && rng != "" && !strings.HasSuffix(rng, end) {
				select {
				case <-time.After(slow):
				case <-r.Context().Done():
					return
				}
			}
			http.ServeContent(w, r, "", time.Time{}, bytes.NewReader(store.object()))
		}
	}))
	t.Cleanup(server.Close)
	return store, server
}

func (s *objectStore) object() []byte {
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []byte
	for i := 1; i <= len(s.parts); i++ {
		out = append(out, s.parts[i]...)
	}
	return out
}

func archiveArgs(server *httptest.Server, id string) protocol.ArchiveArgs {
	urls := make([]string, 64)
	for i := range urls {
		urls[i] = fmt.Sprintf("%s/archive?partNumber=%d", server.URL, i+1)
	}
	return protocol.ArchiveArgs{SandboxID: id, PartSize: 1 << 20, PartURLs: urls}
}

func TestArchiveAndRestoreOnAnotherNode(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	store, server := newObjectStore(t)
	h.create(t, "source", 1)
	sourceRoot := vm.RootDir(h.jailBase, "source")
	workspace, err := os.OpenFile(filepath.Join(sourceRoot, "workspace.ext4"), os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := workspace.WriteAt([]byte("uncommitted work"), 300<<20); err != nil {
		t.Fatal(err)
	}
	workspace.Close()

	if _, err := h.m.Archive(ctx, archiveArgs(server, "source")); !errors.Is(err, ErrNotPaused) {
		t.Fatalf("archiving a running sandbox must fail, got %v", err)
	}
	if _, err := h.m.Pause(ctx, "source"); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.Archive(ctx, archiveArgs(server, "source")); !errors.Is(err, ErrDisksNotSynced) {
		t.Fatalf("archiving a sandbox whose pause did not sync its disks must fail, got %v", err)
	}
	if len(store.object()) != 0 {
		t.Fatal("a refused archive must not upload anything")
	}
	if _, err := h.m.Resume(ctx, "source"); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.PauseWith(ctx, protocol.PauseArgs{SandboxID: "source", SyncDisks: true}); err != nil {
		t.Fatal(err)
	}
	res, err := h.m.Archive(ctx, archiveArgs(server, "source"))
	if err != nil {
		t.Fatalf("archive: %v", err)
	}
	object := store.object()
	sum := sha256.Sum256(object)
	if res.Bytes != int64(len(object)) || res.SHA256 != hex.EncodeToString(sum[:]) || !res.DisksSynced {
		t.Fatalf("archive result %+v does not describe the object", res)
	}
	if len(res.Parts) == 0 || res.Parts[0].ETag != `"etag-1"` {
		t.Fatalf("parts %+v", res.Parts)
	}
	if res.Bytes > 1<<20 {
		t.Fatalf("a mostly empty 1 GiB workspace archived to %d bytes", res.Bytes)
	}
	if info, _ := h.m.Status(ctx, "source"); info.State != protocol.StatePaused {
		t.Fatalf("archiving must leave the sandbox paused, got %s", info.State)
	}
	if err := h.m.Delete(ctx, "source"); err != nil {
		t.Fatal(err)
	}

	// Another node: nothing of the source on disk, not even the template.
	other := newHarness(t)
	if err := os.RemoveAll(other.tmplDir); err != nil {
		t.Fatal(err)
	}
	source := &protocol.ArchiveSource{URL: server.URL + "/archive", Bytes: res.Bytes, SHA256: res.SHA256}
	if _, err := other.m.Create(ctx, protocol.CreateArgs{SandboxID: "restored", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 1, FromArchive: source}); err != nil {
		t.Fatalf("restore: %v", err)
	}
	restoredRoot := vm.RootDir(other.jailBase, "restored")
	data, _ := os.ReadFile(filepath.Join(restoredRoot, "workspace.ext4"))
	if len(data) != 1<<30 || string(data[300<<20:300<<20+16]) != "uncommitted work" {
		t.Fatal("the restored workspace must hold what the guest wrote")
	}
	if vm.Exists(filepath.Join(restoredRoot, "mem")) {
		t.Fatal("a restored sandbox has no memory image until its first pause")
	}
	booted := other.launcher.Last()
	for _, call := range booted.Calls() {
		if call.Path == "/snapshot/load" {
			t.Fatal("a restored sandbox must cold boot")
		}
	}
	meta, _ := LoadMetadata(restoredRoot)
	if meta.State != protocol.StateRunning || meta.Tag != "t1" || meta.ID != "restored" {
		t.Fatalf("restored metadata %+v", meta)
	}
	if _, err := other.m.Pause(ctx, "restored"); err != nil {
		t.Fatalf("pause restored: %v", err)
	}

	corrupt := &protocol.ArchiveSource{URL: source.URL, Bytes: source.Bytes, SHA256: strings.Repeat("0", 64)}
	if _, err := other.m.Create(ctx, protocol.CreateArgs{SandboxID: "corrupt", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 1, FromArchive: corrupt}); err == nil {
		t.Fatal("an archive that fails its checksum must not boot")
	}
	if _, err := other.m.Create(ctx, protocol.CreateArgs{SandboxID: "wrongsize", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 2, FromArchive: source}); err == nil {
		t.Fatal("a workspace size mismatch must fail")
	}
	for _, id := range []string{"corrupt", "wrongsize"} {
		if vm.Exists(vm.JailDir(other.jailBase, id)) {
			t.Fatalf("a failed restore must remove the jail of %s", id)
		}
	}
	if string(store.object()) != string(object) {
		t.Fatal("a restore must never change the archive")
	}
}

func TestResumeInterruptsAnArchive(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	store, server := newObjectStore(t)
	store.gate = make(chan struct{})
	defer close(store.gate)
	h.create(t, "busy", 1)
	if _, err := h.m.PauseWith(ctx, protocol.PauseArgs{SandboxID: "busy", SyncDisks: true}); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() {
		_, err := h.m.Archive(ctx, archiveArgs(server, "busy"))
		done <- err
	}()
	for {
		sb, _ := h.m.get("busy")
		sb.mu.Lock()
		started := sb.cancelArchive != nil
		sb.mu.Unlock()
		if started {
			break
		}
	}
	if _, err := h.m.Resume(ctx, "busy"); err != nil {
		t.Fatalf("resume during an archive: %v", err)
	}
	if err := <-done; !errors.Is(err, ErrArchiveInterrupted) {
		t.Fatalf("the archive must report the interruption, got %v", err)
	}
}

func TestArchiveDisksRestoresOnAnotherNode(t *testing.T) {
	h := newHarness(t)
	// fakevm.CopyFile reads whole files into memory; a 1 GiB workspace
	// needs a copy that keeps holes, as a reflink does.
	h.m.cloneFile = sparseCopy
	ctx := context.Background()
	store, server := newObjectStore(t)
	if err := os.MkdirAll(h.m.cfg.SnapshotDir, 0o700); err != nil {
		t.Fatal(err)
	}
	h.create(t, "source", 1)
	workspacePath := filepath.Join(vm.RootDir(h.jailBase, "source"), "workspace.ext4")
	writeAt := func(text string) {
		t.Helper()
		workspace, err := os.OpenFile(workspacePath, os.O_WRONLY, 0)
		if err != nil {
			t.Fatal(err)
		}
		defer workspace.Close()
		if _, err := workspace.WriteAt([]byte(text), 300<<20); err != nil {
			t.Fatal(err)
		}
	}
	writeAt("project set up")
	if _, err := h.m.PauseWith(ctx, protocol.PauseArgs{SandboxID: "source", SyncDisks: true}); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.SaveDisks(ctx, protocol.SaveDisksArgs{SandboxID: "source", SnapshotID: "snap1"}); err != nil {
		t.Fatal(err)
	}
	// The source keeps working after the save; the snapshot must not follow it.
	writeAt("later changes!")

	args := archiveArgs(server, "")
	missing := protocol.ArchiveDisksArgs{SnapshotID: "absent", PartSize: args.PartSize, PartURLs: args.PartURLs}
	if _, err := h.m.ArchiveDisks(ctx, missing); !errors.Is(err, ErrDiskSnapshotNotFound) {
		t.Fatalf("archiving an unknown disk snapshot must fail with not found, got %v", err)
	}
	res, err := h.m.ArchiveDisks(ctx, protocol.ArchiveDisksArgs{SnapshotID: "snap1", PartSize: args.PartSize, PartURLs: args.PartURLs})
	if err != nil {
		t.Fatalf("archive disks: %v", err)
	}
	object := store.object()
	sum := sha256.Sum256(object)
	if res.Bytes != int64(len(object)) || res.SHA256 != hex.EncodeToString(sum[:]) || !res.DisksSynced || len(res.Parts) == 0 {
		t.Fatalf("archive result %+v does not describe the object", res)
	}
	if infos := h.m.DiskSnapshots(); len(infos) != 1 || infos[0].ID != "snap1" {
		t.Fatalf("archiving must keep the disk snapshot on the node, got %+v", infos)
	}

	other := newHarness(t)
	// The shared download clones the 1 GiB workspace into each jail, and
	// fakevm.CopyFile reads whole files.
	other.m.cloneFile = sparseCopy
	if err := os.RemoveAll(other.tmplDir); err != nil {
		t.Fatal(err)
	}
	source := &protocol.ArchiveSource{URL: server.URL + "/archive", Bytes: res.Bytes, SHA256: res.SHA256}
	if _, err := other.m.Create(ctx, protocol.CreateArgs{SandboxID: "fresh", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 1, FromArchive: source}); err != nil {
		t.Fatalf("create from the disk snapshot archive: %v", err)
	}
	restored := filepath.Join(vm.RootDir(other.jailBase, "fresh"), "workspace.ext4")
	got := make([]byte, 14)
	file, err := os.Open(restored)
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	if _, err := file.ReadAt(got, 300<<20); err != nil {
		t.Fatal(err)
	}
	if vm.FileSize(restored) != 1<<30 || string(got) != "project set up" {
		t.Fatalf("a sandbox created from the archive must hold the snapshot's disks, not the source's later writes; got %q", got)
	}

	// The archive holds no memory, so it cold boots and can take a cache
	// drive like a disk-snapshot clone; one with a memory image cannot.
	other.m.cfg.CacheImageDir = filepath.Join(other.dataDir, "cache-images")
	if err := os.MkdirAll(other.m.cfg.CacheImageDir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(other.m.cfg.CacheImageDir, "go-cache"), []byte("warm cache"), 0o644); err != nil {
		t.Fatal(err)
	}
	withMemory := *source
	withMemory.TailOffset, withMemory.TailSHA256 = 1, "00"
	if _, err := other.m.Create(ctx, protocol.CreateArgs{SandboxID: "warm-cached", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 1, FromArchive: &withMemory, CacheImage: "go-cache"}); !errors.Is(err, ErrCacheImage) {
		t.Fatalf("an archive with memory must refuse a cache drive, got %v", err)
	}
	if _, err := other.m.Create(ctx, protocol.CreateArgs{SandboxID: "cached", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 1, FromArchive: source, CacheImage: "go-cache"}); err != nil {
		t.Fatalf("create from the disk snapshot archive with a cache drive: %v", err)
	}
	if data, _ := os.ReadFile(filepath.Join(vm.RootDir(other.jailBase, "cached"), "cache.ext4")); string(data) != "warm cache" {
		t.Fatalf("the restored sandbox must get a clone of the cache image, got %q", data)
	}
	cacheDrive := false
	for _, call := range other.launcher.Last().Calls() {
		cacheDrive = cacheDrive || call.Path == "/drives/cache"
	}
	if !cacheDrive {
		t.Fatal("the cold boot from the archive must attach the cache drive")
	}
	if err := other.m.Delete(ctx, "cached"); err != nil {
		t.Fatal(err)
	}

	// A copy on the other node: an archive of another workspace size is
	// refused and leaves nothing behind, a matching one becomes a disk
	// snapshot the node clones like one it saved itself.
	other.m.cloneFile = sparseCopy
	mismatch := protocol.CopyDisksArgs{SnapshotID: "snap1", Template: "default", WorkspaceGB: 2, FromArchive: source}
	if _, err := other.m.CopyDisks(ctx, mismatch); !errors.Is(err, ErrArchiveMismatch) {
		t.Fatalf("copying an archive of another workspace size must fail with a mismatch, got %v", err)
	}
	if infos := other.m.DiskSnapshots(); len(infos) != 0 {
		t.Fatalf("a refused copy must leave no disk snapshot, got %+v", infos)
	}
	copyArgs := protocol.CopyDisksArgs{SnapshotID: "snap1", Template: "default", WorkspaceGB: 1, FromArchive: source}
	if _, err := other.m.CopyDisks(ctx, copyArgs); err != nil {
		t.Fatalf("copy disks: %v", err)
	}
	if infos := other.m.DiskSnapshots(); len(infos) != 1 || infos[0].ID != "snap1" || infos[0].WorkspaceGB != 1 {
		t.Fatalf("the copy must be listed as the disk snapshot, got %+v", infos)
	}
	// A repeated copy keeps the one already there without downloading.
	if _, err := other.m.CopyDisks(ctx, protocol.CopyDisksArgs{SnapshotID: "snap1", Template: "default", WorkspaceGB: 1, FromArchive: &protocol.ArchiveSource{URL: server.URL + "/gone", Bytes: 1, SHA256: "00"}}); err != nil {
		t.Fatalf("copying a snapshot the node holds must succeed, got %v", err)
	}
	if _, err := other.m.Create(ctx, protocol.CreateArgs{SandboxID: "cloned", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 1, FromDiskSnapshot: "snap1"}); err != nil {
		t.Fatalf("create from the copied disk snapshot: %v", err)
	}
	cloned, err := os.Open(filepath.Join(vm.RootDir(other.jailBase, "cloned"), "workspace.ext4"))
	if err != nil {
		t.Fatal(err)
	}
	defer cloned.Close()
	if _, err := cloned.ReadAt(got, 300<<20); err != nil {
		t.Fatal(err)
	}
	if string(got) != "project set up" {
		t.Fatalf("a sandbox cloned from the copy must hold the snapshot's disks, got %q", got)
	}

	// A burst of creates from the archive on one node downloads it once
	// and clones each sandbox's disks from that download.
	gate := make(chan struct{})
	release := sync.OnceFunc(func() { close(gate) })
	defer release()
	store.mu.Lock()
	store.gets = nil
	store.getGate = gate
	store.mu.Unlock()
	const burst = 3
	errs := make(chan error, burst)
	for i := range burst {
		go func() {
			_, err := other.m.Create(ctx, protocol.CreateArgs{SandboxID: fmt.Sprintf("burst-%d", i), Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 1, FromArchive: source})
			errs <- err
		}()
	}
	deadline := time.Now().Add(10 * time.Second)
	for {
		other.m.downloadsMu.Lock()
		waiting := 0
		for _, d := range other.m.downloads {
			waiting += d.users
		}
		other.m.downloadsMu.Unlock()
		if waiting == burst {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("%d of %d creates wait on a shared download", waiting, burst)
		}
		time.Sleep(10 * time.Millisecond)
	}
	release()
	for range burst {
		if err := <-errs; err != nil {
			t.Fatalf("create in a burst from the archive: %v", err)
		}
	}
	store.mu.Lock()
	gets := len(store.gets)
	store.mu.Unlock()
	if gets != 1 {
		t.Fatalf("a burst of %d creates must download the archive once, got %d downloads", burst, gets)
	}
	for i := range burst {
		file, err := os.Open(filepath.Join(vm.RootDir(other.jailBase, fmt.Sprintf("burst-%d", i)), "workspace.ext4"))
		if err != nil {
			t.Fatal(err)
		}
		_, err = file.ReadAt(got, 300<<20)
		file.Close()
		if err != nil {
			t.Fatal(err)
		}
		if string(got) != "project set up" {
			t.Fatalf("sandbox burst-%d must hold the snapshot's disks, got %q", i, got)
		}
	}
	entries, err := os.ReadDir(other.m.cfg.SnapshotDir)
	if err != nil {
		t.Fatal(err)
	}
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), diskSnapshotTmpPrefix) {
			t.Fatalf("the shared download must leave nothing behind, found %s", entry.Name())
		}
	}
}

// sparseCopy copies src to dst, leaving zero blocks as holes.
func sparseCopy(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	info, err := in.Stat()
	if err != nil {
		return err
	}
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o644)
	if err != nil {
		return err
	}
	defer out.Close()
	block := make([]byte, 1<<20)
	zero := make([]byte, len(block))
	for offset := int64(0); offset < info.Size(); offset += int64(len(block)) {
		n, err := in.ReadAt(block, offset)
		if err != nil && !errors.Is(err, io.EOF) {
			return err
		}
		if n > 0 && string(block[:n]) != string(zero[:n]) {
			if _, err := out.WriteAt(block[:n], offset); err != nil {
				return err
			}
		}
	}
	return out.Truncate(info.Size())
}

func TestArchiveWithMemoryResumesWarmOnACompatibleNode(t *testing.T) {
	if !fakevm.UserfaultfdSupported() {
		t.Skip("this kernel has no unprivileged userfaultfd")
	}
	ctx := context.Background()
	node := func(compat string) *harness {
		h := newHarness(t)
		h.m.cfg.SnapshotCompat = compat
		h.launcher.SizedMemory = true
		return h
	}
	h := node("zen5")
	store, server := newObjectStore(t)
	args := protocol.CreateArgs{SandboxID: "src", Template: "default", VCPUs: 2, MemoryMB: 128, WorkspaceGB: 1}
	if _, err := h.m.Create(ctx, args); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.PauseWith(ctx, protocol.PauseArgs{SandboxID: "src", SyncDisks: true}); err != nil {
		t.Fatal(err)
	}
	// What the guest had in memory, which the restore must hand back.
	memPath := filepath.Join(vm.RootDir(h.jailBase, "src"), "mem")
	mem, err := os.OpenFile(memPath, os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	for _, at := range []int64{5 << 20, 33<<20 + 123, 128<<20 - 8192} {
		if _, err := mem.WriteAt(bytes.Repeat([]byte(fmt.Sprintf("page@%d ", at)), 300), at); err != nil {
			t.Fatal(err)
		}
	}
	mem.Close()
	want, _ := os.ReadFile(memPath)
	// The chunks the guest touched on its last resume, which the archive
	// carries so the restore fetches them first; the restored memory must
	// not depend on it.
	if err := saveWorkingSet(vm.RootDir(h.jailBase, "src"), workingSetFile, []int{528, 2047, 80, 1024}); err != nil {
		t.Fatal(err)
	}

	sb, err := h.m.get("src")
	if err != nil {
		t.Fatal(err)
	}
	sb.mu.Lock()
	sb.meta.EgressResolved = map[netip.Addr]string{netip.MustParseAddr("203.0.113.7"): "api.example.com"}
	sb.mu.Unlock()

	archiveArgs := archiveArgs(server, "src")
	if res, err := h.m.Archive(ctx, archiveArgs); err != nil || res.TailOffset != 0 {
		t.Fatalf("an archive the server did not ask memory of answered %+v, %v", res, err)
	}
	store.mu.Lock()
	store.parts = map[int][]byte{}
	store.mu.Unlock()
	archiveArgs.Memory = true
	res, err := h.m.Archive(ctx, archiveArgs)
	if err != nil {
		t.Fatal(err)
	}
	if res.TailOffset <= 0 || res.TailOffset >= res.Bytes || res.Compat != "zen5" || res.MemoryBytes != 4*archive.MemoryChunkSize {
		t.Fatalf("archive result %+v does not describe its memory", res)
	}
	if err := h.m.Delete(ctx, "src"); err != nil {
		t.Fatal(err)
	}
	source := &protocol.ArchiveSource{URL: server.URL + "/archive", Bytes: res.Bytes, SHA256: res.SHA256, TailOffset: res.TailOffset, TailSHA256: res.TailSHA256}

	other := node("zen5")
	other.m.cfg.DiffSnapshots = true
	restore := args
	restore.SandboxID, restore.FromArchive = "dst", source
	restore.Egress = &protocol.Egress{Domains: []string{"api.example.com"}}
	created, err := other.m.Create(ctx, restore)
	if err != nil {
		t.Fatalf("restore: %v", err)
	}
	if !created.MemoryPending {
		t.Fatal("a warm restore must report its memory as pending")
	}
	// The guest still holds the addresses it resolved on the other node.
	if calls := strings.Join(other.net.Snapshot(), "\n"); !strings.Contains(calls, "domains=[api.example.com] resolved=map[203.0.113.7:api.example.com]") {
		t.Fatalf("the restore forgot what the guest had resolved:\n%s", calls)
	}
	store.mu.Lock()
	firstGet := store.gets[0]
	store.mu.Unlock()
	if firstGet != fmt.Sprintf("bytes=%d-%d", res.TailOffset, res.Bytes-1) {
		t.Fatalf("the restore read %q first, not the disk stream", firstGet)
	}
	inst := other.launcher.Last()
	var backend any
	for _, call := range inst.Calls() {
		if call.Path == "/actions" {
			t.Fatal("a warm restore must not boot the kernel")
		}
		if call.Path == "/snapshot/load" {
			backend = call.Body["mem_backend"].(map[string]any)["backend_type"]
		}
	}
	if backend != "Uffd" {
		t.Fatalf("snapshot loaded with %v memory", backend)
	}
	if loaded := other.events.wait(t, protocol.EventMemoryLoaded, 10*time.Second); loaded.SandboxID != "dst" {
		t.Fatalf("memory_loaded for %q", loaded.SandboxID)
	}
	if !bytes.Equal(inst.Memory(), want) {
		t.Fatal("the restored guest memory differs from the archived image")
	}
	// The restore leaves its own list for the next archive: what it
	// faulted on plus what the prefetch served, so the stored chunks the
	// archive named ([16 63 2]) stay listed; local resumes' list is not
	// touched.
	dstRoot := vm.RootDir(other.jailBase, "dst")
	if got := loadWorkingSet(dstRoot, archiveWorkingSetFile, 64); !slices.Contains(got, 16) || !slices.Contains(got, 63) || !slices.Contains(got, 2) || slices.Contains(got, 32) {
		t.Fatalf("the restore's working set %v does not keep the stored chunks its archive named", got)
	}
	if _, err := os.Lstat(filepath.Join(dstRoot, workingSetFile)); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("a restore from archive wrote the local resumes' working set (%v)", err)
	}
	// Loaded, the memory is released: the VM no longer depends on this
	// daemon, so an in-place upgrade keeps it running.
	if lazy, served := other.m.HandoverBlocked(); lazy != 0 || served != 0 {
		t.Fatalf("after its memory loaded, a warm restore still blocks a handover: %d lazy, %d served", lazy, served)
	}
	// With Diff snapshots, the restore wrote the archived memory to the
	// jail's memory file and loaded the VM with dirty-page tracking, so its
	// first pause is a Diff onto that file.
	if base, err := os.ReadFile(filepath.Join(vm.RootDir(other.jailBase, "dst"), "mem")); err != nil || !bytes.Equal(base, want) {
		t.Fatalf("the restore's memory base differs from the archived image (%v)", err)
	}
	var tracked, snapshotType any
	if _, err := other.m.Pause(ctx, "dst"); err != nil {
		t.Fatalf("pause after a warm restore: %v", err)
	}
	for _, call := range inst.Calls() {
		switch call.Path {
		case "/snapshot/load":
			tracked = call.Body["track_dirty_pages"]
		case "/snapshot/create":
			snapshotType = call.Body["snapshot_type"]
		}
	}
	if tracked != true || snapshotType != "Diff" {
		t.Fatalf("a warm restore loaded with track_dirty_pages %v and paused with a %v snapshot, want true and Diff", tracked, snapshotType)
	}

	// A guest whose memory takes longer to fault in from the archive than
	// BootTimeout, and that answers only once it is all on the node, gets
	// its BootTimeout after the load instead of a cold boot.
	slow := node("zen5")
	slow.m.cfg.BootTimeout = 400 * time.Millisecond
	store.mu.Lock()
	store.slowRanges = 800 * time.Millisecond
	store.mu.Unlock()
	agent := slow.m.agent
	slow.m.agent = func(path string) vsock.Agent {
		return lateAgent{Agent: agent(path), from: time.Now().Add(time.Second)}
	}
	restore.SandboxID = "slow"
	created, err = slow.m.Create(ctx, restore)
	store.mu.Lock()
	store.slowRanges = 0
	store.mu.Unlock()
	if err != nil {
		t.Fatalf("restore whose memory loaded slower than BootTimeout: %v", err)
	}
	if !created.MemoryPending {
		t.Fatal("a guest that answered after its memory loaded must resume warm, not cold boot")
	}
	if launched := slow.launcher.Instances(); len(launched) != 1 {
		t.Fatalf("want only the warm restore, launched %d instances", len(launched))
	}

	// A guest whose memory cannot be fetched never answers, so its synced
	// disks cold boot once the memory server stops, well inside the wait a
	// slow load gets.
	unfetchable := node("zen5")
	unfetchable.m.cfg.BootTimeout = 10 * time.Second
	unfetchable.launcher.HungRestores = true
	store.mu.Lock()
	store.failBefore = source.TailOffset
	store.mu.Unlock()
	restore.SandboxID = "nomem"
	// A deadline gives the wait a bound, as the server's restore timeout
	// does: without one a slow load waits on.
	restoreCtx, cancelRestore := context.WithTimeout(ctx, 40*time.Second)
	defer cancelRestore()
	started := time.Now()
	created, err = unfetchable.m.Create(restoreCtx, restore)
	store.mu.Lock()
	store.failBefore = 0
	store.mu.Unlock()
	if err != nil {
		t.Fatalf("restore whose memory cannot be fetched: %v", err)
	}
	if created.MemoryPending || len(unfetchable.launcher.Instances()) != 2 {
		t.Fatalf("want the warm restore, then a cold boot; memory pending %v, launched %d instances", created.MemoryPending, len(unfetchable.launcher.Instances()))
	}
	if took := time.Since(started); took > unfetchable.m.cfg.BootTimeout {
		t.Fatalf("the cold boot started after %s, want it once the memory server stopped", took)
	}

	// A node that cannot load the VM state cold boots the disks.
	third := node("zen4")
	restore.SandboxID = "cold"
	created, err = third.m.Create(ctx, restore)
	if err != nil {
		t.Fatalf("cold restore: %v", err)
	}
	if created.MemoryPending {
		t.Fatal("a cold restore has no memory pending")
	}
	for _, call := range third.launcher.Last().Calls() {
		if call.Path == "/snapshot/load" {
			t.Fatal("an incompatible node must not load the VM state")
		}
	}

	// A node with the same key whose KVM refuses the VM state (as 6.8.0-149
	// refused 6.8.0-151's MSRs) cold boots the synced disks instead of
	// failing every restore.
	refusing := node("zen5")
	refusing.launcher.RefuseSnapshotLoads = true
	restore.SandboxID = "refused"
	created, err = refusing.m.Create(ctx, restore)
	if err != nil {
		t.Fatalf("restore on a node that refuses the VM state: %v", err)
	}
	if created.MemoryPending {
		t.Fatal("a cold boot after a refused load has no memory pending")
	}
	if launched := refusing.launcher.Instances(); len(launched) != 2 {
		t.Fatalf("want the refused load and a cold boot, launched %d instances", len(launched))
	}
	booted := false
	for _, call := range refusing.launcher.Last().Calls() {
		booted = booted || call.Path == "/actions"
	}
	if !booted {
		t.Fatal("the disks were not cold booted after the refused load")
	}

	// A guest that never answers is not cold booted while its Firecracker,
	// which did not die, may still write the disks.
	hung := node("zen5")
	hung.m.cfg.BootTimeout = 300 * time.Millisecond
	hung.launcher.HungRestores = true
	hung.launcher.FailKill = true
	t.Cleanup(func() {
		for _, inst := range hung.launcher.Instances() {
			inst.Crash()
		}
	})
	restore.SandboxID = "hung"
	if _, err := hung.m.Create(ctx, restore); !errors.Is(err, ErrVMNotKilled) {
		t.Fatalf("restore of a hung guest that did not die: %v, want %v", err, ErrVMNotKilled)
	}
	if launched := hung.launcher.Instances(); len(launched) != 1 {
		t.Fatalf("want only the warm restore, launched %d instances", len(launched))
	}
	for _, call := range hung.launcher.Last().Calls() {
		if call.Path == "/actions" {
			t.Fatal("the disks of a VM that did not die were cold booted")
		}
	}
	if vm.Exists(vm.JailDir(hung.jailBase, "hung")) {
		t.Fatal("a failed restore must remove its jail")
	}
	if len(store.object()) == 0 {
		t.Fatal("a failed restore must leave the archive")
	}
}

func TestUnsyncedPauseArchivesOnlyWithItsMemory(t *testing.T) {
	ctx := context.Background()
	node := func(compat string) *harness {
		h := newHarness(t)
		h.m.cfg.SnapshotCompat = compat
		h.launcher.SizedMemory = true
		return h
	}
	h := node("zen5")
	store, server := newObjectStore(t)
	args := protocol.CreateArgs{SandboxID: "src", Template: "default", VCPUs: 2, MemoryMB: 128, WorkspaceGB: 1}
	if _, err := h.m.Create(ctx, args); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.Pause(ctx, "src"); err != nil {
		t.Fatal(err)
	}
	archiveArgs := archiveArgs(server, "src")
	if _, err := h.m.Archive(ctx, archiveArgs); !errors.Is(err, ErrDisksNotSynced) {
		t.Fatalf("an unsynced pause archived without its memory: %v", err)
	}
	archiveArgs.Memory = true
	res, err := h.m.Archive(ctx, archiveArgs)
	if err != nil {
		t.Fatalf("an unsynced pause must archive with its memory: %v", err)
	}
	if res.DisksSynced || res.TailOffset <= 0 || res.Compat != "zen5" {
		t.Fatalf("archive result %+v must carry the memory and say the disks are unsynced", res)
	}
	source := &protocol.ArchiveSource{URL: server.URL + "/archive", Bytes: res.Bytes, SHA256: res.SHA256, TailOffset: res.TailOffset, TailSHA256: res.TailSHA256}

	// A node that cannot load the memory must not cold boot the disks.
	other := node("zen4")
	restore := args
	restore.SandboxID, restore.FromArchive = "cold", source
	if _, err := other.m.Create(ctx, restore); !errors.Is(err, ErrArchiveNeedsWarmRestore) {
		t.Fatalf("an unsynced archive cold booted on an incompatible node: %v", err)
	}
	if vm.Exists(vm.JailDir(other.jailBase, "cold")) {
		t.Fatal("a refused restore must remove its jail")
	}
	if len(store.object()) == 0 {
		t.Fatal("a refused restore must leave the archive")
	}

	// Its memory image, taken while the guest hung, never answers once
	// loaded, so a compatible node cold boots the disks instead of failing
	// every restore.
	if !fakevm.UserfaultfdSupported() {
		t.Skip("this kernel has no unprivileged userfaultfd")
	}
	hung := node("zen5")
	hung.m.cfg.BootTimeout = 300 * time.Millisecond
	hung.launcher.HungRestores = true
	restore.SandboxID = "hung"
	created, err := hung.m.Create(ctx, restore)
	if err != nil {
		t.Fatalf("restore of an unsynced archive whose guest hung: %v", err)
	}
	if created.MemoryPending {
		t.Fatal("a cold boot has no memory pending")
	}
	launched := hung.launcher.Instances()
	if len(launched) != 2 {
		t.Fatalf("want the warm restore, then a cold boot; launched %d instances", len(launched))
	}
	booted := false
	for _, call := range launched[1].Calls() {
		booted = booted || call.Path == "/actions"
	}
	if !booted {
		t.Fatal("the second instance did not boot the kernel")
	}
	if st, err := hung.m.Status(ctx, "hung"); err != nil || st.State != protocol.StateRunning {
		t.Fatalf("after the cold boot: %+v, %v", st, err)
	}
}

func TestArchiveWithLazyDisksRestoresTheirDisks(t *testing.T) {
	testArchiveWithLazyDisks(t, nil)
}

// A sealed archive restores the same ways, holds none of the guest's bytes
// in the clear, and opens only with its own key and ID.
func TestSealedArchiveWithLazyDisksRestoresTheirDisks(t *testing.T) {
	testArchiveWithLazyDisks(t, &protocol.ArchiveSeal{Key: bytes.Repeat([]byte{7}, 32), ID: "2/9f1c"})
}

// A disk snapshot archived with lazy disks holds only their indexes in its
// disk stream, and a create or a copy from it gets the snapshot's disks,
// with no memory image ahead of them.
func TestArchiveDisksWithLazyDisksRestoresAndCopies(t *testing.T) {
	h := newHarness(t)
	h.m.cloneFile = sparseCopy
	ctx := context.Background()
	_, server := newObjectStore(t)
	if err := os.MkdirAll(h.m.cfg.SnapshotDir, 0o700); err != nil {
		t.Fatal(err)
	}
	h.create(t, "source", 1)
	root := vm.RootDir(h.jailBase, "source")
	workspace, err := os.OpenFile(filepath.Join(root, "workspace.ext4"), os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	// One write straddles two 2 MiB chunks.
	for _, at := range []int64{0, 300<<20 + 7, 4<<20 - 3} {
		if _, err := workspace.WriteAt(bytes.Repeat([]byte(fmt.Sprintf("disk@%d ", at)), 100), at); err != nil {
			t.Fatal(err)
		}
	}
	workspace.Close()
	if _, err := h.m.PauseWith(ctx, protocol.PauseArgs{SandboxID: "source", SyncDisks: true}); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.SaveDisks(ctx, protocol.SaveDisksArgs{SandboxID: "source", SnapshotID: "snap1"}); err != nil {
		t.Fatal(err)
	}
	wantWorkspace, _ := os.ReadFile(filepath.Join(root, "workspace.ext4"))
	wantRootfs, _ := os.ReadFile(filepath.Join(root, "rootfs.ext4"))

	args := archiveArgs(server, "")
	res, err := h.m.ArchiveDisks(ctx, protocol.ArchiveDisksArgs{SnapshotID: "snap1", PartSize: args.PartSize, PartURLs: args.PartURLs, LazyDisks: true})
	if err != nil {
		t.Fatalf("archive disks: %v", err)
	}
	if !res.LazyDisks || res.TailOffset <= 0 || res.TailSHA256 == "" || res.Compat != "" || res.MemoryBytes != 0 {
		t.Fatalf("archive result %+v does not describe lazy disks without memory", res)
	}
	if tail := res.Bytes - res.TailOffset; tail > 64<<10 {
		t.Fatalf("the disk stream is %d bytes; it must not hold the disks", tail)
	}
	source := &protocol.ArchiveSource{URL: server.URL + "/archive", Bytes: res.Bytes, SHA256: res.SHA256, TailOffset: res.TailOffset, TailSHA256: res.TailSHA256, LazyDisks: true}
	sameDisks := func(t *testing.T, what, dir string) {
		t.Helper()
		gotWorkspace, _ := os.ReadFile(filepath.Join(dir, "workspace.ext4"))
		gotRootfs, _ := os.ReadFile(filepath.Join(dir, "rootfs.ext4"))
		if !bytes.Equal(gotWorkspace, wantWorkspace) || !bytes.Equal(gotRootfs, wantRootfs) {
			t.Fatalf("%s: the disks differ from the snapshot's", what)
		}
		for _, name := range []string{"workspace.ext4.fill", "rootfs.ext4.fill", "workspace.ext4.index", "rootfs.ext4.index"} {
			if vm.Exists(filepath.Join(dir, name)) {
				t.Fatalf("%s: %s left behind", what, name)
			}
		}
	}

	other := newHarness(t)
	other.m.cloneFile = sparseCopy
	if err := os.RemoveAll(other.tmplDir); err != nil {
		t.Fatal(err)
	}
	if _, err := other.m.Create(ctx, protocol.CreateArgs{SandboxID: "fresh", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 1, FromArchive: source}); err != nil {
		t.Fatalf("create from the lazy disk snapshot archive: %v", err)
	}
	sameDisks(t, "create", vm.RootDir(other.jailBase, "fresh"))

	// It cold boots, so it takes a granted cache. An archive with memory does
	// not, and is refused before the node copies one for it.
	other.m.cfg.CacheImageDir, other.m.cfg.CacheImagesBytes = filepath.Join(other.dataDir, "cache-images"), 1<<30
	if err := os.MkdirAll(other.m.cfg.CacheImageDir, 0o700); err != nil {
		t.Fatal(err)
	}
	agent := &copyingAgent{masters: map[string]string{"a": "cache a"}, copies: map[string]int{}}
	other.m.cacheImages.source = agent
	withMemory := *source
	withMemory.LazyDisks = false
	cached := protocol.CreateArgs{SandboxID: "cached", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 1, FromArchive: &withMemory, CacheGrant: grantFor("a")}
	if _, err := other.m.Create(ctx, cached); !errors.Is(err, ErrCacheImage) || agent.copies["a"] != 0 {
		t.Fatalf("an archive with memory answered %v after %d copies", err, agent.copies["a"])
	}
	cached.FromArchive = source
	if created, err := other.m.Create(ctx, cached); err != nil || created.CacheGeneration != 2 {
		t.Fatalf("create from the lazy archive with a cache grant: generation %d, %v", created.CacheGeneration, err)
	}
	if data, _ := os.ReadFile(filepath.Join(vm.RootDir(other.jailBase, "cached"), "cache.ext4")); string(data) != "cache a" {
		t.Fatalf("the sandbox got cache %q", data)
	}

	if _, err := other.m.CopyDisks(ctx, protocol.CopyDisksArgs{SnapshotID: "snap1", Template: "default", WorkspaceGB: 1, FromArchive: source}); err != nil {
		t.Fatalf("copy disks: %v", err)
	}
	_, dir, err := other.m.loadDiskSnapshot("snap1")
	if err != nil {
		t.Fatalf("the copy must be a disk snapshot: %v", err)
	}
	sameDisks(t, "copy", dir)
}

func testArchiveWithLazyDisks(t *testing.T, seal *protocol.ArchiveSeal) {
	if !fakevm.UserfaultfdSupported() {
		t.Skip("this kernel has no unprivileged userfaultfd")
	}
	ctx := context.Background()
	node := func(compat string) *harness {
		h := newHarness(t)
		h.m.cfg.SnapshotCompat = compat
		h.launcher.SizedMemory = true
		return h
	}
	h := node("zen5")
	store, server := newObjectStore(t)
	args := protocol.CreateArgs{SandboxID: "src", Template: "default", VCPUs: 2, MemoryMB: 128, WorkspaceGB: 1}
	if _, err := h.m.Create(ctx, args); err != nil {
		t.Fatal(err)
	}
	root := vm.RootDir(h.jailBase, "src")
	// Writes in three chunks of the sparse workspace, one straddling two.
	workspace, err := os.OpenFile(filepath.Join(root, "workspace.ext4"), os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	for _, at := range []int64{0, 300<<20 + 7, 4<<20 - 3} {
		if _, err := workspace.WriteAt(bytes.Repeat([]byte(fmt.Sprintf("disk@%d ", at)), 100), at); err != nil {
			t.Fatal(err)
		}
	}
	// Incompressible, so an unsealed object holds it as written.
	marker := make([]byte, 4096)
	if _, err := rand.Read(marker); err != nil {
		t.Fatal(err)
	}
	if _, err := workspace.WriteAt(marker, 8<<20); err != nil {
		t.Fatal(err)
	}
	workspace.Close()
	if _, err := h.m.PauseWith(ctx, protocol.PauseArgs{SandboxID: "src", SyncDisks: true}); err != nil {
		t.Fatal(err)
	}
	wantWorkspace, _ := os.ReadFile(filepath.Join(root, "workspace.ext4"))
	wantRootfs, _ := os.ReadFile(filepath.Join(root, "rootfs.ext4"))

	archiveArgs := archiveArgs(server, "src")
	archiveArgs.Memory, archiveArgs.LazyDisks, archiveArgs.Seal = true, true, seal
	res, err := h.m.Archive(ctx, archiveArgs)
	if err != nil {
		t.Fatal(err)
	}
	if !res.LazyDisks || res.TailOffset <= 0 {
		t.Fatalf("archive result %+v does not describe lazy disks", res)
	}
	if res.Sealed != (seal != nil) {
		t.Fatalf("archive result says sealed %v for seal %v", res.Sealed, seal != nil)
	}
	// What the guest wrote is in an unsealed object and nowhere in a
	// sealed one.
	if found := bytes.Contains(store.object(), marker[:256]); found != (seal == nil) {
		t.Fatalf("the workspace's bytes in the object: %v, sealed: %v", found, seal != nil)
	}
	// The disk stream holds the kernel, the VM state and the indexes, not
	// the disks.
	if tail := res.Bytes - res.TailOffset; tail > 64<<10 {
		t.Fatalf("the disk stream is %d bytes; it must not hold the disks", tail)
	}
	if err := h.m.Delete(ctx, "src"); err != nil {
		t.Fatal(err)
	}
	source := &protocol.ArchiveSource{URL: server.URL + "/archive", Bytes: res.Bytes, SHA256: res.SHA256, TailOffset: res.TailOffset, TailSHA256: res.TailSHA256, LazyDisks: true, Seal: seal}
	if seal != nil {
		otherKey := *seal
		otherKey.Key = bytes.Repeat([]byte{8}, 32)
		otherID := *seal
		otherID.ID = "3/9f1c"
		for name, wrong := range map[string]*protocol.ArchiveSeal{"no seal": nil, "another key": &otherKey, "another ID": &otherID} {
			bad := *source
			bad.Seal = wrong
			restore := args
			restore.SandboxID, restore.FromArchive = "wrong", &bad
			_, err := node("zen5").m.Create(ctx, restore)
			if !errors.Is(err, archive.ErrInvalid) {
				t.Fatalf("a sealed archive restored with %s: %v, want archive.ErrInvalid", name, err)
			}
		}
	}

	// "stuck" is a guest that never answers once its memory loaded: its
	// synced disks cold boot instead.
	for _, tc := range []struct{ id, compat string }{{"warm", "zen5"}, {"cold", "zen4"}, {"stuck", "zen5"}} {
		other := node(tc.compat)
		if tc.id == "stuck" {
			other.m.cfg.BootTimeout = 300 * time.Millisecond
			agent, calls := other.m.agent, 0
			other.m.agent = func(path string) vsock.Agent {
				if calls++; calls == 1 {
					return silentAgent{}
				}
				return agent(path)
			}
		}
		restore := args
		restore.SandboxID, restore.FromArchive = tc.id, source
		created, err := other.m.Create(ctx, restore)
		if err != nil {
			t.Fatalf("%s restore: %v", tc.id, err)
		}
		if tc.id == "warm" {
			if !created.MemoryPending {
				t.Fatal("a warm restore must report its memory as pending")
			}
			other.events.wait(t, protocol.EventMemoryLoaded, 10*time.Second)
		}
		if tc.id == "stuck" {
			booted := false
			for _, call := range other.launcher.Last().Calls() {
				booted = booted || call.Path == "/actions"
			}
			if !booted {
				t.Fatal("a guest that never answered must cold boot its disks")
			}
		}
		restored := vm.RootDir(other.jailBase, tc.id)
		gotWorkspace, _ := os.ReadFile(filepath.Join(restored, "workspace.ext4"))
		gotRootfs, _ := os.ReadFile(filepath.Join(restored, "rootfs.ext4"))
		if !bytes.Equal(gotWorkspace, wantWorkspace) || !bytes.Equal(gotRootfs, wantRootfs) {
			t.Fatalf("%s: the restored disks differ from the archived ones", tc.id)
		}
		for _, name := range []string{"workspace.ext4.fill", "rootfs.ext4.fill", "workspace.ext4.index", "rootfs.ext4.index"} {
			if vm.Exists(filepath.Join(restored, name)) {
				t.Fatalf("%s: %s left in the jail", tc.id, name)
			}
		}
		if _, err := other.m.Pause(ctx, tc.id); err != nil {
			t.Fatalf("%s: pause after the restore: %v", tc.id, err)
		}
	}

	if seal != nil {
		return
	}
	// A daemon that does not know the archive has lazy disks finds no disks
	// in its stream and refuses it.
	old := node("zen5")
	stale := *source
	stale.LazyDisks = false
	restore := args
	restore.SandboxID, restore.FromArchive = "stale", &stale
	if _, err := old.m.Create(ctx, restore); err == nil {
		t.Fatal("an archive with lazy disks must not restore as one without")
	}
	_ = store
}

// lateAgent is a guest agent that answers only from a given time on.
type lateAgent struct {
	vsock.Agent
	from time.Time
}

func (a lateAgent) Ping(ctx context.Context) (vsock.Pong, error) {
	if time.Now().Before(a.from) {
		return vsock.Pong{}, errors.New("no answer yet")
	}
	return a.Agent.Ping(ctx)
}

// silentAgent is a guest agent that never answers.
type silentAgent struct{ vsock.Agent }

func (silentAgent) Ping(context.Context) (vsock.Pong, error) {
	return vsock.Pong{}, errors.New("no answer")
}

// A cache clone never travels in an archive. The template's empty
// placeholder is recreated by a warm restore; a sandbox with a real cache
// mounted archives without its memory and cold boots elsewhere.
func TestArchiveOfTemplateCacheDrives(t *testing.T) {
	if !fakevm.UserfaultfdSupported() {
		t.Skip("this kernel has no unprivileged userfaultfd")
	}
	ctx := context.Background()
	node := func() *harness {
		h := newHarness(t)
		h.m.cfg.SnapshotCompat = "zen5"
		h.launcher.SizedMemory = true
		h.m.builder.CacheDrive = true
		h.m.cfg.CacheImageDir = filepath.Join(h.dataDir, "cache-images")
		if err := os.MkdirAll(h.m.cfg.CacheImageDir, 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(h.m.cfg.CacheImageDir, "go-cache"), []byte("warm cache"), 0o644); err != nil {
			t.Fatal(err)
		}
		return h
	}
	h := node()
	_, server := newObjectStore(t)
	plain := protocol.CreateArgs{SandboxID: "plain", Template: "default", VCPUs: 2, MemoryMB: 128, WorkspaceGB: 1}
	cached := plain
	cached.SandboxID, cached.CacheImage = "cached", "go-cache"
	for _, args := range []protocol.CreateArgs{plain, cached} {
		if _, err := h.m.Create(ctx, args); err != nil {
			t.Fatalf("create %s: %v", args.SandboxID, err)
		}
	}
	if size := vm.FileSize(filepath.Join(vm.RootDir(h.jailBase, "plain"), "cache.ext4")); size != template.CachePlaceholderBytes {
		t.Fatalf("a template create must provide the snapshot's placeholder, got %d bytes", size)
	}
	if data, _ := os.ReadFile(filepath.Join(vm.RootDir(h.jailBase, "cached"), "cache.ext4")); string(data) != "warm cache" {
		t.Fatalf("the cache image must replace the placeholder, got %q", data)
	}
	var patched bool
	for _, call := range h.launcher.Last().Calls() {
		patched = patched || (call.Method == http.MethodPatch && call.Path == "/drives/cache")
	}
	if !patched {
		t.Fatal("the restore must patch the cache drive so the guest sees the image's size")
	}

	if _, err := h.m.Pause(ctx, "cached"); err != nil {
		t.Fatal(err)
	}
	withMemory := archiveArgs(server, "cached")
	withMemory.Memory = true
	if _, err := h.m.Archive(ctx, withMemory); !errors.Is(err, ErrDisksNotSynced) {
		t.Fatalf("an unsynced sandbox with a cache mounted has nothing it can archive, got %v", err)
	}
	if _, err := h.m.Resume(ctx, "cached"); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.PauseWith(ctx, protocol.PauseArgs{SandboxID: "cached", SyncDisks: true}); err != nil {
		t.Fatal(err)
	}
	if res, err := h.m.Archive(ctx, withMemory); err != nil || res.TailOffset != 0 {
		t.Fatalf("a sandbox with a cache mounted must archive without its memory: %+v, %v", res, err)
	}

	if _, err := h.m.PauseWith(ctx, protocol.PauseArgs{SandboxID: "plain", SyncDisks: true}); err != nil {
		t.Fatal(err)
	}
	withMemory.SandboxID = "plain"
	res, err := h.m.Archive(ctx, withMemory)
	if err != nil || res.TailOffset <= 0 {
		t.Fatalf("the placeholder must not keep the memory home: %+v, %v", res, err)
	}
	// The restoring node runs without the flag: the archive alone says the
	// VM state needs a placeholder.
	other := newHarness(t)
	other.m.cfg.SnapshotCompat = "zen5"
	other.launcher.SizedMemory = true
	restore := plain
	restore.SandboxID = "dst"
	restore.FromArchive = &protocol.ArchiveSource{URL: server.URL + "/archive", Bytes: res.Bytes, SHA256: res.SHA256, TailOffset: res.TailOffset, TailSHA256: res.TailSHA256}
	created, err := other.m.Create(ctx, restore)
	if err != nil || !created.MemoryPending {
		t.Fatalf("warm restore: %+v, %v", created, err)
	}
	if size := vm.FileSize(filepath.Join(vm.RootDir(other.jailBase, "dst"), "cache.ext4")); size != template.CachePlaceholderBytes {
		t.Fatalf("a warm restore must recreate the placeholder, got %d bytes", size)
	}
}

// A sandbox keeps the initramfs and tools drive it was created with, like its
// kernel: through its disk snapshots and archives, onto a node without
// TOOLS_DRIVE, and into every cold boot, where the drive goes read-only after
// the cache drive so the cache stays /dev/vdc.
func TestToolsDriveTravelsWithTheSandbox(t *testing.T) {
	ctx := context.Background()
	h := newHarness(t)
	h.m.builder.ToolsDrive = true
	for name, data := range map[string]string{template.InitrdFile: "initramfs", template.ToolsFile: "guest binaries"} {
		if err := os.WriteFile(filepath.Join(h.tmplDir, name), []byte(data), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.MkdirAll(h.m.cfg.SnapshotDir, 0o700); err != nil {
		t.Fatal(err)
	}
	h.create(t, "source", 1)
	build := h.launcher.Instances()[0]
	checkBoot := func(inst *fakevm.Instance, what string) {
		t.Helper()
		var initrd any
		var drives []string
		for _, call := range inst.Calls() {
			if call.Method == http.MethodPut && call.Path == "/boot-source" {
				initrd = call.Body["initrd_path"]
			}
			if call.Method == http.MethodPut && strings.HasPrefix(call.Path, "/drives/") {
				drives = append(drives, strings.TrimPrefix(call.Path, "/drives/"))
				if call.Path == "/drives/tools" && call.Body["is_read_only"] != true {
					t.Errorf("%s: the tools drive must be read-only: %v", what, call.Body)
				}
			}
		}
		if initrd != "/initrd" || len(drives) == 0 || drives[len(drives)-1] != "tools" {
			t.Errorf("%s: initrd %v, drives %v", what, initrd, drives)
		}
	}
	checkBoot(build, "template build")
	hasBootFiles := func(dir, what string) {
		t.Helper()
		for name, data := range map[string]string{"initrd": "initramfs", "tools.ext4": "guest binaries"} {
			if got, err := os.ReadFile(filepath.Join(dir, name)); err != nil || string(got) != data {
				t.Errorf("%s: %s = %q, %v", what, name, got, err)
			}
		}
	}
	hasBootFiles(vm.RootDir(h.jailBase, "source"), "created sandbox")

	if _, err := h.m.PauseWith(ctx, protocol.PauseArgs{SandboxID: "source", SyncDisks: true}); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.SaveDisks(ctx, protocol.SaveDisksArgs{SandboxID: "source", SnapshotID: "snap1"}); err != nil {
		t.Fatal(err)
	}
	hasBootFiles(filepath.Join(h.m.cfg.SnapshotDir, "snap1"), "disk snapshot")
	if _, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: "clone", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 1, FromDiskSnapshot: "snap1"}); err != nil {
		t.Fatal(err)
	}
	hasBootFiles(vm.RootDir(h.jailBase, "clone"), "clone")
	checkBoot(h.launcher.Last(), "clone's cold boot")

	_, server := newObjectStore(t)
	res, err := h.m.Archive(ctx, archiveArgs(server, "source"))
	if err != nil {
		t.Fatal(err)
	}
	other := newHarness(t)
	restore := protocol.CreateArgs{SandboxID: "restored", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 1,
		FromArchive: &protocol.ArchiveSource{URL: server.URL + "/archive", Bytes: res.Bytes, SHA256: res.SHA256}}
	if _, err := other.m.Create(ctx, restore); err != nil {
		t.Fatal(err)
	}
	hasBootFiles(vm.RootDir(other.jailBase, "restored"), "archive restore")
	checkBoot(other.launcher.Last(), "archive restore's cold boot")

	// A sandbox created without the drive keeps booting its rootfs's binaries.
	other.create(t, "plain", 1)
	if vm.Exists(filepath.Join(vm.RootDir(other.jailBase, "plain"), "tools.ext4")) {
		t.Error("a node without TOOLS_DRIVE must not give new sandboxes the drive")
	}
	for _, call := range other.launcher.Last().Calls() {
		if call.Path == "/drives/tools" {
			t.Error("a sandbox without the drive must not attach one")
		}
	}
}

// newc writes an uncompressed newc cpio archive of regular files, the format
// of the template's initramfs.
func newc(files ...[2]string) []byte {
	var b strings.Builder
	pad := func(n int) { b.WriteString("\x00\x00\x00"[:(4-n%4)%4]) }
	for i, f := range append(files, [2]string{"TRAILER!!!", ""}) {
		h := fmt.Sprintf("070701%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X",
			i+1, 0o100644, 0, 0, 1, 0, len(f[1]), 0, 0, 0, 0, len(f[0])+1, 0)
		b.WriteString(h + f[0] + "\x00")
		pad(len(h) + len(f[0]) + 1)
		b.WriteString(f[1])
		pad(len(f[1]))
	}
	return []byte(b.String())
}

// With TOOLS_PMEM the tools drive is a read-only virtio-pmem device instead of
// a block drive, in the template build and in cold boots, but only for an
// initramfs whose sbx-boot looks for one: an older one would boot without
// its binaries. The marker counts only as a file name, not inside a file.
func TestToolsDriveAsPmem(t *testing.T) {
	ctx := context.Background()
	for _, c := range []struct {
		name   string
		initrd []byte
		pmem   bool
	}{
		{"marked", newc([2]string{"init", "sbx-boot"}, [2]string{template.PmemMarker, ""}), true},
		{"older", newc([2]string{"init", "sbx-boot " + template.PmemMarker + "\x00"}), false},
	} {
		t.Run(c.name, func(t *testing.T) {
			h := newHarness(t)
			h.m.builder.ToolsDrive = true
			h.m.builder.ToolsPmem = true
			if err := os.WriteFile(filepath.Join(h.tmplDir, template.InitrdFile), c.initrd, 0o644); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(h.tmplDir, template.ToolsFile), []byte("guest binaries"), 0o644); err != nil {
				t.Fatal(err)
			}
			if err := os.MkdirAll(h.m.cfg.SnapshotDir, 0o700); err != nil {
				t.Fatal(err)
			}
			checkBoot := func(inst *fakevm.Instance, what string) {
				t.Helper()
				var pmem, drive bool
				for _, call := range inst.Calls() {
					switch {
					case call.Method == http.MethodPut && call.Path == "/pmem/tools":
						pmem = true
						if call.Body["read_only"] != true || call.Body["path_on_host"] == nil || call.Body["root_device"] == true {
							t.Errorf("%s: pmem %v", what, call.Body)
						}
					case call.Method == http.MethodPut && call.Path == "/drives/tools":
						drive = true
					}
				}
				if pmem != c.pmem || drive == c.pmem {
					t.Errorf("%s: pmem %v, block drive %v", what, pmem, drive)
				}
			}
			h.create(t, "source", 1)
			checkBoot(h.launcher.Instances()[0], "template build")
			meta, err := os.ReadFile(filepath.Join(h.tmplDir, "shapes", "2x4096", template.MetadataFile))
			if err != nil {
				t.Fatal(err)
			}
			var shape template.Metadata
			if err := json.Unmarshal(meta, &shape); err != nil || shape.ToolsPmem != c.pmem || !shape.ToolsDrive {
				t.Errorf("shape metadata %s", meta)
			}
			if _, err := h.m.PauseWith(ctx, protocol.PauseArgs{SandboxID: "source", SyncDisks: true}); err != nil {
				t.Fatal(err)
			}
			if _, err := h.m.SaveDisks(ctx, protocol.SaveDisksArgs{SandboxID: "source", SnapshotID: "snap1"}); err != nil {
				t.Fatal(err)
			}
			if _, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: "clone", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 1, FromDiskSnapshot: "snap1"}); err != nil {
				t.Fatal(err)
			}
			checkBoot(h.launcher.Last(), "clone's cold boot")
		})
	}
}

func TestArchiveCarriesTheWorkingSetAsStoredMemoryChunks(t *testing.T) {
	root := t.TempDir()
	// 64 KiB resume chunks: 528 and 530 share 2 MiB chunk 16, 1024 is chunk
	// 32 (zeros in the image below), and 9999 lies past a 128 MiB image.
	if err := saveWorkingSet(root, workingSetFile, []int{528, 2047, 530, 80, 1024, 9999}); err != nil {
		t.Fatal(err)
	}
	set := archiveWorkingSet(root, 128<<20)
	if got := fmt.Sprint(set); got != "[16 63 2 32]" {
		t.Fatalf("archived working set %s, expected [16 63 2 32] in touch order", got)
	}
	index := archive.MemoryIndex{ChunkSize: archive.MemoryChunkSize, Size: 128 << 20, Chunks: make([]archive.MemoryChunk, 64)}
	for _, i := range []int{2, 16, 63} {
		index.Chunks[i].Length = 100
	}
	// A header from another writer may name chunks past the image.
	if got := fmt.Sprint(storedWorkingSet(index, append(set, 64, -1))); got != "[16 63 2]" {
		t.Fatalf("restore prefetch %s, expected only the stored chunks [16 63 2]", got)
	}
	// After a restore from archive the jail holds its archive-chunk list;
	// the newer of the two files wins.
	if err := saveWorkingSet(root, archiveWorkingSetFile, []int{40, 7, 64, 41}); err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-time.Minute)
	if err := os.Chtimes(filepath.Join(root, workingSetFile), old, old); err != nil {
		t.Fatal(err)
	}
	if got := fmt.Sprint(archiveWorkingSet(root, 128<<20)); got != "[40 7 41]" {
		t.Fatalf("with the restore's list newer, archived working set %s, expected [40 7 41]", got)
	}
	if err := os.Chtimes(filepath.Join(root, archiveWorkingSetFile), old.Add(-time.Minute), old.Add(-time.Minute)); err != nil {
		t.Fatal(err)
	}
	if got := fmt.Sprint(archiveWorkingSet(root, 128<<20)); got != "[16 63 2 32]" {
		t.Fatalf("with a local resume's list newer, archived working set %s, expected [16 63 2 32]", got)
	}
	if set := archiveWorkingSet(t.TempDir(), 128<<20); set != nil {
		t.Fatalf("a jail without a working set archived %v", set)
	}
}

func TestARestoreListKeepsRoomForWhatItsConfigureFaultedOn(t *testing.T) {
	// The guest faulted on 600 chunks before configure, 200 during it
	// (one of them, 5, also before), and the archive had named 1000 and
	// 1001, of which it touched 1000.
	var touched, configured []int
	for i := range 600 {
		touched = append(touched, i)
	}
	configured = append(configured, 5)
	for i := 2000; i < 2199; i++ {
		configured = append(configured, i)
	}
	wasTouched := func(i int) bool { return i != 1001 }
	set := restoreWorkingSet(touched[:maxArchiveWorkingSet], configured, []int{1000, 1001}, wasTouched)
	if len(set) != maxArchiveWorkingSet {
		t.Fatalf("list of %d chunks", len(set))
	}
	pre := maxArchiveWorkingSet - maxConfigureWorkingSet
	// Chunk 5 moves to configure's part, so the first 384 run to 384.
	if !slices.Equal(set[:6], []int{0, 1, 2, 3, 4, 6}) || set[pre-1] != pre {
		t.Fatalf("the list starts %v and its pre-configure part ends with %d", set[:6], set[pre-1])
	}
	if !slices.Equal(set[pre:], configured[:maxConfigureWorkingSet]) {
		t.Fatalf("configure's part %v", set[pre:pre+3])
	}
	// A short list keeps everything, configure's chunks after the rest,
	// then the named chunk the guest never touched.
	if got := fmt.Sprint(restoreWorkingSet([]int{9, 5, 7}, []int{7, 4}, []int{1000, 1001}, wasTouched)); got != "[9 5 7 4 1001]" {
		t.Fatalf("short list %s", got)
	}
}

func TestArchiveDisksWithMemoryRestoresWarmOnAnotherNode(t *testing.T) {
	if !fakevm.UserfaultfdSupported() {
		t.Skip("this kernel has no unprivileged userfaultfd")
	}
	ctx := context.Background()
	node := func(compat string) *harness {
		h := newHarness(t)
		h.m.cfg.SnapshotCompat = compat
		h.launcher.SizedMemory = true
		return h
	}
	h := node("zen5")
	_, server := newObjectStore(t)
	args := protocol.CreateArgs{SandboxID: "src", Template: "default", VCPUs: 2, MemoryMB: 128, WorkspaceGB: 1}
	if _, err := h.m.Create(ctx, args); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.PauseWith(ctx, protocol.PauseArgs{SandboxID: "src", SyncDisks: true}); err != nil {
		t.Fatal(err)
	}
	memPath := filepath.Join(vm.RootDir(h.jailBase, "src"), "mem")
	mem, err := os.OpenFile(memPath, os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := mem.WriteAt(bytes.Repeat([]byte("dev server "), 300), 40<<20); err != nil {
		t.Fatal(err)
	}
	mem.Close()
	want, _ := os.ReadFile(memPath)
	if _, err := h.m.SaveDisks(ctx, protocol.SaveDisksArgs{SandboxID: "src", SnapshotID: "warm", Memory: true}); err != nil {
		t.Fatal(err)
	}
	parts := archiveArgs(server, "")
	res, err := h.m.ArchiveDisks(ctx, protocol.ArchiveDisksArgs{SnapshotID: "warm", PartSize: parts.PartSize, PartURLs: parts.PartURLs})
	if err != nil {
		t.Fatal(err)
	}
	if res.TailOffset <= 0 || res.Compat != "zen5" || res.MemoryBytes <= 0 {
		t.Fatalf("a memory snapshot's archive must carry its memory: %+v", res)
	}
	source := &protocol.ArchiveSource{URL: server.URL + "/archive", Bytes: res.Bytes, SHA256: res.SHA256, TailOffset: res.TailOffset, TailSHA256: res.TailSHA256}

	// A node of the same kind resumes the snapshot's guest from the store.
	other := node("zen5")
	restore := args
	restore.SandboxID, restore.FromArchive = "fork", source
	created, err := other.m.Create(ctx, restore)
	if err != nil || !created.MemoryRestored {
		t.Fatalf("create from a memory snapshot's archive %+v %v", created, err)
	}
	other.events.wait(t, protocol.EventMemoryLoaded, 10*time.Second)
	if !bytes.Equal(other.launcher.Last().Memory(), want) {
		t.Fatal("the fork's memory differs from the snapshot's image")
	}

	// Another kind of node cold boots the synced disks instead.
	cold := node("zen4")
	restore.SandboxID = "cold"
	created, err = cold.m.Create(ctx, restore)
	if err != nil || created.MemoryRestored {
		t.Fatalf("create on another kind of node %+v %v", created, err)
	}

	// A copy onto another node's disk takes the disks only.
	if _, err := cold.m.CopyDisks(ctx, protocol.CopyDisksArgs{SnapshotID: "warm", Template: "default", WorkspaceGB: 1, MemoryMB: 128, FromArchive: source}); err != nil {
		t.Fatalf("copy of a memory snapshot's archive: %v", err)
	}
	if listed := cold.m.DiskSnapshots(); len(listed) != 1 || listed[0].MemoryMB != 0 {
		t.Fatalf("a copy must hold no memory: %+v", listed)
	}
	if vm.Exists(filepath.Join(cold.m.cfg.SnapshotDir, "warm", "mem")) {
		t.Fatal("a copy must not write the memory image to the node's disk")
	}
}
