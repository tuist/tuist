package macosandbox

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
)

type fakeRuntime struct {
	states                 map[string]string
	memory                 map[string]string
	busy                   bool
	worker                 WorkerStatus
	workerEnv              map[string]string
	saveErr, errorRecovery error
	// guestErr fails every guest call, as a guest whose agent stopped
	// answering does, until the sandbox's guest counts as lost.
	guestErr                 error
	stops                    int
	createErr                error
	saveStarted, saveRelease chan struct{}
	shutdowns                int
	creates, warms, recovers int
	claimedVolumeGB          int
	// unflushed fails the guest flush before a pause; archiveStarted, when
	// set, holds an archive until its context ends.
	unflushed      bool
	archiveStarted chan struct{}
	// Warm VMs boot in the background.
	mu          sync.Mutex
	cpuPermille int64
	memoryState string
	loadErr     error
	onLoad      func()
	captures    int
	snapshots   map[string]protocol.DiskSnapshotInfo
	// prepare, when set, runs as a restore's PrepareRestore.
	prepare func(template, tag string) error
	// guest, when set, runs as Recover's and a worker status's guest call.
	guest func(context.Context) error
}

func (f *fakeRuntime) PrepareRestore(_ context.Context, template, tag string) error {
	if f.prepare == nil {
		return nil
	}
	return f.prepare(template, tag)
}

func (f *fakeRuntime) Create(_ context.Context, r *Record) error {
	f.creates++
	if f.createErr != nil {
		f.states[r.SandboxID] = "booting" // A VM that never became ready.
		return f.createErr
	}
	f.states[r.SandboxID] = "running"
	f.memory[r.SandboxID] = "in-memory-session"
	return nil
}

