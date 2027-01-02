// Package macosandbox owns persistent macOS sandbox VMs on one Kubernetes Node.
// Journals and execution Pods survive control-plane and kubelet restarts. A
// paused resident keeps its Pod and full charge until a checkpoint is fenced.
package macosandbox

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"sync"
	"sync/atomic"
	"time"

	"github.com/google/uuid"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
	"k8s.io/apimachinery/pkg/types"
)

var ErrCapacity = errors.New("macOS sandbox capacity unavailable")

// ErrVMLost is a VM the runtime proved has no process and no checkpoint. It
// holds no CPU or memory and can never resume; only a delete remains.
var ErrVMLost = errors.New("cold-boot fallback refused")

// Runtime must fence its process before Save or Delete succeeds. Recover must
// never cold boot or accept an old checkpoint for a disk that has since run.
type Runtime interface {
	Create(context.Context, *Record) error
	// Warm boots a VM no sandbox owns yet; Claim finishes one for its
	// sandbox. Create is Warm followed by Claim.
	Warm(context.Context, *Record) error
	Claim(context.Context, *Record) error
	Busy(context.Context, *Record) (bool, error)
	Resume(context.Context, *Record) error
	// Pause with force skips the guest's busy check.
	Pause(ctx context.Context, r *Record, force bool) error
	Save(context.Context, *Record) error
	// Shutdown resumes a resident paused VM, shuts its guest down cleanly
	// and waits for its process to exit, leaving no checkpoint.
	Shutdown(context.Context, *Record) error
	// SaveDisks copies a fenced VM's disks into a disk snapshot, which
	// creates with FromDiskSnapshot clone; DeleteDisks removes one.
	SaveDisks(context.Context, *Record, string) (protocol.DiskSnapshotInfo, error)
	DeleteDisks(context.Context, string) error
	DiskSnapshots() ([]protocol.DiskSnapshotInfo, error)
	// ArchiveDisks uploads a disk snapshot for other hosts; CopyDisks fills
	// one from such an upload. Neither touches a VM.
	ArchiveDisks(context.Context, protocol.ArchiveDisksArgs) (protocol.ArchiveResult, error)
	CopyDisks(context.Context, protocol.CopyDisksArgs) (protocol.DiskSnapshotInfo, error)
	Delete(context.Context, *Record) error
	// Stop ends a VM's process without a checkpoint and keeps its disk.
	Stop(context.Context, *Record) error
	Recover(context.Context, *Record) error
	// Archive uploads an evicted sandbox's disk; it changes nothing on the host.
	Archive(context.Context, *Record, protocol.ArchiveArgs) (protocol.ArchiveResult, error)
	Exec(context.Context, *Record, protocol.ExecArgs, func(protocol.Stream)) (protocol.ExecResult, error)
	Worker(context.Context, *Record, string, map[string]string) (WorkerStatus, error)
	GuestLoad(context.Context, *Record) (GuestLoad, error)
	// CaptureFrozen saves what the host can see of a VM whose guest stopped
	// answering, and returns the file it wrote.
	CaptureFrozen(context.Context, *Record) (string, error)
}

// GuestLoad is one sample of a running guest.
type GuestLoad struct {
	// CPUPermille is the recent CPU use of the guest's sandbox user, in
	// thousandths of one core.
	CPUPermille int64
	// Memory is the guest's memory pressure, swap and load as sysctl prints
	// them, empty on Linux.
	Memory string
}

type WorkerStatus struct {
	Running  bool   `json:"running"`
	ID       string `json:"id"`
	ExitCode int    `json:"exit_code"`
}

// Capacity owns durable Kubernetes reservations. Release requires an already
// fenced VM; a failed API write retains the Pod and is retried during recovery.
type Capacity interface {
	Reserve(context.Context, *Record) error
	Allow(context.Context, *Record) error
	Release(context.Context, *Record) error
	// Transfer moves a warm Pod's charge to the sandbox's execution
	// reservation: the reservation exists before the warm Pod is deleted.
	Transfer(ctx context.Context, r *Record, namespace, name string, uid types.UID) error
}

type Record struct {
	protocol.CreateArgs
	NodeUID     string `json:"node_uid"`
	State       string `json:"state"`
	Resident    bool   `json:"resident"`
	Instance    string `json:"instance,omitempty"`
	RuntimePath string `json:"runtime_path,omitempty"`
	ToolsPath   string `json:"tools_path,omitempty"`
	PID         int    `json:"pid,omitempty"`
	WorkerID    string `json:"worker_id,omitempty"`
	// HoldID is detached guest work the host cannot observe, such as an Amp
	// Orb's turn. It protects the running VM from idle eviction until a pause
	// or a release with the same ID, or until HoldUntil when that is set.
	HoldID    string    `json:"hold_id,omitempty"`
	HoldUntil time.Time `json:"hold_until"`
	// HoldIssuedMs is the server's issue time of the newest hold that
	// reached the sandbox; an older one arriving late is dropped, so a lease
	// sent off the request path cannot replace the next command's hold.
	HoldIssuedMs   int64     `json:"hold_issued_ms,omitempty"`
	FinishedWorkID string    `json:"finished_work_id,omitempty"`
	IdleAt         time.Time `json:"idle_at"`
	CreatedAt      time.Time `json:"created_at"`
	Error          string    `json:"error,omitempty"`
	// Operation is persisted before side effects. Uncertain saves/restores are
	// reconciled against the runtime, never optimistically released.
	Operation string `json:"operation,omitempty"`
	// VM names a claimed warm VM (`sbw-<pod UID>`), which keeps the name and
	// env share it booted with. Cold-created sandboxes leave it empty.
	VM string `json:"vm,omitempty"`
	// WorkspaceVolumeGB is the quota of the workspace volume the VM already
	// has, 0 before it has one. Warm VMs add it before a sandbox claims them.
	WorkspaceVolumeGB int `json:"workspace_volume_gb,omitempty"`
	// CheckoutShare is the VM's checkout share, bound when it first boots, or
	// empty for a VM that booted without one (checkout.go).
	CheckoutShare string `json:"checkout_share,omitempty"`
	// Checkout is the grant of the session whose export the host takes at the
	// VM's next fence.
	Checkout *protocol.CheckoutGrant `json:"checkout,omitempty"`
	// DisksSynced: the guest flushed its file systems to disk right before the
	// VM last stopped running, so its disk files alone hold what it wrote. An
	// archive carries no checkpoint, so only such a sandbox is archived, and only
	// such a sandbox is saved as a disk snapshot.
	DisksSynced bool `json:"disks_synced,omitempty"`
	// ShutDown: a disk snapshot save shut the guest down (SaveDisks with
	// shutdown), so the VM has no checkpoint and the sandbox cannot resume.
	ShutDown bool `json:"shut_down,omitempty"`
	// FailingSince is when the sandbox's operations started failing without
	// a success since; zero while they succeed. It bounds how long a failed
	// VM holds its reservation (guestLost, stopFailingAfter).
	FailingSince time.Time `json:"failing_since,omitzero"`
	// GuestlessCheckpoint: the last checkpoint was saved without the guest
	// (guestLost). A resume whose guest then does not answer stops the VM
	// instead of running it with a dead guest until the next checkpoint.
	GuestlessCheckpoint bool `json:"guestless_checkpoint,omitempty"`
}

