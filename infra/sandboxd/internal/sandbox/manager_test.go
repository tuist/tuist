package sandbox

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/prometheus/client_golang/prometheus/testutil"

	"github.com/tuist/tuist/infra/sandboxd/internal/egress"
	"github.com/tuist/tuist/infra/sandboxd/internal/fakevm"
	"github.com/tuist/tuist/infra/sandboxd/internal/firecracker"
	"github.com/tuist/tuist/infra/sandboxd/internal/network"
	"github.com/tuist/tuist/infra/sandboxd/internal/template"
	"github.com/tuist/tuist/infra/sandboxd/internal/vm"
	"github.com/tuist/tuist/infra/sandboxd/internal/vsock"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

type eventSink struct {
	mu     sync.Mutex
	events []protocol.Event
	cond   *sync.Cond
}

func TestExpiredExecutionCannotCreateAfterDeletion(t *testing.T) {
	h := newHarness(t)
	args := protocol.CreateArgs{SandboxID: "expired-execution", Template: "default", VCPUs: 2, MemoryMB: 4096, ExpiresAtUnix: time.Now().Add(-time.Second).Unix()}
	if err := h.m.Delete(context.Background(), args.SandboxID); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.Create(context.Background(), args); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("expired create: %v", err)
	}
	if len(h.m.List()) != 0 {
		t.Fatal("expired request resurrected a deleted executor")
	}
}

func newEventSink() *eventSink {
	s := &eventSink{}
	s.cond = sync.NewCond(&s.mu)
	return s
}

func (s *eventSink) add(e protocol.Event) {
	s.mu.Lock()
	s.events = append(s.events, e)
	s.cond.Broadcast()
	s.mu.Unlock()
}

func (s *eventSink) wait(t *testing.T, name string, timeout time.Duration) protocol.Event {
	t.Helper()
	deadline := time.Now().Add(timeout)
	s.mu.Lock()
	defer s.mu.Unlock()
	for {
		for _, e := range s.events {
			if e.Event == name {
				return e
			}
		}
		if time.Now().After(deadline) {
			t.Fatalf("event %s not emitted; have %+v", name, s.events)
		}
		timer := time.AfterFunc(20*time.Millisecond, s.cond.Broadcast)
		s.cond.Wait()
		timer.Stop()
	}
}

type harness struct {
	m        *Manager
	launcher *fakevm.Launcher
	net      *fakevm.Network
	slots    *network.Slots
	events   *eventSink
	dataDir  string
	jailBase string
	tmplDir  string
}

func seedTemplate(t *testing.T, dataDir string) string {
	t.Helper()
	dir := filepath.Join(dataDir, "templates", "default", "t1")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, template.KernelFile), []byte("kernel"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, template.RootfsFile), []byte("pristine rootfs"), 0o644); err != nil {
		t.Fatal(err)
	}
	return dir
}

func newHarness(t *testing.T) *harness {
	t.Helper()
	dataDir := t.TempDir()
	return newHarnessOn(t, dataDir, seedTemplate(t, dataDir), &fakevm.Launcher{})
}

// restart is the next daemon on the same node: the same data directory and
// vmm container (launcher), nothing else from this process.
func (h *harness) restart(t *testing.T) *harness {
	t.Helper()
	return newHarnessOn(t, h.dataDir, h.tmplDir, h.launcher)
}

func newHarnessOn(t *testing.T, dataDir, tmplDir string, launcher *fakevm.Launcher) *harness {
	t.Helper()
	jailBase := filepath.Join(dataDir, "jail")
	net := &fakevm.Network{}
	slots := network.NewSlots(8)
	events := newEventSink()
	store := &template.Store{Dir: filepath.Join(dataDir, "templates")}
	agent := func(path string) vsock.Agent { return vsock.NewUDSClient(path, firecracker.AgentPort) }
	builder := &template.Builder{
		Store: store, Launcher: launcher, Network: net, Slots: slots, Agent: agent, JailBase: jailBase,
		JailerEnabled: true, UIDBase: 10000, DNS: []string{"10.128.0.10"}, FirecrackerVersion: "v1.16.1",
		WorkspaceGB: 10, BootTimeout: 5 * time.Second, Events: events.add,
		CloneFile: fakevm.CopyFile,
	}
	m := New(Config{
		JailBase: jailBase, FirecrackerBin: "/fc", JailerBin: "/jailer", JailerEnabled: true, UIDBase: 10000,
		DNS: []string{"10.128.0.10"}, DefaultTemplate: "default", BootTimeout: 5 * time.Second, StopWorkerGrace: 2 * time.Second, FirecrackerVersion: "v1.16.1",
		SnapshotDir: filepath.Join(dataDir, "snapshots"),
	}, Deps{
		Store: store, Builder: builder, Launcher: launcher, Network: net, Slots: slots, Agent: agent,
		Metrics: NewMetrics(nil), Events: events.add,
		CloneFile: fakevm.CopyFile,
	})
	return &harness{m: m, launcher: launcher, net: net, slots: slots, events: events, dataDir: dataDir, jailBase: jailBase, tmplDir: tmplDir}
}

const testID = "abc123def456xyz"

func (h *harness) create(t *testing.T, id string, workspaceGB int) protocol.CreateResult {
	t.Helper()
	res, err := h.m.Create(context.Background(), protocol.CreateArgs{SandboxID: id, Template: "default", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: workspaceGB})
	if err != nil {
		t.Fatalf("create: %v", err)
	}
	return res
}

func callPaths(inst *fakevm.Instance) []string {
	var out []string
	for _, c := range inst.Calls() {
		if c.Method == "GET" {
			continue
		}
		out = append(out, c.Method+" "+c.Path)
	}
	return out
}

func TestLifecycle(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	res := h.create(t, testID, 20)
	if res.BootMs < 0 {
		t.Fatalf("boot_ms %d", res.BootMs)
	}
	root := vm.RootDir(h.jailBase, testID)
	for _, name := range []string{"vmlinux", "mem", "snapshot", "rootfs.ext4", "workspace.ext4", MetadataFile} {
		if !vm.Exists(filepath.Join(root, name)) {
			t.Fatalf("missing %s in jail root", name)
		}
	}
	if size := vm.FileSize(filepath.Join(root, "workspace.ext4")); size != 20<<30 {
		t.Fatalf("workspace size %d", size)
	}
	meta, err := LoadMetadata(root)
	if err != nil {
		t.Fatal(err)
	}
	if meta.State != protocol.StateRunning || meta.Slot != 0 || meta.Generation != 0 || meta.Hostname != "sbx-abc123def456" || meta.Template != "default" || meta.Tag != "t1" || meta.WorkspaceGB != 20 || meta.FirecrackerVersion != "v1.16.1" {
		t.Fatalf("metadata %+v", meta)
	}
	// Instance 0 was the template build; instance 1 is the sandbox.
	instances := h.launcher.Instances()
	if len(instances) != 2 {
		t.Fatalf("expected 2 vms (template build + sandbox), got %d", len(instances))
	}
	inst := instances[1]
	paths := callPaths(inst)
	if strings.Join(paths, ",") != "PUT /snapshot/load,PATCH /drives/workspace" {
		t.Fatalf("create api calls %v", paths)
	}
	load := inst.Calls()[len(inst.Calls())-2]
	for _, c := range inst.Calls() {
		if c.Path == "/snapshot/load" {
			load = c
		}
	}
	backend, _ := load.Body["mem_backend"].(map[string]any)
	if load.Body["snapshot_path"] != "/snapshot" || backend["backend_path"] != "/mem" || backend["backend_type"] != "File" || load.Body["resume_vm"] != true {
		t.Fatalf("snapshot load body %v", load.Body)
	}
	configures := inst.Agent.RequestsOf("configure")
	if len(configures) != 1 || configures[0]["hostname"] != "sbx-abc123def456" || configures[0]["format_workspace"] != true {
		t.Fatalf("configure requests %v", configures)
	}
	if dns, _ := configures[0]["dns"].([]any); len(dns) != 1 || dns[0] != "10.128.0.10" {
		t.Fatalf("configure dns %v", configures[0]["dns"])
	}
	if len(inst.Agent.RequestsOf("set_time")) != 1 {
		t.Fatal("expected one set_time")
	}
	ns := network.NamespaceName(testID)
	if calls := h.net.Snapshot(); calls[len(calls)-1] != "setup "+ns+" 0" {
		t.Fatalf("network calls %v", calls)
	}

	info, err := h.m.Status(ctx, testID)
	if err != nil || info.State != protocol.StateRunning || info.WorkerRunning || info.VCPUs != 2 || info.MemoryMB != 4096 {
		t.Fatalf("status %+v %v", info, err)
	}

	var mu sync.Mutex
	var output []string
	execRes, err := h.m.Exec(ctx, protocol.ExecArgs{SandboxID: testID, Cmd: []string{"echo", "hi"}}, func(stream string, data []byte) {
		mu.Lock()
		output = append(output, stream+":"+string(data))
		mu.Unlock()
	})
	if err != nil || execRes.ExitCode != 0 {
		t.Fatalf("exec %+v %v", execRes, err)
	}
	if strings.Join(output, "") != "stdout:echo hi\n" {
		t.Fatalf("exec output %q", output)
	}
	execs := inst.Agent.RequestsOf("exec")
	if execs[0]["cwd"] != "/workspace" {
		t.Fatalf("exec should default cwd to /workspace: %v", execs[0])
	}

	worker, err := h.m.StartWorker(ctx, protocol.StartWorkerArgs{SandboxID: testID, WorkID: "work_1", Env: map[string]string{"ANTHROPIC_WORK_SECRET": "s3cret", "SBX_MAX_IDLE": "30s"}})
	if err != nil || worker.ExecID == "" {
		t.Fatalf("start worker %+v %v", worker, err)
	}
	if _, err := h.m.StartWorker(ctx, protocol.StartWorkerArgs{SandboxID: testID}); !errors.Is(err, ErrWorkerRunning) {
		t.Fatalf("second worker should be refused, got %v", err)
	}
	info, _ = h.m.Status(ctx, testID)
	if !info.WorkerRunning {
		t.Fatal("worker_running should be true")
	}
	if _, err := h.m.Pause(ctx, testID); !errors.Is(err, ErrBusy) {
		t.Fatalf("pause with worker should be refused, got %v", err)
	}
	workerExec := inst.Agent.RequestsOf("exec")[1]
	if cmd, _ := workerExec["cmd"].([]any); len(cmd) != 1 || cmd[0] != "/usr/local/bin/sbx-worker" {
		t.Fatalf("worker cmd %v", workerExec["cmd"])
	}
	if env, _ := workerExec["env"].(map[string]any); env["ANTHROPIC_WORK_SECRET"] != "s3cret" {
		t.Fatalf("worker env not passed: %v", workerExec["env"])
	}
	if err := h.m.StopWorker(ctx, testID); err != nil {
		t.Fatalf("stop worker: %v", err)
	}
	exited := h.events.wait(t, protocol.EventWorkerExited, 5*time.Second)
	if exited.SandboxID != testID || exited.WorkID != "work_1" || exited.ExitCode == nil || *exited.ExitCode != 143 || exited.DurationMs < 0 {
		t.Fatalf("worker_exited %+v", exited)
	}
	if err := h.m.StopWorker(ctx, testID); !errors.Is(err, ErrNoWorker) {
		t.Fatalf("stop without worker should fail, got %v", err)
	}

	pauseRes, err := h.m.Pause(ctx, testID)
	if err != nil {
		t.Fatalf("pause: %v", err)
	}
	if pauseRes.MemBytes <= 0 {
		t.Fatalf("pause result %+v", pauseRes)
	}
	paths = callPaths(inst)
	if strings.Join(paths[2:], ",") != "PATCH /vm,PUT /snapshot/create" {
		t.Fatalf("pause api calls %v", paths)
	}
	var create fakevm.Call
	for _, c := range inst.Calls() {
		if c.Path == "/snapshot/create" {
			create = c
		}
	}
	if create.Body["snapshot_path"] != "/snapshot.new" || create.Body["mem_file_path"] != "/mem.new" || create.Body["snapshot_type"] != "Full" {
		t.Fatalf("snapshot create body %v", create.Body)
	}
	if !inst.Killed() {
		t.Fatal("pause must kill firecracker")
	}
	if vm.Exists(filepath.Join(root, "mem.new")) || vm.Exists(filepath.Join(root, "snapshot.new")) {
		t.Fatal("pause must rename the new snapshot files over the old ones")
	}
	memData, _ := os.ReadFile(filepath.Join(root, "mem"))
	if !strings.HasPrefix(string(memData), "mem_file_path "+testID) {
		t.Fatalf("mem should be the sandbox's own snapshot, got %q", memData)
	}
	templateMem, _ := os.ReadFile(filepath.Join(h.tmplDir, "shapes", "2x4096", template.MemFile))
	if !strings.HasPrefix(string(templateMem), "mem_file_path tmpl-") {
		t.Fatalf("template memfile must be untouched by a sandbox pause, got %q", templateMem)
	}
	meta, _ = LoadMetadata(root)
	if meta.State != protocol.StatePaused || meta.Generation != 1 {
		t.Fatalf("metadata after pause %+v", meta)
	}
	if calls := h.net.Snapshot(); calls[len(calls)-1] != "teardown "+ns+" 0" {
		t.Fatalf("network calls after pause %v", calls)
	}
	if _, err := h.m.Pause(ctx, testID); !errors.Is(err, ErrNotRunning) {
		t.Fatalf("double pause should fail, got %v", err)
	}
	if _, err := h.m.Exec(ctx, protocol.ExecArgs{SandboxID: testID, Cmd: []string{"true"}}, nil); !errors.Is(err, ErrNotRunning) {
		t.Fatalf("exec on paused should fail, got %v", err)
	}

	resumeRes, err := h.m.Resume(ctx, testID)
	if err != nil {
		t.Fatalf("resume: %v", err)
	}
	if resumeRes.RestoreMs < 0 {
		t.Fatalf("resume result %+v", resumeRes)
	}
	resumed := h.launcher.Last()
	if resumed == inst {
		t.Fatal("resume must spawn a new firecracker")
	}
	if paths := callPaths(resumed); strings.Join(paths, ",") != "PUT /snapshot/load" {
		t.Fatalf("resume api calls %v", paths)
	}
	configures = resumed.Agent.RequestsOf("configure")
	if len(configures) != 1 || configures[0]["format_workspace"] != nil {
		t.Fatalf("resume configure must not format: %v", configures)
	}
	meta, _ = LoadMetadata(root)
	if meta.State != protocol.StateRunning || meta.Generation != 1 || meta.Slot != 0 {
		t.Fatalf("metadata after resume %+v", meta)
	}
	launches := len(h.launcher.Instances())
	if _, err := h.m.Resume(ctx, testID); err != nil {
		t.Fatalf("resume of a running sandbox must succeed without respawning, got %v", err)
	}
	if len(h.launcher.Instances()) != launches {
		t.Fatal("resume of a running sandbox spawned another vm")
	}

	if err := h.m.Delete(ctx, testID); err != nil {
		t.Fatalf("delete: %v", err)
	}
	if !resumed.Killed() {
		t.Fatal("delete must kill the vm")
	}
	if vm.Exists(vm.JailDir(h.jailBase, testID)) {
		t.Fatal("delete must remove the jail dir")
	}
	if len(h.m.List()) != 0 {
		t.Fatalf("list after delete %v", h.m.List())
	}
	if slot, _ := h.slots.Allocate(); slot != 0 {
		t.Fatalf("slot should be released, got %d", slot)
	}
	if _, err := h.m.Status(ctx, testID); !errors.Is(err, ErrNotFound) {
		t.Fatalf("status after delete %v", err)
	}
}

