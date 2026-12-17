package sandbox

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/tuist/tuist/infra/sandboxd/internal/vm"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

func TestDiskSnapshotLifecycle(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	if err := os.MkdirAll(h.m.cfg.SnapshotDir, 0o700); err != nil {
		t.Fatal(err)
	}
	h.create(t, "source", 10)
	sourceRoot := vm.RootDir(h.jailBase, "source")
	if err := os.WriteFile(filepath.Join(sourceRoot, "workspace.ext4"), []byte("prepared workspace"), 0o644); err != nil {
		t.Fatal(err)
	}

	res, err := h.m.PauseWith(ctx, protocol.PauseArgs{SandboxID: "source", SyncDisks: true})
	if err != nil || !res.DisksSynced {
		t.Fatalf("synced pause %+v %v", res, err)
	}
	var synced bool
	for _, exec := range h.launcher.Instances()[1].Agent.RequestsOf("exec") {
		if cmd, _ := exec["cmd"].([]any); len(cmd) == 1 && cmd[0] == "/bin/sync" {
			synced = true
		}
	}
	if !synced {
		t.Fatal("a synced pause must run sync in the guest")
	}
	if meta, _ := LoadMetadata(sourceRoot); !meta.DisksSynced {
		t.Fatalf("metadata must record the synced disks: %+v", meta)
	}

	// A paused sandbox's status measures the disks a save clones.
	if info, err := h.m.Status(ctx, "source"); err != nil || info.DisksBytes == 0 || info.MemBytes == 0 {
		t.Fatalf("paused status %+v %v, want disks_bytes and mem_bytes", info, err)
	}

	if _, err := h.m.SaveDisks(ctx, protocol.SaveDisksArgs{SandboxID: "source", SnapshotID: "snap1"}); err != nil {
		t.Fatalf("save disks: %v", err)
	}
	dir := filepath.Join(h.m.cfg.SnapshotDir, "snap1")
	for _, name := range []string{"vmlinux", "rootfs.ext4", "workspace.ext4", diskSnapshotFile} {
		if !vm.Exists(filepath.Join(dir, name)) {
			t.Fatalf("disk snapshot is missing %s", name)
		}
	}
	listed := h.m.DiskSnapshots()
	if len(listed) != 1 || listed[0].ID != "snap1" || listed[0].Template != "default" || listed[0].TemplateTag != "t1" || listed[0].WorkspaceGB != 10 {
		t.Fatalf("disk snapshots %+v", listed)
	}

	launches := len(h.launcher.Instances())
	// The clone carries an egress policy, as a fork of a restricted sandbox
	// does: it is in place before the clone's VM starts, whether its guest
	// boots or resumes from a memory image.
	egress := &protocol.Egress{Domains: []string{"api.example.com"}}
	if _, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: "clone", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 10, FromDiskSnapshot: "snap1", Egress: egress}); err != nil {
		t.Fatalf("create from disk snapshot: %v", err)
	}
	cloneRoot := vm.RootDir(h.jailBase, "clone")
	calls := h.net.Snapshot()
	var setups, applied int
	for i, call := range calls {
		if strings.HasPrefix(call, "setup sbx-clone ") {
			setups++
			if i+1 < len(calls) && strings.HasPrefix(calls[i+1], "egress sbx-clone ") && strings.HasSuffix(calls[i+1], "domains=[api.example.com]") {
				applied++
			}
		}
	}
	if setups == 0 || applied != setups {
		t.Fatalf("every network setup of the clone must apply its policy next:\n%s", strings.Join(calls, "\n"))
	}
	if meta, _ := LoadMetadata(cloneRoot); meta.Egress == nil || meta.Egress.Domains[0] != "api.example.com" {
		t.Fatalf("the clone's metadata must keep its policy: %+v", meta.Egress)
	}
	if data, _ := os.ReadFile(filepath.Join(cloneRoot, "workspace.ext4")); string(data) != "prepared workspace" {
		t.Fatalf("the clone must get the snapshot's workspace, got %q", data)
	}
	if vm.Exists(filepath.Join(cloneRoot, "mem")) {
		t.Fatal("a clone has no memory image until its first pause")
	}
	if len(h.launcher.Instances()) != launches+1 {
		t.Fatal("a create from a disk snapshot must not build the template shape")
	}
	booted := h.launcher.Last()
	var loaded, started bool
	for _, call := range booted.Calls() {
		switch call.Path {
		case "/snapshot/load":
			loaded = true
		case "/actions":
			started = true
		}
	}
	if loaded || !started {
		t.Fatalf("a clone must cold boot (loaded=%v started=%v)", loaded, started)
	}
	if configures := booted.Agent.RequestsOf("configure"); len(configures) != 1 || configures[0]["format_workspace"] != nil {
		t.Fatalf("a clone must keep its workspace: %v", configures)
	}
	meta, _ := LoadMetadata(cloneRoot)
	if meta.State != protocol.StateRunning || meta.Tag != "t1" || meta.DisksSynced {
		t.Fatalf("clone metadata %+v", meta)
	}
	if _, err := h.m.Pause(ctx, "clone"); err != nil {
		t.Fatalf("pause clone: %v", err)
	}
	if _, err := h.m.Resume(ctx, "clone"); err != nil {
		t.Fatalf("resume clone: %v", err)
	}

	if _, err := h.m.Resume(ctx, "source"); err != nil {
		t.Fatalf("resume source: %v", err)
	}
	if meta, _ := LoadMetadata(sourceRoot); meta.DisksSynced {
		t.Fatal("a resume must clear the synced flag")
	}
	if _, err := h.m.Pause(ctx, "source"); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.SaveDisks(ctx, protocol.SaveDisksArgs{SandboxID: "source", SnapshotID: "snap2"}); !errors.Is(err, ErrDisksNotSynced) {
		t.Fatalf("saving unsynced disks must fail, got %v", err)
	}

	if _, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: "wrongsize", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 20, FromDiskSnapshot: "snap1"}); !errors.Is(err, ErrDiskSnapshotMismatch) {
		t.Fatalf("a workspace size mismatch must fail, got %v", err)
	}
	if vm.Exists(vm.JailDir(h.jailBase, "wrongsize")) {
		t.Fatal("a failed clone must remove its jail")
	}
	if _, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: "missing", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 10, FromDiskSnapshot: "nosuch"}); !errors.Is(err, ErrDiskSnapshotNotFound) {
		t.Fatalf("a missing snapshot must fail, got %v", err)
	}

	if err := h.m.DeleteDisks(ctx, "snap1"); err != nil {
		t.Fatal(err)
	}
	if err := h.m.DeleteDisks(ctx, "snap1"); err != nil {
		t.Fatalf("deleting an absent snapshot must succeed, got %v", err)
	}
	if len(h.m.DiskSnapshots()) != 0 {
		t.Fatal("deleted snapshot still listed")
	}
	if data, _ := os.ReadFile(filepath.Join(cloneRoot, "workspace.ext4")); string(data) != "prepared workspace" {
		t.Fatal("deleting a snapshot must not touch its clones")
	}
}