// A resident VM in error keeps its reservation while Reconcile retries it.
// On 2026-12-29 a macOS guest whose agent stopped answering failed every
// idle eviction's busy check, so its host held one of its two VM slots for
// days (7708a317 on larch b09). After guestLostAfter an eviction checkpoints
// without the guest (TartRuntime.Save): the VM keeps its memory and disk and
// gives its slot back. After stopFailingAfter a VM that still cannot be
// recovered is stopped, keeping its disk, as a lost one is (recover).
const (
	guestLostAfter   = 15 * time.Minute
	stopFailingAfter = time.Hour
)

func (r *Record) markFailing() {
	if r.FailingSince.IsZero() {
		r.FailingSince = time.Now().UTC()
	}
}

func (r *Record) failingFor() time.Duration {
	if r.FailingSince.IsZero() {
		return 0
	}
	return time.Since(r.FailingSince)
}

// guestLost: the sandbox has failed long enough that its guest is not
// expected to answer, so an eviction no longer asks it.
func (r *Record) guestLost() bool { return r.failingFor() >= guestLostAfter }

// Warm VMs carry their own prefix: a host restart deletes the unclaimed ones
// instead of treating them as orphaned sandboxes.
const sandboxVMPrefix, warmVMPrefix = "sbx-", "sbw-"

func (r *Record) VMName() string {
	if r.VM != "" {
		return r.VM
	}
	return sandboxVMPrefix + r.SandboxID
}

// envName is the VM's env share directory, bound when it first boots.
func (r *Record) envName() string {
	if r.VM != "" {
		return r.VM
	}
	return r.SandboxID
}

// UseRuntime makes new records start with the runtime at path. Records that
// exist keep theirs: a checkpoint resumes only with the runtime that saved it.
func (m *Manager) UseRuntime(path string) { m.runtime.Store(&path) }

func (m *Manager) runtimePath() string {
	if p := m.runtime.Load(); p != nil {
		return *p
	}
	return m.RuntimePath
}

func (r *Record) Info() protocol.SandboxInfo {
	return protocol.SandboxInfo{ID: r.SandboxID, State: r.State, Resident: r.Resident || r.Operation != "", Template: r.Template,
		TemplateTag: r.TemplateTag, VCPUs: r.VCPUs, MemoryMB: r.MemoryMB, WorkspaceGB: r.WorkspaceGB,
		Hostname: r.Hostname, WorkerRunning: r.WorkerID != "", FinishedWorkID: r.FinishedWorkID, CreatedAt: r.CreatedAt, Error: r.Error}
}

type Manager struct {
	Root, NodeUID string
	// RuntimePath is the runtime new records start with, until UseRuntime
	// replaces it (StartRuntime's background build).
	RuntimePath string
	runtime     atomic.Pointer[string]
	ToolsPath   string
	// Templates are the host's prepared templates; a create's TemplateTag
	// is its template's image.
	Templates *Templates
	published atomic.Value
	Runtime   Runtime
	Capacity  Capacity
	Emit      func(protocol.Event)
	Grace     time.Duration
	// Checkouts is nil on a host without the runner cache.
	Checkouts Checkouts
	// The same gate is used by the CI launcher. TryLock there avoids putting
	// a slow checkpoint or restore on the single Pod reconcile worker.
	Gate    sync.Mutex
	records map[string]*Record
	active  map[string]int
	// archiving cancels each sandbox's upload in progress (archive.go).
	archiving map[string]context.CancelFunc
	// Ready and booting warm VMs by Pod UID, and whether one is booting.
	warm        map[types.UID]*warmVM
	warmBooting bool
	// waiting holds the sandboxes with a call running outside the gate
	// (offGate), so Reconcile leaves them alone and Delete can cancel it.
	// reserveSlot keeps Capacity.Reserve calls one at a time, as the gate
	// did, so two creates never count each other's hold in Fits.
	waiting     map[string]*gateWait
	reserveSlot chan struct{}
	// The warm shapes reports last read per template, answered while the
	// gate is held (warmShapes).
	warmShapesMu   sync.Mutex
	lastWarmShapes map[string][]string

	cpuMu sync.Mutex
	cpu   map[string]cpuReading

	// preparing holds restores whose archived image is being pulled, before
	// the gated create records them (prepareRestore).
	preparingMu sync.Mutex
	preparing   map[string]*preparation

	// PortRelay is the host:port the server dials with a port ticket
	// (ports.go); empty disables port forwarding.
	PortRelay string
	portsMu   sync.Mutex
	ports     map[string]portTicket
	// reverse holds the connections reverse forwards announced, by the
	// random ID the host gave each, until a ticket claims them.
	reverse map[string]reverseConnection
	// sessions holds resumable connections by ID (sessions.go).
	sessions map[string]*portSession
	// ArchiveImagesFile keeps the images the server last named for its
	// archives (KeepImages) across restarts; empty keeps them in memory.
	// archiveImages holds them once read, under Gate.
	ArchiveImagesFile string
	archiveImages     []string
	archiveImagesRead bool
}

// cpuReading integrates sampled guest CPU use into a monotonic total, the
// `cpu_ms` the server compares between reports to tell an idle guest.
type cpuReading struct {
	ms int64
	at time.Time
	// samples are the guest's latest ones, and failures counts the probes that
	// failed since: a guest that stops answering is reported with both.
	samples  []string
	failures int
}

func (m *Manager) Load(ctx context.Context) error {
	m.Gate.Lock()
	defer m.Gate.Unlock()
	if m.NodeUID == "" {
		return errors.New("node UID is required")
	}
	if err := os.MkdirAll(m.Root, 0700); err != nil {
		return err
	}
	m.records = map[string]*Record{}
	m.active = map[string]int{}
	m.warm = map[types.UID]*warmVM{}
	entries, err := os.ReadDir(m.Root)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if entry.IsDir() || filepath.Ext(entry.Name()) != ".json" {
			continue
		}
		data, err := os.ReadFile(filepath.Join(m.Root, entry.Name()))
		if err != nil {
			return err
		}
		var r Record
		if err = json.Unmarshal(data, &r); err != nil {
			return fmt.Errorf("invalid sandbox journal %s: %w", entry.Name(), err)
		}
		if validID(r.SandboxID) && entry.Name() == r.SandboxID+".json" && r.NodeUID != m.NodeUID {
			// A host moved between envs, or re-registered, keeps journals bound
			// to its previous Node; the server that owns them has to archive them.
			return fmt.Errorf("sandbox journal ownership mismatch: sandbox %s belongs to Node %s, not this Node %s; operator reconciliation required", r.SandboxID, r.NodeUID, m.NodeUID)
		}
		if !validID(r.SandboxID) || entry.Name() != r.SandboxID+".json" {
			return errors.New("sandbox journal ownership mismatch; operator reconciliation required")
		}
		m.records[r.SandboxID] = &r
		if r.Operation == "delete" || r.Operation == "release" {
			m.publish()
			continue
		}
		if lost, err := m.recover(ctx, &r); err != nil {
			r.State = "error"
			r.Error = err.Error()
			r.markFailing()
		} else if lost {
			continue
		}
		// A reservation is removed only when the runtime positively recovered a
		// fenced checkpoint. Unknown/error VMs keep their previous Pod charge.
		if r.State == "paused" && !r.Resident {
			if err = m.Capacity.Release(ctx, &r); err != nil {
				return err
			}
		}
		if err = m.persist(&r); err != nil {
			return err
		}
	}
	return nil
}