func TestResumeGrowsARootfsSmallerThanItsTemplate(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	h.create(t, testID, 10)
	root := vm.RootDir(h.jailBase, testID)
	rootfs := filepath.Join(root, firecracker.RootfsPath)
	resizes := func(inst *fakevm.Instance) []string {
		var scripts []string
		for _, req := range inst.Agent.RequestsOf("exec") {
			if cmd, _ := req["cmd"].([]any); len(cmd) == 3 && strings.Contains(fmt.Sprint(cmd[2]), "resize2fs /dev/vda") {
				scripts = append(scripts, fmt.Sprint(cmd[2]))
			}
		}
		return scripts
	}
	rootfsPatched := func(inst *fakevm.Instance) bool {
		return strings.Contains(strings.Join(callPaths(inst), ","), "PATCH /drives/rootfs")
	}
	pending := func() bool {
		meta, err := LoadMetadata(root)
		if err != nil {
			t.Fatal(err)
		}
		return meta.RootfsGrowPending
	}
	cycle := func() *fakevm.Instance {
		t.Helper()
		if _, err := h.m.Pause(ctx, testID); err != nil {
			t.Fatalf("pause: %v", err)
		}
		if _, err := h.m.Resume(ctx, testID); err != nil {
			t.Fatalf("resume: %v", err)
		}
		return h.launcher.Last()
	}

	// A sandbox whose rootfs already matches its template is left alone.
	if inst := cycle(); rootfsPatched(inst) || len(resizes(inst)) != 0 {
		t.Fatalf("a full-size rootfs was resized: %v", callPaths(inst))
	}

	// The node's template grows, as a new tag with a larger rootfs does,
	// and the guest's first resize fails.
	const templateBytes = 3 << 20
	if err := os.Truncate(filepath.Join(h.tmplDir, template.RootfsFile), templateBytes); err != nil {
		t.Fatal(err)
	}
	h.launcher.ExecHook = func(req map[string]any, out func(string, []byte)) (int, bool) {
		cmd, _ := req["cmd"].([]any)
		if len(cmd) == 3 && strings.Contains(fmt.Sprint(cmd[2]), "resize2fs") {
			out("stderr", []byte("resize2fs: Permission denied\n"))
			return 1, true
		}
		return 0, false
	}
	inst := cycle()
	if size := vm.FileSize(rootfs); size != templateBytes {
		t.Fatalf("rootfs is %d bytes, want the template's %d", size, templateBytes)
	}
	if !rootfsPatched(inst) || len(resizes(inst)) != 1 || !strings.Contains(resizes(inst)[0], fmt.Sprintf("-ge %d ]", templateBytes)) {
		t.Fatalf("the guest was not asked to grow to %d bytes: calls %v, resizes %v", templateBytes, callPaths(inst), resizes(inst))
	}
	if !pending() {
		t.Fatal("a failed guest resize was not kept for the next resume")
	}

	// The next resume retries it, although the file already has its size.
	h.launcher.ExecHook = nil
	if inst := cycle(); !rootfsPatched(inst) || len(resizes(inst)) != 1 {
		t.Fatalf("the pending resize was not retried: calls %v", callPaths(inst))
	}
	if pending() {
		t.Fatal("a finished resize is still pending")
	}
	if inst := cycle(); rootfsPatched(inst) || len(resizes(inst)) != 0 {
		t.Fatalf("a grown rootfs was resized again: %v", callPaths(inst))
	}
}

func TestResumeColdBootsAMemoryImageWhoseGuestNeverAnswers(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	h.create(t, testID, 10)
	h.m.cfg.BootTimeout = 300 * time.Millisecond
	root := vm.RootDir(h.jailBase, testID)
	if _, err := h.m.Pause(ctx, testID); err != nil {
		t.Fatalf("pause: %v", err)
	}

	// A failure before the image is loaded leaves it valid for the next
	// resume.
	h.launcher.FailLaunch = errors.New("launch refused (test)")
	if _, err := h.m.Resume(ctx, testID); err == nil {
		t.Fatal("a failed launch resumed")
	}
	if meta, _ := LoadMetadata(root); meta.ColdBoot || meta.State != protocol.StatePaused {
		t.Fatalf("a failed launch changed the sandbox: %+v", meta)
	}

	// The image holds a guest that hung: it resumes but never answers.
	h.launcher.HungRestores = true
	before := len(h.launcher.Instances())
	if _, err := h.m.Resume(ctx, testID); err != nil {
		t.Fatalf("resume: %v", err)
	}
	launched := h.launcher.Instances()[before:]
	if len(launched) != 2 {
		t.Fatalf("want a restore and a cold boot, launched %d instances", len(launched))
	}
	restored, booted := launched[0], launched[1]
	if !strings.Contains(strings.Join(callPaths(restored), ","), "PUT /snapshot/load") || !restored.Killed() {
		t.Fatalf("the hung restore was not attempted and killed: %v", callPaths(restored))
	}
	if paths := strings.Join(callPaths(booted), ","); strings.Contains(paths, "/snapshot/load") || !strings.Contains(paths, "PUT /actions") {
		t.Fatalf("the fallback did not cold boot: %v", callPaths(booted))
	}
	for _, stale := range []string{firecracker.MemPath, firecracker.SnapshotPath} {
		if vm.Exists(filepath.Join(root, stale)) {
			t.Fatalf("the hung image %s was kept", stale)
		}
	}
	if meta, _ := LoadMetadata(root); meta.ColdBoot || meta.State != protocol.StateRunning {
		t.Fatalf("after the cold boot: %+v", meta)
	}

	// The next pause writes a fresh image, which resumes warm.
	h.launcher.HungRestores = false
	if _, err := h.m.Pause(ctx, testID); err != nil {
		t.Fatalf("pause: %v", err)
	}
	if _, err := h.m.Resume(ctx, testID); err != nil {
		t.Fatalf("resume: %v", err)
	}
	if paths := strings.Join(callPaths(h.launcher.Last()), ","); !strings.Contains(paths, "PUT /snapshot/load") {
		t.Fatalf("a fresh image did not resume warm: %v", paths)
	}
}

func TestResumeKeepsTheDisksOfAHungRestoreThatDoesNotDie(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	h.create(t, testID, 10)
	h.m.cfg.BootTimeout = 300 * time.Millisecond
	root := vm.RootDir(h.jailBase, testID)
	if _, err := h.m.Pause(ctx, testID); err != nil {
		t.Fatalf("pause: %v", err)
	}

	h.launcher.HungRestores = true
	h.launcher.FailKill = true
	before := len(h.launcher.Instances())
	if _, err := h.m.Resume(ctx, testID); !errors.Is(err, ErrVMNotKilled) {
		t.Fatalf("resume: %v, want %v", err, ErrVMNotKilled)
	}
	launched := h.launcher.Instances()[before:]
	t.Cleanup(func() {
		for _, inst := range launched {
			inst.Crash()
		}
	})
	// The restored VM may still write the disks: no second VM boots on them.
	if len(launched) != 1 {
		t.Fatalf("want only the hung restore, launched %d instances", len(launched))
	}
	meta, err := LoadMetadata(root)
	if err != nil {
		t.Fatal(err)
	}
	if meta.State != protocol.StateError || meta.ColdBoot {
		t.Fatalf("want the sandbox in error without a cold boot pending, got %+v", meta)
	}
	if e := h.events.wait(t, protocol.EventSandboxDied, time.Second); e.SandboxID != testID {
		t.Fatalf("sandbox_died for %q", e.SandboxID)
	}
	if _, err := h.m.Resume(ctx, testID); !errors.Is(err, ErrNotPaused) {
		t.Fatalf("a later resume: %v, want %v", err, ErrNotPaused)
	}
	if got := len(h.launcher.Instances()) - before; got != 1 {
		t.Fatalf("a later resume launched another VM: %d instances", got)
	}
}

func TestCreateValidation(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	if _, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: "bad/id", VCPUs: 2, MemoryMB: 4096}); err == nil {
		t.Fatal("bad id accepted")
	}
	if _, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: "ok", VCPUs: 0, MemoryMB: 4096}); err == nil {
		t.Fatal("zero vcpus accepted")
	}
	if _, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: "ok", Template: "nope", VCPUs: 2, MemoryMB: 4096}); err == nil {
		t.Fatal("unknown template accepted")
	}
	h.create(t, "dup", 0)
	if _, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: "dup", VCPUs: 2, MemoryMB: 4096}); !errors.Is(err, ErrAlreadyExists) {
		t.Fatalf("duplicate should fail, got %v", err)
	}
	meta, _ := LoadMetadata(vm.RootDir(h.jailBase, "dup"))
	if meta.WorkspaceGB != DefaultWorkspaceGB {
		t.Fatalf("default workspace %+v", meta)
	}
	// Same workspace size as the template: no drive patch.
	inst := h.launcher.Last()
	if paths := callPaths(inst); strings.Join(paths, ",") != "PUT /snapshot/load" {
		t.Fatalf("api calls %v", paths)
	}
}

func TestCreateFailureCleansUp(t *testing.T) {
	h := newHarness(t)
	// Build the template first so the failure hits the sandbox launch.
	h.create(t, "warm", 0)
	if err := h.m.Delete(context.Background(), "warm"); err != nil {
		t.Fatal(err)
	}
	h.launcher.FailLaunch = errors.New("no kvm")
	_, err := h.m.Create(context.Background(), protocol.CreateArgs{SandboxID: "fails", VCPUs: 2, MemoryMB: 4096})
	if err == nil || !strings.Contains(err.Error(), "no kvm") {
		t.Fatalf("expected launch failure, got %v", err)
	}
	if len(h.m.List()) != 0 {
		t.Fatalf("failed create left a registry entry: %v", h.m.List())
	}
	if vm.Exists(vm.JailDir(h.jailBase, "fails")) {
		t.Fatal("failed create left its jail dir")
	}
	calls := h.net.Snapshot()
	if calls[len(calls)-1] != "teardown "+network.NamespaceName("fails")+" 0" {
		t.Fatalf("network calls %v", calls)
	}
	if h.slots.InUse() != 0 {
		t.Fatal("slot leaked")
	}
}

