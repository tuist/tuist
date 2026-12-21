package template

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/fakevm"
	"github.com/tuist/tuist/infra/sandboxd/internal/firecracker"
	"github.com/tuist/tuist/infra/sandboxd/internal/network"
	"github.com/tuist/tuist/infra/sandboxd/internal/vm"
	"github.com/tuist/tuist/infra/sandboxd/internal/vsock"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

func TestShapeParsing(t *testing.T) {
	shape, err := ParseShape("2x4096")
	if err != nil || shape.VCPUs != 2 || shape.MemoryMB != 4096 || shape.String() != "2x4096" {
		t.Fatalf("got %+v %v", shape, err)
	}
	for _, bad := range []string{"", "2", "x4096", "0x4096", "2x64", "2 x 4096", "33x4096"} {
		if _, err := ParseShape(bad); err == nil {
			t.Fatalf("%q should be rejected", bad)
		}
	}
	shapes, err := ParseShapes(" 2x4096, 4x8192 ,")
	if err != nil || len(shapes) != 2 || shapes[1].String() != "4x8192" {
		t.Fatalf("got %v %v", shapes, err)
	}
	if shapes, err := ParseShapes(""); err != nil || len(shapes) != 0 {
		t.Fatalf("empty list: %v %v", shapes, err)
	}
}

func seedTemplate(t *testing.T, dir, name, tag string) Template {
	t.Helper()
	tdir := filepath.Join(dir, name, tag)
	if err := os.MkdirAll(tdir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(tdir, KernelFile), []byte("kernel"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(tdir, RootfsFile), []byte("pristine rootfs"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(tdir, MetadataFile), []byte(`{"name":"default","tag":"t1","kernel":"vmlinux-6.1"}`), 0o644); err != nil {
		t.Fatal(err)
	}
	return Template{Name: name, Tag: tag, Dir: tdir}
}

func TestStoreDiscovery(t *testing.T) {
	dir := t.TempDir()
	store := &Store{Dir: dir}
	if list, err := store.List(); err != nil || len(list) != 0 {
		t.Fatalf("empty store: %v %v", list, err)
	}
	seedTemplate(t, dir, "default", "t1")
	if err := os.MkdirAll(filepath.Join(dir, "default", "broken"), 0o755); err != nil {
		t.Fatal(err)
	}
	list, err := store.List()
	if err != nil || len(list) != 1 || list[0].Tag != "t1" {
		t.Fatalf("list: %v %v", list, err)
	}
	if _, err := store.Get("default", "broken"); err == nil {
		t.Fatal("broken template should not resolve")
	}
	got, err := store.Resolve("default", "")
	if err != nil || got.Tag != "t1" {
		t.Fatalf("resolve single tag: %+v %v", got, err)
	}
	seedTemplate(t, dir, "default", "t2")
	if _, err := store.Resolve("default", ""); err == nil || !strings.Contains(err.Error(), "several tags") {
		t.Fatalf("expected ambiguity error, got %v", err)
	}
	if got, err := store.Resolve("default", "t2"); err != nil || got.Tag != "t2" {
		t.Fatalf("resolve explicit: %+v %v", got, err)
	}
	if _, err := store.Resolve("missing", ""); err == nil {
		t.Fatal("missing template should error")
	}
}

func TestBuildID(t *testing.T) {
	id := BuildID(Template{Name: "default", Tag: "sha-abc.1"}, Shape{VCPUs: 2, MemoryMB: 4096})
	if !strings.HasPrefix(id, "tmpl-") || len(id) != 37 {
		t.Fatalf("got %q", id)
	}
	if err := vm.ValidateID(BuildID(Template{Name: strings.Repeat("n", 40), Tag: strings.Repeat("t", 40)}, Shape{VCPUs: 2, MemoryMB: 4096})); err != nil {
		t.Fatal(err)
	}
	tmpl := Template{Name: "bazel", Tag: "sha-" + strings.Repeat("a", 40)}
	shape := Shape{VCPUs: 2, MemoryMB: 4096}
	id = BuildID(tmpl, shape)
	if socket := filepath.Join(vm.RootDir("/data/sandboxes/jail", id), firecracker.APISocketPath); len(socket) >= 108 {
		t.Fatalf("full image pin exceeds Unix socket limit: %s", socket)
	}
	if id != BuildID(tmpl, shape) {
		t.Fatal("template ID is not stable")
	}
	for _, other := range []string{
		BuildID(Template{Name: "bazel", Tag: tmpl.Tag + "b"}, shape),
		BuildID(Template{Name: "other", Tag: tmpl.Tag}, shape),
		BuildID(tmpl, Shape{VCPUs: 4, MemoryMB: 4096}),
	} {
		if id == other {
			t.Fatal("distinct template identities collided")
		}
	}
}

type eventSink struct {
	mu     sync.Mutex
	events []protocol.Event
}

func (s *eventSink) add(e protocol.Event) {
	s.mu.Lock()
	s.events = append(s.events, e)
	s.mu.Unlock()
}

func (s *eventSink) all() []protocol.Event {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]protocol.Event(nil), s.events...)
}

