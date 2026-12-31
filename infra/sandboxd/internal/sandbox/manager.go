// Package sandbox is the node-side sandbox lifecycle: create from a template
// snapshot, pause to disk, resume, delete, exec and the worker process. One
// registry entry per sandbox with an on-disk metadata.json in its jail root.
package sandbox

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"log/slog"
	"maps"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/blobcache"
	"github.com/tuist/tuist/infra/sandboxd/internal/checkout"
	"github.com/tuist/tuist/infra/sandboxd/internal/egress"
	"github.com/tuist/tuist/infra/sandboxd/internal/firecracker"
	"github.com/tuist/tuist/infra/sandboxd/internal/hostinfo"
	"github.com/tuist/tuist/infra/sandboxd/internal/lazydisk"
	"github.com/tuist/tuist/infra/sandboxd/internal/network"
	"github.com/tuist/tuist/infra/sandboxd/internal/template"
	"github.com/tuist/tuist/infra/sandboxd/internal/uffd"
	"github.com/tuist/tuist/infra/sandboxd/internal/vm"
	"github.com/tuist/tuist/infra/sandboxd/internal/vsock"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

const (
	DefaultWorkspaceGB     = 10
	DefaultBootTimeout     = 60 * time.Second
	DefaultWorkerPath      = "/usr/local/bin/sbx-worker"
	DefaultStopWorkerGrace = 30 * time.Second
	guestWorkspace         = "/workspace"
)

type Config struct {
	JailBase        string
	FirecrackerBin  string
	JailerBin       string
	JailerEnabled   bool
	UIDBase         int
	DNS             []string
	DefaultTemplate string
	// DefaultTemplateTag is the tag creates use for the default template
	// when the caller names none, so older template versions left on disk
	// never make the default ambiguous. SetDefaultTemplateTag moves it when
	// the installer completes a newer tag.
	DefaultTemplateTag string
	// ToolsDrive: templates boot through their initramfs and tools drive
	// (template.Builder.ToolsDrive), so a guest runs the drive's binaries
	// whatever rootfs it boots, and a cold boot of a disk snapshot may take
	// the current template's boot files (adoptCurrentBoot).
	ToolsDrive bool
	// ReportRootfsSource reports every template's rootfs_source, booted
	// through the tools drive or not. Remote execution workers set it: the
	// server pins actions to it, and they never boot disk snapshots.
	ReportRootfsSource bool
	BootTimeout        time.Duration
	WorkerPath         string
	StopWorkerGrace    time.Duration
	// AllowedShapes, when set, is the only set of shapes Create accepts.
	// Every new shape costs a template build and a memory image on disk,
	// so nodes only offer the shapes they are sized for.
	AllowedShapes []template.Shape
	// SnapshotDir holds disk snapshots; empty disables them.
	SnapshotDir string
	// CacheImageDir holds ext4 cache images that creates may attach as an
	// extra drive; empty disables cache drives.
	CacheImageDir string
	// CacheImagesBytes bounds the masters copied into CacheImageDir for
	// cache grants; zero refuses grants.
	CacheImagesBytes int64
	// CacheImagesTTL removes a copied master unused for this long, so one of
	// a cleared volume or a deleted account does not linger on the node.
	CacheImagesTTL time.Duration
	// FirecrackerVersion is the running binary's version, recorded with
	// every memory image a pause writes.
	FirecrackerVersion string
	// SnapshotCompat is the node's hostinfo.SnapshotCompat. Archives carry
	// memory only when it is set, and restore it warm only where it matches.
	SnapshotCompat string
	// DiffSnapshots restores VMs from their local memory image with KVM
	// dirty-page tracking, and pauses such a VM with a Diff snapshot merged
	// into a reflink of that image, so a pause writes what the guest changed
	// since its restore rather than all of its memory.
	DiffSnapshots bool
	// UffdResumes restores a paused sandbox's memory through userfaultfd,
	// served from its jail's memory file and filled eagerly, instead of
	// mapping that file: the guest's memory is then anonymous, so balloon
	// and free page reporting discards are madvise calls rather than one
	// mapping each. Template creates keep mapping the shared template
	// memfile.
	UffdResumes bool
	// BackgroundArchiveBytesPerSecond caps an archive the server asks for
	// in the background (ArchiveArgs.Background); zero is no cap.
	BackgroundArchiveBytesPerSecond int64
}

type Deps struct {
	Store    *template.Store
	Builder  *template.Builder
	Launcher vm.Launcher
	Network  network.Interface
	Slots    *network.Slots
	Agent    func(vsockPath string) vsock.Agent
	// CloneFile defaults to vm.Reflink; fake-VM tests can copy their tiny fixtures.
	CloneFile func(src, dst string) error
	// HTTPClient moves archives to and from object storage.
	HTTPClient *http.Client
	Metrics    *Metrics
	// Blobs, when set, serves execution guests large input blobs from the
	// node; see serveBlobs.
	Blobs *blobcache.Cache
	// Checkouts, when set, is the node's runner-cache agent: a worker whose
	// start_worker carries a checkout grant is served the repository's master
	// and exports back to it; see armCheckout.
	Checkouts      checkout.Agent
	CheckoutLimits checkout.Limits
	// Workspaces, when set with Checkouts, keeps prepared workspaces built
	// from seeds, which a fresh sandbox's first worker starts from; see
	// preparedWorkspace.
	Workspaces *checkout.Workspaces
	// Cgroups, when set, spawns each VM into its own cgroup weighted by its
	// guaranteed CPU (hostinfo.VMCgroups).
	Cgroups *hostinfo.VMCgroups
	Events  func(protocol.Event)
	Log     *slog.Logger

	// CacheImages copies granted runner-cache masters onto the node: the
	// node's runner-cache agent. Nil refuses cache grants.
	CacheImages CacheImageSource
	// Installer, when set, installs template tags on demand
	// (OpInstallTemplate). Nil refuses installs.
	Installer *template.Installer
}

type Manager struct {
	cfg       Config
	store     *template.Store
	builder   *template.Builder
	installer *template.Installer
	launcher  vm.Launcher
	net       network.Interface
	slots     *network.Slots
	agent     func(string) vsock.Agent
	cloneFile func(string, string) error
	http      *http.Client
	metrics   *Metrics
	events    func(protocol.Event)
	log       *slog.Logger
	claims    *Claims
	ptys      *PTYs
	ports     *PTYs
	blobs     *blobcache.Cache
	// checkouts and checkoutLimits serve workers' checkout grants.
	checkouts      checkout.Agent
	cacheImages    cacheImages
	checkoutLimits checkout.Limits
	workspaces     *checkout.Workspaces
	cgroups        *hostinfo.VMCgroups

	// defaultTag is the current DefaultTemplateTag.
	defaultTag atomic.Pointer[string]
	// restoring counts the creates from an archive in flight
	// (restoreStreaming).
	restoring atomic.Int32

	mu        sync.Mutex
	sandboxes map[string]*Sandbox
	// snapMu serializes changes to the disk snapshot directory with the
	// clones read from it.
	snapMu sync.Mutex
	// downloads holds the archive downloads in flight that concurrent
	// restores of the same archive share (fetchArchive); under downloadsMu.
	downloadsMu sync.Mutex
	downloads   map[string]*sharedDownload
}

type workerRun struct {
	proc    vsock.Process
	started time.Time
	done    chan struct{}
}

// Sandbox is one registry entry. opMu serializes lifecycle operations; mu
// guards the fields for readers.
type Sandbox struct {
	opMu sync.Mutex
	mu   sync.Mutex

	meta     Metadata
	root     string
	inst     vm.Instance
	agent    vsock.Agent
	worker   *workerRun
	inflight int
	// pausing is set, together with the busy check, for the whole of a
	// pause, so no exec or worker can start against a VM that is being
	// snapshotted.
	pausing bool
	// epoch changes on every spawn and deliberate kill so a death watcher
	// can tell whether the process it saw exit is still the current one.
	epoch uint64
	// resumes counts resumes and deletes asked for, and cancelArchive stops
	// an archive in flight, so a sandbox the server wants back never waits
	// out an upload.
	resumes       uint64
	cancelArchive context.CancelFunc
	// fresh is set on a sandbox created from the template snapshot until its
	// first exec or worker: its workspace is the empty disk the create
	// formatted, which a prepared workspace may replace.
	fresh bool
	// inputsSwapped is set once an execution VM got its scope's inputs
	// image as its workspace; see inputsWorkspace.
	inputsSwapped bool
	// memoryPending is set while a warm restore still reads memory from
	// its archive, disksPending while it still reads its disks (lazy, until
	// then); EventMemoryLoaded reports both cleared.
	memoryPending bool
	disksPending  bool
	lazy          *lazyDisks
	// memoryLoading is closed once a warm restore's memory is all on the
	// node; set only while that restore waits for its guest agent.
	memoryLoading chan struct{}
	// memoryStopped is closed when that restore's memory server stopped
	// before the memory was all on the node, set alongside memoryLoading:
	// the guest's faults then go unserved, so it will not answer.
	memoryStopped chan struct{}
	// memoryServer serves that restore's memory from its archive, set
	// alongside memoryLoading, so attach can log what configure waited on.
	memoryServer *uffd.Server
	// configureStarted is when attach began configuring that restore's
	// guest, so its archive list can keep room for what configure faulted
	// on; under mu.
	configureStarted time.Time
	// memoryServed is the instance whose guest memory this process serves
	// through userfaultfd: a warm restore's, until its memory is all on the
	// node and released (uffd.Options.Release). It cannot outlive the
	// daemon until then.
	memoryServed vm.Instance
	// snapshotted is the instance a pause last asked for a snapshot of.
	// Any snapshot clears KVM's dirty log, even one this process never
	// installs, so that VM can never take a Diff again (trackFromBase).
	snapshotted vm.Instance
	// reinflatedMiB is how far HoldBalloons re-inflated inst's balloon
	// since its process started (reinflateBudgetMiB).
	reinflatedMiB int
}

var (
	ErrNotFound      = errors.New("sandbox not found")
	ErrAlreadyExists = errors.New("sandbox already exists")
	ErrNotRunning    = errors.New("sandbox is not running")
	ErrNotPaused     = errors.New("sandbox is not paused")
	ErrBusy          = errors.New("sandbox has a worker or exec running")
	ErrPausing       = errors.New("sandbox is being paused")
	ErrShape         = errors.New("shape is not offered by this node")
	ErrNoWorker      = errors.New("no worker running")
	ErrWorkerRunning = errors.New("worker already running")
	// ErrVMNotKilled marks a failed spawn whose Firecracker did not die
	// when killed: it may still hold, and write, the sandbox's disks.
	ErrVMNotKilled = errors.New("firecracker did not die")
)

func New(cfg Config, deps Deps) *Manager {
	if cfg.WorkerPath == "" {
		cfg.WorkerPath = DefaultWorkerPath
	}
	if cfg.BootTimeout == 0 {
		cfg.BootTimeout = DefaultBootTimeout
	}
	if cfg.StopWorkerGrace == 0 {
		cfg.StopWorkerGrace = DefaultStopWorkerGrace
	}
	if deps.Log == nil {
		deps.Log = slog.Default()
	}
	if deps.Agent == nil {
		deps.Agent = func(path string) vsock.Agent { return vsock.NewUDSClient(path, firecracker.AgentPort) }
	}
	if deps.Events == nil {
		deps.Events = func(protocol.Event) {}
	}
	if deps.CloneFile == nil {
		deps.CloneFile = vm.Reflink
	}
	if deps.HTTPClient == nil {
		deps.HTTPClient = defaultHTTPClient()
	}
	m := &Manager{
		cfg: cfg, store: deps.Store, builder: deps.Builder, installer: deps.Installer, launcher: deps.Launcher, net: deps.Network,
		slots: deps.Slots, agent: deps.Agent, metrics: deps.Metrics, events: deps.Events, log: deps.Log,
		cloneFile: deps.CloneFile,
		http:      deps.HTTPClient,
		blobs:     deps.Blobs,
		checkouts: deps.Checkouts, checkoutLimits: deps.CheckoutLimits, workspaces: deps.Workspaces, cacheImages: cacheImages{source: deps.CacheImages},
		cgroups:   deps.Cgroups,
		sandboxes: map[string]*Sandbox{},
		claims:    NewClaims(),
		ptys:      NewPTYs(),
		ports:     NewPTYs(),
	}
	m.SetDefaultTemplateTag(cfg.DefaultTemplateTag)
	return m
}

// DefaultTemplateTag is the tag creates of the default template use when
// the caller names none.
func (m *Manager) DefaultTemplateTag() string { return *m.defaultTag.Load() }

// SetDefaultTemplateTag makes creates that name no tag use tag from now on.
// Sandboxes already created keep the tag they were created from.
func (m *Manager) SetDefaultTemplateTag(tag string) { m.defaultTag.Store(&tag) }

// Claims holds the claimed execs waiting for their direct caller.
func (m *Manager) Claims() *Claims { return m.claims }

func (m *Manager) get(id string) (*Sandbox, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	sb, ok := m.sandboxes[id]
	if !ok {
		return nil, fmt.Errorf("%w: %s", ErrNotFound, id)
	}
	return sb, nil
}

func (m *Manager) namespace(id string) string { return network.NamespaceName(id) }