// A sandbox whose VM died (an OOM kill) keeps its disks; recovering it
// cold boots them at the next resume. One that never saw its VM exit, or
// whose disks were still arriving from an archive, is refused.
func TestRecoverSandboxColdBootsAVMThatDied(t *testing.T) {
	h := newHarness(t)
	h.create(t, testID, 0)
	if err := h.m.RecoverSandbox(context.Background(), testID); !errors.Is(err, ErrNotRecoverable) {
		t.Fatalf("recover of a running sandbox: %v", err)
	}
	h.launcher.Last().Crash()
	h.events.wait(t, protocol.EventSandboxDied, 5*time.Second)
	root := vm.RootDir(h.jailBase, testID)

	fill := filepath.Join(root, firecracker.WorkspacePath+lazyDiskSuffix)
	if err := os.WriteFile(fill, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := h.m.RecoverSandbox(context.Background(), testID); !errors.Is(err, ErrNotRecoverable) {
		t.Fatalf("recover with a disk still loading: %v", err)
	}
	if err := os.Remove(fill); err != nil {
		t.Fatal(err)
	}

	for range 2 { // a retried recover answers as recovered
		if err := h.m.RecoverSandbox(context.Background(), testID); err != nil {
			t.Fatalf("recover: %v", err)
		}
	}
	if meta, _ := LoadMetadata(root); meta.State != protocol.StatePaused || !meta.ColdBoot || meta.Error != "" {
		t.Fatalf("recovered metadata %+v", meta)
	}
	if _, err := h.m.Resume(context.Background(), testID); err != nil {
		t.Fatalf("resume after recover: %v", err)
	}
	for _, call := range h.launcher.Last().Calls() {
		if call.Path == "/snapshot/load" {
			t.Fatal("a recovered sandbox must cold boot, never load its stale memory image")
		}
	}
	if meta, _ := LoadMetadata(root); meta.State != protocol.StateRunning || meta.ColdBoot {
		t.Fatalf("after cold boot %+v", meta)
	}
}

func TestSandboxDeathIsReported(t *testing.T) {
	h := newHarness(t)
	h.create(t, testID, 0)
	inst := h.launcher.Last()
	inst.Crash()
	event := h.events.wait(t, protocol.EventSandboxDied, 5*time.Second)
	if event.SandboxID != testID || event.Reason == "" {
		t.Fatalf("sandbox_died %+v", event)
	}
	deadline := time.Now().Add(2 * time.Second)
	for {
		info, _ := h.m.Status(context.Background(), testID)
		if info.State == protocol.StateError {
			if info.Error == "" {
				t.Fatal("error state without reason")
			}
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("state %+v", info)
		}
		time.Sleep(10 * time.Millisecond)
	}
	if _, err := h.m.Exec(context.Background(), protocol.ExecArgs{SandboxID: testID, Cmd: []string{"true"}}, nil); !errors.Is(err, ErrNotRunning) {
		t.Fatalf("exec on dead sandbox: %v", err)
	}
	if err := h.m.Delete(context.Background(), testID); err != nil {
		t.Fatalf("delete dead sandbox: %v", err)
	}
}

func TestPauseSnapshotFailureKeepsRunning(t *testing.T) {
	h := newHarness(t)
	h.create(t, testID, 0)
	inst := h.launcher.Last()
	inst.FailSnapshotCreate = true
	_, err := h.m.Pause(context.Background(), testID)
	if err == nil {
		t.Fatal("expected snapshot failure")
	}
	info, _ := h.m.Status(context.Background(), testID)
	if info.State != protocol.StateRunning {
		t.Fatalf("state after failed pause %+v", info)
	}
	if inst.Killed() {
		t.Fatal("vm must survive a failed snapshot")
	}
	paths := callPaths(inst)
	if paths[len(paths)-1] != "PATCH /vm" {
		t.Fatalf("expected a resume after the failed snapshot: %v", paths)
	}
	if _, err := h.m.Exec(context.Background(), protocol.ExecArgs{SandboxID: testID, Cmd: []string{"true"}}, nil); err != nil {
		t.Fatalf("exec after failed pause: %v", err)
	}
}

// A Firecracker that stops answering is killed and left for the server to
// recover, instead of failing every pause until the daemon restarts; a pause
// whose caller gave up first leaves it alone.
func TestPauseKillsAVMWhoseFirecrackerStoppedAnswering(t *testing.T) {
	timeout := wedgedAPITimeout
	wedgedAPITimeout = 200 * time.Millisecond
	t.Cleanup(func() { wedgedAPITimeout = timeout })
	h := newHarness(t)
	h.create(t, testID, 0)
	inst := h.launcher.Last()
	inst.HangPauseVM = true

	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	if _, err := h.m.Pause(ctx, testID); err == nil {
		t.Fatal("expected the pause to fail")
	}
	if info, _ := h.m.Status(context.Background(), testID); info.State != protocol.StateRunning || inst.Killed() {
		t.Fatalf("a pause its caller gave up on killed the vm: %+v killed=%v", info, inst.Killed())
	}

	if _, err := h.m.Pause(context.Background(), testID); err == nil {
		t.Fatal("expected the pause to fail")
	}
	if !inst.Killed() {
		t.Fatal("a vm that stopped answering must be killed")
	}
	died := h.events.wait(t, protocol.EventSandboxDied, 5*time.Second)
	if died.SandboxID != testID || !strings.HasPrefix(died.Reason, vmExitedReason) {
		t.Fatalf("sandbox_died %+v: the server recovers only %q", died, vmExitedReason)
	}
	if n := testutil.ToFloat64(h.m.metrics.Deaths.WithLabelValues("wedged")); n != 1 {
		t.Fatalf("wedged deaths %v", n)
	}
	if err := h.m.RecoverSandbox(context.Background(), testID); err != nil {
		t.Fatalf("recover: %v", err)
	}
	if _, err := h.m.Resume(context.Background(), testID); err != nil {
		t.Fatalf("resume after recover: %v", err)
	}
	for _, call := range h.launcher.Last().Calls() {
		if call.Path == "/snapshot/load" {
			t.Fatal("a recovered sandbox must cold boot, never load its stale memory image")
		}
	}
}

func TestPauseWhileDisksLoadKeepsRunning(t *testing.T) {
	h := newHarness(t)
	h.create(t, testID, 0)
	inst := h.launcher.Last()
	sb, err := h.m.get(testID)
	if err != nil {
		t.Fatal(err)
	}
	// A warm restore whose disks still arrive from its archive.
	ld := &lazyDisks{start: make(chan struct{}), loaded: make(chan struct{}), filled: make(chan struct{})}
	sb.mu.Lock()
	sb.lazy, sb.disksPending = ld, true
	sb.mu.Unlock()

	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	if _, err := h.m.Pause(ctx, testID); !errors.Is(err, ErrDisksLoading) {
		t.Fatalf("pause while the disks load answered %v", err)
	}
	if info, _ := h.m.Status(context.Background(), testID); info.State != protocol.StateRunning || inst.Killed() {
		t.Fatalf("a refused pause must leave the guest running: %+v killed=%v", info, inst.Killed())
	}
	for _, path := range callPaths(inst) {
		if path == "PATCH /vm" || path == "PUT /snapshot/create" {
			t.Fatalf("a refused pause must not touch the vm: %v", callPaths(inst))
		}
	}

	close(ld.loaded)
	close(ld.filled)
	if _, err := h.m.Pause(context.Background(), testID); err != nil {
		t.Fatalf("pause once the disks loaded: %v", err)
	}
	if loaded := h.events.wait(t, protocol.EventMemoryLoaded, 5*time.Second); loaded.SandboxID != testID {
		t.Fatalf("memory_loaded for %q", loaded.SandboxID)
	}
}

// The worker learns that its disks still load, and only then.
func TestWorkerIsToldWhileDisksLoad(t *testing.T) {
	for _, loading := range []bool{true, false} {
		h := newHarness(t)
		h.create(t, testID, 0)
		sb, err := h.m.get(testID)
		if err != nil {
			t.Fatal(err)
		}
		sb.mu.Lock()
		sb.disksPending = loading
		sb.mu.Unlock()
		if _, err := h.m.StartWorker(context.Background(), protocol.StartWorkerArgs{SandboxID: testID, Env: map[string]string{"KEPT": "yes"}}); err != nil {
			t.Fatal(err)
		}
		env, _ := h.launcher.Last().Agent.RequestsOf("exec")[0]["env"].(map[string]any)
		if _, told := env[protocol.DisksLoadingEnv]; told != loading || env["KEPT"] != "yes" {
			t.Fatalf("loading=%t: worker env %v", loading, env)
		}
	}
}

func TestRecover(t *testing.T) {
	h := newHarness(t)
	base := filepath.Join(h.jailBase, "firecracker")
	write := func(id string, meta Metadata, files ...string) {
		root := vm.RootDir(h.jailBase, id)
		if err := os.MkdirAll(root, 0o755); err != nil {
			t.Fatal(err)
		}
		for _, f := range files {
			if err := os.WriteFile(filepath.Join(root, f), []byte("x"), 0o644); err != nil {
				t.Fatal(err)
			}
		}
		if meta.ID != "" {
			if err := meta.Save(root); err != nil {
				t.Fatal(err)
			}
		}
	}
	write("wasrunning", Metadata{ID: "wasrunning", Template: "default", Tag: "t1", VCPUs: 2, MemoryMB: 4096, Hostname: "sbx-wasrunning", State: protocol.StateRunning, Slot: 3, Generation: 2, PausedCPUMs: 9000}, "mem", "snapshot", "mem.new", "rootfs.ext4", "workspace.ext4", "vmlinux")
	write("nosnapshot", Metadata{ID: "nosnapshot", Template: "default", Tag: "t1", VCPUs: 2, MemoryMB: 4096, State: protocol.StateRunning, Slot: 1})
	write("waspaused", Metadata{ID: "waspaused", Template: "default", Tag: "t1", VCPUs: 2, MemoryMB: 4096, State: protocol.StatePaused, Slot: 0, Generation: 1, FirecrackerVersion: "v1.16.1", PausedCPUMs: 1200}, "mem", "snapshot")
	write("sameversion", Metadata{ID: "sameversion", Template: "default", Tag: "t1", VCPUs: 2, MemoryMB: 4096, State: protocol.StatePaused, Slot: 5, Generation: 2, FirecrackerVersion: "v1.16.1"}, "mem", "snapshot", "rootfs.ext4", "workspace.ext4", "vmlinux")
	write("oldversion", Metadata{ID: "oldversion", Template: "default", Tag: "t1", VCPUs: 2, MemoryMB: 4096, State: protocol.StatePaused, Slot: 4, Generation: 3, FirecrackerVersion: "v1.16.0"}, "mem", "snapshot", "rootfs.ext4", "workspace.ext4", "vmlinux")
	write("tmpl-default-t1-2x4096", Metadata{}, "mem")
	h.net.Existing = []string{"sbx-stale", "sbx-tmpl-deadbeef"}

	if err := h.m.Recover(context.Background()); err != nil {
		t.Fatal(err)
	}
	byID := map[string]protocol.SandboxInfo{}
	for _, info := range h.m.List() {
		byID[info.ID] = info
	}
	if len(byID) != 5 {
		t.Fatalf("recovered %v", byID)
	}
	// A sandbox that was running when the daemon died has disks newer than
	// its last memory image, so it comes back paused but marked for a cold
	// boot rather than a memory restore.
	if byID["wasrunning"].State != protocol.StatePaused || !byID["wasrunning"].ColdBoot || byID["wasrunning"].Generation != 2 {
		t.Fatalf("wasrunning %+v", byID["wasrunning"])
	}
	if byID["waspaused"].ColdBoot {
		t.Fatalf("a cleanly paused sandbox must keep its memory image: %+v", byID["waspaused"])
	}
	// A clean pause keeps reporting its CPU reading; a VM the daemon lost
	// was never read, and must not report an earlier pause's.
	if byID["waspaused"].CPUMs != 1200 || byID["wasrunning"].CPUMs != 0 {
		t.Fatalf("paused cpu_ms: waspaused %d, wasrunning %d; want 1200 and 0", byID["waspaused"].CPUMs, byID["wasrunning"].CPUMs)
	}
	// Another Firecracker version cannot load the memory image a clean
	// pause left, so the sandbox cold boots on its disks instead.
	if byID["oldversion"].State != protocol.StatePaused || !byID["oldversion"].ColdBoot {
		t.Fatalf("oldversion %+v", byID["oldversion"])
	}
	if byID["sameversion"].ColdBoot {
		t.Fatalf("a memory image this Firecracker wrote must be kept: %+v", byID["sameversion"])
	}
	if byID["nosnapshot"].State != protocol.StateError || byID["nosnapshot"].Error == "" {
		t.Fatalf("nosnapshot %+v", byID["nosnapshot"])
	}
	if byID["waspaused"].State != protocol.StatePaused {
		t.Fatalf("waspaused %+v", byID["waspaused"])
	}
	if vm.Exists(filepath.Join(base, "tmpl-default-t1-2x4096")) {
		t.Fatal("jail dir without metadata should be removed")
	}
	if vm.Exists(filepath.Join(vm.RootDir(h.jailBase, "wasrunning"), "mem.new")) {
		t.Fatal("stale mem.new should be removed")
	}
	meta, _ := LoadMetadata(vm.RootDir(h.jailBase, "wasrunning"))
	if meta.State != protocol.StatePaused || !meta.ColdBoot {
		t.Fatalf("recovered state must be persisted: %+v", meta)
	}
	calls := strings.Join(h.net.Snapshot(), "\n")
	for _, want := range []string{"teardown sbx-stale -1", "teardown sbx-tmpl-deadbeef -1"} {
		if !strings.Contains(calls, want) {
			t.Fatalf("missing %q in network calls:\n%s", want, calls)
		}
	}
	for _, slot := range []int{0, 1, 3} {
		if err := h.slots.Reserve(slot); err == nil {
			t.Fatalf("slot %d should have been reserved by recovery", slot)
		}
	}
	if slot, _ := h.slots.Allocate(); slot != 2 {
		t.Fatalf("next free slot should be 2, got %d", slot)
	}
	// The recovered sandbox resumes from its own snapshot.
	if _, err := h.m.Resume(context.Background(), "waspaused"); err == nil {
		t.Fatal("resume without rootfs/workspace/vmlinux should fail")
	}
	write("waspaused", Metadata{}, "rootfs.ext4", "workspace.ext4", "vmlinux")
	if _, err := h.m.Resume(context.Background(), "waspaused"); err != nil {
		t.Fatalf("resume recovered sandbox: %v", err)
	}
	// The cold-boot sandbox boots from its kernel and disks: no snapshot is
	// loaded, the stale memory image is discarded and the flag clears.
	if _, err := h.m.Resume(context.Background(), "wasrunning"); err != nil {
		t.Fatalf("cold boot recovered sandbox: %v", err)
	}
	booted := h.launcher.Last()
	root := vm.RootDir(h.jailBase, "wasrunning")
	if vm.Exists(filepath.Join(root, "mem")) || vm.Exists(filepath.Join(root, "snapshot")) {
		t.Fatal("stale memory image must be removed after a cold boot")
	}
	meta, _ = LoadMetadata(root)
	if meta.State != protocol.StateRunning || meta.ColdBoot {
		t.Fatalf("cold boot must clear the flag: %+v", meta)
	}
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
		t.Fatalf("cold boot must InstanceStart without loading a snapshot (loaded=%v started=%v)", loaded, started)
	}
	if _, err := h.m.Pause(context.Background(), "wasrunning"); err != nil {
		t.Fatalf("pause after cold boot: %v", err)
	}
	if !vm.Exists(filepath.Join(root, "mem")) || !vm.Exists(filepath.Join(root, "snapshot")) {
		t.Fatal("pause after a cold boot must write a fresh memory image")
	}
	// Recovery compares this against the running binary; a pause that left
	// it out would cold boot every sandbox after each daemon restart.
	if meta, _ = LoadMetadata(root); meta.FirecrackerVersion != "v1.16.1" {
		t.Fatalf("pause must record the Firecracker version: %+v", meta)
	}
}