func newBuilder(t *testing.T, dataDir string, launcher *fakevm.Launcher, net *fakevm.Network, sink *eventSink) *Builder {
	t.Helper()
	return &Builder{
		Store:              &Store{Dir: filepath.Join(dataDir, "templates")},
		Launcher:           launcher,
		Network:            net,
		Slots:              network.NewSlots(16),
		Agent:              func(path string) vsock.Agent { return vsock.NewUDSClient(path, firecracker.AgentPort) },
		CloneFile:          fakevm.CopyFile,
		JailBase:           filepath.Join(dataDir, "jail"),
		FirecrackerBin:     "/usr/local/bin/firecracker",
		JailerBin:          "/usr/local/bin/jailer",
		JailerEnabled:      true,
		UIDBase:            10000,
		DNS:                []string{"10.128.0.10"},
		FirecrackerVersion: "v1.16.1",
		WorkspaceGB:        10,
		BootTimeout:        5 * time.Second,
		Events:             sink.add,
	}
}

func TestBuilderEnsureBuildsShapeSnapshot(t *testing.T) {
	dataDir := t.TempDir()
	tmpl := seedTemplate(t, filepath.Join(dataDir, "templates"), "default", "t1")
	launcher := &fakevm.Launcher{}
	net := &fakevm.Network{}
	sink := &eventSink{}
	var observed []string
	b := newBuilder(t, dataDir, launcher, net, sink)
	b.Observe = func(shape Shape, elapsed time.Duration, err error) {
		observed = append(observed, shape.String())
	}
	shape := Shape{VCPUs: 2, MemoryMB: 4096}

	artifacts, err := b.Ensure(context.Background(), tmpl, shape)
	if err != nil {
		t.Fatal(err)
	}
	shapeDir := tmpl.ShapeDir(shape)
	if artifacts.Dir != shapeDir {
		t.Fatalf("artifacts dir %s", artifacts.Dir)
	}
	for _, name := range []string{BootRootfs, MemFile, SnapshotFile, MetadataFile, ReadyFile} {
		if !vm.Exists(filepath.Join(shapeDir, name)) {
			t.Fatalf("missing %s in %s", name, shapeDir)
		}
	}
	if data, _ := os.ReadFile(artifacts.Rootfs); string(data) != "pristine rootfs" {
		t.Fatalf("boot rootfs content %q", data)
	}
	if !vm.Exists(tmpl.Rootfs()) {
		t.Fatal("pristine rootfs must be kept")
	}
	var meta Metadata
	data, _ := os.ReadFile(filepath.Join(shapeDir, MetadataFile))
	if err := json.Unmarshal(data, &meta); err != nil {
		t.Fatal(err)
	}
	if meta.Name != "default" || meta.Tag != "t1" || meta.VCPUs != 2 || meta.MemoryMB != 4096 || meta.WorkspaceGB != 10 || meta.FirecrackerVersion != "v1.16.1" || meta.Kernel != "vmlinux-6.1" || meta.BuiltAt.IsZero() {
		t.Fatalf("metadata %+v", meta)
	}
	if artifacts.Meta.WorkspaceGB != 10 {
		t.Fatalf("artifacts meta %+v", artifacts.Meta)
	}

	inst := launcher.Last()
	if inst == nil {
		t.Fatal("no vm launched")
	}
	calls := inst.Calls()
	var sequence []string
	byPath := map[string]map[string]any{}
	for _, c := range calls {
		if c.Method == "GET" {
			continue
		}
		sequence = append(sequence, c.Method+" "+c.Path)
		byPath[c.Method+" "+c.Path] = c.Body
	}
	want := []string{"PUT /machine-config", "PUT /boot-source", "PUT /drives/rootfs", "PUT /drives/workspace", "PUT /network-interfaces/eth0", "PUT /vsock", "PUT /actions", "PATCH /vm", "PUT /snapshot/create"}
	if strings.Join(sequence, ",") != strings.Join(want, ",") {
		t.Fatalf("api sequence\n got %v\nwant %v", sequence, want)
	}
	if byPath["PUT /machine-config"]["vcpu_count"] != float64(2) || byPath["PUT /machine-config"]["mem_size_mib"] != float64(4096) {
		t.Fatalf("machine config %v", byPath["PUT /machine-config"])
	}
	bootArgs, _ := byPath["PUT /boot-source"]["boot_args"].(string)
	if !strings.Contains(bootArgs, "sbx.dns=10.128.0.10") || !strings.Contains(bootArgs, "sbx.hostname=sandbox") || byPath["PUT /boot-source"]["kernel_image_path"] != "/vmlinux" {
		t.Fatalf("boot source %v", byPath["PUT /boot-source"])
	}
	if byPath["PUT /drives/workspace"]["path_on_host"] != "/workspace.ext4" || byPath["PUT /drives/rootfs"]["is_root_device"] != true {
		t.Fatalf("drives %v %v", byPath["PUT /drives/rootfs"], byPath["PUT /drives/workspace"])
	}
	if byPath["PUT /vsock"]["uds_path"] != "/v.sock" || byPath["PUT /vsock"]["guest_cid"] != float64(3) {
		t.Fatalf("vsock %v", byPath["PUT /vsock"])
	}
	if byPath["PATCH /vm"]["state"] != "Paused" {
		t.Fatalf("vm state %v", byPath["PATCH /vm"])
	}
	if byPath["PUT /snapshot/create"]["snapshot_path"] != "/snapshot" || byPath["PUT /snapshot/create"]["mem_file_path"] != "/mem" || byPath["PUT /snapshot/create"]["snapshot_type"] != "Full" {
		t.Fatalf("snapshot create %v", byPath["PUT /snapshot/create"])
	}
	if !inst.Killed() {
		t.Fatal("template vm must be killed, never resumed")
	}
	if pings := inst.Agent.RequestsOf("ping"); len(pings) == 0 {
		t.Fatal("expected ping before snapshot")
	}
	if len(inst.Agent.RequestsOf("configure")) != 0 {
		t.Fatal("template build must not configure the guest")
	}

	if vm.Exists(vm.JailDir(b.JailBase, BuildID(tmpl, shape))) {
		t.Fatal("build jail dir should be removed")
	}
	if vm.Exists(shapeDir + buildSuffix) {
		t.Fatal("staging dir should be renamed away")
	}
	netCalls := net.Snapshot()
	ns := network.BuildNamespaceName(BuildID(tmpl, shape))
	if len(netCalls) != 2 || netCalls[0] != "setup "+ns+" 0" || netCalls[1] != "teardown "+ns+" 0" {
		t.Fatalf("network calls %v", netCalls)
	}
	if b.Slots.InUse() != 0 {
		t.Fatal("build slot should be released")
	}
	events := sink.all()
	if len(events) != 1 || events[0].Event != protocol.EventTemplateReady || events[0].Name != "default" || events[0].Tag != "t1" || events[0].Shape != "2x4096" {
		t.Fatalf("events %+v", events)
	}
	if len(observed) != 1 {
		t.Fatalf("observed %v", observed)
	}
	if got := tmpl.ReadyShapes(); len(got) != 1 || got[0] != shape {
		t.Fatalf("ready shapes %v", got)
	}

	// A second Ensure is served from disk without another build.
	if _, err := b.Ensure(context.Background(), tmpl, shape); err != nil {
		t.Fatal(err)
	}
	if len(launcher.Instances()) != 1 {
		t.Fatal("ready shape must not rebuild")
	}
}

