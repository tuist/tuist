package template

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/firecracker"
	"github.com/tuist/tuist/infra/sandboxd/internal/network"
	"github.com/tuist/tuist/infra/sandboxd/internal/vm"
	"github.com/tuist/tuist/infra/sandboxd/internal/vsock"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

const (
	DefaultWorkspaceGB = 10
	DefaultBootTimeout = 2 * time.Minute
	// TemplateHostname is the hostname baked into the snapshot; configure
	// replaces it in every sandbox.
	TemplateHostname = "sandbox"
	// BuildOverheadBytes is what a build may hold beyond its guest's memory:
	// Firecracker and the jailer, and the snapshot's page cache not yet
	// written back.
	BuildOverheadBytes = 512 << 20
	// BuildMarginBytes stays free in the VMs' container next to a build's
	// cap, for vmm and the running guests while the build runs, so the
	// build's own limit is reached before the container's.
	BuildMarginBytes = 256 << 20
	// MinBuildBytes is the smallest cap a build is started with; below it
	// the build fails without booting.
	MinBuildBytes = 256 << 20
	// PrebuildGuestBytes is the most guest memory Prebuild asks room for. A
	// build's guest touches a few hundred MiB before its snapshot (the rest
	// of its memory file is punched), and its cap is lowered to the room
	// anyway, so a 16 GiB shape builds under a 9 GiB cap as a 8 GiB one
	// does. Asking room for the whole guest left the 16 GiB shape every
	// Linux agent sandbox boots at to its first create, which waited for
	// the build (17-37 s in production on Dec 1).
	PrebuildGuestBytes = 8192 << 20
)

// BuildCgroups holds template builds to a memory cap below what the VMs'
// container has left (hostinfo.VMCgroups). The kubelet makes an OOM of the
// container kill every VM in it, so a build that outgrew the room left by
// running sandboxes used to take them down with it; capped, it fails alone.
type BuildCgroups interface {
	MemoryRoom() (uint64, bool)
	OpenCapped(id string, maxBytes uint64) (*os.File, error)
	Remove(id string) error
}

// Builder boots a template with a shape and snapshots it. Builds are
// serialized per (template, shape); concurrent Ensure calls wait for the
// running build.
type Builder struct {
	Store    *Store
	Launcher vm.Launcher
	Network  network.Interface
	Slots    *network.Slots
	Agent    func(vsockPath string) vsock.Agent
	// CloneFile defaults to vm.Reflink; fake-VM tests can copy their tiny fixtures.
	CloneFile          func(src, dst string) error
	JailBase           string
	FirecrackerBin     string
	JailerBin          string
	JailerEnabled      bool
	UIDBase            int
	DNS                []string
	FirecrackerVersion string
	WorkspaceGB        int
	BootTimeout        time.Duration
	Log                *slog.Logger
	Events             func(protocol.Event)
	// Observe receives the duration and outcome of every build.
	Observe func(shape Shape, elapsed time.Duration, err error)
	// CacheDrive puts an empty placeholder cache drive into every shape
	// snapshot, so a create from it can swap a cache image in after restore
	// instead of cold booting.
	CacheDrive bool
	// Balloon gives every shape snapshot firecracker.ReportingBalloon, so
	// guests restored from it return their free memory to the host.
	Balloon bool
	// ToolsDrive boots every shape snapshot of a template that carries an
	// initramfs and a tools drive (Template.HasTools) through them, so its
	// guests run the binaries on the drive instead of the rootfs's.
	ToolsDrive bool
	// EmbeddedExecutor boots every shape snapshot with
	// EmbeddedExecutorArg, so the guest agent runs a remote execution action
	// in its own process (sandbox-image's remote-execution.md). Only
	// remote-execution daemons set it: an agent in this mode serves one
	// action and tunes its runtime for a VM destroyed after it.
	EmbeddedExecutor bool
	// ToolsPmem attaches that tools drive as a read-only virtio-pmem device
	// instead of a block drive when the template's initramfs takes one
	// (InitrdTakesPmem), so guests read the binaries through DAX from the
	// host's shared pages and their memory snapshots never hold them.
	ToolsPmem bool
	// Cgroups, when set, spawns every build into its own capped cgroup and
	// lets Prebuild skip a shape the container has no room for.
	Cgroups BuildCgroups

	mu     sync.Mutex
	builds map[string]*build
}