// Create makes a sandbox from a template shape snapshot and boots it.
func (m *Manager) Create(ctx context.Context, args protocol.CreateArgs) (res protocol.CreateResult, err error) {
	if args.ExpiresAtUnix != 0 {
		var cancel context.CancelFunc
		ctx, cancel = context.WithDeadline(ctx, time.Unix(args.ExpiresAtUnix, 0))
		defer cancel()
		if err := ctx.Err(); err != nil {
			return res, err
		}
	}
	start := time.Now()
	defer func() {
		m.metrics.observe(protocol.OpCreate, err)
		if err == nil && m.metrics != nil {
			m.metrics.Create.Observe(time.Since(start).Seconds())
		}
	}()
	if err := vm.ValidateID(args.SandboxID); err != nil {
		return res, err
	}
	shape := template.Shape{VCPUs: args.VCPUs, MemoryMB: args.MemoryMB}
	if err := shape.Validate(); err != nil {
		return res, err
	}
	if !m.shapeAllowed(shape) {
		return res, fmt.Errorf("%w: %s", ErrShape, shape)
	}
	if args.MemoryRequestMB == shape.MemoryMB {
		args.MemoryRequestMB = 0
	}
	if args.MemoryRequestMB != 0 {
		if args.MemoryRequestMB < 128 || args.MemoryRequestMB > shape.MemoryMB {
			return res, fmt.Errorf("%w: memory request %d MiB is not within 128 MiB and the guest's %d MiB", ErrShape, args.MemoryRequestMB, shape.MemoryMB)
		}
		// Only a guest with a balloon can be held to its request.
		if m.builder == nil || !m.builder.Balloon {
			return res, fmt.Errorf("%w: this node's guests have no balloon, so they cannot burst above a memory request", ErrShape)
		}
	}
	if _, err := egress.Parse(args.Egress); err != nil {
		return res, err
	}
	if args.WorkspaceGB <= 0 {
		args.WorkspaceGB = DefaultWorkspaceGB
	}
	if args.Hostname == "" {
		args.Hostname = m.namespace(args.SandboxID)
	}
	// A disk snapshot or an archive carries its own kernel and disks, so it
	// needs neither the template on disk nor its shape snapshot.
	fromSnapshot := args.FromDiskSnapshot != ""
	fromArchive := args.FromArchive != nil
	if fromSnapshot && fromArchive {
		return res, errors.New("create takes a disk snapshot or an archive, not both")
	}
	// An archive without a memory image always cold boots, like a disk
	// snapshot, so it can take a cache drive; one with memory restores a guest
	// that never had it. A tail means memory unless the disks are lazy; an
	// archive with both is refused once its header is read. Checked before the
	// grant, whose copy takes seconds.
	if (args.CacheGrant != nil || args.CacheImage != "") && fromArchive && args.FromArchive.TailOffset > 0 && !args.FromArchive.LazyDisks {
		return res, fmt.Errorf("%w: a create from an archive with memory cannot attach one", ErrCacheImage)
	}
	if args.CacheGrant != nil {
		if args.CacheImage != "" {
			return res, fmt.Errorf("%w: a create takes a cache image or a cache grant, not both", ErrCacheImage)
		}
		// Assigns the named err, which the deferred report below reads.
		var name string
		var generation int64
		var release func()
		name, generation, release, err = m.grantedCacheImage(ctx, *args.CacheGrant)
		if err != nil {
			return res, err
		}
		defer release()
		// Whether the image was copied now or reused, this names the cache a
		// sandbox's disks received.
		m.log.Info("cache image granted to sandbox", "sandbox", args.SandboxID, "image", name, "scope", args.CacheGrant.Scope, "generation", generation, "granted_generation", args.CacheGrant.BaseGeneration)
		defer func() {
			if err == nil {
				res.CacheGeneration = generation
			}
		}()
		args.CacheImage = name
	}
	if args.CacheImage != "" {
		if m.cfg.CacheImageDir == "" {
			return res, fmt.Errorf("%w: this daemon has no cache image directory", ErrCacheImage)
		}
		if err := vm.ValidateID(args.CacheImage); err != nil {
			return res, fmt.Errorf("%w: %v", ErrCacheImage, err)
		}
	}
	var tmpl template.Template
	if fromSnapshot || fromArchive {
		if fromSnapshot {
			if err := vm.ValidateID(args.FromDiskSnapshot); err != nil {
				return res, err
			}
		}
		tmpl.Name = args.Template
		if tmpl.Name == "" {
			tmpl.Name = m.cfg.DefaultTemplate
		}
	} else {
		var err error
		if tmpl, err = m.resolveTemplate(args.Template, args.TemplateTag); err != nil {
			return res, err
		}
	}
	log := m.log.With("sandbox", args.SandboxID)

	root := vm.RootDir(m.cfg.JailBase, args.SandboxID)
	sb := &Sandbox{root: root, meta: Metadata{
		ID: args.SandboxID, Template: tmpl.Name, Tag: tmpl.Tag, VCPUs: shape.VCPUs, MemoryMB: shape.MemoryMB,
		MemoryRequestMB: args.MemoryRequestMB,
		WorkspaceGB:     args.WorkspaceGB, Hostname: args.Hostname, CPUGuaranteeMilli: args.CPUGuaranteeMilli,
		State: "creating", Slot: -1, CreatedAt: time.Now().UTC(), Egress: args.Egress,
	}}
	m.mu.Lock()
	// Check under the same lock that publishes the new sandbox. After the
	// lease expires, delete either sees this in-flight create and waits on
	// opMu, or no later replay can insert it behind the deletion.
	if err := ctx.Err(); err != nil {
		m.mu.Unlock()
		return res, err
	}
	if _, exists := m.sandboxes[args.SandboxID]; exists {
		m.mu.Unlock()
		return res, fmt.Errorf("%w: %s", ErrAlreadyExists, args.SandboxID)
	}
	sb.opMu.Lock()
	m.sandboxes[args.SandboxID] = sb
	m.mu.Unlock()
	defer sb.opMu.Unlock()
	m.refreshGauges()

	defer func() {
		if err == nil {
			return
		}
		m.discard(sb)
	}()

	if fromSnapshot {
		return m.createFromDiskSnapshot(ctx, sb, args, log)
	}
	if fromArchive {
		return m.createFromArchive(ctx, sb, args, log)
	}
	artifacts, err := m.builder.Ensure(ctx, tmpl, shape)
	if err != nil {
		return res, fmt.Errorf("template %s/%s %s: %w", tmpl.Name, tmpl.Tag, shape, err)
	}
	if args.CacheImage != "" && !artifacts.Meta.CacheDrive {
		return res, fmt.Errorf("%w: template %s/%s %s has no cache drive to swap one into", ErrCacheImage, tmpl.Name, tmpl.Tag, shape)
	}
	slot, err := m.slots.Allocate()
	if err != nil {
		return res, err
	}
	sb.mu.Lock()
	sb.meta.Slot = slot
	sb.mu.Unlock()
	uid := m.cfg.UIDBase + slot

	if err := os.RemoveAll(vm.JailDir(m.cfg.JailBase, args.SandboxID)); err != nil {
		return res, err
	}
	if err := vm.Prepare(root, uid, uid); err != nil {
		return res, err
	}
	if err := vm.HardLink(tmpl.Kernel(), filepath.Join(root, firecracker.KernelPath)); err != nil {
		return res, err
	}
	// The snapshot opens the tools drive on restore, and a cold boot of the
	// sandbox keeps booting through it.
	if artifacts.Meta.ToolsDrive {
		if err := template.LinkTools(tmpl, root); err != nil {
			return res, err
		}
	}
	if err := vm.HardLink(artifacts.Memfile, filepath.Join(root, firecracker.MemPath)); err != nil {
		return res, err
	}
	if err := vm.HardLink(artifacts.Snapshot, filepath.Join(root, firecracker.SnapshotPath)); err != nil {
		return res, err
	}
	rootfs := filepath.Join(root, firecracker.RootfsPath)
	if err := m.cloneFile(artifacts.Rootfs, rootfs); err != nil {
		return res, err
	}
	if err := vm.Chown(rootfs, uid, uid); err != nil {
		return res, err
	}
	workspace := filepath.Join(root, firecracker.WorkspacePath)
	preparedWorkspace := artifacts.Meta.WorkspacePrepared && args.WorkspaceGB == artifacts.Meta.WorkspaceGB
	if preparedWorkspace {
		if err := m.cloneFile(artifacts.Workspace, workspace); err != nil {
			return res, err
		}
	} else {
		if err := vm.Sparse(workspace, int64(args.WorkspaceGB)<<30); err != nil {
			return res, err
		}
	}
	if err := vm.Chown(workspace, uid, uid); err != nil {
		return res, err
	}
	// The snapshot opens its placeholder cache drive on restore, so the jail
	// needs one; a requested cache image takes its place.
	if artifacts.Meta.CacheDrive {
		if args.CacheImage != "" {
			err = m.attachCacheImage(args.CacheImage, root, uid)
			sb.mu.Lock()
			sb.meta.CacheImage = args.CacheImage
			sb.mu.Unlock()
		} else {
			err = m.cachePlaceholder(root, uid)
		}
		if err != nil {
			return res, err
		}
	}

	bootStart := time.Now()
	inst, agent, err := m.restore(ctx, sb, log, func(api *firecracker.Client, inst vm.Instance) error {
		// The guest cached each drive's capacity at template boot; a drive
		// patch makes Firecracker re-read the file size and notify the
		// guest. The guest must drop its buffers for /dev/vdc before it
		// mounts a cache, since it may have read the placeholder's blocks.
		if args.CacheImage != "" {
			if err := api.PatchDrive(ctx, firecracker.DrivePatch{DriveID: firecracker.CacheDriveID, PathOnHost: inst.GuestPath(firecracker.CachePath)}); err != nil {
				return fmt.Errorf("swapping in cache drive: %w", err)
			}
		}
		if args.WorkspaceGB == artifacts.Meta.WorkspaceGB {
			return nil
		}
		return api.PatchDrive(ctx, firecracker.DrivePatch{DriveID: firecracker.WorkspaceDriveID, PathOnHost: inst.GuestPath(firecracker.WorkspacePath)})
	}, !preparedWorkspace)
	if err != nil {
		return res, err
	}
	sb.mu.Lock()
	sb.meta.State = protocol.StateRunning
	sb.meta.Generation = 0
	sb.meta.FirecrackerVersion = artifacts.Meta.FirecrackerVersion
	sb.meta.Error = ""
	sb.fresh = !preparedWorkspace
	err = sb.meta.Save(root)
	sb.mu.Unlock()
	if err != nil {
		return res, err
	}
	m.refreshGauges()
	log.Info("sandbox created", "template", tmpl.Name, "tag", tmpl.Tag, "shape", shape.String(), "slot", slot, "boot", time.Since(bootStart), "pid", inst.PID(), "agent", agent != nil)
	return protocol.CreateResult{BootMs: time.Since(bootStart).Milliseconds()}, nil
}

// resolveTemplate applies the daemon's defaults to a caller's template
// choice: an empty name is the default template, and an empty tag on the
// default template is the configured tag rather than "whatever single
// version is on disk", which stops being unique after a template upgrade.
func (m *Manager) resolveTemplate(name, tag string) (template.Template, error) {
	if name == "" {
		name = m.cfg.DefaultTemplate
	}
	if tag == "" && name == m.cfg.DefaultTemplate {
		tag = m.DefaultTemplateTag()
	}
	return m.store.Resolve(name, tag)
}

// spawn sets up the sandbox's network namespace and starts a Firecracker
// process for it. The returned fail func tears both down again and decorates
// the error with the tail of the Firecracker log.
func (m *Manager) spawn(ctx context.Context, sb *Sandbox, meta Metadata) (vm.Instance, func(error) (vm.Instance, vsock.Agent, error), error) {
	networkStarted := time.Now()
	ns := m.namespace(meta.ID)
	if err := m.net.Setup(ctx, ns, meta.Slot); err != nil {
		return nil, nil, fmt.Errorf("network setup: %w", err)
	}
	if err := m.net.SetEgress(ctx, ns, meta.Slot, meta.Egress, meta.EgressResolved); err != nil {
		_ = m.net.Teardown(context.Background(), ns, meta.Slot)
		return nil, nil, fmt.Errorf("egress policy: %w", err)
	}
	m.observePhase("network_setup", networkStarted)
	launchStarted := time.Now()
	spec := m.vmSpec(meta)
	if m.cgroups != nil {
		guarantee := meta.CPUGuaranteeMilli
		if guarantee == 0 {
			guarantee = protocol.DefaultCPUGuaranteeMilli
		}
		// Without its own cgroup the VM still runs, in the daemon's, as
		// before guarantees: it then shares the daemon's weight.
		// The VM's request is protected: the container's limit reclaims
		// from the daemon's page cache, and from bursts, before it.
		if cgroup, err := m.cgroups.Open(meta.ID, guarantee, uint64(meta.RequestMB())<<20); err != nil { //nolint:gosec // Shapes are positive.
			m.log.Warn("opening the sandbox's cgroup failed; it runs in the daemon's", "sandbox", meta.ID, "error", err)
		} else {
			defer cgroup.Close()
			spec.Cgroup = cgroup
		}
	}
	inst, err := m.launcher.Launch(ctx, spec)
	if err != nil {
		_ = m.net.Teardown(context.Background(), ns, meta.Slot)
		return nil, nil, fmt.Errorf("launching firecracker: %w", err)
	}
	m.observePhase("launch", launchStarted)
	fail := func(err error) (vm.Instance, vsock.Agent, error) {
		killCtx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		if killErr := inst.Kill(killCtx); killErr != nil {
			err = fmt.Errorf("%w; %w: %w", err, ErrVMNotKilled, killErr)
		}
		_ = m.net.Teardown(context.Background(), ns, meta.Slot)
		// The console log carries guest output, so it stays in the daemon's
		// log rather than travelling to the server inside the error.
		m.log.Warn("sandbox spawn failed", "sandbox", meta.ID, "error", err, "log", vm.LogTail(filepath.Join(sb.root, vm.LogFileName), 2048))
		return nil, nil, err
	}
	return inst, fail, nil
}

// waitReady gives the guest agent BootTimeout to answer. A warm archive
// restore's guest runs on memory it faults in from the archive, which can
// take most of that, so its BootTimeout starts once the memory is all on the
// node, or once the deadline leaves only room for a full BootTimeout and a
// cold boot after it. A memory server that stopped ends the wait at once,
// as a guest that will not answer.
func (m *Manager) waitReady(ctx context.Context, sb *Sandbox, agent vsock.Agent, observe func(vsock.PingAttempt)) (err error) {
	sb.mu.Lock()
	loading, stopped := sb.memoryLoading, sb.memoryStopped
	sb.mu.Unlock()
	if stopped != nil {
		parent := ctx
		var cancel context.CancelFunc
		ctx, cancel = context.WithCancel(ctx)
		defer cancel()
		go func() {
			select {
			case <-stopped:
				cancel()
			case <-ctx.Done():
			}
		}()
		defer func() {
			select {
			case <-stopped:
				if err != nil && parent.Err() == nil {
					err = fmt.Errorf("%w: the archived memory's server stopped", vsock.ErrAgentNotReady)
				}
			default:
			}
		}()
	}
	start := time.Now()
	if loading != nil {
		const unbounded = 24 * time.Hour
		deadline := start.Add(unbounded)
		if d, ok := ctx.Deadline(); ok {
			deadline = d.Add(-2 * m.cfg.BootTimeout)
		}
		waitCtx, cancel := context.WithDeadline(ctx, deadline)
		go func() {
			select {
			case <-loading:
				cancel()
			case <-waitCtx.Done():
			}
		}()
		// waitCtx ends this wait, never its own timeout.
		_, err := vsock.WaitReadyObserved(waitCtx, agent, unbounded, observe)
		cancel()
		if err == nil || ctx.Err() != nil {
			return err
		}
	}
	offset := time.Since(start)
	_, err = vsock.WaitReadyObserved(ctx, agent, m.cfg.BootTimeout, func(p vsock.PingAttempt) {
		p.At += offset
		observe(p)
	})
	return err
}

func (m *Manager) vmSpec(meta Metadata) vm.Spec {
	uid := m.cfg.UIDBase + meta.Slot
	return vm.Spec{
		ID: meta.ID, JailBase: m.cfg.JailBase, FirecrackerBin: m.cfg.FirecrackerBin, JailerBin: m.cfg.JailerBin,
		JailerEnabled: m.cfg.JailerEnabled, UID: uid, GID: uid, NetNS: m.namespace(meta.ID),
	}
}