func TestBuilderSerializesConcurrentEnsures(t *testing.T) {
	dataDir := t.TempDir()
	tmpl := seedTemplate(t, filepath.Join(dataDir, "templates"), "default", "t1")
	launcher := &fakevm.Launcher{AgentBootDelay: 100 * time.Millisecond}
	b := newBuilder(t, dataDir, launcher, &fakevm.Network{}, &eventSink{})
	shape := Shape{VCPUs: 4, MemoryMB: 8192}
	var wg sync.WaitGroup
	errs := make(chan error, 5)
	for i := 0; i < 5; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, err := b.Ensure(context.Background(), tmpl, shape)
			errs <- err
		}()
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		if err != nil {
			t.Fatal(err)
		}
	}
	if len(launcher.Instances()) != 1 {
		t.Fatalf("expected one build, got %d", len(launcher.Instances()))
	}
}

func TestBuilderFailureLeavesNoShape(t *testing.T) {
	dataDir := t.TempDir()
	tmpl := seedTemplate(t, filepath.Join(dataDir, "templates"), "default", "t1")
	launcher := &fakevm.Launcher{FailLaunch: errors.New("kvm unavailable")}
	net := &fakevm.Network{}
	b := newBuilder(t, dataDir, launcher, net, &eventSink{})
	shape := Shape{VCPUs: 2, MemoryMB: 4096}
	_, err := b.Ensure(context.Background(), tmpl, shape)
	if err == nil || !strings.Contains(err.Error(), "kvm unavailable") {
		t.Fatalf("expected launch failure, got %v", err)
	}
	if tmpl.ShapeReady(shape) {
		t.Fatal("failed build must not mark the shape ready")
	}
	if vm.Exists(vm.JailDir(b.JailBase, BuildID(tmpl, shape))) {
		t.Fatal("failed build must remove its jail dir")
	}
	calls := net.Snapshot()
	if len(calls) != 2 || !strings.HasPrefix(calls[1], "teardown ") {
		t.Fatalf("network calls %v", calls)
	}
	// The failure is not sticky: the next Ensure builds.
	if _, err := b.Ensure(context.Background(), tmpl, shape); err != nil {
		t.Fatal(err)
	}
}