type build struct {
	done chan struct{}
	err  error
}

// BuildID is the jailer id of a template build.
func BuildID(t Template, shape Shape) string {
	// Full commit tags made the API socket path exceed Linux's 108-byte
	// sockaddr_un limit. Truncating also aliased tags with a common prefix.
	// Keep the jail ID short while including the complete template identity.
	digest := sha256.Sum256(fmt.Appendf(nil, "%q:%q:%s", t.Name, t.Tag, shape.String()))
	return fmt.Sprintf("tmpl-%x", digest[:16])
}

// Ensure returns the shape's artifacts, building the snapshot first if it
// does not exist. The build runs detached from ctx so that a caller giving
// up does not abort a build other callers wait on.
func (b *Builder) Ensure(ctx context.Context, t Template, shape Shape) (Artifacts, error) {
	if err := shape.Validate(); err != nil {
		return Artifacts{}, err
	}
	if t.ShapeReady(shape) {
		return t.Artifacts(shape)
	}
	key := t.Name + "/" + t.Tag + "/" + shape.String()
	b.mu.Lock()
	if b.builds == nil {
		b.builds = map[string]*build{}
	}
	bld, running := b.builds[key]
	if !running {
		bld = &build{done: make(chan struct{})}
		b.builds[key] = bld
		go b.run(t, shape, key, bld)
	}
	b.mu.Unlock()
	select {
	case <-bld.done:
	case <-ctx.Done():
		return Artifacts{}, ctx.Err()
	}
	if bld.err != nil {
		return Artifacts{}, bld.err
	}
	return t.Artifacts(shape)
}

// Prebuild is Ensure for a build nothing waits on (PREBUILD_SHAPES, a new
// template tag): with Cgroups set it builds only when the VMs' container
// has room for the shape's guest memory (at most PrebuildGuestBytes), the
// build overhead and the margin, and otherwise answers false and leaves the
// shape to the first create that needs it, for which the server grows the
// container first. Room is read once; a sandbox placed meanwhile can still
// take it, and the cap then fails the build rather than the container.
func (b *Builder) Prebuild(ctx context.Context, t Template, shape Shape) (bool, error) {
	if b.Cgroups != nil && !t.ShapeReady(shape) {
		need := min(shapeBytes(shape), PrebuildGuestBytes) + BuildOverheadBytes + BuildMarginBytes
		if room, ok := b.Cgroups.MemoryRoom(); ok && room < need {
			b.logger().Info("leaving a template shape for its first create; the VMs' container has no room to build it",
				"template", t.Name, "tag", t.Tag, "shape", shape.String(), "room_bytes", room, "needed_bytes", need)
			return false, nil
		}
	}
	if _, err := b.Ensure(ctx, t, shape); err != nil {
		return false, err
	}
	return true, nil
}

func shapeBytes(shape Shape) uint64 {
	return uint64(shape.MemoryMB) << 20 //nolint:gosec // Validated positive.
}

// buildCap is a build's memory.max: its guest memory plus the overhead,
// lowered to what the container has left less the margin. It fails when
// the container is too full to start one.
func (b *Builder) buildCap(shape Shape) (uint64, error) {
	limit := shapeBytes(shape) + BuildOverheadBytes
	room, ok := b.Cgroups.MemoryRoom()
	if !ok {
		return limit, nil
	}
	if room < MinBuildBytes+BuildMarginBytes {
		return 0, fmt.Errorf("the VMs' container has %d bytes left, too few for a template build", room)
	}
	return min(limit, room-BuildMarginBytes), nil
}

func (b *Builder) run(t Template, shape Shape, key string, bld *build) {
	timeout := b.BootTimeout
	if timeout == 0 {
		timeout = DefaultBootTimeout
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout+5*time.Minute)
	defer cancel()
	start := time.Now()
	err := b.build(ctx, t, shape)
	if b.Observe != nil {
		b.Observe(shape, time.Since(start), err)
	}
	log := b.logger().With("template", t.Name, "tag", t.Tag, "shape", shape.String())
	if err != nil {
		log.Error("template build failed", "error", err, "elapsed", time.Since(start))
	} else {
		log.Info("template ready", "elapsed", time.Since(start))
		if b.Events != nil {
			b.Events(protocol.Event{Type: protocol.FrameEvent, Event: protocol.EventTemplateReady, Name: t.Name, Tag: t.Tag, Shape: shape.String()})
		}
	}
	bld.err = err
	b.mu.Lock()
	delete(b.builds, key)
	b.mu.Unlock()
	close(bld.done)
}