// attach brings the guest agent up to date after a restore or a boot (clock,
// hostname, DNS, workspace) and starts watching the process.
func (m *Manager) attach(ctx context.Context, sb *Sandbox, inst vm.Instance, meta Metadata, formatWorkspace bool, fail func(error) (vm.Instance, vsock.Agent, error)) (vm.Instance, vsock.Agent, error) {
	started := time.Now()
	agent := m.agent(inst.VsockPath())
	readiness := newReadinessLog()
	err := m.waitReady(ctx, sb, agent, readiness.add)
	readiness.report(m.log, meta.ID, time.Since(started), err)
	if err != nil {
		m.logStall("not ready", meta.ID, inst.PID())
		return fail(err)
	}
	// Each step after the agent answers, timed: a restore from archive
	// spent about 6 s at the median between its agent answering and the
	// restore returning (production, 2026-12-12), with its disks still
	// arriving through their mounts.
	answered := time.Now()
	step := answered
	lap := func() time.Duration {
		now := time.Now()
		d := now.Sub(step)
		step = now
		return d
	}
	if err := agent.SetTime(ctx, time.Now()); err != nil {
		return fail(fmt.Errorf("set_time: %w", err))
	}
	setTime := lap()
	m.observePhase("agent_ready", started)
	// A restore whose disks still arrive from its archive: what configure
	// waits on from them.
	sb.mu.Lock()
	lazy := sb.lazy
	memory := sb.memoryServer
	sb.mu.Unlock()
	var disksBefore []diskFaults
	if lazy != nil {
		disksBefore = lazy.faults()
	}
	// And what it waits on from its memory, still arriving from the archive:
	// with the rootfs prefetched, configure still took 1.2 s at the median
	// outside its disk waits (production, 2026-12-14).
	var memoryBefore uffd.Stats
	started = time.Now()
	if memory != nil {
		memoryBefore = memory.Stats()
		sb.mu.Lock()
		sb.configureStarted = started
		sb.mu.Unlock()
	}
	if err := agent.Configure(ctx, vsock.ConfigureRequest{Hostname: meta.Hostname, DNS: m.cfg.DNS, FormatWorkspace: formatWorkspace}); err != nil {
		if formatWorkspace || !rootfsFull(err) {
			return fail(fmt.Errorf("configure: %w", err))
		}
		// The guest filled its own root disk. An agent of an older rootfs
		// stops configuring at /etc/hostname, which is only cosmetic:
		// failing the resume cold booted the sandbox and every later
		// resume failed the same way, so its user could never free the
		// space (production, 2026-11-30). Finish what the agent skipped.
		m.log.Warn("guest root filesystem is full; resuming without rewriting its name and resolver files", "sandbox", meta.ID, "error", err)
		if err := finishConfigure(ctx, agent); err != nil {
			return fail(fmt.Errorf("configure on a full root filesystem: %w", err))
		}
	}
	m.observePhase("guest_configure", started)
	configure := lap()
	var configureDisks []any
	if lazy != nil {
		configureDisks = append(lazy.faultsSince("configure", disksBefore), "rootfs_prefetched", lazy.rootfsPrefetched())
		// What this restore faulted on, for the next archive to fetch first.
		if err := saveWorkingSet(sb.root, rootfsWorkingSetFile, lazy.rootfsWorkingSet()); err != nil {
			m.log.Warn("saving the rootfs working set failed", "sandbox", meta.ID, "error", err)
		}
	}
	if memory != nil {
		// A chunk's wait counts once it is installed, from the guest's
		// first fault on it, which may predate configure.
		now := memory.Stats()
		configureDisks = append(configureDisks, "configure_memory_faults", now.Faulted-memoryBefore.Faulted,
			"configure_memory_wait", now.FaultWait-memoryBefore.FaultWait, "configure_memory_queue", now.FaultQueue-memoryBefore.FaultQueue)
	}
	m.useKVMClock(ctx, agent, meta.ID)
	kvmClock := lap()
	if _, err := agent.Ping(ctx); err != nil {
		return fail(fmt.Errorf("ping: %w", err))
	}
	ping := lap()
	reinflated := m.holdBalloon(ctx, inst.API(), meta, meta.reinflateBudget())
	m.log.Info("guest attached after its agent answered", append([]any{"sandbox", meta.ID, "elapsed", time.Since(answered),
		"set_time", setTime, "configure", configure, "kvm_clock", kvmClock, "ping", ping, "balloon", lap()}, configureDisks...)...)
	sb.mu.Lock()
	sb.epoch++
	epoch := sb.epoch
	sb.inst = inst
	sb.reinflatedMiB = reinflated
	sb.agent = agent
	sb.mu.Unlock()
	go m.watch(sb, inst, epoch)
	return inst, agent, nil
}

// restore spawns Firecracker for sb, loads /snapshot + /mem with resume and
// brings the guest agent up to date. beforeAgent runs after the load and
// before the agent handshake.
func (m *Manager) restore(ctx context.Context, sb *Sandbox, log *slog.Logger, beforeAgent func(*firecracker.Client, vm.Instance) error, formatWorkspace bool) (vm.Instance, vsock.Agent, error) {
	return m.restoreWith(ctx, sb, log, "", m.cfg.DiffSnapshots, beforeAgent, formatWorkspace)
}

// restoreWith is restore with the memory served through the userfaultfd
// socket at memSocket in the jail instead of /mem, when it is set. tracked
// says the jail's mem holds the guest's memory at the load, so with Diff
// snapshots a pause can merge what the guest changed onto it.
func (m *Manager) restoreWith(ctx context.Context, sb *Sandbox, log *slog.Logger, memSocket string, tracked bool, beforeAgent func(*firecracker.Client, vm.Instance) error, formatWorkspace bool) (vm.Instance, vsock.Agent, error) {
	sb.mu.Lock()
	sb.meta.MemoryAnonymous = memSocket != ""
	meta := sb.meta
	sb.mu.Unlock()
	inst, fail, err := m.spawn(ctx, sb, meta)
	if err != nil {
		return nil, nil, err
	}
	api := inst.API()
	loadStarted := time.Now()
	backend := firecracker.MemoryBackend{BackendType: "File", BackendPath: inst.GuestPath(firecracker.MemPath)}
	if memSocket != "" {
		backend = firecracker.MemoryBackend{BackendType: "Uffd", BackendPath: inst.GuestPath(memSocket)}
	}
	// A VM restored from the jail's own memory file, mapped or served from
	// it, has a base a Diff can be merged onto. A warm archive restore
	// tracks dirty pages too, and gets its base once it has written every
	// chunk to the jail's memory file (trackFromBase).
	tracked = tracked && m.cfg.DiffSnapshots
	if err := api.LoadSnapshot(ctx, firecracker.SnapshotLoadParams{
		SnapshotPath:    inst.GuestPath(firecracker.SnapshotPath),
		MemBackend:      backend,
		ResumeVM:        true,
		TrackDirtyPages: m.cfg.DiffSnapshots,
	}); err != nil {
		return fail(err)
	}
	sb.mu.Lock()
	sb.meta.MemoryTracked = tracked
	sb.mu.Unlock()
	m.observePhase("load_snapshot", loadStarted)
	if beforeAgent != nil {
		if err := beforeAgent(api, inst); err != nil {
			return fail(err)
		}
	}
	return m.attach(ctx, sb, inst, meta, formatWorkspace, fail)
}

// resumeChunkSize is the unit restoreServed installs the jail's memory
// file in. A fault waits for its whole chunk, so it is far smaller than an
// archive's 2 MiB: serving a 4 GiB image with 1.2 GiB of data to random
// touches, a fault took 25 µs at the median and under 250 µs at p99 with
// 64 KiB chunks, against 1 to 4 ms with 2 MiB ones, and the whole fill
// finished sooner (0.3 to 0.5 s against 0.6 to 1 s).
const (
	resumeChunkSize = 64 << 10
	// A resume waits on about 9,000 faults at the median (production,
	// 2026-12-08 to 12-10), from guests of up to 16 vCPUs faulting at once;
	// two workers left them queued behind each other.
	resumeFaultWorkers = 8
	resumeFillWorkers  = 4
	// The prefetch installs the working set while the guest boots, taking
	// the guest's faults first like the fill.
	resumePrefetchWorkers = 4
	// workingSetFile holds, beside the jail's memory file, the chunks its
	// last served resume touched (uffd.Server.WorkingSet), in the order
	// it touched them, as little-endian uint32 indexes.
	workingSetFile = "/mem.ws"
	// archiveWorkingSetFile holds, in the same format, the 2 MiB archive
	// chunks a restore from archive touched before it answered, for the
	// next archive to carry. It stays apart from workingSetFile: a local
	// resume prefetching this coarser set read about ten times the chunks
	// it faulted on and resumed no faster than with no list (2026-12-11).
	archiveWorkingSetFile = "/mem.archive.ws"
)

// loadWorkingSet answers the chunks of the jail's working set file name
// that lie within an image of chunks chunks, or nil when there is none.
func loadWorkingSet(root, name string, chunks int) []int {
	data, err := readNoFollow(filepath.Join(root, name))
	if err != nil {
		return nil
	}
	set := make([]int, 0, len(data)/4)
	for off := 0; off+4 <= len(data); off += 4 {
		if i := int(binary.LittleEndian.Uint32(data[off:])); i < chunks {
			set = append(set, i)
		}
	}
	return set
}