// A warm VM is keyed by its VM name until a claim moves it to its sandbox.
func (f *fakeRuntime) Warm(_ context.Context, r *Record) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.warms++
	f.states[r.VMName()] = "warm"
	r.WorkspaceVolumeGB = r.WorkspaceGB
	return nil
}
func (f *fakeRuntime) Claim(_ context.Context, r *Record) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.states[r.VMName()] != "warm" {
		return errors.New("not warm")
	}
	f.claimedVolumeGB = r.WorkspaceVolumeGB
	delete(f.states, r.VMName())
	f.states[r.SandboxID] = "running"
	f.memory[r.SandboxID] = "in-memory-session"
	return nil
}
func (f *fakeRuntime) Resume(ctx context.Context, r *Record) error {
	r.DisksSynced = false
	if f.states[r.SandboxID] != "paused" && f.states[r.SandboxID] != "evicted" {
		return errors.New("not paused")
	}
	f.states[r.SandboxID] = "running"
	// The VM came back, but its guest does not answer the readiness ping,
	// which TartRuntime retries until the command's deadline.
	if f.guestErr != nil {
		<-ctx.Done()
	}
	return f.guestErr
}
func (f *fakeRuntime) Pause(_ context.Context, r *Record, force bool) error {
	if f.busy && !force {
		return errGuestBusy
	}
	r.DisksSynced = !f.unflushed
	f.states[r.SandboxID] = "paused"
	return nil
}
func (f *fakeRuntime) Save(ctx context.Context, r *Record) error {
	if f.saveStarted != nil {
		close(f.saveStarted)
		select {
		case <-f.saveRelease:
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	if f.saveErr != nil {
		return f.saveErr
	}
	guestLost := r.State == "running" && r.guestLost()
	if f.guestErr != nil && r.State == "running" && !guestLost {
		return f.guestErr
	}
	if f.busy && r.State == "running" && !guestLost {
		return errGuestBusy
	}
	if r.State == "running" {
		r.DisksSynced = !f.unflushed && !guestLost
		r.GuestlessCheckpoint = guestLost
	}
	f.states[r.SandboxID] = "evicted"
	return nil
}

// A stopped VM keeps its disk, and no process or checkpoint.
func (f *fakeRuntime) Stop(ctx context.Context, r *Record) error {
	// TartRuntime runs tart under ctx, so an expired one stops nothing.
	if err := ctx.Err(); err != nil {
		return err
	}
	f.stops++
	f.states[r.SandboxID] = "stopped"
	delete(f.memory, r.SandboxID)
	return nil
}

// A shut-down VM is stopped like an evicted one, but keeps no checkpoint.
func (f *fakeRuntime) Shutdown(_ context.Context, r *Record) error {
	if f.states[r.SandboxID] != "paused" {
		return errors.New("not paused")
	}
	f.states[r.SandboxID] = "evicted"
	f.shutdowns++
	return nil
}
func (f *fakeRuntime) Delete(_ context.Context, r *Record) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	delete(f.states, r.VMName())
	delete(f.states, r.SandboxID)
	delete(f.memory, r.SandboxID)
	return nil
}
func (f *fakeRuntime) Recover(ctx context.Context, r *Record) error {
	f.recovers++
	if f.states[r.SandboxID] == "stopped" {
		return fmt.Errorf("sandbox process lost without a checkpoint; %w", ErrVMLost)
	}
	if f.guest != nil {
		return f.guest(ctx)
	}
	if f.errorRecovery != nil {
		return f.errorRecovery
	}
	state, ok := f.states[r.SandboxID]
	if !ok {
		return errors.New("missing VM")
	}
	r.State = state
	r.Resident = true
	if state == "evicted" {
		r.State = "paused"
		r.Resident = false
	}
	// TartRuntime finishes an interrupted eviction of a running VM.
	if state == "running" && r.Operation == "evict" {
		if err := f.Save(ctx, r); err != nil {
			return err
		}
		r.State = "paused"
		r.Resident = false
	}
	return nil
}
func (f *fakeRuntime) Archive(ctx context.Context, r *Record, _ protocol.ArchiveArgs) (protocol.ArchiveResult, error) {
	if f.archiveStarted != nil {
		close(f.archiveStarted)
		<-ctx.Done()
		return protocol.ArchiveResult{}, ctx.Err()
	}
	return protocol.ArchiveResult{Bytes: 1, SHA256: "sum", DisksSynced: true}, nil
}
func (f *fakeRuntime) Busy(context.Context, *Record) (bool, error) { return f.busy, nil }
func (f *fakeRuntime) GuestLoad(context.Context, *Record) (GuestLoad, error) {
	if f.onLoad != nil {
		f.onLoad()
	}
	return GuestLoad{CPUPermille: f.cpuPermille, Memory: f.memoryState}, f.loadErr
}
func (f *fakeRuntime) CaptureFrozen(context.Context, *Record) (string, error) {
	f.captures++
	return "/captured", nil
}
func (f *fakeRuntime) Exec(_ context.Context, r *Record, a protocol.ExecArgs, _ func(protocol.Stream)) (protocol.ExecResult, error) {
	if f.memory[r.SandboxID] != "in-memory-session" {
		return protocol.ExecResult{}, errors.New("memory lost")
	}
	return protocol.ExecResult{}, nil
}

// Only a fenced VM's disks can be saved.
func (f *fakeRuntime) SaveDisks(_ context.Context, r *Record, id string) (protocol.DiskSnapshotInfo, error) {
	if f.states[r.SandboxID] != "evicted" {
		return protocol.DiskSnapshotInfo{}, errors.New("VM still running")
	}
	if f.snapshots == nil {
		f.snapshots = map[string]protocol.DiskSnapshotInfo{}
	}
	f.snapshots[id] = protocol.DiskSnapshotInfo{ID: id, Template: r.Template, WorkspaceGB: r.WorkspaceGB, Bytes: 1}
	return f.snapshots[id], nil
}
func (f *fakeRuntime) DeleteDisks(_ context.Context, id string) error {
	delete(f.snapshots, id)
	return nil
}
func (f *fakeRuntime) ArchiveDisks(context.Context, protocol.ArchiveDisksArgs) (protocol.ArchiveResult, error) {
	return protocol.ArchiveResult{}, errors.New("not archived in tests")
}
func (f *fakeRuntime) CopyDisks(context.Context, protocol.CopyDisksArgs) (protocol.DiskSnapshotInfo, error) {
	return protocol.DiskSnapshotInfo{}, errors.New("not copied in tests")
}
func (f *fakeRuntime) DiskSnapshots() ([]protocol.DiskSnapshotInfo, error) {
	out := []protocol.DiskSnapshotInfo{}
	for _, s := range f.snapshots {
		out = append(out, s)
	}
	return out, nil
}
func (f *fakeRuntime) Worker(ctx context.Context, r *Record, action string, env map[string]string) (WorkerStatus, error) {
	if f.guestErr != nil {
		return WorkerStatus{}, f.guestErr
	}
	if action == "status" && f.guest != nil {
		return WorkerStatus{}, f.guest(ctx)
	}
	if action == "start" {
		f.worker = WorkerStatus{Running: true, ID: r.WorkerID}
		f.workerEnv = env
	}
	if action == "stop" {
		f.worker.Running = false
	}
	return f.worker, nil
}

type fakeCapacity struct {
	allow      bool
	held       map[string]bool
	releaseErr error
	onReserve  func()
}

func (f *fakeCapacity) Reserve(ctx context.Context, r *Record) error {
	if f.onReserve != nil {
		f.onReserve()
	}
	if err := f.Allow(ctx, r); err != nil {
		return err
	}
	if len(f.held) >= 1 && !f.held[r.SandboxID] {
		return ErrCapacity
	}
	f.held[r.SandboxID] = true
	return nil
}
func (f *fakeCapacity) Allow(context.Context, *Record) error {
	if !f.allow {
		return ErrCapacity
	}
	return nil
}
func (f *fakeCapacity) Release(_ context.Context, r *Record) error {
	if f.releaseErr != nil {
		return f.releaseErr
	}
	delete(f.held, r.SandboxID)
	return nil
}
func (f *fakeCapacity) Transfer(_ context.Context, r *Record, _, _ string, _ types.UID) error {
	f.held[r.SandboxID] = true
	return nil
}
func harness(t *testing.T) (*Manager, *fakeRuntime, *fakeCapacity, protocol.CreateArgs) {
	t.Helper()
	runtime := &fakeRuntime{states: map[string]string{}, memory: map[string]string{}}
	capacity := &fakeCapacity{allow: true, held: map[string]bool{}}
	manager := &Manager{Root: t.TempDir(), NodeUID: "node-1", RuntimePath: "/runtime/pinned", ToolsPath: "/tools/pinned", Runtime: runtime, Capacity: capacity}
	if err := manager.Load(context.Background()); err != nil {
		t.Fatal(err)
	}
	return manager, runtime, capacity, protocol.CreateArgs{SandboxID: uuid.NewString(), Template: "macos", VCPUs: 8, MemoryMB: 8192, WorkspaceGB: 10}
}
func TestResidentPauseRetainsCapacityAndMemoryAcrossRecovery(t *testing.T) {
	m, r, c, a := harness(t)
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	if err := m.Pause(ctx, a.SandboxID); err != nil {
		t.Fatal(err)
	}
	if !c.held[a.SandboxID] || !m.Snapshot()[0].Resident {
		t.Fatal("pause released resident charge")
	}
	recovered := &Manager{Root: m.Root, NodeUID: m.NodeUID, Runtime: r, Capacity: c}
	if err := recovered.Load(ctx); err != nil {
		t.Fatal(err)
	}
	if err := recovered.Resume(ctx, a.SandboxID); err != nil {
		t.Fatal(err)
	}
	if _, err := recovered.Exec(ctx, protocol.ExecArgs{SandboxID: a.SandboxID}, nil); err != nil {
		t.Fatal(err)
	}
	if r.creates != 1 {
		t.Fatal("recovery cold booted the sandbox")
	}
	if err := recovered.Delete(ctx, a.SandboxID); err != nil {
		t.Fatal(err)
	}
	if len(c.held) != 0 || len(recovered.Snapshot()) != 0 {
		t.Fatal("delete leaked ownership")
	}
}

// A create can wait for CI to give up a slot. Reports sent meanwhile must
// list the sandbox, or the server reads it as missing once the create ends.
func TestReportsListASandboxWhileItsCreateWaitsForCapacity(t *testing.T) {
	m, _, c, a := harness(t)
	var during []protocol.SandboxInfo
	c.onReserve = func() { during = m.Snapshot() }
	if err := m.Create(context.Background(), a); err != nil {
		t.Fatal(err)
	}
	if len(during) != 1 || during[0].ID != a.SandboxID || during[0].State != "creating" {
		t.Fatalf("report during the reservation wait: %+v", during)
	}
}

// A create waits for CI outside the gate, so other work on the host, such
// as a warm claim's residency hold, does not wait the up to 45 s with it
// (2026-12-11, ber1 b11). Reconcile meanwhile leaves the create alone.
func TestOtherWorkRunsWhileACreateWaitsForCapacity(t *testing.T) {
	m, r, c, a := harness(t)
	ctx := context.Background()
	c.onReserve = func() {
		done := make(chan error, 1)
		go func() { done <- m.Reconcile(ctx) }()
		select {
		case err := <-done:
			if err != nil {
				t.Errorf("reconcile during the reservation wait: %v", err)
			}
		case <-time.After(5 * time.Second):
			t.Error("reconcile waited on the create's reservation")
		}
	}
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	if r.creates != 1 || len(m.Snapshot()) != 1 || m.Snapshot()[0].State != "running" {
		t.Fatalf("create after a reconcile during its wait: creates=%d %+v", r.creates, m.Snapshot())
	}
}

// A delete while the create waits for capacity cancels the create, which
// boots nothing and holds nothing afterwards, even when its reservation
// was granted meanwhile (the fake ignores the cancel). The create fails
// with an error the server does not take for a capacity refusal, so it
// does not place the deleted sandbox on another host.
func TestDeleteCancelsACreateWaitingForCapacity(t *testing.T) {
	m, r, c, a := harness(t)
	ctx := context.Background()
	deleted := make(chan error, 1)
	c.onReserve = func() {
		go func() { deleted <- m.Delete(ctx, a.SandboxID) }()
		waitUntil(t, func() bool {
			m.Gate.Lock()
			defer m.Gate.Unlock()
			return m.waiting[a.SandboxID].deleted
		})
	}
	err := m.Create(ctx, a)
	if !errors.Is(err, errDeletedWhileReserving) || errors.Is(err, ErrCapacity) {
		t.Fatalf("create deleted during its wait: %v", err)
	}
	if err := <-deleted; err != nil {
		t.Fatalf("delete during the wait: %v", err)
	}
	if r.creates != 0 || len(c.held) != 0 || len(m.Snapshot()) != 0 {
		t.Fatalf("after the delete: creates=%d held=%v %+v", r.creates, c.held, m.Snapshot())
	}
	if _, err := os.Stat(filepath.Join(m.Root, a.SandboxID+".json")); !os.IsNotExist(err) {
		t.Fatalf("journal after the delete: %v", err)
	}
}

// A create queued behind another create's wait is cancelled at once, not
// once that wait, up to ciWait, ends.
func TestDeleteCancelsACreateQueuedBehindAnotherReservation(t *testing.T) {
	m, r, _, a := harness(t)
	ctx := context.Background()
	m.reserveSlot = make(chan struct{}, 1)
	m.reserveSlot <- struct{}{}
	created := make(chan error, 1)
	go func() { created <- m.Create(ctx, a) }()
	waitUntil(t, func() bool {
		m.Gate.Lock()
		defer m.Gate.Unlock()
		return m.waiting[a.SandboxID] != nil
	})
	if err := m.Delete(ctx, a.SandboxID); err != nil {
		t.Fatalf("delete of a queued create: %v", err)
	}
	if err := <-created; !errors.Is(err, errDeletedWhileReserving) {
		t.Fatalf("queued create: %v", err)
	}
	if r.creates != 0 || len(m.Snapshot()) != 0 {
		t.Fatalf("after the delete: creates=%d %+v", r.creates, m.Snapshot())
	}
}

func waitUntil(t *testing.T, done func() bool) {
	t.Helper()
	for deadline := time.Now().Add(5 * time.Second); !done(); time.Sleep(time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("timed out")
		}
	}
}