// recover asks the runtime what became of an interrupted VM. A lost VM
// (ErrVMLost) gives its reservation back at once and stays in error, with its
// disk, until the server deletes it, so it neither holds a slot CI or another
// sandbox could use nor is retried on every reconcile. It reports lost=true
// once that is journaled, or when the sandbox was deleted meanwhile; any other
// failure keeps the reservation.
//
// The runtime works on a copy outside the gate: a frozen guest answers nothing
// for 30 seconds on each retry, and under the gate those retries refused every
// CI launch on larch-b09 for four days (2026-12-29 to 2027-01-02). The record
// keeps its charge meanwhile.
func (m *Manager) recover(ctx context.Context, r *Record) (bool, error) {
	recovered := *r
	deleted, err := m.offGate(ctx, r.SandboxID, func(ctx context.Context) error {
		return m.Runtime.Recover(ctx, &recovered)
	})
	if deleted {
		return true, nil
	}
	// Only what the runtime sets: a hold may have ended meanwhile.
	r.State, r.Resident, r.PID, r.Instance, r.DisksSynced = recovered.State, recovered.Resident, recovered.PID, recovered.Instance, recovered.DisksSynced
	r.GuestlessCheckpoint = recovered.GuestlessCheckpoint
	if !errors.Is(err, ErrVMLost) {
		return false, err
	}
	if releaseErr := m.Capacity.Release(ctx, r); releaseErr != nil {
		return false, errors.Join(err, releaseErr)
	}
	slog.Warn("a macOS sandbox VM was lost; released its reservation until the server deletes it", "sandbox", r.SandboxID, "error", err)
	r.State = "error"
	r.Error = err.Error()
	r.Operation = ""
	r.Resident = false
	return true, m.persist(r)
}

// stopFailing handles a failed recovery of r. Until r has failed for
// stopFailingAfter it only records the failure, and Reconcile tries again.
// After that it stops the VM, keeping its disk, and gives its reservation
// back: the sandbox stays in error, no longer resident, until the server
// deletes it, as a lost VM does. Its memory is lost, and its disk holds what
// the guest last flushed.
func (m *Manager) stopFailing(ctx context.Context, r *Record, cause error) error {
	if r.FailingSince.IsZero() {
		r.markFailing()
		return errors.Join(cause, m.persist(r))
	}
	if r.failingFor() < stopFailingAfter {
		return cause
	}
	return m.stop(ctx, r, cause)
}

// stop ends r's VM without a checkpoint, keeping its disk, and gives its
// reservation back. r stays in error, not resident, until the server deletes
// it, as a lost VM does.
func (m *Manager) stop(ctx context.Context, r *Record, cause error) error {
	// A wake's readiness wait runs to its command's deadline, so the stop
	// after it gets its own (staging, 2027-01-02: it failed on the expired
	// one and the VM kept its slot).
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 2*time.Minute)
	defer cancel()
	r.markFailing()
	if err := m.Runtime.Stop(ctx, r); err != nil {
		return errors.Join(cause, err)
	}
	if err := m.Capacity.Release(ctx, r); err != nil {
		return errors.Join(cause, err)
	}
	slog.Warn("stopped a macOS sandbox VM that could not be recovered; released its reservation until the server deletes it",
		"sandbox", r.SandboxID, "failing_since", r.FailingSince, "error", cause)
	r.State = "error"
	r.Error = fmt.Sprintf("stopped after failing since %s: %s", r.FailingSince.Format(time.RFC3339), cause)
	r.Operation = ""
	r.Resident = false
	r.PID = 0
	r.Instance = ""
	r.GuestlessCheckpoint = false
	return m.persist(r)
}

func validID(id string) bool {
	parsed, err := uuid.Parse(id)
	return err == nil && parsed.String() == id
}
func (m *Manager) persist(r *Record) error {
	defer m.publish()
	data, err := json.Marshal(r)
	if err != nil {
		return err
	}
	return atomicFile(filepath.Join(m.Root, r.SandboxID+".json"), data)
}
func atomicFile(path string, data []byte) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".journal-")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if err = f.Chmod(0600); err == nil {
		_, err = f.Write(data)
	}
	if err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	if err = os.Rename(f.Name(), path); err != nil {
		return err
	}
	dir, err := os.Open(filepath.Dir(path))
	if err != nil {
		return err
	}
	defer dir.Close()
	return dir.Sync()
}

// A call running outside the gate for a sandbox. Delete sets deleted and
// cancels the call, and done closes once its caller holds the gate again.
type gateWait struct {
	cancel  context.CancelFunc
	deleted bool
	done    chan struct{}
}

// errDeletedWhileReserving fails a create whose sandbox was deleted while it
// waited for capacity. It is not ErrCapacity: the server must not place the
// deleted sandbox on another host.
var errDeletedWhileReserving = errors.New("sandbox was deleted while its create waited for capacity")

// offGate runs call with the gate released, which the caller holds and holds
// again on return. It reports whether the sandbox was deleted meanwhile, even
// when call succeeded: the caller then stops, and Delete removes the sandbox.
func (m *Manager) offGate(ctx context.Context, id string, call func(context.Context) error) (bool, error) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	if m.waiting == nil {
		m.waiting = map[string]*gateWait{}
	}
	p := &gateWait{cancel: cancel, done: make(chan struct{})}
	m.waiting[id] = p
	m.Gate.Unlock()
	err := call(ctx)
	m.Gate.Lock()
	delete(m.waiting, id)
	close(p.done)
	return p.deleted, err
}

// reserve runs Capacity.Reserve outside the gate.
func (m *Manager) reserve(ctx context.Context, r *Record) error {
	if m.reserveSlot == nil {
		m.reserveSlot = make(chan struct{}, 1)
	}
	deleted, err := m.offGate(ctx, r.SandboxID, func(ctx context.Context) error {
		// A delete also cancels a create still queued behind another's wait.
		select {
		case m.reserveSlot <- struct{}{}:
			defer func() { <-m.reserveSlot }()
			return m.Capacity.Reserve(ctx, r)
		case <-ctx.Done():
			return ctx.Err()
		}
	})
	if deleted {
		return errDeletedWhileReserving
	}
	return err
}

