package sandbox

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"
	"strings"

	"github.com/tuist/tuist/infra/sandboxd/internal/firecracker"
	"github.com/tuist/tuist/infra/sandboxd/internal/vm"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

// vmExitedReason starts the error of a sandbox whose Firecracker process
// the daemon saw exit (watch). Only those are recoverable: every other
// error leaves a VM that may still write the disks, or disks that are not
// whole.
const vmExitedReason = "firecracker exited"

// ErrNotRecoverable refuses a recover of a sandbox whose disks cannot be
// trusted to cold boot.
var ErrNotRecoverable = errors.New("sandbox is not recoverable")

// RecoverSandbox makes a sandbox whose VM exited unexpectedly (an OOM kill, a
// crash) paused again with cold_boot set, so the next resume boots its
// kernel on its own disks, as after an abrupt daemon restart: files the
// guest had written back survive, processes and the last seconds of
// unflushed writes do not. Its memory image is from before the VM ran and
// is never loaded again. A sandbox already paused for a cold boot answers
// as recovered, so a retried recover is harmless.
func (m *Manager) RecoverSandbox(_ context.Context, id string) (err error) {
	defer func() { m.metrics.observe(protocol.OpRecover, err) }()
	sb, err := m.get(id)
	if err != nil {
		return err
	}
	sb.opMu.Lock()
	defer sb.opMu.Unlock()
	if !m.current(id, sb) {
		return fmt.Errorf("%w: %s", ErrNotFound, id)
	}
	sb.mu.Lock()
	err = m.recoverLocked(sb, id)
	sb.mu.Unlock()
	if err == nil {
		m.refreshGauges()
	}
	return err
}

// recoverLocked checks and rewrites the metadata under sb.mu.
func (m *Manager) recoverLocked(sb *Sandbox, id string) error {
	if sb.meta.State == protocol.StatePaused && sb.meta.ColdBoot {
		return nil
	}
	if sb.meta.State != protocol.StateError || sb.inst != nil || !strings.HasPrefix(sb.meta.Error, vmExitedReason) {
		return fmt.Errorf("%w: %s is %s (%s)", ErrNotRecoverable, id, sb.meta.State, sb.meta.Error)
	}
	for _, name := range []string{firecracker.RootfsPath, firecracker.WorkspacePath, firecracker.KernelPath} {
		if !vm.Exists(filepath.Join(sb.root, name)) {
			return fmt.Errorf("%w: %s is missing %s", ErrNotRecoverable, id, name)
		}
	}
	// A VM that died while its disks still arrived from its archive left
	// them partial.
	for _, name := range lazyDiskNames {
		if vm.Exists(filepath.Join(sb.root, name+lazyDiskSuffix)) {
			return fmt.Errorf("%w: %s's disks were still loading from its archive", ErrNotRecoverable, id)
		}
	}
	meta := sb.meta
	meta.State = protocol.StatePaused
	meta.ColdBoot = true
	meta.DisksSynced = false
	meta.Error = ""
	meta.Handover = nil
	meta.PausedCPUMs = 0
	if err := meta.Save(sb.root); err != nil {
		return err
	}
	sb.meta = meta
	m.log.Info("sandbox recovered; it will cold boot on its next resume", "sandbox", id)
	return nil
}