// The server places a create the host refused for capacity again after a
// short wait, under the same sandbox id and often on the same host. Once CI
// frees the slot, that create boots instead of failing as a duplicate.
func TestCreateRefusedForCapacitySucceedsWhenRetriedOnTheSameHost(t *testing.T) {
	m, r, c, a := harness(t)
	ctx := context.Background()
	c.allow = false
	if err := m.Create(ctx, a); !errors.Is(err, ErrCapacity) {
		t.Fatalf("refused create: %v", err)
	}
	c.allow = true
	if err := m.Create(ctx, a); err != nil {
		t.Fatalf("retried create: %v", err)
	}
	if r.creates != 1 || len(m.Snapshot()) != 1 || m.Snapshot()[0].State != "running" {
		t.Fatalf("retried create did not boot: creates=%d %+v", r.creates, m.Snapshot())
	}
	// The retried sandbox survives a host restart like any other.
	recovered := &Manager{Root: m.Root, NodeUID: m.NodeUID, Runtime: r, Capacity: c}
	if err := recovered.Load(ctx); err != nil {
		t.Fatal(err)
	}
	if s := recovered.Snapshot(); len(s) != 1 || s[0].State != "running" {
		t.Fatalf("after restart: %+v", s)
	}
}

func TestResidencyHoldOutlivesIdleGraceAndCIUntilItsOwnerEndsIt(t *testing.T) {
	m, r, c, a := harness(t)
	m.Grace = time.Nanosecond
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	if err := m.Hold(ctx, a.SandboxID, "amp:amp-thread", 0); err != nil {
		t.Fatal(err)
	}
	// The hold survives a host restart, CI demand and the idle grace.
	recovered := &Manager{Root: m.Root, NodeUID: m.NodeUID, Runtime: r, Capacity: c, Grace: time.Nanosecond}
	if err := recovered.Load(ctx); err != nil {
		t.Fatal(err)
	}
	c.allow = false
	time.Sleep(time.Millisecond)
	if err := recovered.Reconcile(ctx); err != nil {
		t.Fatal(err)
	}
	if r.states[a.SandboxID] != "running" || !c.held[a.SandboxID] {
		t.Fatal("idle eviction interrupted held guest work")
	}
	// A late release from an earlier turn leaves the current hold alone.
	if err := recovered.Release(a.SandboxID, "older-turn"); err != nil {
		t.Fatal(err)
	}
	if err := recovered.Reconcile(ctx); err != nil || r.states[a.SandboxID] != "running" {
		t.Fatal("a stale release ended the hold", err)
	}
	c.allow = true
	if err := recovered.Pause(ctx, a.SandboxID); err != nil {
		t.Fatal(err)
	}
	time.Sleep(time.Millisecond)
	if err := recovered.Reconcile(ctx); err != nil {
		t.Fatal(err)
	}
	if r.states[a.SandboxID] != "evicted" || c.held[a.SandboxID] {
		t.Fatal("the pause did not end the hold")
	}
	// A new turn resumes the evicted VM; releasing it makes it evictable again.
	if err := recovered.Hold(ctx, a.SandboxID, "amp:amp-thread", 0); err != nil || r.states[a.SandboxID] != "running" {
		t.Fatal("hold did not resume the sandbox", err)
	}
	if err := recovered.Release(a.SandboxID, "amp:amp-thread"); err != nil {
		t.Fatal(err)
	}
	time.Sleep(time.Millisecond)
	if err := recovered.Reconcile(ctx); err != nil || r.states[a.SandboxID] != "evicted" {
		t.Fatal("a released sandbox stayed resident", err)
	}
}

// A running VM already holds its charge, so holds on it, new or renewed, need
// no grant while CI holds it. A hold nobody renews expires, and the idle VM is
// checkpointed once its idle grace is up, not when CI asks for the room.
func TestHoldsOnARunningVMNeedNoGrantAndExpire(t *testing.T) {
	m, r, c, a := harness(t)
	m.Grace = time.Minute
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	if err := m.Hold(ctx, a.SandboxID, "commands", 0); err != nil {
		t.Fatal(err)
	}
	c.allow = false
	if err := m.Hold(ctx, a.SandboxID, "commands", 100*time.Millisecond); err != nil {
		t.Fatalf("renewing the current hold needed the grant: %v", err)
	}
	if err := m.Hold(ctx, a.SandboxID, "amp:other", 100*time.Millisecond); err != nil {
		t.Fatalf("a new hold on a running VM needed the grant: %v", err)
	}
	if err := m.Reconcile(ctx); err != nil || r.states[a.SandboxID] != "running" {
		t.Fatal("CI evicted a sandbox under a live hold", err)
	}
	time.Sleep(150 * time.Millisecond)
	if err := m.Reconcile(ctx); err != nil || r.states[a.SandboxID] != "running" {
		t.Fatal("CI demand evicted an idle VM before its grace was up", err)
	}
	m.Grace = time.Nanosecond
	if err := m.Reconcile(ctx); err != nil {
		t.Fatal(err)
	}
	if r.states[a.SandboxID] != "evicted" || c.held[a.SandboxID] {
		t.Fatal("an expired hold kept the VM past its idle grace")
	}
}

func TestExecHoldsAndLateLeasesDoNotReplaceNewerHolds(t *testing.T) {
	m, r, _, a := harness(t)
	m.Grace = time.Nanosecond
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	// The exec carries the next command's open hold, decided at 2000; the
	// previous command's lease, decided at 1000, arrives after it.
	if _, err := m.Exec(ctx, protocol.ExecArgs{SandboxID: a.SandboxID, Cmd: []string{"true"}, WorkID: "commands", IssuedAtMs: 2000}, nil); err != nil {
		t.Fatal(err)
	}
	if err := m.HoldIssued(ctx, a.SandboxID, "commands", 50*time.Millisecond, 1000); err != nil {
		t.Fatal(err)
	}
	time.Sleep(100 * time.Millisecond)
	if err := m.Reconcile(ctx); err != nil || r.states[a.SandboxID] != "running" {
		t.Fatal("a late lease turned the running command's open hold into one that expired", err)
	}
	// A newer lease does replace it.
	if err := m.HoldIssued(ctx, a.SandboxID, "commands", 50*time.Millisecond, 3000); err != nil {
		t.Fatal(err)
	}
	time.Sleep(100 * time.Millisecond)
	if err := m.Reconcile(ctx); err != nil || r.states[a.SandboxID] != "evicted" {
		t.Fatalf("a newer lease did not end on time: %v %s", err, r.states[a.SandboxID])
	}
}