func TestCreateUsesConfiguredDefaultTemplateTag(t *testing.T) {
	h := newHarness(t)
	// A second, newer version of the default template left beside the first
	// (a template upgrade) must not make the default ambiguous.
	newer := filepath.Join(h.dataDir, "templates", "default", "t2")
	if err := os.MkdirAll(newer, 0o755); err != nil {
		t.Fatal(err)
	}
	for _, f := range []string{template.KernelFile, template.RootfsFile} {
		if err := os.WriteFile(filepath.Join(newer, f), []byte("newer "+f), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := h.m.Create(context.Background(), protocol.CreateArgs{SandboxID: "ambiguous", VCPUs: 2, MemoryMB: 4096}); err == nil {
		t.Fatal("without a configured tag two versions on disk must be ambiguous")
	}
	h.m.SetDefaultTemplateTag("t2")
	if _, err := h.m.Create(context.Background(), protocol.CreateArgs{SandboxID: "configured", VCPUs: 2, MemoryMB: 4096}); err != nil {
		t.Fatalf("create with the configured default tag: %v", err)
	}
	info, _ := h.m.Status(context.Background(), "configured")
	if info.TemplateTag != "t2" {
		t.Fatalf("expected the configured tag t2, got %+v", info)
	}
	// An explicit tag still wins.
	if _, err := h.m.Create(context.Background(), protocol.CreateArgs{SandboxID: "explicit", TemplateTag: "t1", VCPUs: 2, MemoryMB: 4096}); err != nil {
		t.Fatalf("create with an explicit tag: %v", err)
	}
	info, _ = h.m.Status(context.Background(), "explicit")
	if info.TemplateTag != "t1" {
		t.Fatalf("expected the explicit tag t1, got %+v", info)
	}
	// Following the installer moves the default for later creates only.
	h.m.SetDefaultTemplateTag("t1")
	if _, err := h.m.Create(context.Background(), protocol.CreateArgs{SandboxID: "switched", VCPUs: 2, MemoryMB: 4096}); err != nil {
		t.Fatalf("create after the default tag moved: %v", err)
	}
	if info, _ = h.m.Status(context.Background(), "switched"); info.TemplateTag != "t1" {
		t.Fatalf("expected the new default tag t1, got %+v", info)
	}
	if info, _ = h.m.Status(context.Background(), "configured"); info.TemplateTag != "t2" {
		t.Fatalf("an existing sandbox must keep its tag, got %+v", info)
	}
}

func TestShutdownStopsWorkersAndPausesEverything(t *testing.T) {
	h := newHarness(t)
	h.create(t, "idle", 0)
	h.create(t, "busy", 0)
	if _, err := h.m.StartWorker(context.Background(), protocol.StartWorkerArgs{SandboxID: "busy", WorkID: "work-1"}); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	h.m.Shutdown(ctx)
	idle, _ := h.m.Status(ctx, "idle")
	busy, _ := h.m.Status(ctx, "busy")
	if idle.State != protocol.StatePaused {
		t.Fatalf("idle sandbox should be paused: %+v", idle)
	}
	// A rollout's pauses must leave sandboxes the server can archive.
	for _, id := range []string{"idle", "busy"} {
		if meta, _ := LoadMetadata(vm.RootDir(h.jailBase, id)); !meta.DisksSynced {
			t.Fatalf("a shutdown pause must sync the disks of %s: %+v", id, meta)
		}
	}
	if busy.State != protocol.StatePaused || busy.WorkerRunning {
		t.Fatalf("busy sandbox should have its worker stopped and be paused: %+v", busy)
	}
	// The worker_exited event has no connection left to go out on; the
	// next daemon's hello carries the finished work instead.
	if meta, _ := LoadMetadata(vm.RootDir(h.jailBase, "busy")); meta.Info(false).FinishedWorkID != "work-1" {
		t.Fatalf("the stopped worker's work must be recorded: %+v", meta)
	}
}

// Step 2b: an in-place upgrade of the daemon leaves its VMs running, and
// the next daemon attaches them where they are instead of cold booting.
func TestHandoverLeavesVMsRunningForTheNextDaemon(t *testing.T) {
	h := newHarness(t)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	// As long as the server's IDs, which the namespace names shorten.
	const idle = "0f8e7d6c-5b4a-4938-a716-151413121110"
	h.create(t, idle, 0)
	h.create(t, "busy", 0)
	h.create(t, "restored", 0)
	if _, err := h.m.StartWorker(ctx, protocol.StartWorkerArgs{SandboxID: "busy", WorkID: "work-1"}); err != nil {
		t.Fatal(err)
	}
	// A warm restore's memory is served by this process until it is all on
	// the node, so until then that VM cannot outlive it.
	restored, _ := h.m.get("restored")
	restored.mu.Lock()
	restored.memoryServed = restored.inst
	restored.mu.Unlock()
	instances := map[string]*fakevm.Instance{}
	for _, inst := range h.launcher.Instances() {
		instances[inst.ID()] = inst
	}

	h.m.Handover(ctx)

	for _, id := range []string{idle, "busy"} {
		meta, _ := LoadMetadata(vm.RootDir(h.jailBase, id))
		if meta.State != protocol.StateRunning || meta.Handover == nil || meta.Handover.PID != 4242 || meta.Handover.Start != instances[id].Start() {
			t.Fatalf("%s after the handover: %+v", id, meta)
		}
		if instances[id].Killed() || !instances[id].Detached() {
			t.Fatalf("%s's VM must keep running, detached", id)
		}
	}
	if busy, _ := h.m.Status(ctx, "busy"); busy.WorkerRunning {
		t.Fatal("the worker's exec stream ends with the daemon; it must be stopped first")
	}
	if meta, _ := LoadMetadata(vm.RootDir(h.jailBase, "restored")); meta.State != protocol.StatePaused || meta.Handover != nil {
		t.Fatalf("a sandbox whose memory the daemon serves must be paused: %+v", meta)
	}

	next := h.restart(t)
	// The namespaces live on with their VMs.
	next.net.Existing = []string{network.NamespaceName(idle), "sbx-busy", "sbx-restored"}
	if err := next.m.Recover(ctx); err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{idle, "busy"} {
		info, err := next.m.Status(ctx, id)
		if err != nil || info.State != protocol.StateRunning || info.ColdBoot {
			t.Fatalf("%s after the next daemon's recovery: %+v, %v", id, info, err)
		}
		if instances[id].Attaches.Load() != 1 {
			t.Fatalf("%s was attached %d times", id, instances[id].Attaches.Load())
		}
		if meta, _ := LoadMetadata(vm.RootDir(h.jailBase, id)); meta.Handover != nil {
			t.Fatalf("%s still records a handover: %+v", id, meta)
		}
	}
	// The stopped worker's worker_exited event was lost with the old
	// connection, so the next daemon reports its work as finished until
	// another worker starts.
	if busy, _ := next.m.Status(ctx, "busy"); busy.FinishedWorkID != "work-1" || busy.WorkerRunning {
		t.Fatalf("busy after the handover must report work-1 finished: %+v", busy)
	}
	if _, err := next.m.StartWorker(ctx, protocol.StartWorkerArgs{SandboxID: "busy", WorkID: "work-2"}); err != nil {
		t.Fatal(err)
	}
	if busy, _ := next.m.Status(ctx, "busy"); busy.FinishedWorkID != "" {
		t.Fatalf("a started worker must clear the finished work: %+v", busy)
	}
	res, err := next.m.Exec(ctx, protocol.ExecArgs{SandboxID: idle, Cmd: []string{"echo", "hi"}}, nil)
	if err != nil || res.ExitCode != 0 {
		t.Fatalf("exec on a re-attached sandbox: %+v, %v", res, err)
	}
	calls := strings.Join(next.net.Snapshot(), "\n")
	for _, want := range []string{"adopt " + network.NamespaceName(idle) + " 4242", "adopt sbx-busy 4242"} {
		if !strings.Contains(calls, want) {
			t.Fatalf("missing %q in network calls:\n%s", want, calls)
		}
	}
	if strings.Contains(calls, "teardown "+network.NamespaceName(idle)) || !strings.Contains(calls, "teardown sbx-restored") {
		t.Fatalf("recovery must tear down only the networks of sandboxes it did not re-attach:\n%s", calls)
	}
	// The re-attached VM is the new daemon's: its death is noticed.
	instances[idle].Crash()
	next.events.wait(t, protocol.EventSandboxDied, 5*time.Second)
}

// Whatever goes wrong between the two daemons ends in today's cold boot,
// never in a VM running beside the sandbox's next spawn.
func TestRecoverColdBootsAHandoverItCannotAttach(t *testing.T) {
	h := newHarness(t)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	h.create(t, "died", 0)
	h.create(t, "unrecorded", 0)
	instances := map[string]*fakevm.Instance{}
	for _, inst := range h.launcher.Instances() {
		instances[inst.ID()] = inst
	}
	h.m.Handover(ctx)
	// One VM died while no daemon held it; the other's record was lost.
	instances["died"].Crash()
	root := vm.RootDir(h.jailBase, "unrecorded")
	meta, _ := LoadMetadata(root)
	meta.Handover = nil
	if err := meta.Save(root); err != nil {
		t.Fatal(err)
	}

	next := h.restart(t)
	if err := next.m.Recover(ctx); err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"died", "unrecorded"} {
		info, _ := next.m.Status(ctx, id)
		if info.State != protocol.StatePaused || !info.ColdBoot {
			t.Fatalf("%s must cold boot: %+v", id, info)
		}
	}
	if !instances["unrecorded"].Killed() {
		t.Fatal("a VM vmm holds that no sandbox claims must be killed")
	}
	if _, err := next.m.Resume(ctx, "unrecorded"); err != nil {
		t.Fatalf("resume after the lost handover: %v", err)
	}
}

// A vmm that is stopping keeps nothing: the daemon pauses as on Shutdown.
func TestHandoverPausesWhatVMMWillNotKeep(t *testing.T) {
	h := newHarness(t)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	h.create(t, "idle", 0)
	h.launcher.RefuseDetach = true
	h.m.Handover(ctx)
	meta, _ := LoadMetadata(vm.RootDir(h.jailBase, "idle"))
	if meta.State != protocol.StatePaused || meta.Handover != nil || !meta.DisksSynced {
		t.Fatalf("after a refused detach: %+v", meta)
	}
	if info, _ := h.m.Status(ctx, "idle"); info.State != protocol.StatePaused {
		t.Fatalf("status after a refused detach: %+v", info)
	}
}

func TestTemplatesAdvertiseReadyShapes(t *testing.T) {
	h := newHarness(t)
	infos := h.m.Templates()
	if len(infos) != 1 || !infos[0].Ready || len(infos[0].Shapes) != 0 || infos[0].Name != "default" || infos[0].Tag != "t1" {
		t.Fatalf("templates before build %+v", infos)
	}
	if infos[0].RootfsBytes != int64(len("pristine rootfs")) {
		t.Fatalf("rootfs_bytes = %d, want the size of the template's rootfs image", infos[0].RootfsBytes)
	}
	if err := h.m.BuildTemplate(context.Background(), "default", "", template.Shape{VCPUs: 4, MemoryMB: 8192}); err != nil {
		t.Fatal(err)
	}
	infos = h.m.Templates()
	if len(infos[0].Shapes) != 1 || infos[0].Shapes[0] != "4x8192" {
		t.Fatalf("templates after build %+v", infos)
	}
}

func TestRemoteExecutionWorkersReportRootfsSourceWithoutToolsDrive(t *testing.T) {
	h := newHarness(t)
	if err := os.WriteFile(filepath.Join(h.tmplDir, "metadata.json"), []byte(`{"name":"default","rootfs_source":"sha-rootfs"}`), 0o644); err != nil {
		t.Fatal(err)
	}
	// An agent sandbox daemon without the tools drive keeps it to itself:
	// its disk snapshots boot their own binaries.
	if infos := h.m.Templates(); infos[0].RootfsSource != "" {
		t.Fatalf("rootfs source %q without the tools drive", infos[0].RootfsSource)
	}
	h.m.cfg.ReportRootfsSource = true
	if infos := h.m.Templates(); infos[0].RootfsSource != "sha-rootfs" {
		t.Fatalf("rootfs source %q, want sha-rootfs", infos[0].RootfsSource)
	}
}

func TestMetadataRoundTrip(t *testing.T) {
	root := t.TempDir()
	meta := Metadata{ID: "s1", Template: "default", Tag: "t1", VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 10, Hostname: "sbx-s1", State: protocol.StatePaused, Slot: 4, Generation: 3, CreatedAt: time.Now().UTC().Truncate(time.Second)}
	if err := meta.Save(root); err != nil {
		t.Fatal(err)
	}
	loaded, err := LoadMetadata(root)
	if err != nil {
		t.Fatal(err)
	}
	if loaded.ID != "s1" || loaded.Slot != 4 || loaded.Generation != 3 || loaded.State != protocol.StatePaused || !loaded.CreatedAt.Equal(meta.CreatedAt) || loaded.UpdatedAt.IsZero() {
		t.Fatalf("loaded %+v", loaded)
	}
	if loaded.Shape().String() != "2x4096" {
		t.Fatal("shape")
	}
	info := loaded.Info(true)
	if info.TemplateTag != "t1" || !info.WorkerRunning || info.State != protocol.StatePaused {
		t.Fatalf("info %+v", info)
	}
	if _, err := LoadMetadata(t.TempDir()); err == nil {
		t.Fatal("missing metadata should error")
	}
	if err := os.WriteFile(filepath.Join(root, MetadataFile), []byte(`{"state":"paused"}`), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := LoadMetadata(root); err == nil {
		t.Fatal("metadata without id should error")
	}
}

type fakeOps struct {
	calls []string
	// execChunks, when set, is the output Exec streams instead of the
	// default two lines.
	execChunks [][]byte
}

func (f *fakeOps) Create(ctx context.Context, args protocol.CreateArgs) (protocol.CreateResult, error) {
	f.calls = append(f.calls, "create "+args.SandboxID)
	if args.VCPUs != 2 || args.MemoryMB != 4096 || args.WorkspaceGB != 10 || args.Hostname != "sbx-abc" {
		return protocol.CreateResult{}, errors.New("args not decoded")
	}
	return protocol.CreateResult{BootMs: 42}, nil
}
func (f *fakeOps) Resume(ctx context.Context, id string) (protocol.ResumeResult, error) {
	f.calls = append(f.calls, "resume "+id)
	return protocol.ResumeResult{RestoreMs: 7}, nil
}
func (f *fakeOps) PauseWith(ctx context.Context, args protocol.PauseArgs) (protocol.PauseResult, error) {
	f.calls = append(f.calls, fmt.Sprintf("pause %s sync=%t", args.SandboxID, args.SyncDisks))
	return protocol.PauseResult{}, ErrBusy
}
func (f *fakeOps) SaveDisks(ctx context.Context, args protocol.SaveDisksArgs) (protocol.SaveDisksResult, error) {
	f.calls = append(f.calls, "save_disks "+args.SandboxID+" "+args.SnapshotID)
	return protocol.SaveDisksResult{DurationMs: 9}, nil
}
func (f *fakeOps) DeleteDisks(ctx context.Context, id string) error {
	f.calls = append(f.calls, "delete_disks "+id)
	return nil
}
func (f *fakeOps) Archive(ctx context.Context, args protocol.ArchiveArgs) (protocol.ArchiveResult, error) {
	f.calls = append(f.calls, fmt.Sprintf("archive %s parts=%d", args.SandboxID, len(args.PartURLs)))
	if ctx.Err() != nil {
		return protocol.ArchiveResult{}, ctx.Err()
	}
	return protocol.ArchiveResult{Bytes: 3}, nil
}
func (f *fakeOps) ArchiveDisks(ctx context.Context, args protocol.ArchiveDisksArgs) (protocol.ArchiveResult, error) {
	f.calls = append(f.calls, fmt.Sprintf("archive_disks %s parts=%d", args.SnapshotID, len(args.PartURLs)))
	if ctx.Err() != nil {
		return protocol.ArchiveResult{}, ctx.Err()
	}
	return protocol.ArchiveResult{Bytes: 3}, nil
}
func (f *fakeOps) CopyDisks(ctx context.Context, args protocol.CopyDisksArgs) (protocol.SaveDisksResult, error) {
	f.calls = append(f.calls, "copy_disks "+args.SnapshotID)
	if ctx.Err() != nil {
		return protocol.SaveDisksResult{}, ctx.Err()
	}
	return protocol.SaveDisksResult{DurationMs: 9}, nil
}
func (f *fakeOps) Delete(ctx context.Context, id string) error {
	f.calls = append(f.calls, "delete "+id)
	return nil
}
func (f *fakeOps) RecoverSandbox(ctx context.Context, id string) error {
	f.calls = append(f.calls, "recover "+id)
	return nil
}
func (f *fakeOps) Exec(ctx context.Context, args protocol.ExecArgs, out vsock.OutputFunc) (protocol.ExecResult, error) {
	f.calls = append(f.calls, "exec "+args.SandboxID)
	if ctx.Err() != nil {
		return protocol.ExecResult{}, ctx.Err()
	}
	if f.execChunks != nil {
		for _, chunk := range f.execChunks {
			out("stdout", chunk)
		}
		return protocol.ExecResult{ExitCode: 0}, nil
	}
	out("stdout", []byte("hello\n"))
	out("stderr", []byte("warn\n"))
	return protocol.ExecResult{ExitCode: 3, DurationMs: 5}, nil
}
func (f *fakeOps) StartWorker(ctx context.Context, args protocol.StartWorkerArgs) (protocol.StartWorkerResult, error) {
	f.calls = append(f.calls, "start_worker "+args.SandboxID)
	if args.Env["ANTHROPIC_WORK_ID"] != "w1" {
		return protocol.StartWorkerResult{}, errors.New("env not decoded")
	}
	return protocol.StartWorkerResult{ExecID: "e1"}, nil
}
func (f *fakeOps) StopWorker(ctx context.Context, id string) error {
	f.calls = append(f.calls, "stop_worker "+id)
	return nil
}
func (f *fakeOps) Status(ctx context.Context, id string) (protocol.SandboxInfo, error) {
	f.calls = append(f.calls, "status "+id)
	return protocol.SandboxInfo{ID: id, State: protocol.StateRunning}, nil
}

func TestDispatch(t *testing.T) {
	ops := &fakeOps{}
	run := func(op, args string) (protocol.Result, []protocol.Stream) {
		var streams []protocol.Stream
		cmd := protocol.Command{Type: protocol.FrameCommand, ID: "c-" + op, Op: op, Args: json.RawMessage(args)}
		res := Dispatch(context.Background(), ops, cmd, func(s protocol.Stream) { streams = append(streams, s) })
		return res, streams
	}
	res, _ := run("create", `{"sandbox_id":"s1","template":"default","vcpus":2,"memory_mb":4096,"workspace_gb":10,"hostname":"sbx-abc"}`)
	if !res.OK || res.ID != "c-create" || res.Data.(protocol.CreateResult).BootMs != 42 {
		t.Fatalf("create result %+v", res)
	}
	res, _ = run("resume", `{"sandbox_id":"s1"}`)
	if !res.OK || res.Data.(protocol.ResumeResult).RestoreMs != 7 {
		t.Fatalf("resume result %+v", res)
	}
	res, _ = run("pause", `{"sandbox_id":"s1","sync_disks":true}`)
	if res.OK || !strings.Contains(res.Error, "worker or exec running") {
		t.Fatalf("pause result %+v", res)
	}
	res, streams := run("exec", `{"sandbox_id":"s1","cmd":["ls"],"cwd":"/workspace","timeout_ms":1000}`)
	if !res.OK || res.Data.(protocol.ExecResult).ExitCode != 3 {
		t.Fatalf("exec result %+v", res)
	}
	if len(streams) != 2 || streams[0].Stream != "stdout" || streams[0].ID != "c-exec" || streams[0].Type != protocol.FrameStream || streams[0].DataB64 != "aGVsbG8K" || streams[1].Stream != "stderr" {
		t.Fatalf("streams %+v", streams)
	}
	res, _ = run("start_worker", `{"sandbox_id":"s1","env":{"ANTHROPIC_WORK_ID":"w1"}}`)
	if !res.OK || res.Data.(protocol.StartWorkerResult).ExecID != "e1" {
		t.Fatalf("start_worker result %+v", res)
	}
	res, _ = run("stop_worker", `{"sandbox_id":"s1"}`)
	if !res.OK {
		t.Fatalf("stop_worker result %+v", res)
	}
	res, _ = run("status", `{"sandbox_id":"s1"}`)
	if !res.OK || res.Data.(protocol.SandboxInfo).State != protocol.StateRunning {
		t.Fatalf("status result %+v", res)
	}
	res, _ = run("save_disks", `{"sandbox_id":"s1","snapshot_id":"snap1"}`)
	if !res.OK || res.Data.(protocol.SaveDisksResult).DurationMs != 9 {
		t.Fatalf("save_disks result %+v", res)
	}
	res, _ = run("delete_disks", `{"snapshot_id":"snap1"}`)
	if !res.OK {
		t.Fatalf("delete_disks result %+v", res)
	}
	res, _ = run("archive", `{"sandbox_id":"s1","part_size":1048576,"part_urls":["https://a","https://b"]}`)
	if !res.OK || res.Data.(protocol.ArchiveResult).Bytes != 3 {
		t.Fatalf("archive result %+v", res)
	}
	res, _ = run("delete", `{"sandbox_id":"s1"}`)
	if !res.OK {
		t.Fatalf("delete result %+v", res)
	}
	res, _ = run("explode", `{}`)
	if res.OK || !strings.Contains(res.Error, "unknown op") {
		t.Fatalf("unknown op result %+v", res)
	}
	res, _ = run("create", ``)
	if res.OK || !strings.Contains(res.Error, "missing args") {
		t.Fatalf("missing args result %+v", res)
	}
	res, _ = run("create", `{"vcpus":"two"}`)
	if res.OK || !strings.Contains(res.Error, "decoding args") {
		t.Fatalf("bad args result %+v", res)
	}
	if strings.Join(ops.calls, ",") != "create s1,resume s1,pause s1 sync=true,exec s1,start_worker s1,stop_worker s1,status s1,save_disks s1 snap1,delete_disks snap1,archive s1 parts=2,delete s1" {
		t.Fatalf("calls %v", ops.calls)
	}
	data, _ := json.Marshal(Dispatch(context.Background(), ops, protocol.Command{ID: "x", Op: "delete", Args: json.RawMessage(`{"sandbox_id":"s1"}`)}, nil))
	if string(data) != `{"type":"result","id":"x","ok":true,"data":{}}` {
		t.Fatalf("delete result encoding %s", data)
	}
}

func TestLifecycleOpsRunDetachedFromCommandContext(t *testing.T) {
	ops := &fakeOps{}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	res := Dispatch(ctx, ops, protocol.Command{ID: "c", Op: "resume", Args: json.RawMessage(`{"sandbox_id":"s1"}`)}, nil)
	if !res.OK {
		t.Fatalf("lifecycle op should not see the cancelled context: %+v", res)
	}
	res = Dispatch(ctx, ops, protocol.Command{ID: "c", Op: "copy_disks", Args: json.RawMessage(`{"snapshot_id":"snap1"}`)}, nil)
	if !res.OK {
		t.Fatalf("copy_disks fills a snapshot on the node and should not see the cancelled context: %+v", res)
	}
	res = Dispatch(ctx, ops, protocol.Command{ID: "c", Op: "exec", Args: json.RawMessage(`{"sandbox_id":"s1","cmd":["ls"]}`)}, nil)
	if res.OK {
		t.Fatalf("exec should see the cancelled context: %+v", res)
	}
	// The server aborts the multipart upload of an archive whose
	// connection ended, so the upload stops with it.
	res = Dispatch(ctx, ops, protocol.Command{ID: "c", Op: "archive", Args: json.RawMessage(`{"sandbox_id":"s1","part_size":1,"part_urls":["u"]}`)}, nil)
	if res.OK {
		t.Fatalf("archive should see the cancelled context: %+v", res)
	}
	res = Dispatch(ctx, ops, protocol.Command{ID: "c", Op: "archive_disks", Args: json.RawMessage(`{"snapshot_id":"snap1","part_size":1,"part_urls":["u"]}`)}, nil)
	if res.OK {
		t.Fatalf("archive_disks should see the cancelled context: %+v", res)
	}
}

func TestDeleteIsIdempotent(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	leftover := vm.JailDir(h.jailBase, "lost123")
	if err := os.MkdirAll(leftover, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := h.m.Delete(ctx, "lost123"); err != nil {
		t.Fatalf("delete of an unknown sandbox must succeed, got %v", err)
	}
	if vm.Exists(leftover) {
		t.Fatal("delete of an unknown sandbox left its jail dir")
	}
	if err := h.m.Delete(ctx, "../escape"); err == nil {
		t.Fatal("delete accepted an id that is not a path segment")
	}

	h.create(t, "first", 0)
	if err := h.m.Delete(ctx, "first"); err != nil {
		t.Fatal(err)
	}
	h.create(t, "second", 0)
	// A delete of the first id arriving late must not release the slot the
	// second sandbox reuses.
	if err := h.m.Delete(ctx, "first"); err != nil {
		t.Fatalf("second delete: %v", err)
	}
	if h.slots.InUse() != 1 {
		t.Fatalf("slots in use = %d, want 1", h.slots.InUse())
	}
}

func TestDeleteAfterDiscardDoesNotReleaseTheSlotTwice(t *testing.T) {
	h := newHarness(t)
	h.create(t, "stale", 0)
	sb, err := h.m.get("stale")
	if err != nil {
		t.Fatal(err)
	}
	sb.opMu.Lock()
	h.m.discard(sb)
	sb.opMu.Unlock()
	h.create(t, "reuses", 0)
	if err := h.m.Delete(context.Background(), "stale"); err != nil {
		t.Fatal(err)
	}
	if h.slots.InUse() != 1 {
		t.Fatalf("slots in use = %d, want 1", h.slots.InUse())
	}
	if _, err := h.m.get("reuses"); err != nil {
		t.Fatal("the sandbox reusing the slot lost its registry entry")
	}
}

func TestPausingRefusesExecAndWorker(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	h.create(t, testID, 0)
	sb, err := h.m.get(testID)
	if err != nil {
		t.Fatal(err)
	}
	sb.mu.Lock()
	sb.pausing = true
	sb.mu.Unlock()
	if _, err := h.m.Exec(ctx, protocol.ExecArgs{SandboxID: testID, Cmd: []string{"true"}}, nil); !errors.Is(err, ErrPausing) {
		t.Fatalf("exec during a pause: %v", err)
	}
	if _, err := h.m.StartWorker(ctx, protocol.StartWorkerArgs{SandboxID: testID}); !errors.Is(err, ErrPausing) {
		t.Fatalf("start_worker during a pause: %v", err)
	}
	sb.mu.Lock()
	sb.pausing = false
	sb.mu.Unlock()
	if _, err := h.m.Pause(ctx, testID); err != nil {
		t.Fatalf("pause: %v", err)
	}
	sb.mu.Lock()
	stillPausing := sb.pausing
	sb.mu.Unlock()
	if stillPausing {
		t.Fatal("pause left the pausing flag set")
	}
}

// The `ssh tuist.run` gateway dials the node right after the server admits
// its terminal or port: a pause in progress, or one starting in between,
// refused it with 503 (2026-12-23).
func TestTerminalAndPortTicketsAreNotAdmittedOrPausedUnder(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	h.create(t, testID, 0)
	sb, err := h.m.get(testID)
	if err != nil {
		t.Fatal(err)
	}
	ticket := func(name string, life time.Duration) protocol.OpenPTYArgs {
		args := ptyArgs(name, time.Now().Add(life))
		args.SandboxID = testID
		return args
	}
	port := func(args protocol.OpenPTYArgs) protocol.OpenPortArgs {
		return protocol.OpenPortArgs{SandboxID: testID, Port: 22, TicketSHA256: args.TicketSHA256, ExpiresAtMs: args.ExpiresAtMs}
	}

	sb.mu.Lock()
	sb.pausing = true
	sb.mu.Unlock()
	if err := h.m.AdmitPTY(ticket("during-pty", time.Minute)); !errors.Is(err, ErrPausing) {
		t.Fatalf("open_pty during a pause: %v", err)
	}
	if err := h.m.AdmitPort(port(ticket("during-port", time.Minute))); !errors.Is(err, ErrPausing) {
		t.Fatalf("open_port during a pause: %v", err)
	}
	sb.mu.Lock()
	sb.pausing = false
	sb.mu.Unlock()

	// An admitted terminal keeps the sandbox up until its ticket is redeemed.
	if err := h.m.AdmitPTY(ticket("pty", time.Minute)); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.Pause(ctx, testID); !errors.Is(err, ErrBusy) {
		t.Fatalf("paused under an admitted terminal: %v", err)
	}
	// The fake agent opens no terminals, which still redeems the ticket.
	if _, _, err := h.m.OpenPTY(ctx, "pty", vsock.PTYRequest{}); err == nil || errors.Is(err, ErrPTYRefused) || errors.Is(err, ErrPausing) {
		t.Fatalf("open the terminal: %v", err)
	}
	// An admitted port keeps it up until its ticket expires unused.
	if err := h.m.AdmitPort(port(ticket("port", 200*time.Millisecond))); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.Pause(ctx, testID); !errors.Is(err, ErrBusy) {
		t.Fatalf("paused under an admitted port: %v", err)
	}
	time.Sleep(400 * time.Millisecond)
	if _, err := h.m.Pause(ctx, testID); err != nil {
		t.Fatalf("pause after the tickets were redeemed or expired: %v", err)
	}
	if err := h.m.AdmitPTY(ticket("paused", time.Minute)); !errors.Is(err, ErrNotRunning) {
		t.Fatalf("open_pty on a paused sandbox: %v", err)
	}
	// A shutdown still pauses a sandbox whose terminal was never opened.
	if _, err := h.m.Resume(ctx, testID); err != nil {
		t.Fatal(err)
	}
	if err := h.m.AdmitPTY(ticket("unused", time.Minute)); err != nil {
		t.Fatal(err)
	}
	h.m.Shutdown(ctx)
	sb.mu.Lock()
	state := sb.meta.State
	sb.mu.Unlock()
	if state != protocol.StatePaused {
		t.Fatalf("shutdown left the sandbox %s under an unused ticket", state)
	}
}

func TestCreateRefusesShapesTheNodeDoesNotOffer(t *testing.T) {
	h := newHarness(t)
	h.m.cfg.AllowedShapes = []template.Shape{{VCPUs: 2, MemoryMB: 4096}}
	ctx := context.Background()
	if _, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: "odd", VCPUs: 2, MemoryMB: 4097}); !errors.Is(err, ErrShape) {
		t.Fatalf("create with an unoffered shape: %v", err)
	}
	if err := h.m.BuildTemplate(ctx, "default", "", template.Shape{VCPUs: 4, MemoryMB: 8192}); !errors.Is(err, ErrShape) {
		t.Fatalf("template build of an unoffered shape: %v", err)
	}
	h.create(t, "offered", 0)
}

func TestLineLoggerCapsGuestOutput(t *testing.T) {
	var out bytes.Buffer
	logger := newLineLogger(slog.New(slog.NewTextHandler(&out, nil)))
	logger.write("stdout", bytes.Repeat([]byte("x"), 3*maxLineBytes))
	if logged := strings.Count(out.String(), "guest output"); logged != 1 {
		t.Fatalf("an unterminated chunk past the line limit logged %d lines", logged)
	}
	if strings.Count(out.String(), "x") > maxLineBytes+10 {
		t.Fatal("a logged line was not cut at the limit")
	}
	for i := 0; i < maxLoggedLines+50; i++ {
		logger.write("stdout", []byte("line\n"))
	}
	if logged := strings.Count(out.String(), "line=line"); logged != maxLoggedLines-1 {
		t.Fatalf("logged %d short lines, want %d", logged, maxLoggedLines-1)
	}
	if !strings.Contains(out.String(), "exceeded the logging limit") {
		t.Fatal("the logger did not say it stopped")
	}
}

func TestDispatchStopsStreamingExecOutputPastTheLimit(t *testing.T) {
	chunk := bytes.Repeat([]byte("y"), 300*1024)
	ops := &fakeOps{}
	for i := 0; i < 10; i++ {
		ops.execChunks = append(ops.execChunks, chunk)
	}
	var streamed int
	cmd := protocol.Command{Type: protocol.FrameCommand, ID: "c-exec", Op: "exec", Args: json.RawMessage(`{"sandbox_id":"s1","cmd":["yes"]}`)}
	res := Dispatch(context.Background(), ops, cmd, func(s protocol.Stream) {
		data, err := base64.StdEncoding.DecodeString(s.DataB64)
		if err != nil {
			t.Fatal(err)
		}
		streamed += len(data)
	})
	if !res.OK {
		t.Fatalf("exec result %+v", res)
	}
	if streamed != maxExecStreamBytes {
		t.Fatalf("streamed %d bytes, want exactly %d", streamed, maxExecStreamBytes)
	}
}

func TestDispatchReclaimsTheCgroupDownToTheTarget(t *testing.T) {
	var asked uint64
	original := reclaimMemory
	reclaimMemory = func(target uint64) protocol.ReclaimResult {
		asked = target
		return protocol.ReclaimResult{MemoryBytes: 16 << 30, UsedBytes: 5 << 30}
	}
	t.Cleanup(func() { reclaimMemory = original })

	cmd := protocol.Command{Type: protocol.FrameCommand, ID: "c-reclaim", Op: protocol.OpReclaim, Args: json.RawMessage(`{"target_bytes":8589934592}`)}
	res := Dispatch(context.Background(), &fakeOps{}, cmd, nil)
	if !res.OK || res.ID != "c-reclaim" {
		t.Fatalf("reclaim result %+v", res)
	}
	if asked != 8<<30 {
		t.Fatalf("reclaimed down to %d, want 8 GiB", asked)
	}
	if got := res.Data.(protocol.ReclaimResult); got.MemoryBytes != 16<<30 || got.UsedBytes != 5<<30 {
		t.Fatalf("reclaim data %+v", got)
	}

	missing := protocol.Command{Type: protocol.FrameCommand, ID: "c-reclaim", Op: protocol.OpReclaim}
	if res := Dispatch(context.Background(), &fakeOps{}, missing, nil); res.OK {
		t.Fatalf("a reclaim without a target must fail, got %+v", res)
	}
}

func TestPreparedWorkspaceClonesArePrivateAndSizeChangesStillFormat(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	tmpl, err := h.m.store.Resolve("default", "t1")
	if err != nil {
		t.Fatal(err)
	}
	artifacts, err := h.m.builder.Ensure(ctx, tmpl, template.Shape{VCPUs: 2, MemoryMB: 4096})
	if err != nil {
		t.Fatal(err)
	}
	// Tiny stand-in for the formatted filesystem, so the fake VM test does
	// not copy a 10 GiB sparse disk through os.ReadFile.
	if err := os.WriteFile(artifacts.Workspace, []byte("pristine workspace"), 0644); err != nil {
		t.Fatal(err)
	}
	artifacts.Meta.WorkspacePrepared = true
	encoded, _ := json.Marshal(artifacts.Meta)
	if err := os.WriteFile(filepath.Join(artifacts.Dir, template.MetadataFile), encoded, 0644); err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"prepared-first", "prepared-second"} {
		h.create(t, id, 10)
		workspace := filepath.Join(vm.RootDir(h.jailBase, id), firecracker.WorkspacePath)
		data, err := os.ReadFile(workspace)
		if err != nil || string(data) != "pristine workspace" {
			t.Fatalf("action inherited a used workspace: %q %v", data, err)
		}
		requests := h.launcher.Last().Agent.RequestsOf("configure")
		if len(requests) != 1 || requests[0]["format_workspace"] == true {
			t.Fatalf("prepared workspace was reformatted: %v", requests)
		}
		if err := os.WriteFile(workspace, []byte("action-private data"), 0644); err != nil {
			t.Fatal(err)
		}
		if err := h.m.Delete(ctx, id); err != nil {
			t.Fatal(err)
		}
	}
	h.create(t, "different-size", 20)
	requests := h.launcher.Last().Agent.RequestsOf("configure")
	if len(requests) != 1 || requests[0]["format_workspace"] != true {
		t.Fatalf("different-sized workspace must be formatted: %v", requests)
	}
	if err := h.m.Delete(ctx, "different-size"); err != nil {
		t.Fatal(err)
	}
}