func (m *Manager) begin(r *Record, op string) error {
	r.Operation = op
	r.Error = ""
	return m.persist(r)
}
func (m *Manager) finish(r *Record, err error) error {
	if errors.Is(err, errGuestBusy) {
		// The guest refused before anything changed: the VM still runs.
		r.Operation = ""
		return errors.Join(err, m.persist(r))
	}
	if err != nil {
		r.State = "error"
		r.Error = err.Error()
		r.markFailing()
	} else {
		r.Error = ""
		r.Operation = ""
		r.FailingSince = time.Time{}
	}
	return errors.Join(err, m.persist(r))
}
func (m *Manager) get(id string) (*Record, error) {
	if !validID(id) {
		return nil, errors.New("invalid sandbox id")
	}
	r := m.records[id]
	if r == nil {
		return nil, errors.New("sandbox not found")
	}
	return r, nil
}

// sameCreate compares create arguments by value, archive source included,
// so a retried create from an archive matches its journal.
func sameCreate(a, b protocol.CreateArgs) bool {
	if (a.FromArchive == nil) != (b.FromArchive == nil) {
		return false
	}
	// The server presigns a new URL for every attempt; the checksum and
	// size name the archive.
	if a.FromArchive != nil {
		x, y := *a.FromArchive, *b.FromArchive
		x.URL, y.URL = "", ""
		if x != y {
			return false
		}
	}
	a.FromArchive, b.FromArchive = nil, nil
	return a == b
}

// restorePreparer is a Runtime that fetches the image a restore clones before
// the host gate is taken.
type restorePreparer interface {
	PrepareRestore(ctx context.Context, template, tag string) error
}

// A restore preparing its archived image. Reports list it as creating: the
// server gives up on a creating sandbox its host has not listed for 150
// seconds (`reconcile_missing`). On 2026-12-07 two restores on ber1 b11 and
// larch a03 were abandoned 152 and 154 seconds into pulls of their images,
// which now run in the background instead (TartRuntime.PrepareRestore); a
// seed from the CI store still runs here. It is not journaled: it reserves
// nothing, and a host that restarts mid-way has nothing to keep.
type preparation struct {
	info protocol.SandboxInfo
	done chan struct{}
	err  error
}

// prepareRestore pulls a restore's archived image once per sandbox. The
// server sends the same create again when the host's connection drops,
// and that create waits on the pull in flight instead of starting another.
// owner reports whether this create started the pull, and so ends it with
// donePreparing once the gated create has recorded the sandbox or failed.
func (m *Manager) prepareRestore(ctx context.Context, p restorePreparer, a protocol.CreateArgs) (owner bool, err error) {
	m.preparingMu.Lock()
	if prep := m.preparing[a.SandboxID]; prep != nil {
		m.preparingMu.Unlock()
		select {
		case <-prep.done:
			return false, prep.err
		case <-ctx.Done():
			return false, ctx.Err()
		}
	}
	// Resident as a journaled create in flight reports itself (Info), so the
	// server's row keeps what it had while the pull runs.
	prep := &preparation{done: make(chan struct{}), info: protocol.SandboxInfo{ID: a.SandboxID, State: "creating", Resident: true, Template: a.Template,
		TemplateTag: a.TemplateTag, VCPUs: a.VCPUs, MemoryMB: a.MemoryMB, WorkspaceGB: a.WorkspaceGB, Hostname: a.Hostname, CreatedAt: time.Now().UTC()}}
	if m.preparing == nil {
		m.preparing = map[string]*preparation{}
	}
	m.preparing[a.SandboxID] = prep
	m.preparingMu.Unlock()

	started := time.Now()
	prep.err = p.PrepareRestore(ctx, a.Template, a.TemplateTag)
	slog.Info("macOS restore image prepared", "sandbox_id", a.SandboxID, "template", a.Template, "image", a.TemplateTag, "pull_ms", time.Since(started).Milliseconds(), "error", prep.err)
	close(prep.done)
	return true, prep.err
}

func (m *Manager) donePreparing(id string) {
	m.preparingMu.Lock()
	delete(m.preparing, id)
	m.preparingMu.Unlock()
}

func (m *Manager) Create(ctx context.Context, a protocol.CreateArgs) error {
	// A restore of an archive made on an earlier image first needs that
	// image, whose pull took 23 minutes on ber1 b03 on 2026-12-02. CI launches
	// need the gate (LaunchGuard), so under it the host refused every CI
	// runner that long. The image is prepared before the gate, and a pull
	// runs in the background while the restore is refused; under the gate
	// it is only a cache check.
	// Its time is logged apart from the restore's own (`download_ms`), which
	// starts after it, so a slow restore shows whether it waited on the pull.
	if p, ok := m.Runtime.(restorePreparer); ok && a.FromArchive != nil {
		owner, err := m.prepareRestore(ctx, p, a)
		if owner {
			defer m.donePreparing(a.SandboxID)
		}
		if err != nil {
			return err
		}
	}
	received := time.Now()
	m.Gate.Lock()
	defer m.Gate.Unlock()
	gated := time.Now()
	if !validID(a.SandboxID) || a.VCPUs != 8 || (a.MemoryMB != 8192 && a.MemoryMB != 16384 && a.MemoryMB != 24576) || a.WorkspaceGB < 1 || a.WorkspaceGB > 100 {
		return errors.New("invalid macOS sandbox shape")
	}
	// A sandbox cloned from a disk snapshot runs the image the snapshot was
	// saved from. One the host lacks fails before anything is reserved, with
	// the error the server forgets its copy on.
	if a.FromDiskSnapshot != "" && a.TemplateTag == "" {
		snapshot, err := m.diskSnapshot(a.FromDiskSnapshot)
		if err != nil {
			return err
		}
		a.TemplateTag = snapshot.TemplateTag
	}
	if a.TemplateTag == "" {
		a.TemplateTag, _ = m.Templates.Image(a.Template)
	}
	if r := m.records[a.SandboxID]; r != nil {
		if !sameCreate(r.CreateArgs, a) {
			return errors.New("sandbox already exists with different configuration")
		}
		if r.State == "running" && r.Operation == "" {
			return nil
		}
		return errors.New("sandbox already exists; reconcile its recorded operation")
	}
	if a.FromArchive == nil {
		if w := m.claimWarm(a); w != nil {
			return m.createOnWarm(ctx, a, w)
		}
	}
	r := &Record{RuntimePath: m.runtimePath(), ToolsPath: m.ToolsPath, CreateArgs: a, NodeUID: m.NodeUID, State: "creating", CreatedAt: time.Now().UTC(), IdleAt: time.Now().UTC()}
	// Recorded before the journal publishes it, so reports sent while the
	// reservation waits for CI list the sandbox.
	m.records[a.SandboxID] = r
	if err := m.begin(r, "create"); err != nil {
		delete(m.records, a.SandboxID)
		m.publish()
		return err
	}
	// The reservation can wait up to ciWait for CI to retire a runner. Under
	// the gate that wait held up every other operation on the host: on
	// 2026-12-11 a cold create on ber1 b11 held it 45 s after a warm claim
	// there had finished, and the claim's residency hold, and so its
	// create_sandbox, waited the full 45 s. The record is published and
	// marked waiting, so Reconcile leaves it alone meanwhile and Delete
	// cancels it.
	if err := m.reserve(ctx, r); err != nil {
		// No runtime side effect has happened yet. A failed reservation can be
		// released without touching a VM, so queued CI is never blocked by it.
		if releaseErr := m.Capacity.Release(ctx, r); releaseErr != nil {
			r.State = "error"
			r.Operation = "release"
			return m.finish(r, errors.Join(err, releaseErr))
		}
		// Released, the refused create leaves nothing behind: the server's
		// capacity wait places the same sandbox again, often on this host, and
		// that create must start afresh instead of meeting this record.
		if removeErr := removeJournal(filepath.Join(m.Root, a.SandboxID+".json")); removeErr != nil {
			r.State = "error"
			r.Operation = ""
			return m.finish(r, errors.Join(err, removeErr))
		}
		delete(m.records, a.SandboxID)
		m.publish()
		return err
	}
	r.Resident = true // An uncertain start must retain its reservation.
	if err := m.persist(r); err != nil {
		return err
	}
	// The time before the boot, which its phases leave out: the launch gate
	// CI shares, then the reservation's API requests.
	slog.Info("macOS sandbox reserved", "sandbox_id", a.SandboxID, "gate_ms", gated.Sub(received).Milliseconds(), "reserve_ms", time.Since(gated).Milliseconds())
	err := m.Runtime.Create(ctx, r)
	if err == nil {
		r.State = "running"
		r.IdleAt = time.Now().UTC()
	}
	return m.finish(r, err)
}