func TestGuestCPUIntegratesIntoMonotonicReportedTime(t *testing.T) {
	m, r, _, a := harness(t)
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	r.cpuPermille = 500
	m.SampleCPU(ctx)
	time.Sleep(200 * time.Millisecond)
	m.SampleCPU(ctx)
	// Half a core for at least 200 ms is at least 100 ms of CPU time.
	if got := m.Snapshot()[0].CPUMs; got < 100 || got > 400 {
		t.Fatalf("cpu_ms = %d", got)
	}
	if err := m.Pause(ctx, a.SandboxID); err != nil {
		t.Fatal(err)
	}
	if m.Snapshot()[0].CPUMs != 0 {
		t.Fatal("a paused sandbox reported guest CPU")
	}
}

// A guest that stops answering is captured once, with the samples from before
// it froze. One paused during its probe is not frozen, and one that answers
// again can freeze again.
func TestFrozenGuestIsCapturedOnceWithItsLastSamples(t *testing.T) {
	var logs bytes.Buffer
	previous := slog.Default()
	slog.SetDefault(slog.New(slog.NewTextHandler(&logs, nil)))
	t.Cleanup(func() { slog.SetDefault(previous) })
	m, r, _, a := harness(t)
	ctx := t.Context()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	sample := func(err error, times int) {
		r.loadErr = err
		for range times {
			m.SampleCPU(ctx)
		}
	}
	frozen := errors.New("guest returned no completion proof")
	r.memoryState = "pressure-before-freeze"
	sample(nil, 1)
	sample(frozen, 1)
	if r.captures != 0 {
		t.Fatal("one failed probe counted as a freeze")
	}
	sample(frozen, 5)
	if r.captures != 1 || !strings.Contains(logs.String(), "stopped answering") || !strings.Contains(logs.String(), "pressure-before-freeze") || !strings.Contains(logs.String(), "/captured") {
		t.Fatalf("captures %d, logs %s", r.captures, logs.String())
	}
	sample(nil, 1)
	sample(frozen, 2)
	if r.captures != 2 {
		t.Fatalf("a second freeze was captured %d times", r.captures-1)
	}
	sample(nil, 1)
	sample(frozen, 1)
	r.onLoad = func() { m.records[a.SandboxID].Operation = "pause" }
	sample(frozen, 1)
	if r.captures != 2 {
		t.Fatal("a guest paused during its probe was captured")
	}
}
func TestIdleEvictionSparesWorkAndRetainsFailedFence(t *testing.T) {
	m, r, c, a := harness(t)
	m.Grace = time.Nanosecond
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	if _, err := m.Worker(ctx, a.SandboxID, "start", map[string]string{"ANTHROPIC_WORK_ID": "work-1"}); err != nil {
		t.Fatal(err)
	}
	c.allow = false
	if err := m.Reconcile(ctx); err != nil {
		t.Fatal(err)
	}
	if !c.held[a.SandboxID] {
		t.Fatal("idle eviction interrupted active work")
	}
	r.worker.Running = false
	r.saveErr = errors.New("checkpoint failed")
	if err := m.Reconcile(ctx); err == nil {
		t.Fatal("expected save failure")
	}
	if !c.held[a.SandboxID] {
		t.Fatal("failed checkpoint freed capacity")
	}
	r.saveErr = nil
	if err := m.Reconcile(ctx); err != nil {
		t.Fatal(err)
	}
	if c.held[a.SandboxID] || m.Snapshot()[0].Resident {
		t.Fatal("successful eviction kept charge")
	}
	if err := m.Resume(ctx, a.SandboxID); !errors.Is(err, ErrCapacity) {
		t.Fatalf("resume admitted while CI holds the grant: %v", err)
	}
}

// A guest whose agent stopped answering fails every idle eviction's busy
// check. Its VM kept its reservation for days (7708a317, 2026-12-29); once
// the guest counts as lost the eviction checkpoints without it, keeping the
// sandbox's memory and disk, and gives the reservation back.
func TestLostGuestIsCheckpointedWithoutItAndReleasesItsSlot(t *testing.T) {
	m, r, c, a := harness(t)
	m.Grace = time.Nanosecond
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	r.guestErr = errors.New("guest returned no completion proof")
	for range 2 {
		if err := m.Reconcile(ctx); err == nil {
			t.Fatal("eviction succeeded without an answering guest")
		}
	}
	if info := m.Snapshot()[0]; !c.held[a.SandboxID] || !info.Resident || info.State != "error" {
		t.Fatalf("a failed eviction released the slot: held=%t %+v", c.held[a.SandboxID], info)
	}
	m.records[a.SandboxID].FailingSince = time.Now().Add(-guestLostAfter + time.Minute)
	if err := m.Reconcile(ctx); err == nil || !c.held[a.SandboxID] {
		t.Fatalf("the guest was given up early: err=%v held=%t", err, c.held[a.SandboxID])
	}
	m.records[a.SandboxID].FailingSince = time.Now().Add(-guestLostAfter)
	if err := m.Reconcile(ctx); err != nil {
		t.Fatal(err)
	}
	info := m.Snapshot()[0]
	if c.held[a.SandboxID] || info.Resident || info.State != "paused" {
		t.Fatalf("the checkpointed sandbox kept its slot: held=%t %+v", c.held[a.SandboxID], info)
	}
	if r.memory[a.SandboxID] == "" || r.stops != 0 || m.disksSynced(a.SandboxID) {
		t.Fatalf("checkpoint lost memory or claimed flushed disks: memory=%q stops=%d", r.memory[a.SandboxID], r.stops)
	}
	if m.records[a.SandboxID].FailingSince != (time.Time{}) {
		t.Fatal("a successful checkpoint kept the failure clock")
	}
	// A wake restores the dead guest. Rather than run it, and hold the slot,
	// until the next guest-less checkpoint, the host stops it, keeping its
	// disk, and later wakes are refused without taking the slot.
	// The wake's command deadline ends the readiness wait, so the stop
	// cannot use it (staging, 2027-01-02: the VM kept running and held its
	// slot for another guest-less checkpoint).
	wake, cancel := context.WithTimeout(ctx, 20*time.Millisecond)
	defer cancel()
	if err := m.Resume(wake, a.SandboxID); err == nil {
		t.Fatal("resumed a guest that does not answer")
	}
	info = m.Snapshot()[0]
	if c.held[a.SandboxID] || info.Resident || info.State != "error" || r.stops != 1 || r.states[a.SandboxID] != "stopped" {
		t.Fatalf("failed resume kept the slot: held=%t stops=%d %+v", c.held[a.SandboxID], r.stops, info)
	}
	if err := m.Resume(ctx, a.SandboxID); err == nil || c.held[a.SandboxID] {
		t.Fatalf("a stopped sandbox took its slot back: err=%v held=%t", err, c.held[a.SandboxID])
	}
	if err := m.Reconcile(ctx); err != nil || c.held[a.SandboxID] || m.Snapshot()[0].State != "error" {
		t.Fatalf("reconcile revived the stopped sandbox: err=%v", err)
	}
}