type deletionNetwork struct {
	network.Interface
	started chan struct{}
	release <-chan struct{}
	once    sync.Once
	failure error
}

func (n *deletionNetwork) Teardown(ctx context.Context, _ string, _ int) error {
	n.once.Do(func() { close(n.started) })
	if n.release != nil {
		select {
		case <-n.release:
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	return n.failure
}

type deletionInstance struct {
	vm.Instance
	networkStarted <-chan struct{}
	killed         chan struct{}
	failure        error
}

func (i *deletionInstance) Kill(ctx context.Context) error {
	select {
	case <-i.networkStarted:
	case <-ctx.Done():
		return ctx.Err()
	}
	if i.failure != nil {
		return i.failure
	}
	err := i.Instance.Kill(ctx)
	if i.killed != nil {
		close(i.killed)
		i.killed = nil
	}
	return err
}

func TestDeleteOverlapsIndependentCleanupButWaitsForBoth(t *testing.T) {
	h := newHarness(t)
	h.create(t, testID, 10)
	sb, _ := h.m.get(testID)
	release := make(chan struct{})
	net := &deletionNetwork{Interface: h.net, started: make(chan struct{}), release: release}
	h.m.net = net
	killed := make(chan struct{})
	sb.inst = &deletionInstance{Instance: sb.inst, networkStarted: net.started, killed: killed}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	done := make(chan error, 1)
	go func() { done <- h.m.Delete(ctx, testID) }()
	select {
	case <-killed:
	case <-ctx.Done():
		t.Fatal("VM exit waited for network teardown")
	}
	if !vm.Exists(sb.root) || !h.m.current(testID, sb) {
		t.Fatal("resources released before network teardown completed")
	}
	close(release)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func TestDeleteFailureRetainsInstanceAndReservationForRetry(t *testing.T) {
	for _, phase := range []string{"kill", "network"} {
		t.Run(phase, func(t *testing.T) {
			h := newHarness(t)
			h.create(t, testID, 10)
			sb, _ := h.m.get(testID)
			net := &deletionNetwork{Interface: h.net, started: make(chan struct{})}
			inst := &deletionInstance{Instance: sb.inst, networkStarted: net.started}
			if phase == "kill" {
				inst.failure = errors.New("unconfirmed death")
			} else {
				net.failure = errors.New("network still present")
			}
			sb.inst = inst
			h.m.net = net
			if err := h.m.Delete(context.Background(), testID); err == nil {
				t.Fatal("unconfirmed cleanup succeeded")
			}
			if !vm.Exists(sb.root) || !h.m.current(testID, sb) || sb.meta.Slot < 0 || sb.inst != inst {
				t.Fatal("failed cleanup lost the instance or reservation")
			}
			inst.failure, net.failure = nil, nil
			if err := h.m.Delete(context.Background(), testID); err != nil {
				t.Fatal(err)
			}
			if vm.Exists(sb.root) || h.m.current(testID, sb) {
				t.Fatal("successful retry left resources")
			}
		})
	}
}

func TestCPUTimeIsReportedWhileRunningAndAtPause(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	h.create(t, testID, 1)
	h.launcher.Last().SetCPUTime(1500 * time.Millisecond)

	if got := h.m.List()[0].CPUMs; got != 1500 {
		t.Fatalf("running cpu_ms = %d, want 1500", got)
	}
	h.launcher.Last().SetCPUTime(2500 * time.Millisecond)
	h.launcher.Last().SetResidentMemory(vm.Memory{AnonBytes: 3 << 30, FileBytes: 1 << 29})
	res, err := h.m.Pause(ctx, testID)
	if err != nil {
		t.Fatalf("pause: %v", err)
	}
	if res.CPUMs != 2500 {
		t.Fatalf("pause cpu_ms = %d, want 2500", res.CPUMs)
	}
	if res.MemoryAnonBytes != 3<<30 || res.MemoryFileBytes != 1<<29 {
		t.Fatalf("pause memory = %d anon, %d file", res.MemoryAnonBytes, res.MemoryFileBytes)
	}
	// A paused sandbox keeps reporting the reading of its pause, also
	// after the daemon restarts, so the server bills a pause it only learns
	// of from a report.
	if got := h.m.List()[0].CPUMs; got != 2500 {
		t.Fatalf("paused cpu_ms = %d, want the pause's 2500", got)
	}
	meta, err := LoadMetadata(vm.RootDir(h.jailBase, testID))
	if err != nil {
		t.Fatal(err)
	}
	if meta.PausedCPUMs != 2500 {
		t.Fatalf("persisted paused_cpu_ms = %d, want 2500", meta.PausedCPUMs)
	}
}

func TestExecReportsTheCPUTimeTheCommandRan(t *testing.T) {
	h := newHarness(t)
	h.create(t, testID, 1)
	inst := h.launcher.Last()
	// CPU the VM used before the exec, such as its boot, is not the command's.
	inst.SetCPUTime(4 * time.Second)
	inst.Agent.ExecHook = func(map[string]any, func(string, []byte)) (int, bool) {
		inst.SetCPUTime(4*time.Second + 2750*time.Millisecond)
		return 0, true
	}

	res, err := h.m.Exec(context.Background(), protocol.ExecArgs{SandboxID: testID, Cmd: []string{"/usr/local/bin/sbx-executor"}}, nil)
	if err != nil {
		t.Fatal(err)
	}
	if res.CPUMs == nil || *res.CPUMs != 2750 {
		t.Fatalf("exec cpu_ms = %v, want 2750", res.CPUMs)
	}
}

func TestListReportsMemoryOfRunningSandboxesOnly(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	h.create(t, testID, 1)
	h.launcher.Last().SetResidentMemory(vm.Memory{AnonBytes: 3 << 30, FileBytes: 1 << 29})

	got := h.m.List()[0]
	if got.MemoryAnonBytes != 3<<30 || got.MemoryFileBytes != 1<<29 {
		t.Fatalf("running memory = %d anon, %d file", got.MemoryAnonBytes, got.MemoryFileBytes)
	}
	if _, err := h.m.Pause(ctx, testID); err != nil {
		t.Fatalf("pause: %v", err)
	}
	if got := h.m.List()[0]; got.MemoryAnonBytes != 0 || got.MemoryFileBytes != 0 {
		t.Fatalf("paused memory = %d anon, %d file, want none", got.MemoryAnonBytes, got.MemoryFileBytes)
	}
}

// With DiffSnapshots, a VM restored from its memory image is tracked, and its
// pause merges a Diff into a clone of that image: the base survives under
// the diff, and the template memfile the first pause starts from is never
// written through its hard link.
func TestDiffSnapshotsMergeIntoACloneOfTheBase(t *testing.T) {
	h := newHarness(t)
	h.m.cfg.DiffSnapshots = true
	ctx := context.Background()
	h.create(t, testID, 1)
	root := vm.RootDir(h.jailBase, testID)
	templateMem, err := os.ReadFile(filepath.Join(root, firecracker.MemPath))
	if err != nil {
		t.Fatal(err)
	}
	lastCall := func(inst *fakevm.Instance, path string) map[string]any {
		var body map[string]any
		for _, c := range inst.Calls() {
			if c.Method == http.MethodPut && c.Path == path {
				body = c.Body
			}
		}
		return body
	}
	for gen := 1; gen <= 2; gen++ {
		inst := h.launcher.Last()
		if tracked, _ := lastCall(inst, "/snapshot/load")["track_dirty_pages"].(bool); !tracked {
			t.Fatalf("generation %d: load without dirty-page tracking", gen)
		}
		before, err := os.ReadFile(filepath.Join(root, firecracker.MemPath))
		if err != nil {
			t.Fatal(err)
		}
		if _, err := h.m.Pause(ctx, testID); err != nil {
			t.Fatalf("pause: %v", err)
		}
		if got := lastCall(inst, "/snapshot/create")["snapshot_type"]; got != "Diff" {
			t.Fatalf("generation %d: snapshot_type %v, want Diff", gen, got)
		}
		after, err := os.ReadFile(filepath.Join(root, firecracker.MemPath))
		if err != nil {
			t.Fatal(err)
		}
		if !strings.HasPrefix(string(after), strings.TrimRight(string(before), "\x00")+"\ndiff ") {
			t.Fatalf("generation %d: the diff was not merged onto its base:\n%q\nafter\n%q", gen, before, after)
		}
		if _, err := h.m.Resume(ctx, testID); err != nil {
			t.Fatalf("resume: %v", err)
		}
	}
	shapes, _ := filepath.Glob(filepath.Join(h.dataDir, "templates", "default", "t1", "shapes", "*", template.MemFile))
	if len(shapes) != 1 {
		t.Fatalf("template memfiles %v", shapes)
	}
	if got, _ := os.ReadFile(shapes[0]); !bytes.Equal(got, templateMem) {
		t.Fatal("a pause wrote into the template memfile")
	}
}

func balloonTargets(inst *fakevm.Instance) []float64 {
	var out []float64
	for _, c := range inst.Calls() {
		if c.Method == "PATCH" && c.Path == "/balloon" {
			amount, _ := c.Body["amount_mib"].(float64)
			out = append(out, amount)
		}
	}
	return out
}

func TestBurstingGuestIsHeldToItsMemoryRequest(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	args := protocol.CreateArgs{SandboxID: testID, Template: "default", VCPUs: 2, MemoryMB: 4096, MemoryRequestMB: 1024}
	if _, err := h.m.Create(ctx, args); !errors.Is(err, ErrShape) {
		t.Fatalf("a request without a balloon should be refused, got %v", err)
	}
	h.m.builder.Balloon = true
	if _, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: "tiny", Template: "default", VCPUs: 2, MemoryMB: 4096, MemoryRequestMB: 64}); !errors.Is(err, ErrShape) {
		t.Fatalf("a request under 128 MiB should be refused, got %v", err)
	}
	if _, err := h.m.Create(ctx, args); err != nil {
		t.Fatalf("create: %v", err)
	}
	// The balloon holds the guest above its request, 4096 − 1024 MiB.
	if got := balloonTargets(h.launcher.Last()); len(got) != 1 || got[0] != 3072 {
		t.Fatalf("balloon targets after create %v", got)
	}
	meta, _ := LoadMetadata(vm.RootDir(h.jailBase, testID))
	if meta.MemoryRequestMB != 1024 || meta.RequestMB() != 1024 || meta.Info(false).MemoryRequestMB != 1024 {
		t.Fatalf("metadata %+v", meta)
	}
	if _, err := h.m.Pause(ctx, testID); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.Resume(ctx, testID); err != nil {
		t.Fatal(err)
	}
	// A resume sets the target again: a guest OOM may have deflated it.
	inst := h.launcher.Last()
	if got := balloonTargets(inst); len(got) != 1 || got[0] != 3072 {
		t.Fatalf("balloon targets after resume %v", got)
	}
	// An OOM deflated it to 2500 MiB and processes still hold the burst:
	// the guest has nothing available, so the balloon must not take it back.
	meta, _ = LoadMetadata(vm.RootDir(h.jailBase, testID))
	mib := func(n int64) *int64 { n <<= 20; return &n }
	inst.SetBalloonStatistics(firecracker.BalloonStatistics{TargetMiB: 3072, ActualMiB: 2500, AvailableMemory: mib(0)})
	h.m.holdBalloon(ctx, inst.API(), meta, -1)
	if got := balloonTargets(inst); len(got) != 1 {
		t.Fatalf("re-inflated into memory the guest uses: %v", got)
	}
	// Short of memory, the guest gets a step of its balloon back at once
	// rather than through its own OOM deflation, when its container has
	// room for it.
	if given, short := h.m.deflateBalloon(ctx, inst.API(), meta, 4096); given != balloonStepMiB || short {
		t.Fatalf("deflate with room gave %d MiB, short %v", given, short)
	}
	if got := balloonTargets(inst); len(got) != 2 || got[1] != 2500-balloonStepMiB {
		t.Fatalf("balloon targets for a guest short of memory %v", got)
	}
	// Only as much as the container has room for, and the guest asks for
	// the carve-out to grow; with no room it gets nothing.
	if given, short := h.m.deflateBalloon(ctx, inst.API(), meta, 300); given != 300 || !short {
		t.Fatalf("deflate with 300 MiB of room gave %d MiB, short %v", given, short)
	}
	if got := balloonTargets(inst); len(got) != 3 || got[2] != 2500-300 {
		t.Fatalf("balloon targets within the container's room %v", got)
	}
	if given, short := h.m.deflateBalloon(ctx, inst.API(), meta, 0); given != 0 || !short {
		t.Fatalf("deflate without room gave %d MiB, short %v", given, short)
	}
	if got := balloonTargets(inst); len(got) != 3 {
		t.Fatalf("deflated a guest past its container's room: %v", got)
	}
	// With room, a guest is left alone.
	inst.SetBalloonStatistics(firecracker.BalloonStatistics{TargetMiB: 3072, ActualMiB: 1000, AvailableMemory: mib(2000)})
	if given, short := h.m.deflateBalloon(ctx, inst.API(), meta, -1); given != 0 || short {
		t.Fatalf("deflated a guest with room: %d MiB, short %v", given, short)
	}
	if got := balloonTargets(inst); len(got) != 3 {
		t.Fatalf("deflated a guest with room: %v", got)
	}
	// Once 2000 MiB is available again it inflates by that, less a margin.
	h.m.holdBalloon(ctx, inst.API(), meta, -1)
	if got := balloonTargets(inst); len(got) != 4 || got[3] != 1000+2000-balloonMarginMiB {
		t.Fatalf("balloon targets after the burst ended %v", got)
	}
	// And to the whole target when the guest has room for it.
	inst.SetBalloonStatistics(firecracker.BalloonStatistics{TargetMiB: 1476, ActualMiB: 1476, AvailableMemory: mib(3200)})
	h.m.holdBalloon(ctx, inst.API(), meta, -1)
	if got := balloonTargets(inst); len(got) != 5 || got[4] != 3072 {
		t.Fatalf("balloon targets with room %v", got)
	}
	// A request equal to the guest is no burst: no balloon target.
	if _, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: "whole", Template: "default", VCPUs: 2, MemoryMB: 4096, MemoryRequestMB: 4096}); err != nil {
		t.Fatal(err)
	}
	if got := balloonTargets(h.launcher.Last()); len(got) != 0 {
		t.Fatalf("balloon targets without a burst %v", got)
	}
}