// createOnWarm gives a sandbox a booted warm VM under the same
// grant as a cold create. Once the claim is journaled the VM is the
// sandbox's: a failure keeps its charge until Reconcile deletes the VM.
func (m *Manager) createOnWarm(ctx context.Context, a protocol.CreateArgs, w *warmVM) error {
	if err := m.Capacity.Allow(ctx, &Record{CreateArgs: a, NodeUID: m.NodeUID}); err != nil {
		m.warm[w.pod] = w
		return err
	}
	now := time.Now().UTC()
	r := &Record{RuntimePath: w.rec.RuntimePath, ToolsPath: w.rec.ToolsPath, CheckoutShare: w.rec.CheckoutShare, CreateArgs: a, NodeUID: m.NodeUID, State: "creating", VM: w.rec.VM, WorkspaceVolumeGB: w.rec.WorkspaceVolumeGB, Resident: true, CreatedAt: now, IdleAt: now}
	m.records[a.SandboxID] = r
	if err := m.begin(r, "claim"); err != nil {
		delete(m.records, a.SandboxID)
		m.publish()
		m.warm[w.pod] = w
		return err
	}
	if err := m.Capacity.Transfer(ctx, r, w.namespace, w.name, w.pod); err != nil {
		return m.finish(r, err)
	}
	err := m.Runtime.Claim(ctx, r)
	if err == nil {
		r.State = "running"
		r.IdleAt = time.Now().UTC()
	}
	return m.finish(r, err)
}
func (m *Manager) Resume(ctx context.Context, id string) error {
	m.Gate.Lock()
	defer m.Gate.Unlock()
	r, err := m.get(id)
	if err != nil {
		return err
	}
	return m.resume(ctx, r)
}

// Called under the host gate, including when a new command races a report of
// an idle eviction. Reservations are reacquired before any guest instruction.
func (m *Manager) resume(ctx context.Context, r *Record) error {
	var err error
	m.interruptArchive(r.SandboxID)
	if r.Operation != "" || r.State == "error" {
		return errors.New("sandbox requires reconciliation")
	}
	if r.ShutDown {
		return errors.New("sandbox was shut down for a disk snapshot and cannot resume")
	}
	// A running VM already holds its charge; only a paused one asks for it.
	if r.State == "running" {
		return nil
	}
	if err = m.Capacity.Allow(ctx, r); err != nil {
		return err
	}
	if r.State != "paused" {
		return errors.New("sandbox is not paused")
	}
	if err = m.Capacity.Reserve(ctx, r); err != nil {
		if !r.Resident {
			return errors.Join(err, m.Capacity.Release(ctx, r))
		}
		return err
	}
	if err = m.begin(r, "resume"); err != nil {
		return err
	}
	// Runtime.Resume distinguishes a retained process from a saved checkpoint.
	err = m.Runtime.Resume(ctx, r)
	if err == nil {
		r.State = "running"
		r.Resident = true
		r.IdleAt = time.Now().UTC()
		r.GuestlessCheckpoint = false
	} else if r.GuestlessCheckpoint {
		// Each wake would otherwise bring the dead guest back and hold the
		// slot until another guest-less checkpoint.
		return errors.Join(err, m.stop(ctx, r, err))
	}
	return m.finish(r, err)
}
func (m *Manager) Pause(ctx context.Context, id string) error {
	return m.pause(ctx, id, false)
}

// ForcePause pauses a sandbox whose guest still reports work, as the server
// does once a sandbox is past its lifetime or run-time cap and its commands
// are cancelled. The guest's processes are frozen with the VM, not killed, so
// a resume continues them. A stale guest exec marker refused every pause of a
// production sandbox for five days (2026-12-01). Work the host itself still
// tracks (a worker, an exec in flight) keeps refusing: it ends on its own.
func (m *Manager) ForcePause(ctx context.Context, id string) error {
	return m.pause(ctx, id, true)
}
func (m *Manager) pause(ctx context.Context, id string, force bool) error {
	m.Gate.Lock()
	defer m.Gate.Unlock()
	r, err := m.get(id)
	if err != nil {
		return err
	}
	if r.State == "paused" && r.Operation == "" {
		return nil
	}
	if r.WorkerID != "" || m.active[id] > 0 {
		return errors.New("sandbox has active work")
	}
	if r.State != "running" || r.Operation != "" {
		return errors.New("sandbox is not running")
	}
	if err = m.begin(r, "pause"); err != nil {
		return err
	}
	err = m.Runtime.Pause(ctx, r, force)
	if err == nil {
		r.State = "paused"
		r.Resident = true
		r.HoldID = "" // The held work paused with the VM; its owner asked for this pause.
		r.HoldUntil = time.Time{}
		r.IdleAt = time.Now().UTC()
	}
	return m.finish(r, err)
}