// A guest that answers again after a guest-less checkpoint resumes normally.
func TestGuestlessCheckpointResumesWhenTheGuestAnswers(t *testing.T) {
	m, r, c, a := harness(t)
	m.Grace = time.Nanosecond
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	r.guestErr = errors.New("guest returned no completion proof")
	if err := m.Reconcile(ctx); err == nil {
		t.Fatal("eviction succeeded without an answering guest")
	}
	m.records[a.SandboxID].FailingSince = time.Now().Add(-guestLostAfter)
	if err := m.Reconcile(ctx); err != nil {
		t.Fatal(err)
	}
	r.guestErr = nil
	if err := m.Resume(ctx, a.SandboxID); err != nil {
		t.Fatal(err)
	}
	if info := m.Snapshot()[0]; !c.held[a.SandboxID] || info.State != "running" || r.stops != 0 || m.records[a.SandboxID].GuestlessCheckpoint {
		t.Fatalf("resume: held=%t stops=%d %+v", c.held[a.SandboxID], r.stops, info)
	}
}

// A VM whose runtime cannot be recovered at all is stopped after
// stopFailingAfter: it keeps its disk for the server's delete and stops
// holding its slot.
func TestUnrecoverableVMIsStoppedKeepingItsDisk(t *testing.T) {
	m, r, c, a := harness(t)
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	rec := m.records[a.SandboxID]
	rec.State, rec.Operation = "error", "pause"
	r.errorRecovery = errors.New("runtime rejected transition")
	if err := m.Reconcile(ctx); err == nil {
		t.Fatal("recovery succeeded")
	}
	if rec.FailingSince.IsZero() {
		t.Fatal("a failed recovery did not start the failure clock")
	}
	rec.FailingSince = time.Now().Add(-stopFailingAfter + time.Minute)
	if err := m.Reconcile(ctx); err == nil || r.stops != 0 || !c.held[a.SandboxID] {
		t.Fatalf("stopped early: err=%v stops=%d held=%t", err, r.stops, c.held[a.SandboxID])
	}
	rec.FailingSince = time.Now().Add(-stopFailingAfter)
	if err := m.Reconcile(ctx); err != nil {
		t.Fatal(err)
	}
	info := m.Snapshot()[0]
	if r.stops != 1 || c.held[a.SandboxID] || info.Resident || info.State != "error" || r.states[a.SandboxID] != "stopped" {
		t.Fatalf("stop: stops=%d held=%t state=%q %+v", r.stops, c.held[a.SandboxID], r.states[a.SandboxID], info)
	}
	recovers := r.recovers
	if err := m.Reconcile(ctx); err != nil || r.recovers != recovers || r.stops != 1 {
		t.Fatalf("a stopped sandbox was retried: err=%v", err)
	}
	// A restart finds it lost and keeps it released until the server deletes it.
	restarted := &Manager{Root: m.Root, NodeUID: m.NodeUID, Runtime: r, Capacity: c}
	if err := restarted.Load(ctx); err != nil {
		t.Fatal(err)
	}
	if c.held[a.SandboxID] || restarted.Snapshot()[0].State != "error" {
		t.Fatal("a restart took the stopped sandbox's slot back")
	}
	if err := restarted.Delete(ctx, a.SandboxID); err != nil || len(restarted.Snapshot()) != 0 {
		t.Fatalf("delete: %v", err)
	}
}

// A worker's guest that stops answering is never evicted or paused, so only
// its failing status checks can bound how long it holds its slot. An answer
// before stopFailingAfter restarts the clock.
func TestFrozenWorkerGuestIsStoppedKeepingItsDisk(t *testing.T) {
	m, r, c, a := harness(t)
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	if _, err := m.Worker(ctx, a.SandboxID, "start", map[string]string{"ANTHROPIC_WORK_ID": "work-1"}); err != nil {
		t.Fatal(err)
	}
	rec := m.records[a.SandboxID]
	r.guestErr = errors.New("guest returned no completion proof")
	if err := m.Reconcile(ctx); err == nil || rec.FailingSince.IsZero() {
		t.Fatalf("a failed worker status did not start the failure clock: err=%v", err)
	}
	r.guestErr = nil
	if err := m.Reconcile(ctx); err != nil || !rec.FailingSince.IsZero() {
		t.Fatalf("an answering guest kept the failure clock: err=%v since=%v", err, rec.FailingSince)
	}
	r.guestErr = errors.New("guest returned no completion proof")
	_ = m.Reconcile(ctx)
	rec.FailingSince = time.Now().Add(-stopFailingAfter + time.Minute)
	if err := m.Reconcile(ctx); err == nil || r.stops != 0 || !c.held[a.SandboxID] {
		t.Fatalf("stopped early: err=%v stops=%d held=%t", err, r.stops, c.held[a.SandboxID])
	}
	rec.FailingSince = time.Now().Add(-stopFailingAfter)
	if err := m.Reconcile(ctx); err != nil {
		t.Fatal(err)
	}
	info := m.Snapshot()[0]
	if r.stops != 1 || c.held[a.SandboxID] || info.Resident || info.State != "error" || r.states[a.SandboxID] != "stopped" {
		t.Fatalf("stop: stops=%d held=%t state=%q %+v", r.stops, c.held[a.SandboxID], r.states[a.SandboxID], info)
	}
	if err := m.Reconcile(ctx); err != nil || r.stops != 1 {
		t.Fatalf("a stopped worker sandbox was retried: err=%v", err)
	}
}

// A guest still running a command refuses idle eviction and pause without
// changing anything, so the sandbox must stay running, not turn to error.
func TestBusyGuestStaysRunningThroughIdleEvictionAndPause(t *testing.T) {
	m, r, c, a := harness(t)
	m.Grace = time.Nanosecond
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	r.busy = true
	if err := m.Reconcile(ctx); !errors.Is(err, errGuestBusy) {
		t.Fatalf("idle eviction of a busy guest: %v", err)
	}
	if err := m.Pause(ctx, a.SandboxID); !errors.Is(err, errGuestBusy) {
		t.Fatalf("pause of a busy guest: %v", err)
	}
	if s := m.Snapshot()[0]; s.State != "running" || !s.Resident || !c.held[a.SandboxID] {
		t.Fatalf("a busy guest's refusal changed the sandbox: %+v", s)
	}
	r.busy = false
	if err := m.Reconcile(ctx); err != nil {
		t.Fatal(err)
	}
	if s := m.Snapshot()[0]; s.State != "paused" || s.Resident || c.held[a.SandboxID] {
		t.Fatalf("eviction after the guest went idle: %+v", s)
	}
}

// A guest that keeps reporting work (a leaked exec marker) must not hold its
// sandbox past its lifetime: a forced pause skips the guest's busy check and
// the idle eviction then frees the VM's slot.
func TestForcePauseOverridesABusyGuestButNotHostTrackedWork(t *testing.T) {
	m, r, c, a := harness(t)
	m.Grace = time.Nanosecond
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	r.busy = true
	if err := m.Pause(ctx, a.SandboxID); !errors.Is(err, errGuestBusy) {
		t.Fatalf("plain pause of a busy guest: %v", err)
	}
	m.active[a.SandboxID]++
	if err := m.ForcePause(ctx, a.SandboxID); err == nil {
		t.Fatal("forced pause ran over an exec the host still tracks")
	}
	m.active[a.SandboxID]--
	if err := m.ForcePause(ctx, a.SandboxID); err != nil {
		t.Fatal(err)
	}
	if err := m.Reconcile(ctx); err != nil {
		t.Fatal(err)
	}
	if s := m.Snapshot()[0]; s.State != "paused" || s.Resident || c.held[a.SandboxID] {
		t.Fatalf("forced pause did not free the slot: %+v", s)
	}
}