// saveWorkingSet replaces the jail's working set file name; like
// Metadata.Save, it never writes through a planted symlink.
func saveWorkingSet(root, name string, set []int) error {
	data := make([]byte, 0, 4*len(set))
	for _, i := range set {
		data = binary.LittleEndian.AppendUint32(data, uint32(i))
	}
	path := filepath.Join(root, name)
	tmp := path + ".tmp"
	if err := os.Remove(tmp); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	file, err := os.OpenFile(tmp, os.O_CREATE|os.O_EXCL|os.O_WRONLY|syscall.O_NOFOLLOW, 0o600)
	if err != nil {
		return err
	}
	if _, err := file.Write(data); err != nil {
		file.Close()
		return err
	}
	if err := file.Close(); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// restoreServed is restore with the guest's memory served from the jail's
// memory file through userfaultfd (Config.UffdResumes) instead of mapped
// from it: Firecracker maps the guest's memory anonymously, a fault
// installs its chunk ahead of the rest, and once the restore answers a fill
// installs everything else. Once every chunk is in, the memory is released
// and the VM no longer depends on this process; until then a handover pauses it
// (memoryServed). Pages that are zero in the file stay the kernel's zero
// page, so the guest holds what it held at its pause, now as anonymous
// memory charged to its cgroup rather than clean page cache of the file.
//
// The jail's mem stays the base a Diff merges onto, as for a mapped
// restore. A bursting guest whose image holds more than its request is
// still mapped from the file: installing all of it at once would pass the
// cap CapBursts gives its cgroup, where file pages could have been
// reclaimed instead.
func (m *Manager) restoreServed(ctx context.Context, sb *Sandbox, log *slog.Logger, beforeAgent func(*firecracker.Client, vm.Instance) error, formatWorkspace bool) (vm.Instance, vsock.Agent, error) {
	sb.mu.Lock()
	meta := sb.meta
	sb.mu.Unlock()
	memPath := filepath.Join(sb.root, firecracker.MemPath)
	// A pause punches the image's zero blocks, so what it allocates is
	// about what the guest held.
	if held := allocatedBytes(memPath); meta.BalloonTargetMiB() > 0 && held > int64(meta.RequestMB())<<20 {
		log.Info("restoring a bursting guest's memory from its file: its image holds more than its request", "image_bytes", held, "request_mb", meta.RequestMB())
		return m.restore(ctx, sb, log, beforeAgent, formatWorkspace)
	}
	source, err := uffd.OpenFile(memPath, resumeChunkSize)
	if err != nil {
		log.Warn("serving the guest's memory failed; mapping its file", "error", err)
		return m.restore(ctx, sb, log, beforeAgent, formatWorkspace)
	}
	sockPath := filepath.Join(sb.root, memSocket)
	server, err := uffd.Listen(sockPath)
	if err == nil {
		uid := m.cfg.UIDBase + meta.Slot
		if err = vm.Chown(sockPath, uid, uid); err != nil {
			server.Close()
		}
	}
	if err != nil {
		source.Close()
		log.Warn("serving the guest's memory failed; mapping its file", "error", err)
		return m.restore(ctx, sb, log, beforeAgent, formatWorkspace)
	}
	serveCtx, stopServing := context.WithCancel(context.Background())
	served := make(chan error, 1)
	// The fill waits for the restore to answer: reading the whole image
	// while the resuming guest faults queued its chunks behind the fill's
	// on the disk, which took resumes of cold images from about 0.1 s to
	// 0.3 s and more (2026-12-07 to 12-09).
	restored := make(chan struct{})
	started := time.Now()
	// Set once the memory is released, which may come before the restore
	// below returns; under sb.mu.
	released := false
	// The chunks the guest touched while its last resume restored are read
	// in a few large requests from the start, instead of one small read per
	// fault: a resume waited 0.27 s at the median on about 2,200 faults,
	// three quarters of it reading the image (2026-12-10).
	prefetch := loadWorkingSet(sb.root, workingSetFile, int((source.Size()+resumeChunkSize-1)/resumeChunkSize))
	go func() {
		defer source.Close()
		served <- server.Serve(serveCtx, source, uffd.Options{
			FaultWorkers: resumeFaultWorkers, FillWorkers: resumeFillWorkers, FillAfter: restored, Release: true,
			Prefetch: prefetch, PrefetchWorkers: resumePrefetchWorkers,
			// Reading ahead around faults (twice) made the guest's own
			// reads slower, so the prefetch and fill now wait for them.
			YieldToFaults: true,
			OnLoaded: func(stats uffd.Stats) {
				sb.mu.Lock()
				if stats.Released {
					released = true
					sb.memoryServed = nil
				}
				sb.mu.Unlock()
				m.observePhase("memory_fill", started)
				log.Info("sandbox memory loaded from its image", "elapsed", time.Since(started), "chunks", stats.Chunks,
					"faulted", stats.Faulted, "filled", stats.Filled, "prefetched", stats.Prefetched, "zero", stats.Zero, "faults", stats.Faults, "bytes", stats.Bytes, "released", stats.Released)
			},
		})
	}()
	inst, agent, err := m.restoreWith(ctx, sb, log, memSocket, true, beforeAgent, formatWorkspace)
	close(restored)
	if err != nil {
		stopServing()
		server.Close()
		<-served
		return nil, nil, err
	}
	// What the guest waited on before it answered, split into waiting for
	// a fault worker and reading the image, so a slow resume says which.
	stats := server.Stats()
	workingSet := server.WorkingSet()
	// How well the last resume's faults predicted this one's: a fault on a
	// listed chunk means the prefetch had not reached it yet, one on an
	// unlisted chunk that the list missed it.
	listed := make(map[int]bool, len(prefetch))
	for _, i := range prefetch {
		listed[i] = true
	}
	faultedListed := 0
	for _, i := range workingSet {
		if listed[i] {
			faultedListed++
		}
	}
	log.Info("sandbox memory faults before the resume answered", "elapsed", time.Since(started), "faulted", stats.Faulted,
		"faults", stats.Faults, "fault_wait", stats.FaultWait, "fault_queue", stats.FaultQueue, "fault_read", stats.FaultRead,
		"fault_wait_max", stats.FaultWaitMax, "prefetch", len(prefetch), "prefetched", stats.Prefetched, "working_set", len(workingSet),
		"faulted_listed", faultedListed, "faulted_unlisted", len(workingSet)-faultedListed, "yield_wait", stats.YieldWait)
	if err := saveWorkingSet(sb.root, workingSetFile, workingSet); err != nil {
		log.Warn("saving the memory working set failed", "error", err)
	}
	// The memory server lives as long as this Firecracker process.
	go func() {
		select {
		case <-inst.Done():
			stopServing()
			<-served
		case err := <-served:
			stopServing()
			if err != nil && !errors.Is(err, uffd.ErrProcessGone) {
				m.memoryFailed(sb, inst, fmt.Errorf("serving memory from its image: %w", err))
			}
		}
	}()
	sb.mu.Lock()
	if !released {
		sb.memoryServed = inst
	}
	sb.mu.Unlock()
	return inst, agent, nil
}

// boot starts the sandbox from its kernel and its own disks without any
// memory image: the cold path for a sandbox whose last snapshot no longer
// matches its disks. For the guest it is a power cut: processes are gone,
// flushed data survives with its journals replayed on mount, and writes
// still in its page cache are lost.
func (m *Manager) boot(ctx context.Context, sb *Sandbox, log *slog.Logger) (vm.Instance, vsock.Agent, error) {
	sb.mu.Lock()
	// A booted guest has no memory image under it to merge a Diff onto.
	sb.meta.MemoryTracked = false
	sb.meta.MemoryAnonymous = true
	sb.meta.EgressResolved = nil
	meta := sb.meta
	sb.mu.Unlock()
	inst, fail, err := m.spawn(ctx, sb, meta)
	if err != nil {
		return nil, nil, err
	}
	api := inst.API()
	tools := hasTools(sb.root)
	steps := []struct {
		name string
		fn   func() error
	}{
		{"machine-config", func() error {
			return api.PutMachineConfig(ctx, firecracker.MachineConfig{VCPUCount: meta.VCPUs, MemSizeMiB: meta.MemoryMB, SMT: false, TrackDirtyPages: false})
		}},
		{"boot-source", func() error {
			source := firecracker.BootSource{KernelImagePath: inst.GuestPath(firecracker.KernelPath), BootArgs: firecracker.BootArgs(m.cfg.DNS, meta.Hostname)}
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
		// A cold reboot keeps the cache drive the sandbox was created with.
		{"cache drive", func() error {
			if !vm.Exists(filepath.Join(sb.root, firecracker.CachePath)) {
				return nil
			}
			return api.PutDrive(ctx, firecracker.Drive{DriveID: firecracker.CacheDriveID, PathOnHost: inst.GuestPath(firecracker.CachePath)})
		}},
		// So does the tools drive, after the cache so the cache stays /dev/vdc.
		// A cold boot starts from no device state, so whether it is pmem
		// follows the setting and the jail's own initramfs.
		{"tools drive", func() error {
			if !tools {
				return nil
			}
			if m.builder != nil && m.builder.ToolsPmem && template.InitrdTakesPmem(filepath.Join(sb.root, firecracker.InitrdPath)) {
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
		// A cold boot gets the balloon shape snapshots get, so the sandbox
		// returns free memory from here on whatever it was created from.
		{"balloon", func() error {
			if m.builder == nil || !m.builder.Balloon {
				return nil
			}
			return api.PutBalloon(ctx, firecracker.ReportingBalloon)
		}},
		{"instance start", func() error { return api.InstanceStart(ctx) }},
	}
	for _, step := range steps {
		if err := step.fn(); err != nil {
			return fail(fmt.Errorf("%s: %w", step.name, err))
		}
	}
	log.Info("sandbox cold booting on its own disks", "generation", meta.Generation)
	return m.attach(ctx, sb, inst, meta, false, fail)
}

// releaseCgroup removes the cgroup of a VM whose process is gone. The page
// cache it is still charged for (the memory image a pause wrote, its disk
// I/O) moves to the container's cgroup, out of the VM's memory.low, so the
// reclaim before a carve-out shrink can drop it. The next spawn opens a
// fresh cgroup.
func (m *Manager) releaseCgroup(id string) {
	if m.cgroups == nil {
		return
	}
	if err := m.cgroups.Remove(id); err != nil {
		m.log.Warn("removing the sandbox's cgroup failed", "sandbox", id, "error", err)
	}
}

// BalloonInterval is how often HoldBalloons re-inflates a bursting
// guest's balloon toward its target; BalloonPollInterval is how often it
// checks whether a guest needs memory back.
const (
	BalloonInterval     = 30 * time.Second
	BalloonPollInterval = time.Second
)

// A guest whose available memory falls under balloonLowMiB gets up to
// balloonStepMiB of its balloon back each poll. A re-inflation leaves
// balloonMarginMiB available, above the low mark, so the two never chase
// each other. A 16-vCPU build allocates faster than one step a poll: from
// a 512 MiB low mark a production guest fell to 162 MiB available before
// the first deflate landed, so the low mark leaves a poll's worth of room.
const (
	balloonLowMiB    = 1024
	balloonStepMiB   = 1024
	balloonMarginMiB = 1536
)

// reinflateBudgetMiB bounds how far one Firecracker process's balloon is
// re-inflated after its first inflation. For a VM restored from a memory
// file, Firecracker (v1.16.2) returns each ballooned range with its own
// mmap(MAP_FIXED) over the private file mapping, one VMA per range, and
// deflating never merges them back. A burst leaves the guest's free memory
// in scattered 4 KiB pages, so every re-inflated MiB costs about 256 VMAs
// (400 MiB took a staging VM from 53 to 130,166). Past vm.max_map_count
// (1,048,576) that mmap fails and Firecracker panics, killing the VM: two
// production sandboxes died this way on 2026-12-02 after 6 to 7 GiB of
// re-inflation. 1 GiB stays near 260k VMAs; past it, free page reporting
// (2 MiB blocks) still returns freed memory, and the next pause or resume
// starts a fresh process with a fresh budget. A process whose guest memory
// is anonymous has none (Metadata.MemoryAnonymous).
const reinflateBudgetMiB = 1024

// reinflateBudget is the reinflateBudgetMiB of the sandbox's process, or no
// bound (-1) when its guest memory is anonymous: Firecracker then discards
// with madvise, which adds no mappings.
func (m Metadata) reinflateBudget() int {
	if m.MemoryAnonymous {
		return -1
	}
	return reinflateBudgetMiB
}

// holdBalloon sets a bursting guest's balloon to MemoryMB − request, which
// keeps its page cache and idle memory within the request; deflateBalloon
// gives a burst memory back. A deflated balloon re-inflates only as far as
// the guest has memory available, so it squeezes cache and returns memory
// the burst freed but never takes back what processes still hold. A
// failure leaves the guest bursting freely until the next pass, so it is
// only logged.
//
// budgetMiB bounds a re-inflation (reinflateBudgetMiB; negative: no bound);
// the first inflation of a process, at target 0, is free. It returns how
// far it re-inflated.
func (m *Manager) holdBalloon(ctx context.Context, api *firecracker.Client, meta Metadata, budgetMiB int) int {
	target := meta.BalloonTargetMiB()
	if target <= 0 || api == nil {
		return 0
	}
	stats, err := api.GetBalloonStatistics(ctx)
	if err == nil && stats.TargetMiB == target && stats.ActualMiB >= target {
		return 0
	}
	// Re-inflating into memory processes hold makes the guest deflate it
	// again on OOM: a 6 GiB burst took 152 s on staging instead of 0.5 s.
	want := target
	if err == nil && stats.AvailableMemory != nil {
		want = min(target, stats.ActualMiB+int(*stats.AvailableMemory>>20)-balloonMarginMiB)
		if want <= stats.ActualMiB {
			return 0
		}
	}
	reinflate := err == nil && stats.TargetMiB > 0
	if budgetMiB >= 0 && (reinflate || err != nil) {
		// Without statistics the balloon's size is unknown: count from 0.
		base := 0
		if err == nil {
			base = stats.ActualMiB
		}
		want = min(want, base+budgetMiB)
		if want <= base {
			return 0
		}
		reinflate = true
	}
	if err := api.PatchBalloon(ctx, want); err != nil {
		m.log.Warn("holding the guest to its memory request failed", "sandbox", meta.ID, "balloon_mib", want, "error", err)
		return 0
	}
	if !reinflate {
		// A first inflation is not worth a line, nor a share of the budget.
		return 0
	}
	was := 0
	if err == nil {
		was = stats.ActualMiB
	}
	m.log.Info("re-inflated the guest's balloon toward its memory request", "sandbox", meta.ID, "balloon_mib", want, "target_mib", target, "was_mib", was)
	return want - was
}

// holdRunning is HoldBalloons' re-inflation of one running sandbox, within
// what is left of its process's reinflateBudgetMiB when it has one. A
// sandbox being paused is skipped: Firecracker serves the API on the
// thread writing the snapshot, so the call would only time out.
func (m *Manager) holdRunning(ctx context.Context, sb *Sandbox) {
	sb.mu.Lock()
	meta, inst, pausing, used := sb.meta, sb.inst, sb.pausing, sb.reinflatedMiB
	sb.mu.Unlock()
	if inst == nil || pausing || meta.State != protocol.StateRunning {
		return
	}
	if meta.MemoryAnonymous {
		m.holdBalloon(ctx, inst.API(), meta, -1)
		return
	}
	if used >= reinflateBudgetMiB {
		return
	}
	got := m.holdBalloon(ctx, inst.API(), meta, reinflateBudgetMiB-used)
	if got <= 0 {
		return
	}
	sb.mu.Lock()
	if sb.inst == inst {
		sb.reinflatedMiB += got
		used = sb.reinflatedMiB
	}
	sb.mu.Unlock()
	if used >= reinflateBudgetMiB {
		m.log.Info("stopped re-inflating the guest's balloon until its next pause", "sandbox", meta.ID, "reinflated_mib", used)
	}
}

// deflateBalloon lowers a bursting guest's balloon when the guest is short
// of memory, by at most budgetMiB, the memory its container has room for
// (negative: no bound). The guest's own deflate on OOM frees about 1 MiB
// per OOM notification, which held a 6 GiB burst to about 33 MiB/s on
// staging; the host lowering the target takes effect at once. Every MiB
// it gives the guest is host memory the guest can touch, so it never
// gives more than the container holds free: on staging, a deflate past
// the carve-out's headroom OOM-killed the vmm container and every VM in
// it. It returns what it gave and whether the guest needed more than the
// budget allowed, which asks the server to grow the carve-out.
func (m *Manager) deflateBalloon(ctx context.Context, api *firecracker.Client, meta Metadata, budgetMiB int) (int, bool) {
	if meta.BalloonTargetMiB() <= 0 || api == nil {
		return 0, false
	}
	stats, err := api.GetBalloonStatistics(ctx)
	if err != nil || stats.AvailableMemory == nil || *stats.AvailableMemory>>20 >= balloonLowMiB || stats.ActualMiB == 0 {
		return 0, false
	}
	balloon := min(stats.ActualMiB, stats.TargetMiB)
	step := min(balloonStepMiB, balloon)
	short := false
	if budgetMiB >= 0 && budgetMiB < step {
		step, short = budgetMiB, true
	}
	if step <= 0 {
		return 0, short
	}
	if err := api.PatchBalloon(ctx, balloon-step); err != nil {
		m.log.Warn("giving a bursting guest memory back failed", "sandbox", meta.ID, "balloon_mib", balloon-step, "error", err)
		return 0, short
	}
	return step, short
}

// deflateMarginMiB of the container's headroom no deflate hands a guest:
// it absorbs the guest's own deflate on OOM between polls, the VMM's own
// allocations and host page cache that cannot be dropped at once.
const deflateMarginMiB = 512

// deflateBudgetMiB is what HoldBalloons may give guests this poll: the
// container's headroom less deflateMarginMiB, or no bound (-1) when the
// daemon cannot read it.
func deflateBudgetMiB(headroom uint64, ok bool) int {
	if !ok {
		return -1
	}
	return max(0, int(headroom>>20)-deflateMarginMiB) //nolint:gosec // A carve-out is far below 2^63 MiB.
}

// HoldBalloons deflates every running bursting guest's balloon when the
// guest runs short each BalloonPollInterval, within the container's
// headroom (deflateBudgetMiB), and re-inflates it toward its target each
// BalloonInterval. A guest that needs more than the headroom calls
// pressed, which reports to the server so it grows the carve-out.
func (m *Manager) HoldBalloons(ctx context.Context, pressed func()) {
	ticker := time.NewTicker(BalloonPollInterval)
	defer ticker.Stop()
	lastHold := time.Now()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
		hold := time.Since(lastHold) >= BalloonInterval
		if hold {
			lastHold = time.Now()
		}
		m.mu.Lock()
		all := make([]*Sandbox, 0, len(m.sandboxes))
		for _, sb := range m.sandboxes {
			all = append(all, sb)
		}
		m.mu.Unlock()
		budget := deflateBudgetMiB(hostinfo.MemoryHeadroom())
		short := false
		for _, sb := range all {
			sb.mu.Lock()
			meta, inst, pausing := sb.meta, sb.inst, sb.pausing
			sb.mu.Unlock()
			if inst == nil || pausing || meta.State != protocol.StateRunning || meta.BalloonTargetMiB() <= 0 {
				continue
			}
			callCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
			given, needs := m.deflateBalloon(callCtx, inst.API(), meta, budget)
			if budget >= 0 {
				budget -= given
			}
			short = short || needs
			if hold {
				m.holdRunning(callCtx, sb)
			}
			cancel()
		}
		if short && pressed != nil {
			pressed()
		}
	}
}

// BurstCapInterval is how often CapBursts recomputes each bursting VM's
// memory.high and memory.max.
const BurstCapInterval = 250 * time.Millisecond

// The balloon (HoldBalloons) is what keeps a burst within the carve-out;
// these per-VM caps are backstops for what slips past it, such as the
// guest's own deflate on OOM. memory.high leaves burstHighMarginBytes of
// the container's headroom: past it the kernel reclaims the VM's page
// cache and slows its faults, but anonymous guest memory cannot be
// reclaimed without swap, so it is no bound. memory.max leaves
// burstMaxMarginBytes: past it the kernel OOM-kills that one VM rather
// than the container's limit killing the vmm container and every VM in it.
// vmOverheadBytes is what the server charges a VM beyond its guest memory.
const (
	burstHighMarginBytes = 256 << 20
	burstMaxMarginBytes  = 64 << 20
	vmOverheadBytes      = 64 << 20
)

// burstCap is a cap of a bursting VM holding held bytes that reclaim cannot
// drop: its share of the container's headroom past margin on top of them,
// so the bursts together never fill the carve-out, and never below floor,
// its request and overhead, which the server has placed for it. held leaves
// out the VM's droppable page cache because the headroom already counts it
// as free: on top of memory.current, a VM's cache counted twice let its
// guest's anonymous memory pass the container's limit, which OOM-killed the
// vmm container with every VM in it (production, 2026-12-01).
func burstCap(held, headroom uint64, share int, floor, margin uint64) uint64 {
	room := headroom - min(headroom, margin)
	return max(floor, held+room/uint64(max(share, 1))) //nolint:gosec // share is positive.
}

// CapBursts keeps every running bursting guest's cgroup capped at its
// share of the headroom the carve-out has left (burstCap): memory.high
// throttles it, memory.max kills only it. When a VM reaches its
// memory.high, pressed asks the server for a report sooner, whose use
// readings grow the carve-out.
func (m *Manager) CapBursts(ctx context.Context, pressed func()) {
	if m.cgroups == nil {
		return
	}
	ticker := time.NewTicker(BurstCapInterval)
	defer ticker.Stop()
	type caps struct{ high, max uint64 }
	written := map[string]caps{}
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
		headroom, ok := hostinfo.MemoryHeadroom()
		if !ok {
			continue
		}
		type burst struct {
			id    string
			floor uint64
			held  uint64
		}
		var bursts []burst
		m.mu.Lock()
		for _, sb := range m.sandboxes {
			sb.mu.Lock()
			meta := sb.meta
			sb.mu.Unlock()
			// Every bursting VM with a cgroup, not only running ones: a warm
			// archive restore installs the whole stored memory image (15.5
			// GiB of a guest with an 8 GiB request) before its agent answers
			// and its balloon is held, and uncapped it OOM-killed the vmm
			// container with every VM in it (production, 2026-12-01).
			if meta.BalloonTargetMiB() <= 0 {
				continue
			}
			if held, ok := m.cgroups.MemoryHeld(meta.ID); ok {
				bursts = append(bursts, burst{meta.ID, uint64(meta.RequestMB())<<20 + vmOverheadBytes, held}) //nolint:gosec // Shapes are positive.
			}
		}
		m.mu.Unlock()
		capped := false
		seen := make(map[string]caps, len(bursts))
		for _, b := range bursts {
			want := caps{
				high: burstCap(b.held, headroom, len(bursts), b.floor, burstHighMarginBytes),
				max:  burstCap(b.held, headroom, len(bursts), b.floor, burstMaxMarginBytes),
			}
			if b.held > b.floor && b.held+burstHighMarginBytes/2 >= want.high {
				capped = true
			}
			// Rewriting unchanged caps costs syscalls per VM four times a
			// second; skip changes under 16 MiB. A lower memory.max always
			// goes: the container's headroom shrank.
			if last, ok := written[b.id]; ok && want.max >= last.max &&
				max(last.high, want.high)-min(last.high, want.high) < 16<<20 && want.max-last.max < 16<<20 {
				seen[b.id] = last
				continue
			}
			// Raise memory.max before memory.high and lower it after, so
			// memory.high never sits above it.
			var err error
			if want.max >= written[b.id].max {
				err = errors.Join(m.cgroups.SetMemoryMax(b.id, want.max), m.cgroups.SetMemoryHigh(b.id, want.high))
			} else {
				err = errors.Join(m.cgroups.SetMemoryHigh(b.id, want.high), m.cgroups.SetMemoryMax(b.id, want.max))
			}
			if err != nil {
				m.log.Warn("capping a bursting guest's memory failed", "sandbox", b.id, "memory_high", want.high, "memory_max", want.max, "error", err)
				continue
			}
			seen[b.id] = want
		}
		written = seen
		if capped && pressed != nil {
			pressed()
		}
	}
}

// watch turns an unexpected Firecracker exit into the error state.
func (m *Manager) watch(sb *Sandbox, inst vm.Instance, epoch uint64) {
	<-inst.Done()
	sb.mu.Lock()
	if sb.epoch != epoch {
		sb.mu.Unlock()
		return
	}
	reason := vmExitedReason
	if err := inst.ExitError(); err != nil {
		reason = fmt.Sprintf("%s: %v", vmExitedReason, err)
	}
	// Read before releaseCgroup removes the cgroup and its counters.
	cause := "exited"
	if kills, ok := m.cgroups.OOMKills(sb.meta.ID); ok && kills > 0 {
		cause = "oom"
		reason += " (out of memory in its cgroup)"
	}
	sb.inst = nil
	sb.dropAgent()
	sb.meta.State = protocol.StateError
	sb.meta.Error = reason
	meta := sb.meta
	_ = sb.meta.Save(sb.root)
	sb.mu.Unlock()
	m.log.Error("sandbox died", "sandbox", meta.ID, "reason", reason, "cause", cause, "log", vm.LogTail(filepath.Join(sb.root, vm.LogFileName), 1024))
	m.metrics.died(cause)
	m.releaseCgroup(meta.ID)
	_ = m.net.Teardown(context.Background(), m.namespace(meta.ID), meta.Slot)
	m.refreshGauges()
	m.events(protocol.Event{Type: protocol.FrameEvent, Event: protocol.EventSandboxDied, SandboxID: meta.ID, Reason: reason})
}

// detach invalidates the current instance so watch ignores its exit, and
// returns it for the caller to kill.
func (sb *Sandbox) detach() vm.Instance {
	sb.mu.Lock()
	defer sb.mu.Unlock()
	inst := sb.inst
	sb.inst = nil
	sb.dropAgent()
	sb.epoch++
	return inst
}

// discard removes a failed create: process, netns, jail dir, slot,
// registry entry. Caller holds opMu.
func (m *Manager) discard(sb *Sandbox) {
	if inst := sb.detach(); inst != nil {
		killCtx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		_ = inst.Kill(killCtx)
		cancel()
	}
	sb.mu.Lock()
	meta := sb.meta
	sb.mu.Unlock()
	m.releaseCgroup(meta.ID)
	_ = m.net.Teardown(context.Background(), m.namespace(meta.ID), meta.Slot)
	m.dropLazyDisks(sb)
	_ = os.RemoveAll(vm.JailDir(m.cfg.JailBase, meta.ID))
	if meta.Slot >= 0 {
		m.slots.Release(meta.Slot)
		sb.mu.Lock()
		sb.meta.Slot = -1
		sb.mu.Unlock()
	}
	m.mu.Lock()
	if m.sandboxes[meta.ID] == sb {
		delete(m.sandboxes, meta.ID)
	}
	m.mu.Unlock()
	m.refreshGauges()
}

// current reports whether sb is still the registry entry for id. A caller
// that waited on opMu re-checks it: the entry may have been discarded or
// deleted, and its slot handed to another sandbox, in the meantime.
func (m *Manager) current(id string, sb *Sandbox) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.sandboxes[id] == sb
}

func (m *Manager) shapeAllowed(shape template.Shape) bool {
	if len(m.cfg.AllowedShapes) == 0 {
		return true
	}
	for _, allowed := range m.cfg.AllowedShapes {
		if allowed == shape {
			return true
		}
	}
	return false
}

func (m *Manager) Resume(ctx context.Context, id string) (res protocol.ResumeResult, err error) {
	start := time.Now()
	defer func() {
		m.metrics.observe(protocol.OpResume, err)
		if err == nil && m.metrics != nil {
			m.metrics.Resume.Observe(time.Since(start).Seconds())
		}
	}()
	sb, err := m.get(id)
	if err != nil {
		return res, err
	}
	sb.interruptArchive()
	sb.opMu.Lock()
	defer sb.opMu.Unlock()
	if !m.current(id, sb) {
		return res, fmt.Errorf("%w: %s", ErrNotFound, id)
	}
	sb.mu.Lock()
	state := sb.meta.State
	running := state == protocol.StateRunning && sb.inst != nil
	sb.mu.Unlock()
	// A resume whose answer the server never saw is retried; the sandbox
	// it asks for is already up, which is what the caller wants.
	if running {
		return protocol.ResumeResult{}, nil
	}
	if state != protocol.StatePaused {
		return res, fmt.Errorf("%w: %s is %s", ErrNotPaused, id, state)
	}
	sb.mu.Lock()
	coldBoot := sb.meta.ColdBoot
	sb.mu.Unlock()
	required := []string{firecracker.RootfsPath, firecracker.WorkspacePath, firecracker.KernelPath}
	if !coldBoot {
		required = append(required, firecracker.MemPath, firecracker.SnapshotPath)
	}
	for _, name := range required {
		if !vm.Exists(filepath.Join(sb.root, name)) {
			return res, fmt.Errorf("sandbox %s is missing %s", id, name)
		}
	}
	log := m.log.With("sandbox", id)
	var inst vm.Instance
	var agent vsock.Agent
	if coldBoot {
		inst, agent, err = m.boot(ctx, sb, log)
	} else {
		loaded := false
		restore := m.restore
		if m.cfg.UffdResumes {
			restore = m.restoreServed
		}
		inst, agent, err = restore(ctx, sb, log, func(*firecracker.Client, vm.Instance) error {
			loaded = true
			return nil
		}, false)
		if err != nil && loaded && errors.Is(err, ErrVMNotKilled) {
			// The guest ran and its process may still write the disks, so
			// neither they nor the image can be trusted, as in PauseWith.
			// A second VM on them would corrupt them.
			m.markDied(sb, fmt.Sprintf("resume: %v", err), "unusable")
			return res, err
		}
		if err != nil && loaded {
			// The guest ran from the image before the restore failed, as one
			// snapshotted while it hung does when its agent never answers,
			// and was killed, so its disks have moved on past the image.
			// Restoring the image again would fail the same way or hand the
			// guest a stale page cache: cold boot on the disks instead, and
			// record it first so a boot that fails too is not retried
			// from the image.
			log.Warn("restoring the sandbox's memory failed after the guest resumed; cold booting on its own disks", "error", err)
			sb.mu.Lock()
			sb.meta.ColdBoot = true
			sb.meta.DisksSynced = false
			saveErr := sb.meta.Save(sb.root)
			sb.mu.Unlock()
			if saveErr != nil {
				return res, errors.Join(err, saveErr)
			}
			coldBoot = true
			inst, agent, err = m.boot(ctx, sb, log)
		}
	}
	if err != nil {
		return res, err
	}
	m.growRootfs(ctx, sb, inst, agent, log)
	if coldBoot {
		// The old memory image can never be valid again; the next pause
		// writes a fresh pair. Neither can the chunks its resumes touched,
		// which an archive would otherwise send a restore to fetch first.
		for _, stale := range []string{firecracker.MemPath, firecracker.SnapshotPath, workingSetFile, archiveWorkingSetFile} {
			_ = os.Remove(filepath.Join(sb.root, stale))
		}
	}
	sb.mu.Lock()
	sb.meta.State = protocol.StateRunning
	sb.meta.ColdBoot = false
	sb.meta.DisksSynced = false
	sb.meta.Error = ""
	err = sb.meta.Save(sb.root)
	sb.mu.Unlock()
	if err != nil {
		return res, err
	}
	m.refreshGauges()
	log.Info("sandbox resumed", "restore", time.Since(start), "pid", inst.PID())
	return protocol.ResumeResult{RestoreMs: time.Since(start).Milliseconds()}, nil
}

func (m *Manager) Pause(ctx context.Context, id string) (protocol.PauseResult, error) {
	return m.PauseWith(ctx, protocol.PauseArgs{SandboxID: id})
}

// PauseWith snapshots the VM's memory and stops it. With SyncDisks it first
// flushes the guest's page cache, so the disks alone hold everything that
// was written and SaveDisks may copy them; a failed sync still pauses, but
// leaves the disks marked unsynced.
func (m *Manager) PauseWith(ctx context.Context, args protocol.PauseArgs) (res protocol.PauseResult, err error) {
	id := args.SandboxID
	start := time.Now()
	defer func() {
		m.metrics.observe(protocol.OpPause, err)
		if err == nil && m.metrics != nil {
			m.metrics.Pause.Observe(time.Since(start).Seconds())
		}
	}()
	sb, err := m.get(id)
	if err != nil {
		return res, err
	}
	if err := m.awaitLazyDisks(ctx, id, sb); err != nil {
		return res, err
	}
	sb.opMu.Lock()
	defer sb.opMu.Unlock()
	if !m.current(id, sb) {
		return res, fmt.Errorf("%w: %s", ErrNotFound, id)
	}
	sb.mu.Lock()
	inst := sb.inst
	state := sb.meta.State
	busy := sb.worker != nil || sb.inflight > 0
	if state == protocol.StateRunning && inst != nil && !busy {
		sb.pausing = true
	}
	sb.mu.Unlock()
	if state != protocol.StateRunning || inst == nil {
		return res, fmt.Errorf("%w: %s is %s", ErrNotRunning, id, state)
	}
	if busy {
		return res, fmt.Errorf("%w: %s", ErrBusy, id)
	}
	defer func() {
		sb.mu.Lock()
		sb.pausing = false
		sb.mu.Unlock()
	}()
	synced, syncFailed := false, false
	if args.SyncDisks {
		if err := m.syncGuest(ctx, sb); err != nil {
			m.log.Warn("guest sync before pause failed; the disks will not be saved", "sandbox", id, "error", err)
			m.logStall("pre-pause sync failed", id, inst.PID())
			syncFailed = true
		} else {
			synced = true
		}
	}
	// A ballooned guest returns the cache it drops, so the snapshot stores
	// zeros (punched below) instead of cache the guest rereads from disk.
	// A guest whose sync just timed out would only time out again, which
	// would push the pause past the server's 120 s call.
	if m.builder != nil && m.builder.Balloon && !syncFailed {
		dropStart := time.Now()
		if cached, err := m.dropGuestCache(ctx, sb); err != nil {
			m.log.Warn("dropping the guest's page cache before pause failed", "sandbox", id, "error", err)
		} else if cached > 64<<20 {
			awaitReturnedMemory(ctx, inst, 5*time.Second)
			m.log.Info("dropped the guest's page cache before pause", "sandbox", id, "cached_bytes", cached, "duration", time.Since(dropStart))
		}
	}
	api := inst.API()
	stopCtx, stop := context.WithTimeout(ctx, wedgedAPITimeout)
	err = api.PatchVMState(stopCtx, firecracker.VMPaused)
	stop()
	if err != nil {
		if ctx.Err() == nil && errors.Is(err, context.DeadlineExceeded) {
			m.killWedged(sb, inst, fmt.Sprintf("PATCH /vm did not answer in %s", wedgedAPITimeout))
		}
		return res, err
	}
	// The guest's CPU time up to its pause, read before the snapshot's own
	// work adds to the process's, so the server bills the time since the
	// VM's last report.
	var cpuMs int64
	if cpu, ok := inst.CPUTime(); ok {
		cpuMs = cpu.Milliseconds()
	}
	// Its memory too, before writing the snapshot reads every guest page.
	mem, _ := inst.ResidentMemory()
	memNew := filepath.Join(sb.root, "mem.new")
	snapNew := filepath.Join(sb.root, "snapshot.new")
	snapshotType := m.snapshotBase(sb, memNew)
	// Firecracker clears KVM's dirty log with every snapshot it writes,
	// Diff or Full, so once one is asked for, pages the guest changed
	// since the jail's mem are only in mem.new. If that file is not
	// installed (the snapshot fails, this request is cancelled after
	// Firecracker finished it, or the daemon stops and the next one adopts
	// the VM), a later Diff merged onto mem would miss them and restore a
	// corrupted guest. So the VM stops counting as tracked, on disk too,
	// before the snapshot; only a successful install replaces mem.
	sb.mu.Lock()
	sb.snapshotted = inst
	sb.meta.MemoryTracked = false
	saveErr := sb.meta.Save(sb.root)
	sb.mu.Unlock()
	if saveErr != nil {
		_ = os.Remove(memNew)
		resumeCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		if resumeErr := api.PatchVMState(resumeCtx, firecracker.VMResumed); resumeErr != nil {
			return res, fmt.Errorf("saving metadata failed (%v) and the vm could not be resumed: %w", saveErr, resumeErr)
		}
		return res, fmt.Errorf("saving metadata before the snapshot: %w", saveErr)
	}
	writeStart := time.Now()
	if err := api.CreateSnapshot(ctx, firecracker.SnapshotCreateParams{
		SnapshotType: snapshotType,
		SnapshotPath: inst.GuestPath("/snapshot.new"),
		MemFilePath:  inst.GuestPath("/mem.new"),
	}); err != nil {
		_ = os.Remove(memNew)
		_ = os.Remove(snapNew)
		resumeCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		if resumeErr := api.PatchVMState(resumeCtx, firecracker.VMResumed); resumeErr != nil {
			return res, fmt.Errorf("snapshot failed (%v) and the vm could not be resumed: %w", err, resumeErr)
		}
		return res, fmt.Errorf("snapshot: %w", err)
	}
	written := time.Since(writeStart)
	sb.detach()
	killCtx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	if err := inst.Kill(killCtx); err != nil {
		// The process may still be writing to the disks, so neither image
		// can be trusted any more.
		m.markDied(sb, fmt.Sprintf("pause: firecracker did not die: %v", err), "unusable")
		return res, err
	}
	m.releaseCgroup(id)
	// A guest that returns its free memory (the balloon) leaves those pages
	// zero in the image; free their blocks before it is installed so the
	// image uses disk for what the guest holds. Readers see the same bytes.
	if m.builder != nil && m.builder.Balloon {
		punchStart := time.Now()
		if punched, err := vm.PunchZeros(memNew); err != nil {
			m.log.Warn("punching the memory image's zero blocks failed", "sandbox", id, "error", err)
		} else {
			m.log.Info("punched the memory image's zero blocks", "sandbox", id, "punched_bytes", punched, "duration", time.Since(punchStart))
		}
	}
	// A restore whose disks still arrive from its archive holds them
	// whole only once the fill ends.
	if err := m.settleLazyDisks(context.Background(), sb); err != nil {
		m.markDied(sb, fmt.Sprintf("pause: the restored disks could not be completed: %v", err), "unusable")
		return res, err
	}
	resolved := m.net.ResolvedEgress(m.namespace(id))
	sb.mu.Lock()
	sb.meta.EgressResolved = resolved
	meta := sb.meta
	sb.mu.Unlock()
	if err := m.net.Teardown(context.Background(), m.namespace(id), meta.Slot); err != nil {
		m.log.Warn("network teardown", "sandbox", id, "error", err)
	}
	// The memory file the VM was mapped from must not change while it
	// runs; only now that the process is dead is it safe to replace. The
	// two renames are not atomic together: if either fails the pair may be
	// mismatched, but the VM is dead and its disks are consistent, so the
	// sandbox stays usable through a cold boot.
	if err := m.installSnapshot(sb, memNew, snapNew); err != nil {
		m.log.Warn("installing snapshot failed; the sandbox will cold boot", "sandbox", id, "error", err)
		sb.mu.Lock()
		sb.meta.State = protocol.StatePaused
		sb.meta.ColdBoot = true
		sb.meta.DisksSynced = synced
		sb.meta.PausedCPUMs = cpuMs
		sb.meta.Error = ""
		saveErr := sb.meta.Save(sb.root)
		sb.mu.Unlock()
		m.refreshGauges()
		if saveErr != nil {
			return res, saveErr
		}
		return protocol.PauseResult{SnapshotMs: time.Since(start).Milliseconds(), DisksSynced: synced, CPUMs: cpuMs, MemoryAnonBytes: mem.AnonBytes, MemoryFileBytes: mem.FileBytes}, nil
	}
	memBytes := vm.FileSize(filepath.Join(sb.root, firecracker.MemPath))
	sb.mu.Lock()
	// The snapshot read every page, so a warm restore's memory is all on
	// the node now, and its disks were settled above.
	memoryLoaded := sb.memoryPending || sb.disksPending
	sb.memoryPending, sb.disksPending = false, false
	sb.meta.State = protocol.StatePaused
	sb.meta.MemoryTracked = false
	sb.meta.Generation++
	sb.meta.FirecrackerVersion = m.cfg.FirecrackerVersion
	sb.meta.DisksSynced = synced
	sb.meta.PausedCPUMs = cpuMs
	sb.meta.Error = ""
	err = sb.meta.Save(sb.root)
	sb.mu.Unlock()
	if err != nil {
		return res, err
	}
	m.refreshGauges()
	if memoryLoaded {
		m.events(protocol.Event{Type: protocol.FrameEvent, Event: protocol.EventMemoryLoaded, SandboxID: id})
	}
	m.log.Info("sandbox paused", "sandbox", id, "snapshot", time.Since(start), "mem_bytes", memBytes, "generation", meta.Generation+1, "snapshot_type", string(snapshotType), "snapshot_write", written)
	return protocol.PauseResult{SnapshotMs: time.Since(start).Milliseconds(), MemBytes: memBytes, DisksSynced: synced, CPUMs: cpuMs, MemoryAnonBytes: mem.AnonBytes, MemoryFileBytes: mem.FileBytes}, nil
}

// snapshotBase prepares memNew for the pause's snapshot and says which kind
// to take. A VM restored with dirty-page tracking from the jail's mem gets a
// reflink of that file, which Firecracker merges its Diff into (it merges
// into an existing memory file of the guest's size), so only the pages the
// guest changed since its restore are written. Anything else, or a clone
// that fails, takes a Full snapshot over a fresh file.
func (m *Manager) snapshotBase(sb *Sandbox, memNew string) firecracker.SnapshotType {
	sb.mu.Lock()
	tracked, slot, id := sb.meta.MemoryTracked, sb.meta.Slot, sb.meta.ID
	sb.mu.Unlock()
	_ = os.Remove(memNew)
	if !tracked {
		return firecracker.SnapshotFull
	}
	uid := m.cfg.UIDBase + slot
	err := m.cloneFile(filepath.Join(sb.root, firecracker.MemPath), memNew)
	if err == nil {
		// The base may be the template's root-owned memfile; the jailed
		// Firecracker writes the clone.
		err = os.Chmod(memNew, 0o600)
	}
	if err == nil {
		err = vm.Chown(memNew, uid, uid)
	}
	if err != nil {
		_ = os.Remove(memNew)
		m.log.Warn("cloning the memory image for a diff snapshot failed; taking a full one", "sandbox", id, "error", err)
		return firecracker.SnapshotFull
	}
	return firecracker.SnapshotDiff
}

func (m *Manager) Delete(ctx context.Context, id string) (err error) {
	defer func() { m.metrics.observe(protocol.OpDelete, err) }()
	if err := vm.ValidateID(id); err != nil {
		return err
	}
	sb, err := m.get(id)
	if errors.Is(err, ErrNotFound) {
		// Deleting what the node does not hold succeeds: the server may be
		// cleaning up after a lost create or a sandbox the node already
		// dropped. Remove anything left on disk under that id.
		_ = m.net.Teardown(context.Background(), m.namespace(id), -1)
		if err := os.RemoveAll(vm.JailDir(m.cfg.JailBase, id)); err != nil {
			return err
		}
		m.log.Info("delete of an unknown sandbox", "sandbox", id)
		return nil
	}
	if err != nil {
		return err
	}
	sb.interruptArchive()
	sb.opMu.Lock()
	defer sb.opMu.Unlock()
	if !m.current(id, sb) {
		// A concurrent delete or a failed create removed it while this
		// call waited, and released its slot.
		return nil
	}
	sb.mu.Lock()
	meta := sb.meta
	inst := sb.inst
	// Invalidate watch, but retain the instance until death is confirmed.
	// A failed kill must not make the next delete mistake a live VM for nil.
	sb.epoch++
	sb.dropAgent()
	sb.meta.State = protocol.StateError
	sb.meta.Error = "deletion pending"
	sb.mu.Unlock()
	cleanupCtx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	// Network removal and process exit are independent. Await both before
	// removing disks or releasing the slot; a used VM is never pooled.
	networkDone := make(chan error, 1)
	go func() {
		started := time.Now()
		err := m.net.Teardown(cleanupCtx, m.namespace(id), meta.Slot)
		m.observePhase("network_teardown", started)
		networkDone <- err
	}()
	started := time.Now()
	var killErr error
	if inst != nil {
		killErr = inst.Kill(cleanupCtx)
	}
	m.observePhase("kill", started)
	networkErr := <-networkDone
	if killErr != nil || networkErr != nil {
		return errors.Join(killErr, networkErr)
	}
	sb.mu.Lock()
	sb.inst = nil
	sb.mu.Unlock()
	m.dropLazyDisks(sb)
	m.releaseCgroup(id)
	started = time.Now()
	if err := os.RemoveAll(vm.JailDir(m.cfg.JailBase, id)); err != nil {
		return err
	}
	m.observePhase("remove_files", started)
	if meta.Slot >= 0 {
		m.slots.Release(meta.Slot)
		sb.mu.Lock()
		sb.meta.Slot = -1
		sb.mu.Unlock()
	}
	m.mu.Lock()
	if m.sandboxes[id] == sb {
		delete(m.sandboxes, id)
	}
	m.mu.Unlock()
	m.refreshGauges()
	m.log.Info("sandbox deleted", "sandbox", id)
	return nil
}

// installSnapshot moves a freshly written memory image and snapshot into
// place.
func (m *Manager) installSnapshot(sb *Sandbox, memNew, snapNew string) error {
	if err := vm.Rename(memNew, filepath.Join(sb.root, firecracker.MemPath)); err != nil {
		_ = os.Remove(memNew)
		_ = os.Remove(snapNew)
		return err
	}
	if err := vm.Rename(snapNew, filepath.Join(sb.root, firecracker.SnapshotPath)); err != nil {
		_ = os.Remove(snapNew)
		return err
	}
	return nil
}

// markDied moves a sandbox whose VM can no longer be trusted to the error
// state, as watch does for an unexpected exit, and tells the server.
func (m *Manager) markDied(sb *Sandbox, reason, cause string) {
	sb.mu.Lock()
	sb.inst = nil
	sb.dropAgent()
	sb.meta.State = protocol.StateError
	sb.meta.Error = reason
	meta := sb.meta
	_ = sb.meta.Save(sb.root)
	sb.mu.Unlock()
	m.log.Error("sandbox died", "sandbox", meta.ID, "reason", reason, "cause", cause)
	m.metrics.died(cause)
	_ = m.net.Teardown(context.Background(), m.namespace(meta.ID), meta.Slot)
	m.refreshGauges()
	m.events(protocol.Event{Type: protocol.FrameEvent, Event: protocol.EventSandboxDied, SandboxID: meta.ID, Reason: reason})
}

// wedgedAPITimeout is how long a pause waits for Firecracker to stop its
// vCPUs, which takes milliseconds. Firecracker's main thread serves its API
// and vsock, so one that does not answer is stuck: on 2026-12-19 two
// production VMs waited in the kernel on a userfaultfd event for hours, and
// the server retried their pauses every 2.5 minutes until a rollout killed
// them. A variable so tests do not wait it out.
var wedgedAPITimeout = time.Minute

// killWedged kills a VM whose Firecracker stopped answering and moves its
// sandbox to the error the server recovers on its next use (vmExitedReason):
// the guest loses its processes and unflushed writes, as in a crash, and
// cold boots on its own disks. Left running, it could neither pause nor
// serve anything until a daemon restart killed it the same way.
func (m *Manager) killWedged(sb *Sandbox, inst vm.Instance, what string) {
	sb.mu.Lock()
	id := sb.meta.ID
	sb.mu.Unlock()
	m.logStall("firecracker stopped answering", id, inst.PID())
	sb.detach()
	killCtx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	if err := inst.Kill(killCtx); err != nil {
		m.markDied(sb, fmt.Sprintf("%s, and firecracker did not die: %v", what, err), "unusable")
		return
	}
	m.releaseCgroup(id)
	m.markDied(sb, fmt.Sprintf("%s: killed by sandboxd after %s", vmExitedReason, what), "wedged")
}

// dropAgent forgets the guest connection and closes a prewarmed one. The
// caller holds sb.mu.
func (sb *Sandbox) dropAgent() {
	if spare, ok := sb.agent.(interface{ CloseSpare() }); ok {
		spare.CloseSpare()
	}
	sb.agent = nil
}

// acquireAgent marks an exec in flight and returns the agent.
func (m *Manager) acquireAgent(id string) (*Sandbox, vsock.Agent, error) {
	sb, err := m.get(id)
	if err != nil {
		return nil, nil, err
	}
	sb.mu.Lock()
	defer sb.mu.Unlock()
	if sb.meta.State != protocol.StateRunning || sb.agent == nil {
		return nil, nil, fmt.Errorf("%w: %s is %s", ErrNotRunning, id, sb.meta.State)
	}
	if sb.pausing {
		return nil, nil, fmt.Errorf("%w: %s", ErrPausing, id)
	}
	sb.inflight++
	sb.fresh = false
	return sb, sb.agent, nil
}

func (sb *Sandbox) releaseAgent() {
	sb.mu.Lock()
	sb.inflight--
	sb.mu.Unlock()
}

func (m *Manager) Exec(ctx context.Context, args protocol.ExecArgs, out vsock.OutputFunc) (res protocol.ExecResult, err error) {
	defer func() { m.metrics.observe(protocol.OpExec, err) }()
	if len(args.Cmd) == 0 {
		return res, errors.New("exec: cmd is empty")
	}
	sb, agent, err := m.acquireAgent(args.SandboxID)
	if err != nil {
		return res, err
	}
	defer sb.releaseAgent()
	m.inputsWorkspace(ctx, sb, agent, args)
	defer m.serveBlobs(sb, args)()
	if args.TimeoutMs > 0 {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, time.Duration(args.TimeoutMs)*time.Millisecond+10*time.Second)
		defer cancel()
	}
	cwd := args.Cwd
	if cwd == "" {
		cwd = guestWorkspace
	}
	if args.CPUGuaranteeMilli > 0 && m.cgroups != nil {
		// The VM runs at its old weight when this fails; the command still runs.
		if err := m.cgroups.Reweigh(sb.meta.ID, args.CPUGuaranteeMilli); err != nil {
			m.log.Warn("reweighing the sandbox's cgroup failed", "sandbox", sb.meta.ID, "error", err)
		}
	}
	cpuBefore, cpuOK := sb.cpuTime()
	start := time.Now()
	code, err := vsock.RunProcess(ctx, agent, vsock.ExecRequest{Cmd: args.Cmd, Env: args.Env, Cwd: cwd, TimeoutMs: args.TimeoutMs}, out)
	if err != nil {
		return res, err
	}
	res = protocol.ExecResult{ExitCode: code, DurationMs: time.Since(start).Milliseconds()}
	if cpuAfter, ok := sb.cpuTime(); ok && cpuOK {
		cpuMs := (cpuAfter - cpuBefore).Milliseconds()
		res.CPUMs = &cpuMs
	}
	// An execution VM's action follows its preparation, and the VM is never
	// paused in between: open the connection the action will use now.
	if prewarmer, ok := agent.(interface{ Prewarm(context.Context) }); ok && preparesExecution(args.Cmd) {
		go func() {
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			prewarmer.Prewarm(ctx)
		}()
	}
	return res, nil
}

// cpuTime is the running VM's guest CPU time (vm.Instance.CPUTime).
func (sb *Sandbox) cpuTime() (time.Duration, bool) {
	sb.mu.Lock()
	inst := sb.inst
	sb.mu.Unlock()
	if inst == nil {
		return 0, false
	}
	return inst.CPUTime()
}

func (m *Manager) StartWorker(ctx context.Context, args protocol.StartWorkerArgs) (res protocol.StartWorkerResult, err error) {
	defer func() { m.metrics.observe(protocol.OpStartWorker, err) }()
	sb, err := m.get(args.SandboxID)
	if err != nil {
		return res, err
	}
	sb.mu.Lock()
	if sb.meta.State != protocol.StateRunning || sb.agent == nil {
		state := sb.meta.State
		sb.mu.Unlock()
		return res, fmt.Errorf("%w: %s is %s", ErrNotRunning, args.SandboxID, state)
	}
	if sb.pausing {
		sb.mu.Unlock()
		return res, fmt.Errorf("%w: %s", ErrPausing, args.SandboxID)
	}
	if sb.worker != nil {
		sb.mu.Unlock()
		return res, fmt.Errorf("%w: %s", ErrWorkerRunning, args.SandboxID)
	}
	agent, inst := sb.agent, sb.inst
	// Reserve the worker slot before the handshake so two concurrent
	// start_worker commands cannot both start one.
	run := &workerRun{started: time.Now(), done: make(chan struct{})}
	sb.worker = run
	sb.meta.FinishedWorkID = ""
	fresh := sb.fresh && sb.inflight == 0
	sb.fresh = false
	disksLoading := sb.disksPending
	meta := sb.meta
	sb.mu.Unlock()

	if disksLoading {
		args.Env = maps.Clone(args.Env)
		if args.Env == nil {
			args.Env = map[string]string{}
		}
		args.Env[protocol.DisksLoadingEnv] = "1"
	}
	log := m.log.With("sandbox", args.SandboxID, "process", "sbx-worker")
	logLines := newLineLogger(log)
	key, keyed := m.workspaceKey(meta, args.Checkout)
	prepared := keyed && fresh && m.preparedWorkspace(ctx, sb, inst, agent, key, log)
	// Served only while this worker runs: a pause waits for the worker, and
	// the exit below disarms before it frees the worker slot.
	env, disarm := m.armCheckout(inst, args, log, m.recorder(keyed && !prepared, key))
	proc, err := agent.Start(ctx, vsock.ExecRequest{Cmd: []string{m.cfg.WorkerPath}, Env: env, Cwd: guestWorkspace}, logLines.write)
	if err != nil {
		disarm()
		sb.mu.Lock()
		if sb.worker == run {
			sb.worker = nil
		}
		sb.mu.Unlock()
		close(run.done)
		return res, fmt.Errorf("starting worker: %w", err)
	}
	run.proc = proc
	if m.metrics != nil {
		m.metrics.Workers.Inc()
	}
	log.Info("worker started", "exec_id", proc.ID(), "env_keys", len(args.Env))
	go func() {
		code, waitErr := proc.Wait(context.Background())
		disarm()
		logLines.flush()
		duration := time.Since(run.started)
		sb.mu.Lock()
		if sb.worker == run {
			sb.worker = nil
			// In memory only: the pause or handover after a shutdown's
			// StopWorker saves it, and a live daemon emits the event below.
			sb.meta.FinishedWorkID = args.WorkID
		}
		sb.mu.Unlock()
		close(run.done)
		if m.metrics != nil {
			m.metrics.Workers.Dec()
		}
		event := protocol.Event{Type: protocol.FrameEvent, Event: protocol.EventWorkerExited, SandboxID: args.SandboxID, WorkID: args.WorkID, ExitCode: &code, DurationMs: duration.Milliseconds()}
		if waitErr != nil {
			event.Reason = waitErr.Error()
			log.Warn("worker ended abnormally", "error", waitErr, "duration", duration)
		} else {
			log.Info("worker exited", "exit_code", code, "duration", duration)
		}
		m.events(event)
	}()
	return protocol.StartWorkerResult{ExecID: proc.ID()}, nil
}

func (m *Manager) StopWorker(ctx context.Context, id string) (err error) {
	defer func() { m.metrics.observe(protocol.OpStopWorker, err) }()
	sb, err := m.get(id)
	if err != nil {
		return err
	}
	sb.mu.Lock()
	run := sb.worker
	sb.mu.Unlock()
	if run == nil || run.proc == nil {
		return fmt.Errorf("%w: %s", ErrNoWorker, id)
	}
	if err := run.proc.Signal(ctx, 15); err != nil {
		select {
		case <-run.done:
			return nil
		default:
			return fmt.Errorf("signalling worker: %w", err)
		}
	}
	select {
	case <-run.done:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	case <-time.After(m.cfg.StopWorkerGrace):
	}
	m.log.Warn("worker ignored SIGTERM, killing", "sandbox", id)
	if err := run.proc.Signal(ctx, 9); err != nil {
		return fmt.Errorf("killing worker: %w", err)
	}
	select {
	case <-run.done:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	case <-time.After(10 * time.Second):
		return errors.New("worker did not exit after SIGKILL")
	}
}

func (m *Manager) Status(ctx context.Context, id string) (protocol.SandboxInfo, error) {
	sb, err := m.get(id)
	if err != nil {
		return protocol.SandboxInfo{}, err
	}
	info := sb.info(m.cgroups)
	if info.State == protocol.StatePaused {
		info.DisksBytes = snapshotDisksBytes(sb.root)
		info.MemBytes = uint64(max(allocatedBytes(filepath.Join(sb.root, firecracker.MemPath)), 0)) //nolint:gosec // Never negative.
	}
	return info, nil
}

func (sb *Sandbox) info(cgroups *hostinfo.VMCgroups) protocol.SandboxInfo {
	sb.mu.Lock()
	info := sb.meta.Info(sb.worker != nil)
	inst := sb.inst
	sb.mu.Unlock()
	if inst != nil && info.State == protocol.StateRunning {
		if cpu, ok := inst.CPUTime(); ok {
			info.CPUMs = cpu.Milliseconds()
		}
		if mem, ok := inst.ResidentMemory(); ok {
			info.MemoryAnonBytes, info.MemoryFileBytes = mem.AnonBytes, mem.FileBytes
		}
		if current, ok := cgroups.MemoryCurrent(info.ID); ok {
			info.MemoryCurrentBytes = current
		}
	}
	return info
}

func (m *Manager) List() []protocol.SandboxInfo {
	m.mu.Lock()
	all := make([]*Sandbox, 0, len(m.sandboxes))
	for _, sb := range m.sandboxes {
		all = append(all, sb)
	}
	m.mu.Unlock()
	infos := make([]protocol.SandboxInfo, 0, len(all))
	for _, sb := range all {
		infos = append(infos, sb.info(m.cgroups))
	}
	sort.Slice(infos, func(i, j int) bool { return infos[i].ID < infos[j].ID })
	return infos
}

func (m *Manager) Templates() []protocol.TemplateInfo {
	templates, err := m.store.List()
	if err != nil {
		m.log.Warn("listing templates", "error", err)
	}
	infos := make([]protocol.TemplateInfo, 0, len(templates))
	for _, t := range templates {
		shapes := []string{}
		for _, s := range t.ReadyShapes() {
			shapes = append(shapes, s.String())
		}
		info := protocol.TemplateInfo{Name: t.Name, Tag: t.Tag, Ready: true, Shapes: shapes, RootfsBytes: vm.FileSize(t.Rootfs())}
		// Only a guest booted through the tools drive runs binaries that do
		// not come from its rootfs, so only then does the source say which
		// disk snapshots a create of this template can take. A remote
		// execution worker reports it anyway, for the server to pin actions to.
		if m.cfg.ReportRootfsSource || m.cfg.ToolsDrive && t.HasTools() {
			info.RootfsSource = t.RootfsSource()
		}
		infos = append(infos, info)
	}
	return infos
}

// InstallTemplate installs a template tag from its image when the node lacks
// it. The server sends it before a create that names a template the node does
// not report, so the download never runs inside a create's deadline.
func (m *Manager) InstallTemplate(ctx context.Context, args protocol.InstallTemplateArgs) (protocol.InstallTemplateResult, error) {
	if m.installer == nil {
		return protocol.InstallTemplateResult{}, errors.New("this daemon does not install templates")
	}
	if args.Name == "" || args.Tag == "" || (args.Image == "") == (args.Artifact == nil) {
		return protocol.InstallTemplateResult{}, errors.New("install_template needs a name, a tag and either an image or an artifact")
	}
	if args.Name == m.cfg.DefaultTemplate {
		return protocol.InstallTemplateResult{}, fmt.Errorf("the default template %q is installed by its DaemonSet", args.Name)
	}
	start := time.Now()
	var (
		tmpl      template.Template
		installed bool
		err       error
		// source is what the logs name: never the artifact's URL.
		source = args.Image
	)
	if args.Artifact != nil {
		source = "artifact sha256:" + args.Artifact.SHA256
		// Account images boot with the guest binaries the node's default
		// template ships, like disk snapshots of an older tag.
		var boot template.Template
		boot, err = m.store.Resolve(m.cfg.DefaultTemplate, m.DefaultTemplateTag())
		if err == nil {
			tmpl, installed, err = m.installer.EnsureArtifact(ctx, args.Name, args.Tag,
				template.Artifact{URL: args.Artifact.URL, SHA256: args.Artifact.SHA256}, boot, args.RootfsBytes)
		}
	} else {
		tmpl, installed, err = m.installer.Ensure(ctx, args.Name, args.Tag, args.Image, args.RootfsBytes)
	}
	if err != nil {
		m.log.Warn("template install failed", "template", args.Name, "tag", args.Tag, "source", source, "error", err)
		return protocol.InstallTemplateResult{}, err
	}
	res := protocol.InstallTemplateResult{Installed: installed, RootfsBytes: vm.FileSize(tmpl.Rootfs()), DurationMs: time.Since(start).Milliseconds()}
	if installed {
		m.log.Info("template installed", "template", args.Name, "tag", args.Tag, "source", source, "rootfs_bytes", res.RootfsBytes, "duration", time.Since(start))
	}
	return res, nil
}

// BuildTemplate builds a shape snapshot on demand (admin API, prebuild).
func (m *Manager) BuildTemplate(ctx context.Context, name, tag string, shape template.Shape) error {
	if !m.shapeAllowed(shape) {
		return fmt.Errorf("%w: %s", ErrShape, shape)
	}
	tmpl, err := m.resolveTemplate(name, tag)
	if err != nil {
		return err
	}
	_, err = m.builder.Ensure(ctx, tmpl, shape)
	return err
}

func (m *Manager) refreshGauges() {
	if m.metrics == nil {
		return
	}
	counts := map[string]int{protocol.StateRunning: 0, protocol.StatePaused: 0, protocol.StateError: 0, "creating": 0}
	m.mu.Lock()
	for _, sb := range m.sandboxes {
		sb.mu.Lock()
		counts[sb.meta.State]++
		sb.mu.Unlock()
	}
	m.mu.Unlock()
	for state, n := range counts {
		m.metrics.Sandboxes.WithLabelValues(state).Set(float64(n))
	}
}

// Recover rebuilds the registry from the jail directories after a restart.
// A sandbox recorded as running lost its VM, so it is downgraded to paused
// when its snapshot files exist and to error otherwise, unless the previous
// daemon handed it over and the vmm container still holds that very
// process: the daemon then attaches it and it stays running (step 2b).
// Directories without metadata (a create or template build the restart
// interrupted) are removed, as are stale namespaces and the VMs vmm holds
// that no sandbox claims.
func (m *Manager) Recover(ctx context.Context) error {
	m.removePartialDiskSnapshots()
	m.removePartialCacheImages()
	attacher, _ := m.launcher.(vm.Attacher)
	held := map[string]vm.VMMVM{}
	if attacher != nil {
		vms, err := attacher.List(ctx)
		if err != nil {
			m.log.Warn("listing the VMs vmm holds; handed-over sandboxes cold boot", "error", err)
		}
		for _, v := range vms {
			held[v.ID] = v
		}
	}
	var handedOver []*Sandbox
	base := filepath.Join(m.cfg.JailBase, "firecracker")
	entries, err := os.ReadDir(base)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		dir := filepath.Join(base, e.Name())
		root := filepath.Join(dir, "root")
		meta, err := LoadMetadata(root)
		if err != nil {
			m.log.Warn("removing jail directory without metadata", "dir", dir, "error", err)
			if rmErr := os.RemoveAll(dir); rmErr != nil {
				return rmErr
			}
			continue
		}
		if meta.ID != e.Name() {
			m.log.Warn("removing jail directory whose metadata id does not match", "dir", dir, "id", meta.ID)
			_ = os.RemoveAll(dir)
			continue
		}
		for _, stale := range []string{"mem.new", "snapshot.new"} {
			_ = os.Remove(filepath.Join(root, stale))
		}
		if meta.Slot >= 0 {
			if err := m.slots.Reserve(meta.Slot); err != nil {
				meta.State = protocol.StateError
				meta.Error = fmt.Sprintf("slot %d: %v", meta.Slot, err)
			}
		}
		hasDisks := vm.Exists(filepath.Join(root, firecracker.RootfsPath)) && vm.Exists(filepath.Join(root, firecracker.WorkspacePath)) && vm.Exists(filepath.Join(root, firecracker.KernelPath))
		for _, name := range lazyDiskNames {
			// A previous daemon's mount over a disk being restored.
			lazydisk.Unmount(filepath.Join(root, name))
			if vm.Exists(filepath.Join(root, name+lazyDiskSuffix)) {
				// Its disks were still arriving from its archive, which the
				// server restores again.
				meta.State = protocol.StateError
				meta.Error = "daemon restarted while the sandbox's disks were still loading from its archive"
			}
		}
		switch meta.State {
		case protocol.StatePaused:
			if !meta.ColdBoot && meta.FirecrackerVersion != m.cfg.FirecrackerVersion && hasDisks {
				m.log.Warn("sandbox memory image was written by another Firecracker version; it will cold boot on its next resume", "sandbox", meta.ID, "image_version", meta.FirecrackerVersion, "firecracker", m.cfg.FirecrackerVersion)
				meta.ColdBoot = true
			}
		case protocol.StateError:
		default:
			if h := meta.Handover; h != nil && hasDisks && meta.Error == "" {
				if v, ok := held[meta.ID]; ok && !v.Exited && v.PID == h.PID && v.Start == h.Start {
					sb := &Sandbox{root: root, meta: meta}
					m.mu.Lock()
					m.sandboxes[meta.ID] = sb
					m.mu.Unlock()
					handedOver = append(handedOver, sb)
					continue
				}
				m.log.Warn("the sandbox's handed-over VM is gone; it will cold boot on its next resume", "sandbox", meta.ID, "pid", h.PID)
			}
			meta.Handover = nil
			// The VM was running when the daemon stopped, so its disks have
			// moved on since whatever memory image is on disk; restoring that
			// image against them would hand the guest a stale page cache and
			// journal. The sandbox comes back with a cold boot instead.
			if hasDisks {
				m.log.Warn("sandbox was running when the daemon stopped; it will cold boot on its next resume", "sandbox", meta.ID, "generation", meta.Generation)
				meta.State = protocol.StatePaused
				meta.ColdBoot = true
				meta.Error = ""
				// Nothing read its CPU time as it stopped; an earlier
				// pause's reading would bill the wrong interval.
				meta.PausedCPUMs = 0
			} else {
				meta.State = protocol.StateError
				meta.Error = "daemon restarted while running and the sandbox disks are missing"
			}
		}
		if err := meta.Save(root); err != nil {
			return err
		}
		sb := &Sandbox{root: root, meta: meta}
		m.mu.Lock()
		m.sandboxes[meta.ID] = sb
		m.mu.Unlock()
		m.log.Info("recovered sandbox", "sandbox", meta.ID, "state", meta.State, "slot", meta.Slot)
	}
	adopted, adoptedNS := map[string]bool{}, map[string]bool{}
	for _, sb := range handedOver {
		if err := m.adopt(ctx, sb, attacher); err != nil {
			m.lostHandover(sb, err)
			continue
		}
		adopted[sb.meta.ID] = true
		adoptedNS[m.namespace(sb.meta.ID)] = true
	}
	// A VM no sandbox claims (its metadata moved on, or its adoption
	// failed and killed it already) must not run on beside the sandbox's
	// next spawn.
	for id, v := range held {
		if adopted[id] || v.Exited {
			continue
		}
		if inst, err := attacher.Attach(ctx, vm.Spec{ID: id, JailBase: m.cfg.JailBase}, v.PID); err == nil {
			m.log.Warn("killing a VM vmm holds that no sandbox claims", "sandbox", id, "pid", v.PID)
			killCtx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
			_ = inst.Kill(killCtx)
			cancel()
		}
	}
	namespaces, err := m.net.Namespaces(ctx)
	if err != nil {
		m.log.Warn("listing network namespaces", "error", err)
	}
	for _, ns := range namespaces {
		if !strings.HasPrefix(ns, "sbx-") || adoptedNS[ns] {
			continue
		}
		if err := m.net.Teardown(ctx, ns, -1); err != nil {
			m.log.Warn("tearing down stale namespace", "netns", ns, "error", err)
		}
	}
	m.refreshGauges()
	return nil
}

// Shutdown pauses every running sandbox within the deadline so a daemon
// restart restores memory rather than cold booting. A running worker is
// stopped first: its SIGTERM handler force-stops the work item, and
// Anthropic re-queues the session on its next event. Sandboxes that cannot
// be paused in time stay running and are marked for a cold boot on
// recovery.
func (m *Manager) Shutdown(ctx context.Context) {
	// A terminal or port admitted but not yet opened would refuse the pause.
	m.ptys.drop()
	m.ports.drop()
	m.stopAll(ctx, func(id string) {
		// Synced, so the paused sandbox can be archived or saved without its
		// memory image, like any other pause.
		if _, err := m.PauseWith(ctx, protocol.PauseArgs{SandboxID: id, SyncDisks: true}); err != nil {
			m.log.Error("pausing sandbox on shutdown", "sandbox", id, "error", err)
		}
	})
}

// stopAll stops each running sandbox's worker and then runs stop for it,
// concurrently, until ctx expires.
func (m *Manager) stopAll(ctx context.Context, stop func(id string)) {
	var wg sync.WaitGroup
	for _, info := range m.List() {
		if info.State != protocol.StateRunning {
			continue
		}
		wg.Add(1)
		go func(id string, workerRunning bool) {
			defer wg.Done()
			if workerRunning {
				if err := m.StopWorker(ctx, id); err != nil && !errors.Is(err, ErrNoWorker) {
					m.log.Error("stopping worker on shutdown", "sandbox", id, "error", err)
					return
				}
			}
			stop(id)
		}(info.ID, info.WorkerRunning)
	}
	done := make(chan struct{})
	go func() {
		wg.Wait()
		close(done)
	}()
	select {
	case <-done:
	case <-ctx.Done():
		m.log.Warn("shutdown deadline reached with pauses still in flight")
	}
}

// adopt attaches the VM the previous daemon handed over and rebuilds what
// this process holds for it: the Firecracker API, the guest agent, the
// network namespace's name and the exit watch. It checks the process is
// that sandbox's running VM first; on any failure the VM is killed.
func (m *Manager) adopt(ctx context.Context, sb *Sandbox, attacher vm.Attacher) error {
	meta := sb.meta
	inst, err := attacher.Attach(ctx, m.vmSpec(meta), meta.Handover.PID)
	if err != nil {
		return fmt.Errorf("attaching pid %d: %w", meta.Handover.PID, err)
	}
	fail := func(err error) error {
		killCtx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		_ = inst.Kill(killCtx)
		return err
	}
	if h, ok := inst.(vm.Handoff); ok && h.Start() != meta.Handover.Start {
		return fail(fmt.Errorf("pid %d started at %d, not %d", inst.PID(), h.Start(), meta.Handover.Start))
	}
	checkCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	info, err := inst.API().Info(checkCtx)
	if err != nil {
		return fail(fmt.Errorf("firecracker api: %w", err))
	}
	if info.ID != meta.ID || info.State != "Running" {
		return fail(fmt.Errorf("firecracker answers as %q in state %q", info.ID, info.State))
	}
	if err := m.net.Adopt(checkCtx, m.namespace(meta.ID), inst.PID()); err != nil {
		return fail(fmt.Errorf("naming the network namespace: %w", err))
	}
	if err := m.net.SetEgress(checkCtx, m.namespace(meta.ID), meta.Slot, meta.Egress, nil); err != nil {
		return fail(fmt.Errorf("egress policy: %w", err))
	}
	agent := m.agent(inst.VsockPath())
	if _, err := agent.Ping(checkCtx); err != nil {
		return fail(fmt.Errorf("guest agent: %w", err))
	}
	// How far the previous daemon re-inflated this process is unknown, so
	// one mapped from a memory file is not re-inflated again until its next
	// pause. One with anonymous memory, as the previous daemon recorded, has
	// no budget to keep.
	budget := 0
	if meta.MemoryAnonymous {
		budget = -1
	}
	m.holdBalloon(checkCtx, inst.API(), meta, budget)
	sb.mu.Lock()
	sb.epoch++
	epoch := sb.epoch
	sb.inst, sb.agent = inst, agent
	sb.reinflatedMiB = reinflateBudgetMiB
	sb.meta.Handover = nil
	// The previous daemon may have asked for a snapshot it never
	// installed, which cleared the dirty log a Diff relies on (a daemon
	// before this check kept MemoryTracked through that). Without knowing,
	// the first pause takes a Full snapshot.
	sb.meta.MemoryTracked = false
	err = sb.meta.Save(sb.root)
	sb.mu.Unlock()
	go m.watch(sb, inst, epoch)
	if err != nil {
		m.log.Error("saving a re-attached sandbox's metadata", "sandbox", meta.ID, "error", err)
	}
	m.log.Info("sandbox re-attached", "sandbox", meta.ID, "pid", inst.PID(), "slot", meta.Slot)
	return nil
}

// lostHandover is recovery's cold-boot path for a handed-over sandbox whose
// VM could not be attached.
func (m *Manager) lostHandover(sb *Sandbox, cause error) {
	sb.mu.Lock()
	sb.meta.Handover = nil
	sb.meta.State = protocol.StatePaused
	sb.meta.ColdBoot = true
	sb.meta.PausedCPUMs = 0
	meta := sb.meta
	err := sb.meta.Save(sb.root)
	sb.mu.Unlock()
	m.log.Warn("re-attaching a handed-over sandbox failed; it will cold boot on its next resume", "sandbox", meta.ID, "error", cause)
	if err != nil {
		m.log.Error("saving the sandbox's metadata", "sandbox", meta.ID, "error", err)
	}
	m.releaseCgroup(meta.ID)
	_ = m.net.Teardown(context.Background(), m.namespace(meta.ID), meta.Slot)
}

// Handover is Shutdown for an in-place upgrade of the daemon's container
// (step 2b): each running sandbox stays running in the vmm container,
// recorded for the next daemon to attach, instead of pausing. Its running
// worker is stopped first, as on Shutdown, since the worker's exec stream
// ends with this process. So does the memory server of a warm restore and
// the lazy mounts of disks still arriving from an archive: a sandbox that
// depends on either, or that vmm will not keep, is paused as Shutdown
// pauses it.
func (m *Manager) Handover(ctx context.Context) {
	m.stopAll(ctx, func(id string) {
		if m.handOver(ctx, id) {
			return
		}
		if _, err := m.PauseWith(ctx, protocol.PauseArgs{SandboxID: id, SyncDisks: true}); err != nil {
			m.log.Error("pausing sandbox on shutdown", "sandbox", id, "error", err)
		}
	})
}

// HandoverBlocked counts the running sandboxes a handover would pause:
// those whose disks still arrive through the daemon's mounts (minutes after
// a restore) and those whose guest memory the daemon still serves (seconds
// to a minute after a warm restore from an archive).
func (m *Manager) HandoverBlocked() (lazyDisks, memoryServed int) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for _, sb := range m.sandboxes {
		sb.mu.Lock()
		if sb.meta.State == protocol.StateRunning && sb.inst != nil {
			if sb.lazy != nil {
				lazyDisks++
			}
			if sb.memoryServed == sb.inst {
				memoryServed++
			}
		}
		sb.mu.Unlock()
	}
	return lazyDisks, memoryServed
}