// SaveDisks saves a paused sandbox's disks as disk snapshot snapshotID. The
// pause must have synced them. A resident VM is evicted first: Tart copies
// only a stopped VM's disks, and its process may still hold writes. With
// shutdown, a resident VM's guest is shut down cleanly instead, so the saved
// disks hold unmounted file systems rather than ones a running guest synced;
// the sandbox cannot resume afterwards.
func (m *Manager) SaveDisks(ctx context.Context, sandboxID, snapshotID string, shutdown bool) (protocol.DiskSnapshotInfo, error) {
	m.Gate.Lock()
	defer m.Gate.Unlock()
	r, err := m.get(sandboxID)
	if err != nil {
		return protocol.DiskSnapshotInfo{}, err
	}
	if !validID(snapshotID) {
		return protocol.DiskSnapshotInfo{}, errors.New("invalid disk snapshot id")
	}
	if r.State != "paused" || r.Operation != "" || !r.DisksSynced {
		return protocol.DiskSnapshotInfo{}, errors.New("sandbox is not paused with synced disks")
	}
	if r.Resident {
		stop := m.evict
		if shutdown {
			stop = m.shutdown
		}
		if err = stop(ctx, r); err != nil {
			return protocol.DiskSnapshotInfo{}, err
		}
		if r.Resident {
			return protocol.DiskSnapshotInfo{}, errors.New("sandbox has active work")
		}
	}
	return m.Runtime.SaveDisks(ctx, r, snapshotID)
}

// shutdown stops a resident paused VM as evict does, but through a clean
// guest shutdown and without a checkpoint, for SaveDisks.
func (m *Manager) shutdown(ctx context.Context, r *Record) error {
	if r.WorkerID != "" || r.HoldID != "" || m.active[r.SandboxID] > 0 {
		return nil
	}
	if err := m.begin(r, "shutdown"); err != nil {
		return err
	}
	if err := m.Runtime.Shutdown(ctx, r); err != nil {
		return m.finish(r, err)
	}
	m.collectCheckout(r)
	r.Resident = false
	r.ShutDown = true
	r.PID = 0
	r.Instance = ""
	if err := m.finish(r, nil); err != nil {
		return err
	}
	return m.Capacity.Release(ctx, r)
}

// DeleteDisks removes a disk snapshot, waiting out a create cloning it.
func (m *Manager) DeleteDisks(ctx context.Context, snapshotID string) error {
	m.Gate.Lock()
	defer m.Gate.Unlock()
	if !validID(snapshotID) {
		return errors.New("invalid disk snapshot id")
	}
	return m.Runtime.DeleteDisks(ctx, snapshotID)
}

// disksSynced reports whether the sandbox's last pause synced its disks.
func (m *Manager) disksSynced(id string) bool {
	m.Gate.Lock()
	defer m.Gate.Unlock()
	r := m.records[id]
	return r != nil && r.DisksSynced
}

func (m *Manager) diskSnapshot(id string) (protocol.DiskSnapshotInfo, error) {
	snapshots, err := m.Runtime.DiskSnapshots()
	if err != nil {
		return protocol.DiskSnapshotInfo{}, err
	}
	for _, s := range snapshots {
		if s.ID == id {
			return s, nil
		}
	}
	return protocol.DiskSnapshotInfo{}, errSnapshotNotFound
}

// ArchiveDisks and CopyDisks move a snapshot through object storage. They
// run outside the host gate: a transfer takes minutes and must not hold up
// CI launches or other sandboxes.
func (m *Manager) ArchiveDisks(ctx context.Context, args protocol.ArchiveDisksArgs) (protocol.ArchiveResult, error) {
	if !validID(args.SnapshotID) {
		return protocol.ArchiveResult{}, errors.New("invalid disk snapshot id")
	}
	return m.Runtime.ArchiveDisks(ctx, args)
}

func (m *Manager) CopyDisks(ctx context.Context, args protocol.CopyDisksArgs) (protocol.DiskSnapshotInfo, error) {
	if !validID(args.SnapshotID) {
		return protocol.DiskSnapshotInfo{}, errors.New("invalid disk snapshot id")
	}
	return m.Runtime.CopyDisks(ctx, args)
}

// DiskSnapshots lists the host's disk snapshots for its reports. A listing
// that fails reports none rather than stopping the report.
func (m *Manager) DiskSnapshots() []protocol.DiskSnapshotInfo {
	snapshots, err := m.Runtime.DiskSnapshots()
	if err != nil {
		slog.Warn("macOS disk snapshots unreadable", "error", err)
		return nil
	}
	for i := range snapshots {
		if shapes := m.warmSnapshotShapes(snapshots[i].ID); len(shapes) > 0 {
			snapshots[i].Warm = shapes
		}
	}
	return snapshots
}

func (m *Manager) evict(ctx context.Context, r *Record) error {
	if !r.Resident || r.WorkerID != "" || r.HoldID != "" || m.active[r.SandboxID] > 0 {
		return nil
	}
	// A Linux guest cannot be checkpointed, so it stays resident: evicting it
	// would fail the sandbox and kill what it runs between commands, such as
	// an emulator. It keeps its slot until it is deleted.
	if linuxTemplate(r.Template) {
		return nil
	}
	if err := m.begin(r, "evict"); err != nil {
		return err
	}
	if err := m.Runtime.Save(ctx, r); err != nil {
		if errors.Is(err, errGuestBusy) {
			// Like a worker, a command the guest still runs keeps the VM
			// resident; look again after another idle grace.
			r.IdleAt = time.Now().UTC()
		}
		return m.finish(r, err)
	}
	m.collectCheckout(r)
	r.State = "paused"
	r.Resident = false
	r.PID = 0
	r.Instance = ""
	if err := m.finish(r, nil); err != nil {
		return err
	}
	return m.Capacity.Release(ctx, r)
}
func (m *Manager) Delete(ctx context.Context, id string) error {
	m.Gate.Lock()
	defer m.Gate.Unlock()
	if !validID(id) {
		return errors.New("invalid sandbox id")
	}
	// Cancel a call running outside the gate and let its caller finish, then
	// delete whatever it left. A create still waiting for capacity has started
	// no VM, and releases its reservation and forgets the sandbox itself. API
	// clients delete a sandbox while its create is still in flight, and
	// refusing failed those deletes (production, 2026-12-24 and 12-25).
	for p := m.waiting[id]; p != nil; p = m.waiting[id] {
		p.deleted = true
		p.cancel()
		m.Gate.Unlock()
		<-p.done
		m.Gate.Lock()
	}
	r := m.records[id]
	if r == nil {
		return nil
	}
	m.interruptArchive(id)
	if err := m.begin(r, "delete"); err != nil {
		return err
	}
	if err := m.Runtime.Delete(ctx, r); err != nil {
		return m.finish(r, err)
	}
	if err := m.Capacity.Release(ctx, r); err != nil {
		return m.finish(r, err)
	}
	if err := removeJournal(filepath.Join(m.Root, id+".json")); err != nil {
		return err
	}
	delete(m.records, id)
	m.publish()
	return nil
}