func TestBuilderEnsureCallerCancellationDoesNotAbortBuild(t *testing.T) {
	dataDir := t.TempDir()
	tmpl := seedTemplate(t, filepath.Join(dataDir, "templates"), "default", "t1")
	launcher := &fakevm.Launcher{AgentBootDelay: 200 * time.Millisecond}
	b := newBuilder(t, dataDir, launcher, &fakevm.Network{}, &eventSink{})
	shape := Shape{VCPUs: 2, MemoryMB: 4096}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer cancel()
	if _, err := b.Ensure(ctx, tmpl, shape); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("expected deadline, got %v", err)
	}
	if _, err := b.Ensure(context.Background(), tmpl, shape); err != nil {
		t.Fatal(err)
	}
	if len(launcher.Instances()) != 1 {
		t.Fatalf("expected the first build to complete, got %d builds", len(launcher.Instances()))
	}
}

func TestRemoveStaleTagsKeepsCurrentAndInUseTags(t *testing.T) {
	dir := t.TempDir()
	store := &Store{Dir: dir}
	for _, tag := range []string{"old", "paused", "current"} {
		seedTemplate(t, dir, "default", tag)
	}
	other := seedTemplate(t, dir, "bazel", "old")
	// An interrupted seed leaves a tag directory without a rootfs.
	if err := os.MkdirAll(filepath.Join(dir, "default", "partial"), 0o755); err != nil {
		t.Fatal(err)
	}

	removed, err := store.RemoveStaleTags("default", "current", func(tag string) bool { return tag == "paused" })
	if err != nil {
		t.Fatal(err)
	}
	if strings.Join(removed, ",") != "old,partial" {
		t.Fatalf("removed %v, want [old partial]", removed)
	}
	list, err := store.List()
	if err != nil {
		t.Fatal(err)
	}
	var left []string
	for _, tmpl := range list {
		left = append(left, tmpl.Name+"/"+tmpl.Tag)
	}
	if strings.Join(left, ",") != "bazel/old,default/current,default/paused" {
		t.Fatalf("left %v", left)
	}
	if !vm.Exists(other.Rootfs()) {
		t.Fatal("another template's tags must be left alone")
	}
}