// A bursting VM may grow by its share of the container's headroom past
// the margin, never pushing the bursts together past the carve-out, and is
// never capped below its request.
func TestBurstCap(t *testing.T) {
	const gib = 1 << 30
	const margin = 256 << 20
	floor := uint64(4*gib + vmOverheadBytes)
	for _, tc := range []struct {
		name              string
		current, headroom uint64
		share             int
		want              uint64
	}{
		{"alone, room to grow", 5 * gib, 3 * gib, 1, 5*gib + 3*gib - margin},
		{"two bursts split the room", 5 * gib, 3 * gib, 2, 5*gib + (3*gib-margin)/2},
		{"carve-out full: held where it is", 6 * gib, margin / 2, 1, 6 * gib},
		{"under its request: the floor", 1 * gib, 0, 1, floor},
	} {
		if got := burstCap(tc.current, tc.headroom, tc.share, floor, margin); got != tc.want {
			t.Errorf("%s: burstCap = %d MiB, want %d MiB", tc.name, got>>20, tc.want>>20)
		}
	}
}

// Deflates never give guests the container's last deflateMarginMiB, and
// are unbounded only when the headroom cannot be read.
func TestDeflateBudget(t *testing.T) {
	if got := deflateBudgetMiB(1800<<20, true); got != 1800-deflateMarginMiB {
		t.Fatalf("budget = %d MiB", got)
	}
	if got := deflateBudgetMiB(300<<20, true); got != 0 {
		t.Fatalf("budget under the margin = %d MiB", got)
	}
	if got := deflateBudgetMiB(0, false); got != -1 {
		t.Fatalf("budget without a reading = %d", got)
	}
}