// Reports use a published copy, so a slow checkpoint cannot block WebSocket
// heartbeats or hide an in-flight reservation from the server.
func (m *Manager) publish() {
	out := make([]protocol.SandboxInfo, 0, len(m.records))
	for _, r := range m.records {
		out = append(out, r.Info())
	}
	m.published.Store(out)
}
func (m *Manager) Snapshot() []protocol.SandboxInfo {
	out := []protocol.SandboxInfo{}
	if snapshot := m.published.Load(); snapshot != nil {
		out = append(out, snapshot.([]protocol.SandboxInfo)...)
	}
	// A restore still pulling its image, until its record is published.
	m.preparingMu.Lock()
	for id, prep := range m.preparing {
		if !slices.ContainsFunc(out, func(s protocol.SandboxInfo) bool { return s.ID == id }) {
			out = append(out, prep.info)
		}
	}
	m.preparingMu.Unlock()
	m.cpuMu.Lock()
	defer m.cpuMu.Unlock()
	for i := range out {
		if reading, ok := m.cpu[out[i].ID]; ok && out[i].State == "running" {
			out[i].CPUMs = reading.ms
		}
	}
	return out
}

// The server's residency work ID, such as `amp:<orb id>`.
var holdIDPattern = regexp.MustCompile(`^[A-Za-z0-9_.:-]{1,255}$`)

// Hold protects a running sandbox from idle eviction for detached guest work,
// resuming it first like a worker start. A positive ttl ends the hold that
// long from now unless it is renewed; zero keeps it until a release or pause.
// A hold on a running VM takes no capacity it does not already hold, so it
// needs no grant; only resuming a paused one does.
func (m *Manager) Hold(ctx context.Context, id, work string, ttl time.Duration) error {
	return m.HoldIssued(ctx, id, work, ttl, 0)
}

// HoldIssued is Hold ordered by issuedAtMs, the server's time when it
// decided on the hold: a hold older than the newest one the sandbox took is
// dropped. Zero is unordered and always applies.
func (m *Manager) HoldIssued(ctx context.Context, id, work string, ttl time.Duration, issuedAtMs int64) error {
	m.Gate.Lock()
	defer m.Gate.Unlock()
	r, err := m.get(id)
	if err != nil {
		return err
	}
	if !holdIDPattern.MatchString(work) {
		return errors.New("invalid hold identity")
	}
	if staleHold(r, issuedAtMs) {
		return nil
	}
	if r.State == "paused" && r.Operation == "" {
		if err = m.resume(ctx, r); err != nil {
			return err
		}
	}
	if r.State != "running" || r.Operation != "" {
		return errors.New("sandbox is not running")
	}
	setHold(r, work, ttl, issuedAtMs)
	return m.persist(r)
}

func staleHold(r *Record, issuedAtMs int64) bool {
	return issuedAtMs > 0 && issuedAtMs < r.HoldIssuedMs
}

func setHold(r *Record, work string, ttl time.Duration, issuedAtMs int64) {
	until := time.Time{}
	if ttl > 0 {
		until = time.Now().UTC().Add(ttl)
	}
	r.HoldID = work
	r.HoldUntil = until
	if issuedAtMs > r.HoldIssuedMs {
		r.HoldIssuedMs = issuedAtMs
	}
}

// Release ends a hold. Another ID, or none, is left alone, so a late release
// cannot end a newer turn's hold.
func (m *Manager) Release(id, work string) error {
	m.Gate.Lock()
	defer m.Gate.Unlock()
	r, err := m.get(id)
	if err != nil || r.HoldID != work {
		return err
	}
	r.HoldID = ""
	r.HoldUntil = time.Time{}
	r.IdleAt = time.Now().UTC()
	return m.persist(r)
}

// SampleCPU probes each running guest outside the host gate, so a slow guest
// never delays CI launch checks or pauses. A failed probe keeps the previous
// total: the server then sees no activity, as for a quiet guest.
func (m *Manager) SampleCPU(ctx context.Context) {
	m.Gate.Lock()
	running := []Record{}
	for _, r := range m.records {
		if r.State == "running" && r.Operation == "" {
			running = append(running, *r)
		}
	}
	m.Gate.Unlock()
	live := map[string]bool{}
	for i := range running {
		r := &running[i]
		live[r.SandboxID] = true
		probeCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
		load, err := m.Runtime.GuestLoad(probeCtx, r)
		cancel()
		if err != nil {
			m.probeFailed(ctx, r, err)
			continue
		}
		now := time.Now()
		m.cpuMu.Lock()
		if m.cpu == nil {
			m.cpu = map[string]cpuReading{}
		}
		reading, ok := m.cpu[r.SandboxID]
		if ok {
			reading.ms += load.CPUPermille * now.Sub(reading.at).Milliseconds() / 1000
		}
		reading.at = now
		if reading.failures >= frozenAfterProbes {
			slog.Info("macOS sandbox guest answers again", "sandbox_id", r.SandboxID, "failed_probes", reading.failures)
		}
		reading.failures = 0
		reading.samples = append(reading.samples, fmt.Sprintf("%s cpu_permille=%d %s", now.UTC().Format(time.RFC3339), load.CPUPermille, load.Memory))
		if len(reading.samples) > frozenSamples {
			reading.samples = reading.samples[1:]
		}
		m.cpu[r.SandboxID] = reading
		m.cpuMu.Unlock()
	}
	m.cpuMu.Lock()
	for id := range m.cpu {
		if !live[id] {
			delete(m.cpu, id)
		}
	}
	m.cpuMu.Unlock()
}