// A running VM already holds its charge, so commands into it (log reads,
// stdin, cancel) work while CI holds the grant. Resuming one still needs it.
func TestExecIntoRunningSandboxNeedsNoGrantButResumeDoes(t *testing.T) {
	m, _, c, a := harness(t)
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	if err := m.Hold(ctx, a.SandboxID, "commands", 0); err != nil {
		t.Fatal(err)
	}
	c.allow = false
	if _, err := m.Exec(ctx, protocol.ExecArgs{SandboxID: a.SandboxID}, nil); err != nil {
		t.Fatalf("exec into a running sandbox needed the grant: %v", err)
	}
	if err := m.Release(a.SandboxID, "commands"); err != nil {
		t.Fatal(err)
	}
	c.allow = true
	if err := m.Pause(ctx, a.SandboxID); err != nil {
		t.Fatal(err)
	}
	c.allow = false
	if _, err := m.Exec(ctx, protocol.ExecArgs{SandboxID: a.SandboxID}, nil); !errors.Is(err, ErrCapacity) {
		t.Fatalf("exec resumed a paused sandbox without the grant: %v", err)
	}
	if m.Snapshot()[0].State != "paused" {
		t.Fatal("refused exec changed the sandbox's state")
	}
}
func TestConcurrentCreatesCannotOverbookLastSlot(t *testing.T) {
	m, r, c, a := harness(t)
	var wg sync.WaitGroup
	success := make(chan string, 2)
	for i := 0; i < 2; i++ {
		a := a
		a.SandboxID = uuid.NewString()
		wg.Add(1)
		go func() {
			defer wg.Done()
			if m.Create(context.Background(), a) == nil {
				success <- a.SandboxID
			}
		}()
	}
	wg.Wait()
	if len(success) != 1 || r.creates != 1 || len(c.held) != 1 {
		t.Fatalf("overbooked: successes %d creates %d charges %d", len(success), r.creates, len(c.held))
	}
}
func TestReportsAndCILaunchDoNotWaitForCheckpoint(t *testing.T) {
	m, r, c, a := harness(t)
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	c.allow = false
	m.Grace = time.Nanosecond
	r.saveStarted = make(chan struct{})
	r.saveRelease = make(chan struct{})
	done := make(chan error, 1)
	go func() { done <- m.Reconcile(ctx) }()
	<-r.saveStarted
	s := &Service{manager: m, ready: true}
	started := time.Now()
	if _, err := s.LaunchGuard(ctx, "ci"); !errors.Is(err, ErrCapacity) {
		t.Fatal(err)
	}
	if len(m.Snapshot()) != 1 || time.Since(started) > 100*time.Millisecond {
		t.Fatal("slow checkpoint blocked CI worker or heartbeat")
	}
	close(r.saveRelease)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

// On 2026-12-29 a frozen guest on larch-b09 held the gate for 30 seconds of
// every 31, and the host refused every CI runner for four days. While
// Reconcile waits on such a guest, CI launches, the sandbox keeps its charge,
// and a delete ends the wait instead of sitting it out.
func TestFrozenGuestBlocksNeitherCILaunchNorDelete(t *testing.T) {
	for name, freeze := range map[string]func(*testing.T, *Manager, *fakeRuntime, string){
		"failed eviction": func(t *testing.T, m *Manager, r *fakeRuntime, _ string) {
			m.Grace = time.Nanosecond
			r.saveErr = errors.New("guest returned no completion proof")
			if m.Reconcile(t.Context()) == nil {
				t.Fatal("expected the eviction to fail")
			}
		},
		"running worker": func(t *testing.T, m *Manager, _ *fakeRuntime, id string) {
			if _, err := m.Worker(t.Context(), id, "start", map[string]string{"ANTHROPIC_WORK_ID": "work-1"}); err != nil {
				t.Fatal(err)
			}
		},
	} {
		t.Run(name, func(t *testing.T) {
			m, r, _, a := harness(t)
			capacity, _, _ := capacityFixture()
			m.Capacity = capacity
			ctx := t.Context()
			if err := m.Create(ctx, a); err != nil {
				t.Fatal(err)
			}
			freeze(t, m, r, a.SandboxID)
			waiting := make(chan struct{})
			r.guest = func(ctx context.Context) error {
				close(waiting)
				<-ctx.Done()
				return ctx.Err()
			}
			reconcileCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
			defer cancel()
			done := make(chan error, 1)
			go func() { done <- m.Reconcile(reconcileCtx) }()
			<-waiting

			s := &Service{manager: m, capacity: capacity, ready: true}
			release, err := s.LaunchGuard(ctx, "ci")
			if err != nil {
				t.Fatalf("CI launch while the guest hangs: %v", err)
			}
			release()
			pods := capacity.Kube.CoreV1().Pods(Namespace)
			if _, err := pods.Get(ctx, reservationName(a.SandboxID, "mac-1"), metav1.GetOptions{}); err != nil {
				t.Fatalf("the hung sandbox lost its charge: %v", err)
			}

			if err := m.Delete(ctx, a.SandboxID); err != nil {
				t.Fatal(err)
			}
			if err := <-done; err != nil || reconcileCtx.Err() != nil {
				t.Fatalf("the delete waited for the guest: %v, %v", err, reconcileCtx.Err())
			}
			if len(m.Snapshot()) != 0 || len(r.states) != 0 {
				t.Fatalf("after the delete: %+v, VMs %v", m.Snapshot(), r.states)
			}
		})
	}
}
func TestRecoveryRefusesWrongOwnerAndNeverFreesUnknownVM(t *testing.T) {
	m, r, c, a := harness(t)
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	wrong := &Manager{Root: m.Root, NodeUID: "replacement", Runtime: r, Capacity: c}
	err := wrong.Load(ctx)
	if err == nil {
		t.Fatal("accepted previous Node incarnation")
	}
	// The operator has to know which sandbox and which Node to reconcile.
	if !strings.Contains(err.Error(), a.SandboxID) || !strings.Contains(err.Error(), m.NodeUID) {
		t.Fatalf("error %q names neither the sandbox nor its Node", err)
	}
	guard := &Service{err: err}
	if _, gerr := guard.LaunchGuard(ctx, "ci"); gerr == nil || !strings.Contains(gerr.Error(), a.SandboxID) {
		t.Fatalf("launch refused with %v, want the foreign sandbox named", gerr)
	}
	r.errorRecovery = errors.New("runtime unreachable")
	recovered := &Manager{Root: m.Root, NodeUID: m.NodeUID, Runtime: r, Capacity: c}
	if err := recovered.Load(ctx); err != nil {
		t.Fatal(err)
	}
	if !c.held[a.SandboxID] || recovered.Snapshot()[0].State != "error" {
		t.Fatal("unknown VM became free capacity")
	}
}

// A VM found with no process and no checkpoint holds no CPU or memory: it
// gives its slot back once, without being retried every reconcile, and stays
// listed in error until the server deletes it.
func TestLostVMReleasesItsReservationOnceUntilDeleted(t *testing.T) {
	m, r, c, a := harness(t)
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	r.errorRecovery = fmt.Errorf("sandbox process lost without a checkpoint; %w", ErrVMLost)
	c.releaseErr = errors.New("API unavailable")
	recovered := &Manager{Root: m.Root, NodeUID: m.NodeUID, Runtime: r, Capacity: c}
	if err := recovered.Load(ctx); err != nil {
		t.Fatal(err)
	}
	if !c.held[a.SandboxID] || !recovered.Snapshot()[0].Resident {
		t.Fatal("a failed release dropped the reservation")
	}
	c.releaseErr = nil
	if err := recovered.Reconcile(ctx); err != nil {
		t.Fatal(err)
	}
	info := recovered.Snapshot()[0]
	if c.held[a.SandboxID] || info.Resident || info.State != "error" {
		t.Fatalf("lost VM kept its slot: held %v, %+v", c.held[a.SandboxID], info)
	}
	// The release is journaled, so neither a reconcile nor a restart retries it.
	again := &Manager{Root: m.Root, NodeUID: m.NodeUID, Runtime: r, Capacity: c}
	if err := again.Load(ctx); err != nil {
		t.Fatal(err)
	}
	before := r.recovers
	for i := 0; i < 3; i++ {
		if err := again.Reconcile(ctx); err != nil {
			t.Fatal(err)
		}
	}
	if r.recovers != before {
		t.Fatalf("lost VM was recovered %d more times", r.recovers-before)
	}
	if err := again.Delete(ctx, a.SandboxID); err != nil || len(again.Snapshot()) != 0 {
		t.Fatal("lost VM could not be deleted", err)
	}
}
func TestInterruptedDeleteIsRetriedAfterRestart(t *testing.T) {
	m, r, c, a := harness(t)
	ctx := context.Background()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	c.releaseErr = errors.New("API unavailable")
	if m.Delete(ctx, a.SandboxID) == nil {
		t.Fatal("expected failure")
	}
	c.releaseErr = nil
	recovered := &Manager{Root: m.Root, NodeUID: m.NodeUID, Runtime: r, Capacity: c}
	if err := recovered.Load(ctx); err != nil {
		t.Fatal(err)
	}
	if err := recovered.Reconcile(ctx); err != nil {
		t.Fatal(err)
	}
	if len(c.held) != 0 {
		t.Fatal("reservation leaked")
	}
	if _, err := os.Stat(filepath.Join(m.Root, a.SandboxID+".json")); !os.IsNotExist(err) {
		t.Fatal("journal leaked")
	}
}

// A host that cannot reach the server never receives a delete for a create
// that failed there, so recovery must free the slot itself.
func TestFailedCreateIsDeletedAndReleasedAfterRestart(t *testing.T) {
	m, r, c, a := harness(t)
	ctx := context.Background()
	r.createErr = errors.New("VM exited before guest readiness")
	if m.Create(ctx, a) == nil {
		t.Fatal("expected create failure")
	}
	if !c.held[a.SandboxID] {
		t.Fatal("uncertain start released its reservation before the VM was deleted")
	}
	r.createErr = nil
	r.errorRecovery = errors.New("creation did not finish")
	recovered := &Manager{Root: m.Root, NodeUID: m.NodeUID, Runtime: r, Capacity: c}
	if err := recovered.Load(ctx); err != nil {
		t.Fatal(err)
	}
	if err := recovered.Reconcile(ctx); err != nil {
		t.Fatal(err)
	}
	if len(c.held) != 0 || len(r.states) != 0 || len(recovered.Snapshot()) != 0 {
		t.Fatalf("failed create kept its slot: held=%v vms=%v reported=%v", c.held, r.states, recovered.Snapshot())
	}
	if _, err := os.Stat(filepath.Join(m.Root, a.SandboxID+".json")); !os.IsNotExist(err) {
		t.Fatal("journal leaked")
	}
	r.errorRecovery = nil
	if err := recovered.Create(ctx, a); err != nil {
		t.Fatalf("retrying the create: %v", err)
	}
}
func TestDispatchFencesOwnerAndKeepsCredentialsOutOfJournal(t *testing.T) {
	m, _, _, a := harness(t)
	ctx := context.Background()
	data, _ := json.Marshal(a)
	result := m.Dispatch(ctx, protocol.Command{Op: protocol.OpCreate, Args: data}, nil)
	if result.OK {
		t.Fatal("missing generation accepted")
	}
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	if _, err := m.Worker(ctx, a.SandboxID, "start", map[string]string{"ANTHROPIC_WORK_ID": "work-1", "ANTHROPIC_WORK_SECRET": "never-store-me"}); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(m.Root, a.SandboxID+".json"))
	if err != nil {
		t.Fatal(err)
	}
	var journal map[string]any
	if err = json.Unmarshal(data, &journal); err != nil {
		t.Fatal(err)
	}
	if journal["env"] != nil {
		t.Fatal("credentials persisted")
	}
	if journal["runtime_path"] != "/runtime/pinned" || journal["tools_path"] != "/tools/pinned" {
		t.Fatal("runtime compatibility was not pinned")
	}
}