func TestRecoverRemovesPartialDiskSnapshots(t *testing.T) {
	h := newHarness(t)
	partial := filepath.Join(h.m.cfg.SnapshotDir, diskSnapshotTmpPrefix+"snap1")
	if err := os.MkdirAll(partial, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := h.m.Recover(context.Background()); err != nil {
		t.Fatal(err)
	}
	if vm.Exists(partial) {
		t.Fatal("recover must remove a partial disk snapshot")
	}
}

func TestCacheImageDrive(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	if err := os.MkdirAll(h.m.cfg.SnapshotDir, 0o700); err != nil {
		t.Fatal(err)
	}
	h.create(t, "source", 10)
	if err := os.WriteFile(filepath.Join(vm.RootDir(h.jailBase, "source"), "workspace.ext4"), []byte("workspace"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.PauseWith(ctx, protocol.PauseArgs{SandboxID: "source", SyncDisks: true}); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.SaveDisks(ctx, protocol.SaveDisksArgs{SandboxID: "source", SnapshotID: "snap1"}); err != nil {
		t.Fatal(err)
	}
	clone := protocol.CreateArgs{SandboxID: "cached", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 10, FromDiskSnapshot: "snap1", CacheImage: "go-cache"}
	if _, err := h.m.Create(ctx, clone); !errors.Is(err, ErrCacheImage) {
		t.Fatalf("a daemon without a cache image directory must refuse, got %v", err)
	}

	h.m.cfg.CacheImageDir = filepath.Join(h.dataDir, "cache-images")
	if err := os.MkdirAll(h.m.cfg.CacheImageDir, 0o700); err != nil {
		t.Fatal(err)
	}
	master := filepath.Join(h.m.cfg.CacheImageDir, "go-cache")
	if err := os.WriteFile(master, []byte("warm cache"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(master, filepath.Join(h.m.cfg.CacheImageDir, "linked")); err != nil {
		t.Fatal(err)
	}
	fromTemplate := protocol.CreateArgs{SandboxID: "warm", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 10, CacheImage: "go-cache"}
	if _, err := h.m.Create(ctx, fromTemplate); !errors.Is(err, ErrCacheImage) {
		t.Fatalf("a memory-snapshot create cannot gain a drive, got %v", err)
	}
	linked := clone
	linked.SandboxID, linked.CacheImage = "linked", "linked"
	if _, err := h.m.Create(ctx, linked); !errors.Is(err, ErrCacheImage) {
		t.Fatalf("a symlinked cache image must be refused, got %v", err)
	}

	if _, err := h.m.Create(ctx, clone); err != nil {
		t.Fatalf("create with a cache drive: %v", err)
	}
	attached := filepath.Join(vm.RootDir(h.jailBase, "cached"), "cache.ext4")
	if err := os.WriteFile(attached, []byte("guest writes"), 0o644); err != nil {
		t.Fatal(err)
	}
	if data, _ := os.ReadFile(master); string(data) != "warm cache" {
		t.Fatalf("guest writes must not reach the master, got %q", data)
	}
	var drive bool
	for _, call := range h.launcher.Last().Calls() {
		if call.Path == "/drives/cache" {
			drive = true
		}
	}
	if !drive {
		t.Fatal("the cold boot must attach the cache drive")
	}
	if err := h.m.Delete(ctx, "cached"); err != nil {
		t.Fatal(err)
	}
	if vm.Exists(attached) {
		t.Fatal("deleting the sandbox must discard its cache clone")
	}
}

// A disk snapshot of an older tag boots the current template's kernel,
// initramfs and tools drive, and takes its tag, only when the server says it
// was saved from a rootfs of the current template's source.
func TestDiskSnapshotBootsCurrentToolsOfTheSameRootfsSource(t *testing.T) {
	h := newHarness(t)
	h.m.cfg.ToolsDrive = true
	ctx := context.Background()
	if err := os.MkdirAll(h.m.cfg.SnapshotDir, 0o700); err != nil {
		t.Fatal(err)
	}
	h.create(t, "source", 10)
	if err := os.WriteFile(filepath.Join(vm.RootDir(h.jailBase, "source"), "workspace.ext4"), []byte("workspace"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.PauseWith(ctx, protocol.PauseArgs{SandboxID: "source", SyncDisks: true}); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.SaveDisks(ctx, protocol.SaveDisksArgs{SandboxID: "source", SnapshotID: "snap1"}); err != nil {
		t.Fatal(err)
	}

	t2 := filepath.Join(filepath.Dir(h.tmplDir), "t2")
	if err := os.MkdirAll(t2, 0o755); err != nil {
		t.Fatal(err)
	}
	for name, data := range map[string]string{
		"vmlinux": "kernel t2", "rootfs.ext4": "rootfs t2", "initrd": "initrd t2", "tools.ext4": "tools t2",
		"metadata.json": `{"name":"default","rootfs_source":"sha-rootfs"}`,
	} {
		if err := os.WriteFile(filepath.Join(t2, name), []byte(data), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	h.m.SetDefaultTemplateTag("t2")
	for _, info := range h.m.Templates() {
		if want := map[string]string{"t1": "", "t2": "sha-rootfs"}[info.Tag]; info.RootfsSource != want {
			t.Fatalf("template %s reports rootfs source %q, want %q", info.Tag, info.RootfsSource, want)
		}
	}

	clone := func(id, source string) (string, Metadata) {
		t.Helper()
		if _, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: id, Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 10, FromDiskSnapshot: "snap1", RootfsSource: source}); err != nil {
			t.Fatalf("create %s: %v", id, err)
		}
		root := vm.RootDir(h.jailBase, id)
		meta, _ := LoadMetadata(root)
		return root, meta
	}

	root, meta := clone("same", "sha-rootfs")
	if meta.Tag != "t2" {
		t.Fatalf("a snapshot of the same rootfs source must boot the current tag, got %q", meta.Tag)
	}
	for name, want := range map[string]string{"vmlinux": "kernel t2", "initrd": "initrd t2", "tools.ext4": "tools t2"} {
		if data, _ := os.ReadFile(filepath.Join(root, name)); string(data) != want {
			t.Fatalf("%s is %q, want the current template's %q", name, data, want)
		}
	}
	if data, _ := os.ReadFile(filepath.Join(root, "rootfs.ext4")); string(data) == "rootfs t2" {
		t.Fatal("the clone must keep the snapshot's rootfs")
	}
	var initrd bool
	for _, call := range h.launcher.Last().Calls() {
		if call.Path == "/boot-source" && call.Body["initrd_path"] != nil {
			initrd = true
		}
	}
	if !initrd {
		t.Fatal("the clone must boot through the current template's initramfs")
	}

	root, meta = clone("other", "sha-other")
	if meta.Tag != "t1" {
		t.Fatalf("a snapshot of another rootfs source must keep its tag, got %q", meta.Tag)
	}
	if data, _ := os.ReadFile(filepath.Join(root, "vmlinux")); string(data) != "kernel" || vm.Exists(filepath.Join(root, "tools.ext4")) {
		t.Fatalf("a snapshot of another rootfs source must boot its own kernel (%q) and no tools drive", data)
	}
	if data, _ := os.ReadFile(filepath.Join(h.tmplDir, "vmlinux")); string(data) != "kernel" {
		t.Fatal("adopting boot files must not touch the snapshot's template")
	}
}

func TestSnapshotDisksBytesCountsAllocatedBlocks(t *testing.T) {
	root := t.TempDir()
	if err := os.WriteFile(filepath.Join(root, "rootfs.ext4"), make([]byte, 1<<20), 0o644); err != nil {
		t.Fatal(err)
	}
	if got := snapshotDisksBytes(root); got != 0 {
		t.Fatalf("without a workspace = %d, want 0", got)
	}
	// A sparse 1 GiB workspace with 2 MiB written: its size is not what a
	// clone of it can come to hold.
	workspace, err := os.Create(filepath.Join(root, "workspace.ext4"))
	if err != nil {
		t.Fatal(err)
	}
	if err := workspace.Truncate(1 << 30); err != nil {
		t.Fatal(err)
	}
	if _, err := workspace.WriteAt(make([]byte, 2<<20), 1<<29); err != nil {
		t.Fatal(err)
	}
	if err := workspace.Close(); err != nil {
		t.Fatal(err)
	}
	if got := snapshotDisksBytes(root); got < 3<<20 || got >= 8<<20 {
		t.Fatalf("disks = %d, want the 3 MiB the rootfs and workspace allocate", got)
	}
}

func TestDiskSnapshotWithMemory(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	h.create(t, "source", 10)
	sourceRoot := vm.RootDir(h.jailBase, "source")
	// The fake clones by copying, so the sparse workspace stays small.
	if err := os.WriteFile(filepath.Join(sourceRoot, "workspace.ext4"), []byte("workspace"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.PauseWith(ctx, protocol.PauseArgs{SandboxID: "source", SyncDisks: true}); err != nil {
		t.Fatal(err)
	}
	saved, _ := os.ReadFile(filepath.Join(sourceRoot, "mem"))
	if !strings.HasPrefix(string(saved), "mem_file_path source ") {
		t.Fatalf("the source's pause must have written its own memory image, got %q", saved)
	}
	res, err := h.m.SaveDisks(ctx, protocol.SaveDisksArgs{SandboxID: "source", SnapshotID: "warm", Memory: true})
	if err != nil {
		t.Fatalf("save with memory: %v", err)
	}
	if res.MemoryBytes <= 0 {
		t.Fatalf("a save with memory must measure the image, got %+v", res)
	}
	if listed := h.m.DiskSnapshots(); len(listed) != 1 || listed[0].VCPUs != 2 || listed[0].MemoryMB != 4096 {
		t.Fatalf("a memory snapshot must list its shape: %+v", listed)
	}
	// The source moves on; the snapshot keeps the image it saved.
	if _, err := h.m.Resume(ctx, "source"); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.PauseWith(ctx, protocol.PauseArgs{SandboxID: "source", SyncDisks: true}); err != nil {
		t.Fatal(err)
	}

	created, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: "fork", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 10, Hostname: "fork-host", FromDiskSnapshot: "warm"})
	if err != nil || !created.MemoryRestored {
		t.Fatalf("create from a memory snapshot %+v %v", created, err)
	}
	forkRoot := vm.RootDir(h.jailBase, "fork")
	if mem, _ := os.ReadFile(filepath.Join(forkRoot, "mem")); string(mem) != string(saved) {
		t.Fatalf("the fork must restore the image the snapshot saved, got %q want %q", mem, saved)
	}
	booted := h.launcher.Last()
	var loaded, started bool
	for _, call := range booted.Calls() {
		switch call.Path {
		case "/snapshot/load":
			loaded = true
		case "/actions":
			started = true
		}
	}
	if !loaded || started {
		t.Fatalf("a fork must restore memory, not boot (loaded=%v started=%v)", loaded, started)
	}
	configures := booted.Agent.RequestsOf("configure")
	if len(configures) != 1 || configures[0]["hostname"] != "fork-host" || configures[0]["format_workspace"] != nil {
		t.Fatalf("a fork must take its own hostname and keep its workspace: %v", configures)
	}
	if meta, _ := LoadMetadata(forkRoot); meta.State != protocol.StateRunning || meta.Tag != "t1" || meta.FirecrackerVersion != "v1.16.1" {
		t.Fatalf("fork metadata %+v", meta)
	}
	// Its own pause replaces its own image and leaves the snapshot's.
	if _, err := h.m.Pause(ctx, "fork"); err != nil {
		t.Fatal(err)
	}
	if mem, _ := os.ReadFile(filepath.Join(h.m.cfg.SnapshotDir, "warm", "mem")); string(mem) != string(saved) {
		t.Fatalf("a fork's pause must not change the snapshot's image, got %q", mem)
	}

	// Another shape cannot load the image, so it cold boots the disks.
	other, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: "bigger", Template: "default", VCPUs: 4, MemoryMB: 8192, WorkspaceGB: 10, FromDiskSnapshot: "warm"})
	if err != nil || other.MemoryRestored {
		t.Fatalf("create of another shape %+v %v", other, err)
	}
	if vm.Exists(filepath.Join(vm.RootDir(h.jailBase, "bigger"), "mem")) {
		t.Fatal("a cold boot of a memory snapshot must not take its image")
	}

	// Memory Firecracker refuses leaves the synced disks to a cold boot.
	h.launcher.RefuseSnapshotLoads = true
	refused, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: "refused", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 10, FromDiskSnapshot: "warm"})
	h.launcher.RefuseSnapshotLoads = false
	if err != nil || refused.MemoryRestored {
		t.Fatalf("create whose memory load is refused %+v %v", refused, err)
	}
	if meta, _ := LoadMetadata(vm.RootDir(h.jailBase, "refused")); meta.State != protocol.StateRunning {
		t.Fatalf("a refused memory load must still create the sandbox: %+v", meta)
	}

	// An image another Firecracker wrote is never saved.
	h.m.cfg.FirecrackerVersion = "v1.17.0"
	if _, err := h.m.SaveDisks(ctx, protocol.SaveDisksArgs{SandboxID: "source", SnapshotID: "stale", Memory: true}); !errors.Is(err, ErrNoMemoryImage) {
		t.Fatalf("saving another Firecracker's image must fail, got %v", err)
	}
	// Nor loaded: the snapshot cold boots under the new version.
	upgraded, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: "upgraded", Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 10, FromDiskSnapshot: "warm"})
	if err != nil || upgraded.MemoryRestored {
		t.Fatalf("create after a Firecracker upgrade %+v %v", upgraded, err)
	}
}