// Reconcile retries interrupted operations and checkpoints idle residents once
// their bounded grace expires. CI and sandboxes are first come, first served:
// CI demand arriving later does not checkpoint a VM before its grace is up.
func (m *Manager) Reconcile(ctx context.Context) error {
	m.Gate.Lock()
	defer m.Gate.Unlock()
	var errs []error
	grace := m.Grace
	if grace <= 0 || grace > time.Minute {
		grace = 30 * time.Second
	}
	for _, r := range m.records {
		if r.Operation == "release" {
			if err := m.Capacity.Release(ctx, r); err != nil {
				errs = append(errs, err)
				continue
			}
			r.Operation = ""
			if err := m.persist(r); err != nil {
				errs = append(errs, err)
			}
			continue
		}
		if r.State == "error" && !r.Resident && r.Operation == "" {
			continue
		}
		// Its create is still running, waiting for capacity outside the gate.
		if m.waiting[r.SandboxID] != nil {
			continue
		}
		// A create or claim still journaled here failed, and the server saw it
		// fail, so no one has used its guest. Delete it like an explicit delete
		// rather than holding its charge for one: a server that keeps the failed
		// row, or that this host cannot reach, never sends it.
		if r.Operation == "create" || r.Operation == "claim" {
			slog.Warn("deleting a macOS sandbox whose create did not finish", "sandbox", r.SandboxID, "operation", r.Operation, "error", r.Error)
			if err := m.begin(r, "delete"); err != nil {
				errs = append(errs, err)
				continue
			}
		}
		if r.Operation == "delete" {

			if err := m.Runtime.Delete(ctx, r); err != nil {
				errs = append(errs, err)
				continue
			}
			if err := m.Capacity.Release(ctx, r); err != nil {
				errs = append(errs, err)
				continue
			}
			if err := removeJournal(filepath.Join(m.Root, r.SandboxID+".json")); err != nil {
				errs = append(errs, err)
				continue
			}
			delete(m.records, r.SandboxID)
			m.publish()
			continue
		}
		if r.Operation != "" || r.State == "error" {
			lost, err := m.recover(ctx, r)
			if err != nil {
				errs = append(errs, m.stopFailing(ctx, r, err))
				continue
			}
			if lost {
				continue
			}
			if err := m.finish(r, nil); err != nil {
				errs = append(errs, err)
				continue
			}
		}
		if r.WorkerID != "" {
			// Outside the gate like recover: a frozen guest answers nothing.
			var status WorkerStatus
			probed := *r
			deleted, err := m.offGate(ctx, r.SandboxID, func(ctx context.Context) error {
				var err error
				status, err = m.Runtime.Worker(ctx, &probed, "status", nil)
				return err
			})
			if deleted {
				continue
			}
			if err != nil {
				// A pause refuses a sandbox with a worker, so a frozen guest
				// would otherwise keep its reservation until it is deleted.
				errs = append(errs, m.stopFailing(ctx, r, err))
				continue
			}
			if !r.FailingSince.IsZero() && r.State == "running" {
				r.FailingSince = time.Time{}
				if err = m.persist(r); err != nil {
					errs = append(errs, err)
					continue
				}
			}
			if !status.Running && status.ID == r.WorkerID {
				r.FinishedWorkID = r.WorkerID
				r.WorkerID = ""
				r.IdleAt = time.Now().UTC()
				if err = m.persist(r); err != nil {
					errs = append(errs, err)
					continue
				}
				if m.Emit != nil {
					code := status.ExitCode
					m.Emit(protocol.Event{Event: protocol.EventWorkerExited, SandboxID: r.SandboxID, WorkID: status.ID, Generation: m.NodeUID, ExitCode: &code})
				}
			}
		}
		// The server ends a timed hold itself; this only covers a server that
		// never does. The VM then waits out the idle grace like any other.
		if r.HoldID != "" && !r.HoldUntil.IsZero() && !time.Now().Before(r.HoldUntil) {
			slog.Info("a macOS sandbox hold expired", "sandbox", r.SandboxID, "hold", r.HoldID)
			r.HoldID = ""
			r.HoldUntil = time.Time{}
			r.IdleAt = time.Now().UTC()
			if err := m.persist(r); err != nil {
				errs = append(errs, err)
				continue
			}
		}
		if r.Resident && r.WorkerID == "" && r.HoldID == "" && m.active[r.SandboxID] == 0 && time.Since(r.IdleAt) >= grace {
			if err := m.evict(ctx, r); err != nil {
				errs = append(errs, err)
			}
		} else if r.State == "paused" && !r.Resident {
			if err := m.Capacity.Release(ctx, r); err != nil {
				errs = append(errs, err)
			}
		}
	}
	return errors.Join(errs...)
}

// Exec runs a command in the guest. With a WorkID it first holds the
// sandbox for that work, with no expiry, as Hold does (Hello.ExecHolds).
func (m *Manager) Exec(ctx context.Context, a protocol.ExecArgs, out func(protocol.Stream)) (protocol.ExecResult, error) {
	if a.WorkID != "" && !holdIDPattern.MatchString(a.WorkID) {
		return protocol.ExecResult{}, errors.New("invalid hold identity")
	}
	r, done, err := m.startGuestWorkHolding(ctx, a.SandboxID, a.WorkID, a.IssuedAtMs)
	if err != nil {
		return protocol.ExecResult{}, err
	}
	defer done()
	return m.Runtime.Exec(ctx, r, a, out)
}

// startGuestWork resumes a paused sandbox and counts guest work on it until done, so
// eviction waits for the work and the idle clock starts when it ends. It
// returns a copy of the record for the runtime.
func (m *Manager) startGuestWork(ctx context.Context, id string) (*Record, func(), error) {
	return m.startGuestWorkHolding(ctx, id, "", 0)
}

// startGuestWorkHolding is startGuestWork that also holds the sandbox for
// work, when set, under the same gate.
func (m *Manager) startGuestWorkHolding(ctx context.Context, id, work string, issuedAtMs int64) (*Record, func(), error) {
	m.Gate.Lock()
	r, err := m.get(id)
	// Only a resume takes capacity, and resume asks for the grant. A running VM
	// already holds its charge, so its commands work while CI holds the grant;
	// eviction waits for them (active work).
	if err == nil && r.State == "paused" && r.Operation == "" {
		err = m.resume(ctx, r)
	}
	if err == nil && (r.State != "running" || r.Operation != "") {
		err = errors.New("sandbox is not running")
	}
	if err == nil && work != "" && !staleHold(r, issuedAtMs) {
		setHold(r, work, 0, issuedAtMs)
		err = m.persist(r)
	}
	if err != nil {
		m.Gate.Unlock()
		return nil, nil, err
	}
	m.active[id]++
	copy := *r
	m.Gate.Unlock()
	return &copy, func() {
		m.Gate.Lock()
		defer m.Gate.Unlock()
		m.active[id]--
		if m.records[id] != r {
			return
		}
		r.IdleAt = time.Now().UTC()
		_ = m.persist(r)
	}, nil
}
func (m *Manager) Worker(ctx context.Context, id, action string, env map[string]string) (WorkerStatus, error) {
	return m.worker(ctx, id, action, env, nil)
}

// StartWorker starts a worker whose session has a checkout grant (checkout.go).
func (m *Manager) StartWorker(ctx context.Context, id string, env map[string]string, checkout *protocol.CheckoutGrant) (WorkerStatus, error) {
	return m.worker(ctx, id, "start", env, checkout)
}

func (m *Manager) worker(ctx context.Context, id, action string, env map[string]string, checkout *protocol.CheckoutGrant) (WorkerStatus, error) {
	m.Gate.Lock()
	defer m.Gate.Unlock()
	r, err := m.get(id)
	if err != nil {
		return WorkerStatus{}, err
	}
	if action == "start" {
		if r.State == "paused" && r.Operation == "" {
			if err = m.resume(ctx, r); err != nil {
				return WorkerStatus{}, err
			}
		}
		if r.State != "running" || r.Operation != "" {
			return WorkerStatus{}, errors.New("sandbox is not running")
		}
		work := env["ANTHROPIC_WORK_ID"]
		if work == "" {
			return WorkerStatus{}, errors.New("worker identity is required")
		}
		if r.WorkerID != "" && r.WorkerID != work {
			return WorkerStatus{}, errors.New("another worker owns the sandbox")
		}
		r.WorkerID = work // Persist before sending credentials; retries use the same identity.
		env = m.checkoutEnv(ctx, r, env, checkout)
		if err = m.persist(r); err != nil {
			return WorkerStatus{}, err
		}
	}
	status, err := m.Runtime.Worker(ctx, r, action, env)
	// An uncertain start remains charged and busy until guest status proves exit.
	return status, err
}

func removeJournal(path string) error {
	if err := os.Remove(path); err != nil && !os.IsNotExist(err) {
		return err
	}
	dir, err := os.Open(filepath.Dir(path))
	if err != nil {
		return err
	}
	defer dir.Close()
	return dir.Sync()
}