// handOver detaches the sandbox's VM and records it, reporting whether
// nothing is left to do for it (handed over, or no longer running).
func (m *Manager) handOver(ctx context.Context, id string) bool {
	sb, err := m.get(id)
	if err != nil {
		return true
	}
	sb.opMu.Lock()
	defer sb.opMu.Unlock()
	if !m.current(id, sb) {
		return true
	}
	sb.mu.Lock()
	if sb.meta.State != protocol.StateRunning || sb.inst == nil {
		sb.mu.Unlock()
		return true
	}
	inst := sb.inst
	h, ok := inst.(vm.Handoff)
	if !ok || sb.lazy != nil || sb.memoryServed == inst {
		sb.mu.Unlock()
		return false
	}
	// The detach ends the instance on this side; watch must not take that
	// for the VM's death.
	sb.epoch++
	sb.mu.Unlock()
	if err := h.Detach(ctx); err != nil {
		m.log.Warn("vmm did not keep the sandbox; pausing it", "sandbox", id, "error", err)
		sb.mu.Lock()
		sb.epoch++
		epoch := sb.epoch
		sb.mu.Unlock()
		go m.watch(sb, inst, epoch)
		return false
	}
	sb.mu.Lock()
	sb.inst = nil
	sb.dropAgent()
	sb.meta.Handover = &Handover{PID: inst.PID(), Start: h.Start()}
	err = sb.meta.Save(sb.root)
	sb.mu.Unlock()
	if err != nil {
		// The next daemon finds no record, cold boots the sandbox and kills
		// the VM vmm keeps.
		m.log.Error("recording the handed-over sandbox", "sandbox", id, "error", err)
		return true
	}
	m.log.Info("sandbox handed over to the next daemon", "sandbox", id, "pid", inst.PID())
	return true
}