func TestFailedPrelaunchReservationReleaseRetriesWithoutVM(t *testing.T) {
	m, r, c, a := harness(t)
	c.allow = false
	c.releaseErr = errors.New("API unavailable")
	if m.Create(context.Background(), a) == nil {
		t.Fatal("expected admission failure")
	}
	if r.creates != 0 || !m.Snapshot()[0].Resident {
		t.Fatal("unresolved reservation not retained")
	}
	c.releaseErr = nil
	recovered := &Manager{Root: m.Root, NodeUID: m.NodeUID, Runtime: r, Capacity: c}
	if err := recovered.Load(context.Background()); err != nil {
		t.Fatal(err)
	}
	if err := recovered.Reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	if recovered.Snapshot()[0].Resident || recovered.records[a.SandboxID].Operation != "" {
		t.Fatal("release did not settle")
	}
}
func TestEmptyReportIsAnArraySoMissingVMsAreReconciled(t *testing.T) {
	m, _, _, _ := harness(t)
	data, err := json.Marshal(m.Snapshot())
	if err != nil || string(data) != "[]" {
		t.Fatalf("missing ownership report: %s %v", data, err)
	}
}

// A restore the server stopped waiting for is retried with a newly presigned
// URL; it is the same archive.
func TestRetriedRestoreMatchesItsJournalWhateverItsURL(t *testing.T) {
	m, runtime, _, a := harness(t)
	ctx := context.Background()
	a.FromArchive = &protocol.ArchiveSource{URL: "https://store/archive?sig=1", Bytes: 1024, SHA256: "abc"}
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	retry := a
	retry.FromArchive = &protocol.ArchiveSource{URL: "https://store/archive?sig=2", Bytes: 1024, SHA256: "abc"}
	if err := m.Create(ctx, retry); err != nil || runtime.creates != 1 {
		t.Fatalf("retried restore not matched: %v, creates %d", err, runtime.creates)
	}
	other := a
	other.FromArchive = &protocol.ArchiveSource{URL: "https://store/archive?sig=1", Bytes: 1024, SHA256: "def"}
	if m.Create(ctx, other) == nil {
		t.Fatal("a different archive matched")
	}
}