func TestResolveWithoutTagFollowsTheInstallersPointer(t *testing.T) {
	dir := t.TempDir()
	store := &Store{Dir: dir}
	seedTemplate(t, dir, "ci", "sha-old")
	if tmpl, err := store.Resolve("ci", ""); err != nil || tmpl.Tag != "sha-old" {
		t.Fatalf("only tag: got %q, %v", tmpl.Tag, err)
	}
	// An upgrade installs a second tag; without a pointer the name is ambiguous.
	seedTemplate(t, dir, "ci", "sha-new")
	if _, err := store.Resolve("ci", ""); err == nil {
		t.Fatal("expected two tags without a pointer to be ambiguous")
	}
	if err := os.WriteFile(filepath.Join(dir, "ci", CurrentFile), []byte("sha-new\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if tmpl, err := store.Resolve("ci", ""); err != nil || tmpl.Tag != "sha-new" {
		t.Fatalf("got %q, %v, want sha-new", tmpl.Tag, err)
	}
	// An explicit tag still wins over the pointer.
	if tmpl, err := store.Resolve("ci", "sha-old"); err != nil || tmpl.Tag != "sha-old" {
		t.Fatalf("got %q, %v, want sha-old", tmpl.Tag, err)
	}
}

func TestCurrentTagReadsTheInstallersPointer(t *testing.T) {
	dir := t.TempDir()
	store := &Store{Dir: dir}
	seedTemplate(t, dir, "default", "sha-old")
	if tag, err := store.CurrentTag("default"); err != nil || tag != "" {
		t.Fatalf("no pointer yet: got %q, %v", tag, err)
	}
	current := filepath.Join(dir, "default", CurrentFile)
	if err := os.WriteFile(current, []byte("sha-new\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if tag, err := store.CurrentTag("default"); err != nil || tag != "sha-new" {
		t.Fatalf("got %q, %v, want sha-new", tag, err)
	}
	// The pointer is not a tag: listing and pruning skip it.
	if removed, err := store.RemoveStaleTags("default", "sha-new", func(string) bool { return false }); err != nil || strings.Join(removed, ",") != "sha-old" {
		t.Fatalf("removed %v, %v", removed, err)
	}
	if !vm.Exists(current) {
		t.Fatal("pruning must keep the current file")
	}
	// A pointer naming a path outside the template is refused.
	if err := os.WriteFile(current, []byte("../bazel\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := store.CurrentTag("default"); err == nil {
		t.Fatal("expected a traversing tag to be refused")
	}
}

func TestCleanPartialBuilds(t *testing.T) {
	dataDir := t.TempDir()
	tmpl := seedTemplate(t, filepath.Join(dataDir, "templates"), "default", "t1")
	ready := tmpl.ShapeDir(Shape{VCPUs: 2, MemoryMB: 4096})
	partial := tmpl.ShapeDir(Shape{VCPUs: 4, MemoryMB: 8192})
	staging := partial + buildSuffix
	// Built by an older Firecracker, whose snapshot format the current one
	// cannot load.
	stale := tmpl.ShapeDir(Shape{VCPUs: 8, MemoryMB: 16384})
	// Built with a workspace of another size than creates now ask for.
	resized := tmpl.ShapeDir(Shape{VCPUs: 2, MemoryMB: 8192})
	// Built without the cache placeholder the daemon now puts in snapshots.
	uncached := tmpl.ShapeDir(Shape{VCPUs: 4, MemoryMB: 4096})
	// Built without the free-page-reporting balloon the daemon now boots.
	unballooned := tmpl.ShapeDir(Shape{VCPUs: 8, MemoryMB: 8192})
	// Booted with a tools drive the template no longer carries: the daemon
	// runs with TOOLS_DRIVE, but only a template with an initramfs and a
	// drive boots through them.
	tooled := tmpl.ShapeDir(Shape{VCPUs: 1, MemoryMB: 4096})
	// Booted with the embedded executor argument the daemon no longer adds.
	embedded := tmpl.ShapeDir(Shape{VCPUs: 1, MemoryMB: 2048})
	for _, d := range []string{ready, partial, staging, stale, resized, uncached, unballooned, tooled, embedded} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	for dir, meta := range map[string]string{
		ready:       `{"firecracker_version":"v1.16.2","workspace_gb":30,"cache_drive":true,"balloon":true}`,
		stale:       `{"firecracker_version":"v1.16.1","workspace_gb":30,"cache_drive":true,"balloon":true}`,
		resized:     `{"firecracker_version":"v1.16.2","workspace_gb":10,"cache_drive":true,"balloon":true}`,
		uncached:    `{"firecracker_version":"v1.16.2","workspace_gb":30,"balloon":true}`,
		unballooned: `{"firecracker_version":"v1.16.2","workspace_gb":30,"cache_drive":true}`,
		tooled:      `{"firecracker_version":"v1.16.2","workspace_gb":30,"cache_drive":true,"balloon":true,"tools_drive":true}`,
		embedded:    `{"firecracker_version":"v1.16.2","workspace_gb":30,"cache_drive":true,"balloon":true,"embedded_executor":true}`,
	} {
		if err := os.WriteFile(filepath.Join(dir, ReadyFile), nil, 0o644); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, MetadataFile), []byte(meta), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	store := &Store{Dir: filepath.Join(dataDir, "templates")}
	if err := store.CleanPartialBuilds("v1.16.2", 30, true, true, true, false, false); err != nil {
		t.Fatal(err)
	}
	if !vm.Exists(ready) || vm.Exists(partial) || vm.Exists(staging) || vm.Exists(stale) || vm.Exists(resized) || vm.Exists(uncached) || vm.Exists(unballooned) || vm.Exists(tooled) || vm.Exists(embedded) {
		t.Fatal("clean removed the wrong directories")
	}
}

func TestBazelTemplatePreparesAndUnmountsPristineWorkspace(t *testing.T) {
	dataDir := t.TempDir()
	tmpl := seedTemplate(t, filepath.Join(dataDir, "templates"), "bazel", "t1")
	launcher := &fakevm.Launcher{}
	b := newBuilder(t, dataDir, launcher, &fakevm.Network{}, &eventSink{})
	artifacts, err := b.Ensure(context.Background(), tmpl, Shape{VCPUs: 2, MemoryMB: 4096})
	if err != nil {
		t.Fatal(err)
	}
	if !artifacts.Meta.WorkspacePrepared || vm.FileSize(artifacts.Workspace) != 10<<30 {
		t.Fatalf("missing pristine workspace: %+v", artifacts)
	}
	requests := launcher.Last().Agent.RequestsOf("configure")
	if len(requests) != 1 || requests[0]["format_workspace"] != true {
		t.Fatalf("template must format once: %v", requests)
	}
	execs := launcher.Last().Agent.RequestsOf("exec")
	if len(execs) != 1 || execs[0]["cwd"] != "/" || !strings.Contains(fmt.Sprint(execs[0]["cmd"]), "exec /bin/umount /workspace") {
		t.Fatalf("template must unmount before snapshot: %v", execs)
	}
}

func TestPreviousTagIsTheOtherTagTheNodeRanLast(t *testing.T) {
	dir := t.TempDir()
	store := &Store{Dir: dir}
	if tag, err := store.PreviousTag("bazel", "current"); err != nil || tag != "" {
		t.Fatalf("no template: %q %v", tag, err)
	}
	// Installed oldest first, but "rolled-back" ran again after "previous",
	// and the init container rewrote its metadata then.
	base := time.Now().Add(-time.Hour)
	for i, tag := range []string{"rolled-back", "previous", "oldest", "current"} {
		seedTemplate(t, dir, "bazel", tag)
		at := base.Add(time.Duration([]int{3, 2, 1, 4}[i]) * time.Minute)
		if err := os.Chtimes(filepath.Join(dir, "bazel", tag, MetadataFile), at, at); err != nil {
			t.Fatal(err)
		}
	}
	// An interrupted seed has no metadata and never counts.
	if err := os.MkdirAll(filepath.Join(dir, "bazel", "partial"), 0o755); err != nil {
		t.Fatal(err)
	}
	if tag, err := store.PreviousTag("bazel", "current"); err != nil || tag != "rolled-back" {
		t.Fatalf("previous tag %q %v, want rolled-back", tag, err)
	}
	if tag, err := store.PreviousTag("bazel", "rolled-back"); err != nil || tag != "current" {
		t.Fatalf("previous tag of rolled-back %q %v, want current", tag, err)
	}
}

// buildCgroups stands in for hostinfo.VMCgroups: a fixed room and the caps
// builds were opened with.
type buildCgroups struct {
	mu      sync.Mutex
	dir     string
	room    uint64
	known   bool
	caps    map[string]uint64
	removed []string
}

func (c *buildCgroups) MemoryRoom() (uint64, bool) { return c.room, c.known }

func (c *buildCgroups) OpenCapped(id string, maxBytes uint64) (*os.File, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.caps == nil {
		c.caps = map[string]uint64{}
	}
	c.caps[id] = maxBytes
	return os.Open(c.dir)
}

func (c *buildCgroups) Remove(id string) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.removed = append(c.removed, id)
	return nil
}

// A build is capped at its guest memory plus overhead when the container
// has room, and lowered to the room less the margin when it has less, so
// the build's own limit, not the container's, is what it hits.
func TestBuilderCapsEachBuildBelowTheContainersRoom(t *testing.T) {
	shape := Shape{VCPUs: 2, MemoryMB: 4096}
	full := uint64(4096)<<20 + BuildOverheadBytes
	for _, tc := range []struct {
		name string
		room uint64
		want uint64
	}{
		{"plenty of room", 64 << 30, full},
		{"less room than the build", 3 << 30, 3<<30 - BuildMarginBytes},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dataDir := t.TempDir()
			tmpl := seedTemplate(t, filepath.Join(dataDir, "templates"), "default", "t1")
			b := newBuilder(t, dataDir, &fakevm.Launcher{}, &fakevm.Network{}, &eventSink{})
			cg := &buildCgroups{dir: dataDir, room: tc.room, known: true}
			b.Cgroups = cg
			if _, err := b.Ensure(context.Background(), tmpl, shape); err != nil {
				t.Fatal(err)
			}
			id := BuildID(tmpl, shape)
			if got := cg.caps[id]; got != tc.want {
				t.Fatalf("memory.max = %d, want %d", got, tc.want)
			}
			if len(cg.removed) != 1 || cg.removed[0] != id {
				t.Fatalf("removed cgroups %v", cg.removed)
			}
		})
	}
}

