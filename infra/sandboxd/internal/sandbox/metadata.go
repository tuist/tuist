package sandbox

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/netip"
	"os"
	"path/filepath"
	"syscall"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/template"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

const MetadataFile = "metadata.json"

// Metadata is the on-disk record of one sandbox, kept in its jail root.
type Metadata struct {
	ID       string `json:"id"`
	Template string `json:"template"`
	Tag      string `json:"tag"`
	VCPUs    int    `json:"vcpus"`
	MemoryMB int    `json:"memory_mb"`
	// MemoryRequestMB is protocol.CreateArgs.MemoryRequestMB; zero, as in
	// metadata from before bursting, means MemoryMB.
	MemoryRequestMB int    `json:"memory_request_mb,omitempty"`
	WorkspaceGB     int    `json:"workspace_gb"`
	Hostname        string `json:"hostname"`
	State           string `json:"state"`
	Slot            int    `json:"slot"`
	Generation      int    `json:"generation"`
	ColdBoot        bool   `json:"cold_boot,omitempty"`
	// CPUGuaranteeMilli weighs the VM's cgroup; zero, as in metadata from
	// before guarantees, is protocol.DefaultCPUGuaranteeMilli.
	CPUGuaranteeMilli uint64 `json:"cpu_guarantee_milli,omitempty"`
	// FirecrackerVersion wrote the memory image beside the disks; another
	// version cannot load it, so recovery turns a mismatch into a cold boot.
	FirecrackerVersion string `json:"firecracker_version,omitempty"`
	// DisksSynced records that the last pause flushed the guest page cache
	// to the disks, so they can be saved without the memory image.
	DisksSynced bool `json:"disks_synced,omitempty"`
	// PausedCPUMs is the VM's CPU time at its last pause, which reports
	// carry while it stays paused so the server bills a pause it learns of
	// from a report (a daemon shutdown's) up to it. Zero when unread.
	PausedCPUMs int64 `json:"paused_cpu_ms,omitempty"`
	// RootfsGrowPending records that the rootfs file was grown to its
	// template's size and the guest has not grown its filesystem yet.
	RootfsGrowPending bool      `json:"rootfs_grow_pending,omitempty"`
	CreatedAt         time.Time `json:"created_at"`
	UpdatedAt         time.Time `json:"updated_at"`
	Error             string    `json:"error,omitempty"`

	// Egress is protocol.CreateArgs.Egress, applied again on every spawn and
	// re-attach.
	Egress *protocol.Egress `json:"egress,omitempty"`

	// EgressResolved are the addresses Egress admitted at the last pause, by
	// name (network.SetEgress): the guest in the memory image still holds
	// them. A cold boot forgets them.
	EgressResolved map[netip.Addr]string `json:"egress_resolved,omitempty"`

	// CacheImage names the cache image cloned into the jail at create. Its
	// clone is never archived, so a memory image that has it mounted must
	// not travel either. Empty for no cache or the template's placeholder.
	CacheImage string `json:"cache_image,omitempty"`

	// MemoryTracked records that the running VM was restored from this
	// jail's mem with KVM dirty-page tracking, so a pause writes only the
	// pages it changed on top of a clone of that file (Config.DiffSnapshots).
	MemoryTracked bool `json:"memory_tracked,omitempty"`

	// MemoryAnonymous records that the running VM's guest memory is
	// anonymous (a cold boot, or a restore through userfaultfd), not a
	// private mapping of a memory file: Firecracker then discards what the
	// balloon takes with madvise, which adds no mappings, so its balloon
	// re-inflates without reinflateBudgetMiB.
	MemoryAnonymous bool `json:"memory_anonymous,omitempty"`

	// Handover names the Firecracker process a daemon left running in the
	// vmm container for the next daemon to attach (step 2b), with State
	// still running. Without it, or when vmm no longer holds exactly that
	// process, a running sandbox lost its VM.
	Handover *Handover `json:"handover,omitempty"`

	// FinishedWorkID is the work item of the last worker that exited, so
	// the server can end its residency from a hello or report when it missed
	// the worker_exited event, as for a worker a shutdown or handover stops
	// after the server connection closed. Cleared when a worker starts.
	FinishedWorkID string `json:"finished_work_id,omitempty"`
}

// Handover is a process by pid and start time, which together name one
// process: a reused pid starts later.
type Handover struct {
	PID   int    `json:"pid"`
	Start uint64 `json:"start"`
}

func (m Metadata) Shape() template.Shape {
	return template.Shape{VCPUs: m.VCPUs, MemoryMB: m.MemoryMB}
}

// RequestMB is the memory the sandbox is guaranteed: its request when it
// bursts, otherwise its whole guest.
func (m Metadata) RequestMB() int {
	if m.MemoryRequestMB > 0 && m.MemoryRequestMB < m.MemoryMB {
		return m.MemoryRequestMB
	}
	return m.MemoryMB
}

// BalloonTargetMiB is what the guest's balloon holds so its page cache and
// idle memory stay within the request: the guest above it, zero without a
// burst.
func (m Metadata) BalloonTargetMiB() int { return m.MemoryMB - m.RequestMB() }

func (m Metadata) Info(workerRunning bool) protocol.SandboxInfo {
	info := protocol.SandboxInfo{
		ID: m.ID, State: m.State, Template: m.Template, TemplateTag: m.Tag,
		VCPUs: m.VCPUs, MemoryMB: m.MemoryMB, WorkspaceGB: m.WorkspaceGB, Hostname: m.Hostname,
		MemoryRequestMB: m.MemoryRequestMB,
		WorkerRunning:   workerRunning, FinishedWorkID: m.FinishedWorkID, ColdBoot: m.ColdBoot, Generation: m.Generation, CreatedAt: m.CreatedAt, Error: m.Error,
	}
	if m.State == protocol.StatePaused {
		info.CPUMs = m.PausedCPUMs
	}
	return info
}

func LoadMetadata(root string) (Metadata, error) {
	data, err := readNoFollow(filepath.Join(root, MetadataFile))
	if err != nil {
		return Metadata{}, err
	}
	var m Metadata
	if err := json.Unmarshal(data, &m); err != nil {
		return Metadata{}, fmt.Errorf("decoding %s: %w", filepath.Join(root, MetadataFile), err)
	}
	if m.ID == "" {
		return Metadata{}, fmt.Errorf("%s has no id", filepath.Join(root, MetadataFile))
	}
	return m, nil
}

// Save writes the metadata atomically (temp file + rename). The jail root
// belongs to the jailed Firecracker's uid, so neither the temp file nor the
// metadata file is ever opened through a symlink; rename replaces a planted
// link rather than following it.
func (m *Metadata) Save(root string) error {
	m.UpdatedAt = time.Now().UTC()
	data, err := json.MarshalIndent(m, "", "  ")
	if err != nil {
		return err
	}
	path := filepath.Join(root, MetadataFile)
	tmp := path + ".tmp"
	if err := os.Remove(tmp); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	file, err := os.OpenFile(tmp, os.O_CREATE|os.O_EXCL|os.O_WRONLY|syscall.O_NOFOLLOW, 0o644)
	if err != nil {
		return err
	}
	if _, err := file.Write(append(data, '\n')); err != nil {
		file.Close()
		return err
	}
	if err := file.Close(); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func readNoFollow(path string) ([]byte, error) {
	file, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	return io.ReadAll(file)
}