func (b *Builder) logger() *slog.Logger {
	if b.Log != nil {
		return b.Log
	}
	return slog.Default()
}

func (b *Builder) build(ctx context.Context, t Template, shape Shape) (err error) {
	id := BuildID(t, shape)
	log := b.logger().With("build", id)
	slot, err := b.Slots.Allocate()
	if err != nil {
		return err
	}
	defer b.Slots.Release(slot)
	uid := b.UIDBase + slot
	ns := network.BuildNamespaceName(id)
	jailDir := vm.JailDir(b.JailBase, id)
	root := vm.RootDir(b.JailBase, id)
	if err := os.RemoveAll(jailDir); err != nil {
		return err
	}
	defer func() {
		if rmErr := os.RemoveAll(jailDir); rmErr != nil && err == nil {
			err = rmErr
		}
	}()
	if err := vm.Prepare(root, uid, uid); err != nil {
		return err
	}
	workspaceGB := b.WorkspaceGB
	if workspaceGB <= 0 {
		workspaceGB = DefaultWorkspaceGB
	}
	if err := vm.HardLink(t.Kernel(), filepath.Join(root, firecracker.KernelPath)); err != nil {
		return err
	}
	tools := b.ToolsDrive && t.HasTools()
	toolsPmem := tools && b.ToolsPmem && InitrdTakesPmem(t.Initrd())
	if tools {
		if err := LinkTools(t, root); err != nil {
			return err
		}
	}
	rootfs := filepath.Join(root, firecracker.RootfsPath)
	cloneFile := b.CloneFile
	if cloneFile == nil {
		cloneFile = vm.Reflink
	}
	if err := cloneFile(t.Rootfs(), rootfs); err != nil {
		return err
	}
	if err := vm.Chown(rootfs, uid, uid); err != nil {
		return err
	}
	workspace := filepath.Join(root, firecracker.WorkspacePath)
	if err := vm.Sparse(workspace, int64(workspaceGB)<<30); err != nil {
		return err
	}
	if err := vm.Chown(workspace, uid, uid); err != nil {
		return err
	}
	if b.CacheDrive {
		cache := filepath.Join(root, firecracker.CachePath)
		if err := vm.Sparse(cache, CachePlaceholderBytes); err != nil {
			return err
		}
		if err := vm.Chown(cache, uid, uid); err != nil {
			return err
		}
	}

	if err := b.Network.Setup(ctx, ns, slot); err != nil {
		return fmt.Errorf("network setup: %w", err)
	}
	defer func() {
		if tdErr := b.Network.Teardown(context.Background(), ns, slot); tdErr != nil {
			log.Warn("network teardown", "error", tdErr)
		}
	}()

	spec := vm.Spec{
		ID: id, JailBase: b.JailBase, FirecrackerBin: b.FirecrackerBin, JailerBin: b.JailerBin,
		JailerEnabled: b.JailerEnabled, UID: uid, GID: uid, NetNS: ns,
	}
	if b.Cgroups != nil {
		limit, err := b.buildCap(shape)
		if err != nil {
			return err
		}
		// Without a cap (no memory controller) the build runs in the
		// container's cgroup, as before.
		if cgroup, err := b.Cgroups.OpenCapped(id, limit); err != nil {
			log.Warn("capping the template build's memory failed; it runs uncapped", "error", err)
		} else {
			defer cgroup.Close()
			spec.Cgroup = cgroup
			// Registered before the kill below, so it runs after it.
			defer func() {
				if rmErr := b.Cgroups.Remove(id); rmErr != nil {
					log.Warn("removing the template build's cgroup failed", "error", rmErr)
				}
			}()
			log.Info("template build capped", "memory_max", limit)
		}
	}
	inst, err := b.Launcher.Launch(ctx, spec)
	if err != nil {
		return fmt.Errorf("launching firecracker: %w", err)
	}
	defer func() {
		killCtx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		if killErr := inst.Kill(killCtx); killErr != nil {
			log.Warn("killing template vm", "error", killErr)
		}
	}()

	api := inst.API()
	steps := []struct {
		name string
		fn   func() error
	}{
		{"machine-config", func() error {
			return api.PutMachineConfig(ctx, firecracker.MachineConfig{VCPUCount: shape.VCPUs, MemSizeMiB: shape.MemoryMB, SMT: false, TrackDirtyPages: false})
		}},
		{"boot-source", func() error {
			source := firecracker.BootSource{KernelImagePath: inst.GuestPath(firecracker.KernelPath), BootArgs: firecracker.BootArgs(b.DNS, TemplateHostname)}
			if b.EmbeddedExecutor {
				source.BootArgs += " " + EmbeddedExecutorArg
			}
			if tools {
				source.InitrdPath = inst.GuestPath(firecracker.InitrdPath)
			}
			return api.PutBootSource(ctx, source)
		}},
		{"rootfs drive", func() error {
			return api.PutDrive(ctx, firecracker.Drive{DriveID: firecracker.RootDriveID, PathOnHost: inst.GuestPath(firecracker.RootfsPath), IsRootDevice: true})
		}},
		{"workspace drive", func() error {
			return api.PutDrive(ctx, firecracker.Drive{DriveID: firecracker.WorkspaceDriveID, PathOnHost: inst.GuestPath(firecracker.WorkspacePath)})
		}},
		{"cache drive", func() error {
			if !b.CacheDrive {
				return nil
			}
			return api.PutDrive(ctx, firecracker.Drive{DriveID: firecracker.CacheDriveID, PathOnHost: inst.GuestPath(firecracker.CachePath)})
		}},
		{"tools drive", func() error {
			if !tools {
				return nil
			}
			if toolsPmem {
				return api.PutPmem(ctx, firecracker.ToolsPmem(inst.GuestPath(firecracker.ToolsPath)))
			}
			return api.PutDrive(ctx, firecracker.ToolsDrive(inst.GuestPath(firecracker.ToolsPath)))
		}},
		{"network-interface", func() error {
			return api.PutNetworkInterface(ctx, firecracker.NetworkInterface{IfaceID: firecracker.IfaceID, GuestMAC: firecracker.GuestMAC, HostDevName: firecracker.TapName})
		}},
		{"vsock", func() error {
			return api.PutVsock(ctx, firecracker.Vsock{GuestCID: firecracker.GuestCID, UDSPath: inst.GuestPath(firecracker.VsockPath)})
		}},
		{"balloon", func() error {
			if !b.Balloon {
				return nil
			}
			return api.PutBalloon(ctx, firecracker.ReportingBalloon)
		}},
		{"instance start", func() error { return api.InstanceStart(ctx) }},
	}
	for _, step := range steps {
		if err := step.fn(); err != nil {
			return fmt.Errorf("%s: %w: %s", step.name, err, vm.LogTail(filepath.Join(root, vm.LogFileName), 2048))
		}
	}
	bootStart := time.Now()
	agent := b.Agent(inst.VsockPath())
	pong, err := vsock.WaitReady(ctx, agent, b.bootTimeout())
	if err != nil {
		return fmt.Errorf("waiting for guest agent: %w: %s", err, vm.LogTail(filepath.Join(root, vm.LogFileName), 4096))
	}
	log.Info("template guest booted", "boot", time.Since(bootStart), "agent_version", pong.AgentVersion, "agent_protocol", pong.ProtocolVersion)

	// REAPI guests always start from an empty workspace. Format it once in
	// the trusted template, then unmount it before snapshotting. Every action
	// receives a private reflink of these pristine bytes, never a used disk.
	preparedWorkspace := t.Name == "bazel"
	if preparedWorkspace {
		if err := agent.Configure(ctx, vsock.ConfigureRequest{FormatWorkspace: true}); err != nil {
			return fmt.Errorf("prepare template workspace: %w", err)
		}
		process, err := agent.Start(ctx, vsock.ExecRequest{
			Cmd: []string{"/bin/sh", "-ec", "if [ -x /usr/local/bin/sbx-template-prepare ]; then /usr/local/bin/sbx-template-prepare; fi; exec /bin/umount /workspace"},
			Cwd: "/", TimeoutMs: b.bootTimeout().Milliseconds(),
		}, nil)
		if err != nil {
			return fmt.Errorf("prepare template: %w", err)
		}
		if code, err := process.Wait(ctx); err != nil || code != 0 {
			return fmt.Errorf("prepare template exited %d: %v", code, err)
		}
	}

	if err := api.PatchVMState(ctx, firecracker.VMPaused); err != nil {
		return err
	}
	snapStart := time.Now()
	if err := api.CreateSnapshot(ctx, firecracker.SnapshotCreateParams{
		SnapshotType: firecracker.SnapshotFull,
		SnapshotPath: inst.GuestPath(firecracker.SnapshotPath),
		MemFilePath:  inst.GuestPath(firecracker.MemPath),
	}); err != nil {
		return err
	}
	// The template VM is never resumed: the snapshot is only valid together
	// with the disk exactly as it was at this moment.
	killCtx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	if err := inst.Kill(killCtx); err != nil {
		return err
	}
	// A freshly booted guest has touched little of its memory, and every
	// sandbox restored from this shape hard links the memfile, so freeing
	// its zero blocks once saves them on every jail.
	memPath := filepath.Join(root, firecracker.MemPath)
	punched, punchErr := vm.PunchZeros(memPath)
	if punchErr != nil {
		log.Warn("punching the template memfile's zero blocks failed", "error", punchErr)
	}
	log.Info("template snapshot taken", "snapshot", time.Since(snapStart), "mem_bytes", vm.FileSize(memPath), "punched_bytes", punched)

	final := t.ShapeDir(shape)
	staging := final + buildSuffix
	if err := os.RemoveAll(staging); err != nil {
		return err
	}
	if err := os.MkdirAll(staging, 0o755); err != nil {
		return err
	}
	moves := []struct{ src, dst string }{
		{rootfs, filepath.Join(staging, BootRootfs)},
		{filepath.Join(root, firecracker.MemPath), filepath.Join(staging, MemFile)},
		{filepath.Join(root, firecracker.SnapshotPath), filepath.Join(staging, SnapshotFile)},
	}
	if preparedWorkspace {
		moves = append(moves, struct{ src, dst string }{workspace, filepath.Join(staging, BootWorkspace)})
	}
	for _, mv := range moves {
		if err := vm.Rename(mv.src, mv.dst); err != nil {
			return fmt.Errorf("moving %s: %w", mv.src, err)
		}
		// The template Firecracker wrote these as its slot uid, and memfile
		// and snapshot are hard-linked into later jails: left with that
		// owner, the next sandbox in the slot could rewrite the template
		// for every sandbox restored from it. Sandboxes of any jail uid
		// read them (hard links and reflink sources), so they stay
		// world-readable.
		if err := vm.Chown(mv.dst, 0, 0); err != nil {
			return err
		}
		if err := os.Chmod(mv.dst, 0o644); err != nil {
			return err
		}
	}
	meta := Metadata{
		Name: t.Name, Tag: t.Tag, Kernel: t.seedKernel(), VCPUs: shape.VCPUs, MemoryMB: shape.MemoryMB,
		WorkspaceGB: workspaceGB, FirecrackerVersion: b.FirecrackerVersion, BuiltAt: time.Now().UTC(),
		WorkspacePrepared: preparedWorkspace, CacheDrive: b.CacheDrive, Balloon: b.Balloon, ToolsDrive: tools, ToolsPmem: toolsPmem,
		EmbeddedExecutor: b.EmbeddedExecutor,
	}
	if err := writeJSON(filepath.Join(staging, MetadataFile), meta); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(staging, ReadyFile), []byte(meta.BuiltAt.Format(time.RFC3339)+"\n"), 0o644); err != nil {
		return err
	}
	if err := os.RemoveAll(final); err != nil {
		return err
	}
	if err := os.Rename(staging, final); err != nil {
		return err
	}
	return nil
}

func (b *Builder) bootTimeout() time.Duration {
	if b.BootTimeout > 0 {
		return b.BootTimeout
	}
	return DefaultBootTimeout
}

func writeJSON(path string, v any) error {
	data, err := jsonMarshalIndent(v)
	if err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

var ErrNoTemplates = errors.New("no templates found")

// LinkTools hard links t's initramfs and tools drive into a jail root. Like
// the kernel they are shared read-only: Firecracker opens the drive
// read-only, so no guest can change the file other jails link.
func LinkTools(t Template, root string) error {
	if err := vm.HardLink(t.Initrd(), filepath.Join(root, firecracker.InitrdPath)); err != nil {
		return err
	}
	return vm.HardLink(t.Tools(), filepath.Join(root, firecracker.ToolsPath))
}