func TestResumeSucceedsOnAGuestWhoseRootFilesystemIsFull(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	h.create(t, testID, 10)
	root := vm.RootDir(h.jailBase, testID)
	finished := func(inst *fakevm.Instance) bool {
		for _, req := range inst.Agent.RequestsOf("exec") {
			if cmd, _ := req["cmd"].([]any); len(cmd) == 3 && cmd[2] == finishConfigureScript {
				return true
			}
		}
		return false
	}
	const full = "configure: hostname file: write /etc/hostname: no space left on device"

	// A full root disk keeps the memory image: the resume restores warm
	// and finishes what the agent's configure skipped.
	if _, err := h.m.Pause(ctx, testID); err != nil {
		t.Fatalf("pause: %v", err)
	}
	h.launcher.ConfigureError = full
	before := len(h.launcher.Instances())
	if _, err := h.m.Resume(ctx, testID); err != nil {
		t.Fatalf("resume on a full root filesystem: %v", err)
	}
	launched := h.launcher.Instances()[before:]
	if len(launched) != 1 || !strings.Contains(strings.Join(callPaths(launched[0]), ","), "PUT /snapshot/load") {
		t.Fatalf("want one warm restore, launched %d", len(launched))
	}
	if !finished(launched[0]) {
		t.Fatal("the skipped configure steps were not run")
	}
	if meta, _ := LoadMetadata(root); meta.ColdBoot || meta.State != protocol.StateRunning {
		t.Fatalf("after the resume: %+v", meta)
	}

	// Another configure failure still fails the resume, and leaves the
	// sandbox to cold boot, as the full disk did before.
	if _, err := h.m.Pause(ctx, testID); err != nil {
		t.Fatalf("pause: %v", err)
	}
	h.launcher.ConfigureError = "configure: mount /dev/vdb on /workspace: invalid argument"
	if _, err := h.m.Resume(ctx, testID); err == nil {
		t.Fatal("a failed configure resumed")
	}
	if meta, _ := LoadMetadata(root); !meta.ColdBoot || meta.State != protocol.StatePaused {
		t.Fatalf("after the failed resume: %+v", meta)
	}

	// A sandbox left to cold boot on a full root disk boots and runs.
	h.launcher.ConfigureError = full
	if _, err := h.m.Resume(ctx, testID); err != nil {
		t.Fatalf("cold boot on a full root filesystem: %v", err)
	}
	if paths := strings.Join(callPaths(h.launcher.Last()), ","); strings.Contains(paths, "/snapshot/load") || !finished(h.launcher.Last()) {
		t.Fatalf("want a cold boot that finished configuring: %v", paths)
	}
	if meta, _ := LoadMetadata(root); meta.ColdBoot || meta.State != protocol.StateRunning {
		t.Fatalf("after the cold boot: %+v", meta)
	}
}

func lastSnapshotType(inst *fakevm.Instance) any {
	var got any
	for _, c := range inst.Calls() {
		if c.Method == http.MethodPut && c.Path == "/snapshot/create" {
			got = c.Body["snapshot_type"]
		}
	}
	return got
}

// A lost snapshot clears the dirty log but does not update the restore
// base. Check restored bytes, not just which snapshot type the manager asks
// for: writes before the loss, writes after it, and untouched pages must all
// survive. The ordinary Diff case also checks the fake's merge semantics.
func TestDiffSnapshotsPreserveGuestMemory(t *testing.T) {
	for _, interruption := range []string{"none", "cancelled_pause", "handover"} {
		t.Run(interruption, func(t *testing.T) {
			h := newHarness(t)
			h.launcher.ModelMemory = true
			h.m.cfg.DiffSnapshots = true
			ctx := context.Background()
			h.create(t, testID, 1)
			for page, value := range []byte{0x17, 0x39, 0x5b} {
				h.launcher.Last().WriteGuestPage(page, value)
			}
			if _, err := h.m.Pause(ctx, testID); err != nil {
				t.Fatal(err)
			}
			if _, err := h.m.Resume(ctx, testID); err != nil {
				t.Fatal(err)
			}
			inst := h.launcher.Last()
			inst.WriteGuestPage(0, 0x7d)
			switch interruption {
			case "cancelled_pause":
				pauseCtx, cancel := context.WithCancel(ctx)
				defer cancel()
				var once sync.Once
				inst.AfterSnapshot = func(requestCtx context.Context) {
					once.Do(func() {
						cancel()
						<-requestCtx.Done()
					})
				}
				if _, err := h.m.Pause(pauseCtx, testID); !errors.Is(err, context.Canceled) {
					t.Fatalf("pause after snapshot creation: %v, want cancellation", err)
				}
			case "handover":
				// Model an older daemon that took a snapshot without
				// recording the loss of tracking before handing the VM over.
				if err := inst.API().PatchVMState(ctx, firecracker.VMPaused); err != nil {
					t.Fatal(err)
				}
				if err := inst.API().CreateSnapshot(ctx, firecracker.SnapshotCreateParams{
					SnapshotType: firecracker.SnapshotFull,
					SnapshotPath: inst.GuestPath("/discarded.snapshot"),
					MemFilePath:  inst.GuestPath("/discarded.mem"),
				}); err != nil {
					t.Fatal(err)
				}
				if err := inst.API().PatchVMState(ctx, firecracker.VMResumed); err != nil {
					t.Fatal(err)
				}
				h.m.Handover(ctx)
				h = h.restart(t)
				h.m.cfg.DiffSnapshots = true
				h.net.Existing = []string{network.NamespaceName(testID)}
				if err := h.m.Recover(ctx); err != nil {
					t.Fatal(err)
				}
			}
			// Include a nonzero-to-zero change: a diff must write dirty
			// zero pages too, not leave their old nonzero contents behind.
			inst.WriteGuestPage(1, 0)
			want := append(bytes.Repeat([]byte{0x7d}, 4096), make([]byte, 4096)...)
			want = append(want, bytes.Repeat([]byte{0x5b}, 4096)...)
			for cycle := range 2 {
				if _, err := h.m.Pause(ctx, testID); err != nil {
					t.Fatal(err)
				}
				if _, err := h.m.Resume(ctx, testID); err != nil {
					t.Fatal(err)
				}
				if got := h.launcher.Last().GuestBytes(); !bytes.Equal(got, want) {
					t.Fatalf("cycle %d: restored guest memory differs from writes before/after interruption or untouched pages", cycle)
				}
			}
		})
	}
}