// A restore's image pull runs before the host gate: CI launches need the gate,
// and on 2026-12-02 a 23-minute pull under it kept CI off ber1 b03.
func TestRestorePreparesItsImageOutsideTheGate(t *testing.T) {
	m, runtime, _, a := harness(t)
	a.TemplateTag = "ghcr.io/tuist/tuist-runner@sha256:" + strings.Repeat("a", 64)
	a.FromArchive = &protocol.ArchiveSource{URL: "https://store/archive", Bytes: 1024, SHA256: "abc"}
	var prepared []string
	runtime.prepare = func(template, tag string) error {
		if !m.Gate.TryLock() {
			t.Error("the image was prepared under the host gate")
		} else {
			m.Gate.Unlock()
		}
		prepared = append(prepared, template+" "+tag)
		return nil
	}
	if err := m.Create(t.Context(), a); err != nil {
		t.Fatal(err)
	}
	if len(prepared) != 1 || prepared[0] != a.Template+" "+a.TemplateTag || runtime.creates != 1 {
		t.Fatalf("prepared %v, creates %d", prepared, runtime.creates)
	}

	// A failed preparation reserves and journals nothing.
	other := a
	other.SandboxID = uuid.NewString()
	runtime.prepare = func(string, string) error { return ErrCapacity }
	if err := m.Create(t.Context(), other); !errors.Is(err, ErrCapacity) || m.records[other.SandboxID] != nil || runtime.creates != 1 {
		t.Fatalf("failed preparation: %v, creates %d", err, runtime.creates)
	}

	// A cold create pulls nothing first.
	cold, coldRuntime, _, coldArgs := harness(t)
	coldRuntime.prepare = runtime.prepare
	if err := cold.Create(t.Context(), coldArgs); err != nil {
		t.Fatalf("cold create: %v", err)
	}
}

// A restore pulling its archived image is listed as creating, or the server
// abandons it 150 seconds in (2026-12-07). The same create sent again after
// a reconnect waits on that pull rather than starting a second one.
func TestRestorePullingItsImageIsReportedAndPulledOnce(t *testing.T) {
	m, runtime, _, a := harness(t)
	a.TemplateTag = "ghcr.io/tuist/tuist-runner@sha256:" + strings.Repeat("b", 64)
	a.FromArchive = &protocol.ArchiveSource{URL: "https://store/archive?sig=1", Bytes: 1024, SHA256: "abc"}
	started, release := make(chan struct{}), make(chan struct{})
	pulls := 0
	runtime.prepare = func(string, string) error {
		pulls++
		close(started)
		<-release
		return nil
	}
	first := make(chan error, 1)
	go func() { first <- m.Create(t.Context(), a) }()
	<-started

	listed := m.Snapshot()
	if len(listed) != 1 || listed[0].ID != a.SandboxID || listed[0].State != "creating" {
		t.Fatalf("restore pulling its image not reported: %+v", listed)
	}

	resent := a
	resent.FromArchive = &protocol.ArchiveSource{URL: "https://store/archive?sig=2", Bytes: 1024, SHA256: "abc"}
	second := make(chan error, 1)
	go func() { second <- m.Create(t.Context(), resent) }()
	close(release)
	if err := <-first; err != nil {
		t.Fatal(err)
	}
	if err := <-second; err != nil {
		t.Fatalf("resent create: %v", err)
	}
	if pulls != 1 || runtime.creates != 1 {
		t.Fatalf("pulls %d, creates %d", pulls, runtime.creates)
	}
	if listed := m.Snapshot(); len(listed) != 1 || listed[0].State != "running" {
		t.Fatalf("after the restore: %+v", listed)
	}

	// A failed pull leaves nothing listed.
	other := a
	other.SandboxID = uuid.NewString()
	runtime.prepare = func(string, string) error { return ErrCapacity }
	if err := m.Create(t.Context(), other); !errors.Is(err, ErrCapacity) {
		t.Fatalf("failed pull: %v", err)
	}
	if listed := m.Snapshot(); len(listed) != 1 {
		t.Fatalf("failed restore still listed: %+v", listed)
	}
}

// A disk snapshot needs a pause that synced the guest's disks and no resume
// since. Saving evicts a resident VM first, which gives its slot back.
func TestSaveDisksRequiresSyncedPauseAndEvictsFirst(t *testing.T) {
	m, r, c, a := harness(t)
	ctx := t.Context()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	snapshot := uuid.NewString()
	r.unflushed = true
	if err := m.Pause(ctx, a.SandboxID); err != nil {
		t.Fatal(err)
	}
	if _, err := m.SaveDisks(ctx, a.SandboxID, snapshot, false); err == nil {
		t.Fatal("saved the disks of a pause that did not sync them")
	}
	if err := m.Resume(ctx, a.SandboxID); err != nil {
		t.Fatal(err)
	}
	r.unflushed = false
	if err := m.Pause(ctx, a.SandboxID); err != nil {
		t.Fatal(err)
	}
	info, err := m.SaveDisks(ctx, a.SandboxID, snapshot, false)
	if err != nil || info.ID != snapshot {
		t.Fatalf("save: %+v %v", info, err)
	}
	if rec := m.records[a.SandboxID]; rec.Resident || rec.State != "paused" || c.held[a.SandboxID] {
		t.Fatalf("saved without giving the slot back: %+v held=%v", rec, c.held)
	}
	if got := m.DiskSnapshots(); len(got) != 1 || got[0].ID != snapshot {
		t.Fatalf("reported snapshots %+v", got)
	}
	// A sandbox from the snapshot runs the image it was saved from, and one
	// from a snapshot the host lacks fails before reserving anything.
	r.snapshots[snapshot] = protocol.DiskSnapshotInfo{ID: snapshot, Template: "macos", TemplateTag: "image@sha256:old", WorkspaceGB: 10}
	cloned := a
	cloned.SandboxID = uuid.NewString()
	cloned.FromDiskSnapshot = snapshot
	c.held = map[string]bool{}
	if err := m.Create(ctx, cloned); err != nil {
		t.Fatal(err)
	}
	if tag := m.records[cloned.SandboxID].TemplateTag; tag != "image@sha256:old" {
		t.Fatalf("snapshot sandbox reports tag %q", tag)
	}
	missing := a
	missing.SandboxID = uuid.NewString()
	missing.FromDiskSnapshot = uuid.NewString()
	if err := m.Create(ctx, missing); !errors.Is(err, errSnapshotNotFound) || m.records[missing.SandboxID] != nil {
		t.Fatalf("create from a missing snapshot: %v", err)
	}
	for range 2 {
		if err := m.DeleteDisks(ctx, snapshot); err != nil {
			t.Fatal(err)
		}
	}
	if got := m.DiskSnapshots(); len(got) != 0 {
		t.Fatalf("deleted snapshot still reported: %+v", got)
	}
}

// A save that asks for a shutdown stops the guest cleanly instead of
// checkpointing it, gives the slot back, and the sandbox never resumes.
func TestSaveDisksWithShutdownStopsTheGuestAndRefusesResume(t *testing.T) {
	m, r, c, a := harness(t)
	ctx := t.Context()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	if err := m.Pause(ctx, a.SandboxID); err != nil {
		t.Fatal(err)
	}
	snapshot := uuid.NewString()
	if info, err := m.SaveDisks(ctx, a.SandboxID, snapshot, true); err != nil || info.ID != snapshot {
		t.Fatalf("save: %+v %v", info, err)
	}
	if r.shutdowns != 1 {
		t.Fatalf("saved without shutting the guest down: %d shutdowns", r.shutdowns)
	}
	if rec := m.records[a.SandboxID]; rec.Resident || !rec.ShutDown || c.held[a.SandboxID] {
		t.Fatalf("saved without giving the slot back: %+v held=%v", rec, c.held)
	}
	if err := m.Resume(ctx, a.SandboxID); err == nil {
		t.Fatal("resumed a sandbox whose guest was shut down")
	}
	if err := m.Delete(ctx, a.SandboxID); err != nil {
		t.Fatal(err)
	}
}