// lineLogger writes guest stdout/stderr to the daemon log one line at a
// time. The guest is untrusted, so lines are cut at maxLineBytes and a run
// logs at most maxLoggedLines before it is silenced.
type lineLogger struct {
	mu         sync.Mutex
	log        *slog.Logger
	bufs       map[string][]byte
	lines      int
	suppressed bool
}

const (
	maxLineBytes   = 4 * 1024
	maxLoggedLines = 5000
)

func newLineLogger(log *slog.Logger) *lineLogger {
	return &lineLogger{log: log, bufs: map[string][]byte{}}
}

func (l *lineLogger) emit(stream string, line []byte) {
	if l.suppressed {
		return
	}
	if l.lines >= maxLoggedLines {
		l.suppressed = true
		l.log.Warn("guest output exceeded the logging limit; further lines are dropped", "lines", l.lines)
		return
	}
	l.lines++
	if len(line) > maxLineBytes {
		line = line[:maxLineBytes]
	}
	l.log.Info("guest output", "stream", stream, "line", string(line))
}

func (l *lineLogger) write(stream string, data []byte) {
	l.mu.Lock()
	defer l.mu.Unlock()
	buf := append(l.bufs[stream], data...)
	for {
		idx := bytes.IndexByte(buf, '\n')
		if idx < 0 {
			break
		}
		l.emit(stream, buf[:idx])
		buf = buf[idx+1:]
	}
	if len(buf) > maxLineBytes {
		l.emit(stream, buf)
		buf = nil
	}
	l.bufs[stream] = buf
}

func (l *lineLogger) flush() {
	l.mu.Lock()
	defer l.mu.Unlock()
	for stream, buf := range l.bufs {
		if len(buf) > 0 {
			l.emit(stream, buf)
		}
		delete(l.bufs, stream)
	}
}

// Phase names are fixed at call sites; sandbox IDs never become metric labels.
func (m *Manager) observePhase(phase string, started time.Time) {
	duration := time.Since(started)
	if m.metrics != nil {
		m.metrics.Phases.WithLabelValues(phase).Observe(duration.Seconds())
	}
	m.log.Debug("sandbox lifecycle phase", "phase", phase, "duration", duration)
}

func preparesExecution(cmd []string) bool {
	return len(cmd) == 3 && cmd[0] == "/usr/local/bin/sbx-executor" && cmd[1] == "--prepare-cas"
}