// A snapshot Firecracker was asked for cleared KVM's dirty log even when
// sandboxd never installs it, so the VM's next pause must be Full: a Diff
// merged onto the old base would miss what the guest wrote before the
// failed one. The flag is cleared on disk too, for the next daemon.
func TestDiffSnapshotsAfterAFailedSnapshotTakeAFullOne(t *testing.T) {
	h := newHarness(t)
	h.m.cfg.DiffSnapshots = true
	ctx := context.Background()
	h.create(t, testID, 1)
	inst := h.launcher.Last()
	inst.FailSnapshotCreate = true
	if _, err := h.m.Pause(ctx, testID); err == nil {
		t.Fatal("expected snapshot failure")
	}
	if got := lastSnapshotType(inst); got != "Diff" {
		t.Fatalf("the failed snapshot was %v, want Diff (a tracked VM)", got)
	}
	if meta, _ := LoadMetadata(vm.RootDir(h.jailBase, testID)); meta.MemoryTracked {
		t.Fatal("a VM whose snapshot was not installed is still tracked on disk")
	}
	inst.FailSnapshotCreate = false
	if _, err := h.m.Pause(ctx, testID); err != nil {
		t.Fatalf("pause: %v", err)
	}
	if got := lastSnapshotType(inst); got != "Full" {
		t.Fatalf("pause after a failed snapshot took %v, want Full", got)
	}
	// The restore from that full image is tracked again.
	if _, err := h.m.Resume(ctx, testID); err != nil {
		t.Fatal(err)
	}
	next := h.launcher.Last()
	if _, err := h.m.Pause(ctx, testID); err != nil {
		t.Fatal(err)
	}
	if got := lastSnapshotType(next); got != "Diff" {
		t.Fatalf("pause after a full restore took %v, want Diff", got)
	}
}

// A daemon cannot know whether the one before it asked for a snapshot of a
// VM it hands over, so the adopted VM's first pause is Full.
func TestDiffSnapshotsAfterAnAdoptTakeAFullOne(t *testing.T) {
	h := newHarness(t)
	h.m.cfg.DiffSnapshots = true
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	h.create(t, testID, 1)
	inst := h.launcher.Last()
	if meta, _ := LoadMetadata(vm.RootDir(h.jailBase, testID)); !meta.MemoryTracked {
		t.Fatal("a VM created from the template should be tracked")
	}
	h.m.Handover(ctx)
	next := h.restart(t)
	next.m.cfg.DiffSnapshots = true
	next.net.Existing = []string{network.NamespaceName(testID)}
	if err := next.m.Recover(ctx); err != nil {
		t.Fatal(err)
	}
	if inst.Attaches.Load() != 1 {
		t.Fatalf("attached %d times", inst.Attaches.Load())
	}
	if _, err := next.m.Pause(ctx, testID); err != nil {
		t.Fatalf("pause: %v", err)
	}
	if got := lastSnapshotType(inst); got != "Full" {
		t.Fatalf("an adopted VM's first pause took %v, want Full", got)
	}
}

// Each re-inflation of a restored VM's balloon costs Firecracker VMAs it
// never gets back, so a process re-inflates at most reinflateBudgetMiB
// after its first inflation; a resume starts a fresh process and budget.
// An adopted VM's history is unknown, so it is not re-inflated at all.
func TestBalloonReinflationIsBoundedPerProcess(t *testing.T) {
	h := newHarness(t)
	h.m.builder.Balloon = true
	ctx := context.Background()
	if _, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: testID, Template: "default", VCPUs: 2, MemoryMB: 8192, MemoryRequestMB: 1024}); err != nil {
		t.Fatal(err)
	}
	sb, err := h.m.get(testID)
	if err != nil {
		t.Fatal(err)
	}
	inst := h.launcher.Last()
	mib := func(n int64) *int64 { n <<= 20; return &n }
	// After bursts, the guest frees memory again and again.
	burst := func() {
		inst.SetBalloonStatistics(firecracker.BalloonStatistics{TargetMiB: 7168, ActualMiB: 4000, AvailableMemory: mib(6000)})
	}
	burst()
	h.m.holdRunning(ctx, sb)
	if got := balloonTargets(inst); len(got) != 2 || got[1] != 4000+reinflateBudgetMiB {
		t.Fatalf("first re-inflation %v, want one bounded by the budget", got)
	}
	burst()
	h.m.holdRunning(ctx, sb)
	if got := balloonTargets(inst); len(got) != 2 {
		t.Fatalf("re-inflated past the process's budget: %v", got)
	}
	// A sandbox being paused is left alone even with budget.
	if _, err := h.m.Pause(ctx, testID); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.Resume(ctx, testID); err != nil {
		t.Fatal(err)
	}
	inst = h.launcher.Last()
	sb.mu.Lock()
	sb.pausing = true
	sb.mu.Unlock()
	burst()
	h.m.holdRunning(ctx, sb)
	if got := balloonTargets(inst); len(got) != 1 {
		t.Fatalf("re-inflated a sandbox being paused: %v", got)
	}
	sb.mu.Lock()
	sb.pausing = false
	sb.mu.Unlock()
	// The resumed process has a fresh budget.
	h.m.holdRunning(ctx, sb)
	if got := balloonTargets(inst); len(got) != 2 || got[1] != 4000+reinflateBudgetMiB {
		t.Fatalf("re-inflation after a resume %v", got)
	}
	// An adopted process is not re-inflated.
	h.m.Handover(ctx)
	next := h.restart(t)
	next.m.builder.Balloon = true
	next.net.Existing = []string{network.NamespaceName(testID)}
	if err := next.m.Recover(ctx); err != nil {
		t.Fatal(err)
	}
	adopted, err := next.m.get(testID)
	if err != nil {
		t.Fatal(err)
	}
	burst()
	before := len(balloonTargets(inst))
	next.m.holdRunning(ctx, adopted)
	if got := balloonTargets(inst); len(got) != before {
		t.Fatalf("re-inflated an adopted process: %v", got)
	}
}

// With UffdResumes, a resume serves the guest's memory from its jail's
// memory file through userfaultfd: the guest gets exactly that image as
// anonymous memory, the file stays the base of a Diff, and with no file
// mapping for discards to split, the balloon re-inflates without the
// per-process budget. Template creates still map the template memfile.
func TestUffdResumesServeTheJailsMemoryImage(t *testing.T) {
	if !fakevm.UserfaultfdSupported() {
		t.Skip("this kernel has no unprivileged userfaultfd")
	}
	h := newHarness(t)
	h.m.builder.Balloon = true
	h.m.cfg.UffdResumes = true
	h.launcher.SizedMemory = true
	ctx := context.Background()
	if _, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: testID, Template: "default", VCPUs: 2, MemoryMB: 4096, MemoryRequestMB: 512}); err != nil {
		t.Fatal(err)
	}
	if got := loadBackend(h.launcher.Last()); got != "File" {
		t.Fatalf("a template create loaded %v memory, want File", got)
	}
	if _, err := h.m.Pause(ctx, testID); err != nil {
		t.Fatal(err)
	}
	h.m.cfg.DiffSnapshots = true
	// What the guest had in memory, which the resume must hand back.
	memPath := filepath.Join(vm.RootDir(h.jailBase, testID), "mem")
	mem, err := os.OpenFile(memPath, os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	marks := map[int64][]byte{}
	for _, at := range []int64{5 << 20, 33<<20 + 123, 4096<<20 - 8192} {
		marks[at] = bytes.Repeat([]byte(fmt.Sprintf("page@%d ", at)), 300)
		if _, err := mem.WriteAt(marks[at], at); err != nil {
			t.Fatal(err)
		}
	}
	mem.Close()
	if _, err := h.m.Resume(ctx, testID); err != nil {
		t.Fatal(err)
	}
	inst := h.launcher.Last()
	var tracked any
	for _, c := range inst.Calls() {
		if c.Path == "/snapshot/load" {
			tracked = c.Body["track_dirty_pages"]
		}
	}
	if got := loadBackend(inst); got != "Uffd" || tracked != true {
		t.Fatalf("resumed with %v memory and track_dirty_pages %v, want Uffd and true", got, tracked)
	}
	// Loaded, the memory is released and no longer blocks a handover.
	deadline := time.Now().Add(10 * time.Second)
	for _, served := h.m.HandoverBlocked(); served != 0; _, served = h.m.HandoverBlocked() {
		if time.Now().After(deadline) {
			t.Fatal("the resumed guest's memory was never released")
		}
		time.Sleep(10 * time.Millisecond)
	}
	for at, want := range marks {
		if got := inst.Memory()[at : at+int64(len(want))]; !bytes.Equal(got, want) {
			t.Fatalf("the guest's memory at %d differs from its image", at)
		}
	}
	// The image it was served from is the base its next pause merges a
	// Diff onto.
	saved, err := LoadMetadata(vm.RootDir(h.jailBase, testID))
	if err != nil || !saved.MemoryAnonymous || !saved.MemoryTracked {
		t.Fatalf("memory_anonymous %v and memory_tracked %v recorded (%v), want both", saved.MemoryAnonymous, saved.MemoryTracked, err)
	}
	sb, err := h.m.get(testID)
	if err != nil {
		t.Fatal(err)
	}
	mib := func(n int64) *int64 { n <<= 20; return &n }
	inst.SetBalloonStatistics(firecracker.BalloonStatistics{TargetMiB: 3584, ActualMiB: 100, AvailableMemory: mib(3300)})
	h.m.holdRunning(ctx, sb)
	if got := balloonTargets(inst); len(got) == 0 || got[len(got)-1] != 100+3300-balloonMarginMiB {
		t.Fatalf("re-inflation %v of anonymous memory, want one not bounded by the budget", got)
	}
}

func loadBackend(inst *fakevm.Instance) any {
	for _, c := range inst.Calls() {
		if c.Path == "/snapshot/load" {
			return c.Body["mem_backend"].(map[string]any)["backend_type"]
		}
	}
	return nil
}

func TestEgressPolicyHoldsAcrossAResume(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	args := protocol.CreateArgs{SandboxID: testID, Template: "default", VCPUs: 2, MemoryMB: 4096, Egress: &protocol.Egress{Domains: []string{"api.example.com"}}}
	bad := args
	bad.Egress = &protocol.Egress{CIDRs: []string{"not-an-address"}}
	if _, err := h.m.Create(ctx, bad); err == nil {
		t.Fatal("created a sandbox with an invalid egress policy")
	}
	if _, err := h.m.Create(ctx, args); err != nil {
		t.Fatal(err)
	}
	h.net.Resolved = map[netip.Addr]string{netip.MustParseAddr("203.0.113.7"): "api.example.com"}
	if _, err := h.m.Pause(ctx, testID); err != nil {
		t.Fatal(err)
	}
	if _, err := h.m.Resume(ctx, testID); err != nil {
		t.Fatal(err)
	}
	created := "egress " + network.NamespaceName(testID) + " 0 cidrs=[] domains=[api.example.com]"
	resumed := created + " resolved=map[203.0.113.7:api.example.com]"
	calls := h.net.Snapshot()
	if !slices.Contains(calls, created) || !slices.Contains(calls, resumed) {
		t.Fatalf("the policy must apply at create, and at resume with what the guest resolved:\n%s", strings.Join(calls, "\n"))
	}
}

func TestSetEgressChangesARunningGuestAndAPausedOnesNextResume(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	ns := network.NamespaceName(testID)
	if _, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: testID, Template: "default", VCPUs: 2, MemoryMB: 4096}); err != nil {
		t.Fatal(err)
	}
	if err := h.m.SetEgress(ctx, protocol.SetEgressArgs{SandboxID: testID, Egress: &protocol.Egress{Mode: "loud"}}); err == nil {
		t.Fatal("took an invalid policy")
	}
	observe := &protocol.Egress{Domains: []string{"api.example.com"}, Mode: protocol.EgressObserve}
	if err := h.m.SetEgress(ctx, protocol.SetEgressArgs{SandboxID: testID, Egress: observe}); err != nil {
		t.Fatal(err)
	}
	calls := strings.Join(h.net.Snapshot(), "\n")
	if !strings.Contains(calls, "change egress "+ns+" 0 cidrs=[] domains=[api.example.com] mode=observe") {
		t.Fatalf("the running guest was not changed:\n%s", calls)
	}
	if _, err := h.m.Pause(ctx, testID); err != nil {
		t.Fatal(err)
	}
	before := len(h.net.Snapshot())
	if err := h.m.SetEgress(ctx, protocol.SetEgressArgs{SandboxID: testID, Egress: &protocol.Egress{}}); err != nil {
		t.Fatal(err)
	}
	if after := h.net.Snapshot()[before:]; len(after) != 0 {
		t.Fatalf("a paused sandbox has no network to change: %v", after)
	}
	if _, err := h.m.Resume(ctx, testID); err != nil {
		t.Fatal(err)
	}
	if last := h.net.Snapshot(); !slices.Contains(last[before:], "egress "+ns+" 0 cidrs=[] domains=[]") {
		t.Fatalf("the resume did not apply the new policy:\n%s", strings.Join(last[before:], "\n"))
	}
	sb, err := h.m.get(testID)
	if err != nil {
		t.Fatal(err)
	}
	meta, err := LoadMetadata(sb.root)
	if err != nil {
		t.Fatal(err)
	}
	if meta.Egress == nil || len(meta.Egress.Domains) != 0 || meta.Egress.Mode != "" {
		t.Fatalf("saved policy %+v", meta.Egress)
	}
}

func TestEgressLogNamesSandboxesByID(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	if _, err := h.m.Create(ctx, protocol.CreateArgs{SandboxID: testID, Template: "default", VCPUs: 2, MemoryMB: 4096}); err != nil {
		t.Fatal(err)
	}
	traffic := &egress.Log{}
	if h.m.EgressLog(traffic) != nil {
		t.Fatal("an empty log sends a frame")
	}
	traffic.Record(network.NamespaceName(testID), protocol.EgressRecord{Kind: protocol.EgressDNS, Host: "example.com", Verdict: protocol.EgressDenied}, netip.Addr{})
	traffic.Record("sbx-gone", protocol.EgressRecord{Kind: protocol.EgressDNS, Host: "example.com", Verdict: protocol.EgressDenied}, netip.Addr{})
	frame := h.m.EgressLog(traffic)
	if frame == nil || frame.Type != protocol.FrameEgressLog || len(frame.Sandboxes) != 1 || frame.Sandboxes[0].SandboxID != testID || frame.Sandboxes[0].Records[0].Host != "example.com" {
		t.Fatalf("frame %+v", frame)
	}

	// A sandbox's drops name it and add up to the node's.
	for i := range egress.MaxSandboxLogRecords + 3 {
		traffic.Record(network.NamespaceName(testID), protocol.EgressRecord{Kind: protocol.EgressDNS, Host: fmt.Sprintf("h%d.test", i), Verdict: protocol.EgressDenied}, netip.Addr{})
	}
	if frame = h.m.EgressLog(traffic); frame == nil || frame.Dropped != 3 || len(frame.Sandboxes) != 1 || frame.Sandboxes[0].Dropped != 3 {
		t.Fatalf("frame %+v", frame)
	}
}