// A container too full for any build fails the build without booting a VM.
func TestBuilderRefusesABuildTheContainerHasNoRoomFor(t *testing.T) {
	dataDir := t.TempDir()
	tmpl := seedTemplate(t, filepath.Join(dataDir, "templates"), "default", "t1")
	launcher := &fakevm.Launcher{}
	b := newBuilder(t, dataDir, launcher, &fakevm.Network{}, &eventSink{})
	b.Cgroups = &buildCgroups{dir: dataDir, room: MinBuildBytes + BuildMarginBytes - 1, known: true}
	shape := Shape{VCPUs: 2, MemoryMB: 4096}
	if _, err := b.Ensure(context.Background(), tmpl, shape); err == nil {
		t.Fatal("expected the build to be refused")
	}
	if len(launcher.Instances()) != 0 || tmpl.ShapeReady(shape) {
		t.Fatal("a refused build booted a VM or marked the shape ready")
	}
}

// Prebuild leaves a shape for its first create when the container cannot
// hold the guest (at most PrebuildGuestBytes of it), the overhead and the
// margin, and builds it when it can.
func TestPrebuildWaitsForRoom(t *testing.T) {
	small := Shape{VCPUs: 16, MemoryMB: 4096}
	shape := Shape{VCPUs: 16, MemoryMB: 8192}
	large := Shape{VCPUs: 16, MemoryMB: 16384}
	need := uint64(8192)<<20 + BuildOverheadBytes + BuildMarginBytes
	needSmall := uint64(4096)<<20 + BuildOverheadBytes + BuildMarginBytes
	for _, tc := range []struct {
		name  string
		shape Shape
		room  uint64
		known bool
		built bool
	}{
		{"1 GiB floor, as in the production OOMs", shape, 1 << 30, true, false},
		{"one byte short", shape, need - 1, true, false},
		{"exactly enough", shape, need, true, true},
		{"no limit to read", shape, 0, false, true},
		// A 16 GiB guest asks the same room as an 8 GiB one: its build is
		// capped to the room and touches far less than its memory.
		{"16 GiB shape, room for an 8 GiB guest", large, need, true, true},
		{"16 GiB shape, one byte short", large, need - 1, true, false},
		{"16 GiB shape, 1 GiB floor", large, 1 << 30, true, false},
		{"4 GiB shape asks room for its own guest only", small, needSmall, true, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			shape := tc.shape
			dataDir := t.TempDir()
			tmpl := seedTemplate(t, filepath.Join(dataDir, "templates"), "default", "t1")
			launcher := &fakevm.Launcher{}
			b := newBuilder(t, dataDir, launcher, &fakevm.Network{}, &eventSink{})
			b.Cgroups = &buildCgroups{dir: dataDir, room: tc.room, known: tc.known}
			built, err := b.Prebuild(context.Background(), tmpl, shape)
			if err != nil {
				t.Fatal(err)
			}
			if built != tc.built || tmpl.ShapeReady(shape) != tc.built || (len(launcher.Instances()) > 0) != tc.built {
				t.Fatalf("built=%v ready=%v launches=%d, want built=%v", built, tmpl.ShapeReady(shape), len(launcher.Instances()), tc.built)
			}
		})
	}
}
