// Package protocol holds the JSON frames exchanged between sandboxd and the
// Tuist server over the node WebSocket, plus the command argument and result
// shapes. See infra/sandboxd/AGENTS.md "Node to server: WebSocket".
package protocol

import (
	"encoding/json"
	"errors"
	"fmt"
	"time"
)

const (
	FrameHello   = "hello"
	FrameResult  = "result"
	FrameStream  = "stream"
	FrameEvent   = "event"
	FrameReport  = "report"
	FrameCommand = "command"
	// FrameEgressLog carries what restricted guests looked up and connected
	// to since the last one (EgressLog), node to server.
	FrameEgressLog = "egress_log"
	// FrameReconnect asks a node that said Hello.Handover to open a new
	// connection while this one stays open: the server sending it is
	// shutting down, and the commands it carries keep running and answer
	// on the new connection, which the server hands them to.
	FrameReconnect = "reconnect"
)

// Reconnect is the server's FrameReconnect.
type Reconnect struct {
	Type string `json:"type"`
}

const (
	OpCreate      = "create"
	OpResume      = "resume"
	OpPause       = "pause"
	OpDelete      = "delete"
	OpExec        = "exec"
	OpStartWorker = "start_worker"
	OpStopWorker  = "stop_worker"
	OpStatus      = "status"
	OpReclaim     = "reclaim"
	OpSaveDisks   = "save_disks"
	OpDeleteDisks = "delete_disks"
	OpArchive     = "archive"
	// OpArchiveDisks uploads a disk snapshot in the archive format, so any
	// node can create a sandbox from it with CreateArgs.FromArchive.
	OpArchiveDisks = "archive_disks"
	// OpCopyDisks downloads a disk snapshot's archive into the node's disk
	// snapshots, so the node can create sandboxes from it without the
	// download. The answer is a SaveDisksResult.
	OpCopyDisks = "copy_disks"
	// OpInstallTemplate installs a template tag from its template image
	// when the node lacks it (InstallTemplateArgs), so templates other than
	// the default reach only the nodes that run them. The answer is an
	// InstallTemplateResult.
	OpInstallTemplate = "install_template"
	// OpHoldResidency keeps a running macOS sandbox from idle eviction while
	// detached guest work (an Amp Orb's turn) that the host cannot observe
	// runs; a pause or OpReleaseResidency with the same work ID ends it.
	OpHoldResidency    = "hold_residency"
	OpReleaseResidency = "release_residency"
	// OpOpenPort admits one connection to a guest loopback port: the node
	// accepts it on its port relay listener from a caller that presents the
	// ticket whose SHA-256 the command carries. A macOS host answers an
	// OpenPortResult; a Linux node answers nothing and advertises its relay
	// as Hello.PortRelayEndpoint instead, without sessions.
	OpOpenPort = "open_port"
	// OpOpenReversePort admits a reverse forward on a guest loopback port
	// (`tuist sandbox port-forward -R`), the same way: without a
	// ConnectionID the ticket opens the listener, whose relay connection then
	// carries newline-delimited JSON ({"type":"listening"}, then
	// {"type":"connection","id":…} per connection a guest process made);
	// with one it carries that connection's bytes. The answer is an
	// OpenPortResult. A separate op, so a host that predates reverse
	// forwards refuses it instead of treating it as a forward.
	OpOpenReversePort = "open_reverse_port"
	// OpOpenPTY admits one interactive terminal in a running Linux sandbox
	// (`ssh tuist.run`): the node accepts it on its direct endpoint
	// (`GET /v1/pty`) from a caller that presents the ticket whose SHA-256
	// the command carries before ExpiresAtMs. Args: OpenPTYArgs; the answer
	// is empty.
	OpOpenPTY = "open_pty"
	// OpRecover makes a sandbox whose VM exited unexpectedly paused again,
	// to cold boot on its own disks at the next resume. Args: SandboxArgs.
	OpRecover = "recover"
	// OpKeepImages names the images a macOS host keeps cached for archives
	// it may restore (KeepImagesArgs), replacing the previous list, so a
	// restore of an earlier release does not pull its image again. A host
	// keeps only those on a base it already holds.
	OpKeepImages = "keep_images"
	// OpSetEgress replaces a sandbox's egress policy (SetEgressArgs): a
	// running guest gets it at once and loses the connections it no longer
	// allows, a paused one at its next resume. Only a daemon that says
	// Hello.EgressChanges takes it.
	OpSetEgress = "set_egress"
)

// SetEgressArgs is the whole new policy of a sandbox; a nil Egress opens it.
type SetEgressArgs struct {
	SandboxID string  `json:"sandbox_id"`
	Egress    *Egress `json:"egress"`
}

// KeepImagesArgs are the digest-pinned images the server's archives of
// macOS sandboxes and disk snapshots were made on.
type KeepImagesArgs struct {
	Images []string `json:"images"`
}

const (
	EventWorkerExited  = "worker_exited"
	EventSandboxDied   = "sandbox_died"
	EventTemplateReady = "template_ready"
	// EventMemoryLoaded: a sandbox restored from an archive holds all of
	// its memory and disks on the node, so the archive may go.
	EventMemoryLoaded = "memory_loaded"
)

const (
	StateRunning = "running"
	StatePaused  = "paused"
	StateError   = "error"
)

// Envelope is the minimal decode of any frame: enough to route on type.
type Envelope struct {
	Type string `json:"type"`
}

// Capacity is what the server budgets sandboxes against: the memory limit
// of the daemon's own cgroup (every guest lives inside it) and the node's
// CPU count.
type Capacity struct {
	MemoryBytes uint64 `json:"memory_bytes"`
	CPUs        int    `json:"cpus"`
}

// Elastic describes how far the server may resize the daemon's Pod: from
// the floor the chart requests up to the ceiling, in place, through the
// Pod's resize subresource. A zero ceiling, or one not above the floor,
// keeps the memory limit fixed. The CPU request moves the same way, in
// millicores, with no CPU limit: the server raises it to what the node's
// running sandboxes are guaranteed, so guests keep that much of the shared
// CPU pool and burst into the rest.
type Elastic struct {
	PodName            string `json:"pod_name,omitempty"`
	MemoryFloorBytes   uint64 `json:"memory_floor_bytes,omitempty"`
	MemoryCeilingBytes uint64 `json:"memory_ceiling_bytes,omitempty"`
	CPUFloorMilli      uint64 `json:"cpu_floor_milli,omitempty"`
	CPUCeilingMilli    uint64 `json:"cpu_ceiling_milli,omitempty"`
}

type ReclaimArgs struct {
	TargetBytes uint64 `json:"target_bytes"`
}

// ReclaimResult is the cgroup after a reclaim: its limit and what it still
// charges, page cache included.
type ReclaimResult struct {
	MemoryBytes uint64 `json:"memory_bytes"`
	UsedBytes   uint64 `json:"used_bytes"`
}

// DiskReport describes the filesystem behind the data directory and what
// the daemon holds on it. SandboxesBytes counts only what jails own
// exclusively (rootfs deltas, workspaces, their own memory images);
// hardlinked and reflinked template bytes count under TemplatesBytes.
// SnapshotsBytes counts what saved disk snapshots own exclusively.
// BudgetBytes is the share of the filesystem sandboxes may occupy, zero
// when the node sets none.
type DiskReport struct {
	TotalBytes     uint64 `json:"total_bytes"`
	AvailableBytes uint64 `json:"available_bytes"`
	SandboxesBytes uint64 `json:"sandboxes_bytes"`
	TemplatesBytes uint64 `json:"templates_bytes"`
	SnapshotsBytes uint64 `json:"snapshots_bytes"`
	BudgetBytes    uint64 `json:"budget_bytes"`
	// HostTotalBytes and HostAvailableBytes measure the host filesystem the
	// data directory's volume sits on (HOST_DATA_DIR), when that is another
	// filesystem: an encrypted sandbox volume is a sparse file on /data, which
	// it shares with the runner cache and Kata, and the kubelet evicts on
	// /data, not on the volume. Absent without HOST_DATA_DIR.
	HostTotalBytes     uint64 `json:"host_total_bytes,omitempty"`
	HostAvailableBytes uint64 `json:"host_available_bytes,omitempty"`
	// Jails is SandboxesBytes per sandbox ID; it travels as each
	// sandbox's SandboxInfo.DiskBytes.
	Jails map[string]uint64 `json:"-"`
}

// TemplateInfo advertises a template. Ready means the kernel and rootfs are
// on the node so a create can use it (building the shape snapshot lazily if
// needed); Shapes lists the shapes whose snapshot is already built.
type TemplateInfo struct {
	Name   string   `json:"name"`
	Tag    string   `json:"tag"`
	Ready  bool     `json:"ready"`
	Shapes []string `json:"shapes"`
	// RootfsBytes is the size of the rootfs image every sandbox of this
	// template gets a clone of: the most a sandbox's rootfs can ever take on
	// the node, which the server reserves against the disk budget.
	RootfsBytes int64 `json:"rootfs_bytes"`
	// RootfsSource names what the rootfs is built from apart from the tools
	// drive's binaries, reported only by a daemon whose guests boot through
	// the drive. A create from a disk snapshot with the same source boots
	// this tag's kernel, initramfs and tools drive (CreateArgs.RootfsSource).
	RootfsSource string `json:"rootfs_source,omitempty"`
	// Warm lists the shapes (`<vcpus>x<memory_mb>`) of booted macOS VMs a
	// create of this template claims instead of cold-booting, one per VM.
	Warm []string `json:"warm,omitempty"`
}

type SandboxInfo struct {
	// Resident is true while a paused macOS VM still owns a host slot and RAM.
	// False must be sent too: omission leaves the server's old charge intact.
	Resident    bool   `json:"resident"`
	ID          string `json:"id"`
	State       string `json:"state"`
	Template    string `json:"template"`
	TemplateTag string `json:"template_tag"`
	VCPUs       int    `json:"vcpus"`
	MemoryMB    int    `json:"memory_mb"`
	// MemoryRequestMB is CreateArgs.MemoryRequestMB, omitted without a burst.
	MemoryRequestMB int    `json:"memory_request_mb,omitempty"`
	WorkspaceGB     int    `json:"workspace_gb"`
	Hostname        string `json:"hostname"`
	WorkerRunning   bool   `json:"worker_running"`
	FinishedWorkID  string `json:"finished_work_id,omitempty"`
	// ColdBoot marks a paused sandbox whose next resume boots the kernel on
	// its own disks instead of restoring memory, because the daemon lost the
	// VM while it was running and the disks moved on since the last snapshot.
	ColdBoot bool `json:"cold_boot,omitempty"`
	// CPUMs is a running VM's CPU time since its process started, for the
	// server to tell an active guest from an idle one and to meter it. For
	// a paused VM it is the reading taken at its pause, as in PauseResult,
	// so the server can bill a pause it learns of from a report.
	CPUMs int64 `json:"cpu_ms,omitempty"`
	// MemoryAnonBytes and MemoryFileBytes are what a running VM's process
	// holds resident (proportional to sharing): anonymous pages the guest
	// wrote, and pages still backed by the memory file it restored from.
	// Next to MemoryMB they show how much of the reservation the guest
	// actually uses.
	MemoryAnonBytes uint64 `json:"memory_anon_bytes,omitempty"`
	MemoryFileBytes uint64 `json:"memory_file_bytes,omitempty"`
	// MemoryCurrentBytes is what the VM's own cgroup is charged
	// (memory.current): its process's memory plus the host page cache its
	// disks filled. It is what memory bursting meters against the VM's
	// request. Omitted without per-VM memory accounting.
	MemoryCurrentBytes uint64 `json:"memory_current_bytes,omitempty"`
	// DiskBytes is what the sandbox's jail holds on the node that no
	// template or other sandbox shares, measured with the disk report, so
	// the server can reserve a paused sandbox's use instead of its ceiling.
	// Omitted until the first measurement after the sandbox appears.
	DiskBytes uint64 `json:"disk_bytes,omitempty"`
	// DisksBytes is the blocks a paused sandbox's rootfs and workspace
	// allocate, shared or not: the most a disk snapshot cloned from them
	// can come to hold on its own once whatever shares its blocks diverges
	// or goes, so the server reserves it for a save instead of the
	// snapshot's ceiling. Only OpStatus measures it, and only for a paused
	// sandbox whose disks are plain files on the jail's filesystem.
	DisksBytes uint64 `json:"disks_bytes,omitempty"`
	// MemBytes is the blocks a paused sandbox's memory image allocates, which
	// a save with memory clones (SaveDisksArgs.Memory), so the server reserves
	// it instead of the guest's whole memory. Measured like DisksBytes.
	MemBytes   uint64    `json:"mem_bytes,omitempty"`
	Generation int       `json:"generation"`
	CreatedAt  time.Time `json:"created_at"`
	Error      string    `json:"error,omitempty"`
}

// DiskSnapshotInfo describes a saved copy of a paused sandbox's disks that
// new sandboxes can be created from.
type DiskSnapshotInfo struct {
	ID          string    `json:"id"`
	Template    string    `json:"template"`
	TemplateTag string    `json:"template_tag"`
	WorkspaceGB int       `json:"workspace_gb"`
	CreatedAt   time.Time `json:"created_at"`
	// Bytes is what the snapshot holds on its own, which a macOS host
	// reserves against its disk budget. Linux nodes leave it out.
	Bytes int64 `json:"bytes,omitempty"`
	// Warm lists the shapes (`<vcpus>x<memory_mb>`) of booted macOS VMs
	// cloned from this snapshot that a create from it claims, one per VM.
	Warm []string `json:"warm,omitempty"`
	// VCPUs and MemoryMB are the shape of a snapshot that keeps its
	// source's memory image (SaveDisksArgs.Memory). A create of that shape
	// on this node restores the memory; others cold boot its disks.
	VCPUs    int `json:"vcpus,omitempty"`
	MemoryMB int `json:"memory_mb,omitempty"`
}

type Hello struct {
	ControlUID         string             `json:"control_uid,omitempty"`
	Admission          any                `json:"admission,omitempty"`
	Platform           string             `json:"platform,omitempty"`
	Generation         string             `json:"generation,omitempty"`
	ExecutionDeadlines bool               `json:"execution_deadlines,omitempty"`
	ExecutionSlots     int                `json:"execution_slots,omitempty"`
	Type               string             `json:"type"`
	Node               string             `json:"node"`
	DaemonVersion      string             `json:"daemon_version"`
	FirecrackerVersion string             `json:"firecracker_version"`
	Capacity           Capacity           `json:"capacity"`
	Elastic            Elastic            `json:"elastic"`
	Disk               DiskReport         `json:"disk"`
	Templates          []TemplateInfo     `json:"templates"`
	Sandboxes          []SandboxInfo      `json:"sandboxes"`
	DiskSnapshots      []DiskSnapshotInfo `json:"disk_snapshots"`
	// DefaultTemplate and DefaultTemplateTag are the template the daemon was
	// configured with. Templates also lists tags kept from earlier rollouts.
	DefaultTemplate    string `json:"default_template,omitempty"`
	DefaultTemplateTag string `json:"default_template_tag,omitempty"`
	// DirectExecEndpoint serves claims of claimed execs.
	DirectExecEndpoint string `json:"direct_exec_endpoint,omitempty"`
	// PortRelayEndpoint is the Linux node's port relay (`host:port`), where
	// a caller presents an open_port ticket as on a macOS host.
	PortRelayEndpoint string `json:"port_relay_endpoint,omitempty"`
	// SnapshotCompat is equal on nodes that can restore each other's
	// memory snapshots; an archive with memory restores warm only on them.
	SnapshotCompat string `json:"snapshot_compat,omitempty"`
	// Handover: the daemon takes FrameReconnect. The client sets it.
	Handover bool `json:"handover,omitempty"`
	// LazyDisks: the daemon restores archives written with lazy disks
	// (ArchiveArgs.LazyDisks), serving their disks by range.
	LazyDisks bool `json:"lazy_disks,omitempty"`
	// LazyDiskSnapshots: the daemon writes disk snapshot archives with lazy
	// disks (ArchiveDisksArgs.LazyDisks) and restores and copies archives
	// that hold lazy disks without a memory image.
	LazyDiskSnapshots bool `json:"lazy_disk_snapshots,omitempty"`
	// SealedArchives: the daemon seals archives when their command carries
	// an ArchiveSeal, and opens sealed ones (ArchiveSource.Seal).
	SealedArchives bool `json:"sealed_archives,omitempty"`
	// MemorySnapshots: the daemon saves disk snapshots with their source's
	// memory image (SaveDisksArgs.Memory) and restores it on a create.
	MemorySnapshots bool `json:"memory_snapshots,omitempty"`
	// CPUGuarantees: each VM runs in its own cgroup whose CPU weight is
	// its CreateArgs.CPUGuaranteeMilli, so a sandbox keeps its guaranteed
	// share against the node's other sandboxes, not only against other Pods.
	CPUGuarantees bool `json:"cpu_guarantees,omitempty"`
	// Archives: a macOS host archives its evicted sandboxes' disks (OpArchive)
	// and creates sandboxes from such archives. Linux daemons always do.
	Archives bool `json:"archives,omitempty"`
	// CacheGrants: creates take CreateArgs.CacheGrant (CACHE_IMAGES_GIB is
	// set). Disk-snapshot creates always cold boot and can take one; a
	// template create takes one only with CacheDriveInTemplate.
	CacheGrants bool `json:"cache_grants,omitempty"`
	// CacheDriveInTemplate: shape snapshots carry the cache placeholder, so
	// a template create can attach a cache and still restore from memory.
	CacheDriveInTemplate bool `json:"cache_drive_in_template,omitempty"`
	// CacheGrantsFromArchive: a create from an archive without a memory
	// image (a disk snapshot's archive) takes a CacheGrant too; it cold
	// boots like a disk-snapshot create.
	CacheGrantsFromArchive bool `json:"cache_grants_from_archive,omitempty"`
	// InstallableTemplates are the templates the daemon installs on demand
	// (OpInstallTemplate) for its current default tag: the server places a
	// create of one on the node as if it held it and sends exactly these
	// args first when the node does not report that tag.
	InstallableTemplates []InstallTemplateArgs `json:"installable_templates,omitempty"`
	// AccountImages: install_template takes an Artifact (ACCOUNT_IMAGES), so
	// the server can place a create of an "img-<sha256>" template here.
	AccountImages bool `json:"account_images,omitempty"`
	// ExecHolds: a macOS host's exec takes ExecArgs.WorkID and holds the
	// sandbox for it before the command runs, saving the server a separate
	// hold_residency call, and a hold_residency carrying issued_at_ms is
	// dropped when a newer one already reached the sandbox.
	ExecHolds bool `json:"exec_holds,omitempty"`
	// Egress: the daemon enforces CreateArgs.Egress. The server places a
	// sandbox with an egress policy only on such a node.
	Egress bool `json:"egress,omitempty"`
	// EgressChanges: the daemon takes OpSetEgress and Egress.Mode
	// "observe", and sends FrameEgressLog.
	EgressChanges bool `json:"egress_changes,omitempty"`
}

type Result struct {
	Type  string `json:"type"`
	ID    string `json:"id"`
	OK    bool   `json:"ok"`
	Data  any    `json:"data,omitempty"`
	Error string `json:"error,omitempty"`
	// ElapsedMs is how long the node spent handling the command, so the
	// server can tell node time from the connection's in its round trip.
	ElapsedMs int64 `json:"elapsed_ms,omitempty"`
}

type Stream struct {
	Type    string `json:"type"`
	ID      string `json:"id"`
	Stream  string `json:"stream"`
	DataB64 string `json:"data_b64"`
}

type Event struct {
	WorkID     string `json:"work_id,omitempty"`
	Generation string `json:"generation,omitempty"`
	Type       string `json:"type"`
	Event      string `json:"event"`
	SandboxID  string `json:"sandbox_id,omitempty"`
	ExitCode   *int   `json:"exit_code,omitempty"`
	DurationMs int64  `json:"duration_ms,omitempty"`
	Reason     string `json:"reason,omitempty"`
	Name       string `json:"name,omitempty"`
	Tag        string `json:"tag,omitempty"`
	Shape      string `json:"shape,omitempty"`
}

type MemoryReport struct {
	UsedBytes uint64 `json:"used_bytes"`
}

// Report is sent periodically and as soon as the daemon's memory limit
// changes, so a resize reaches the server's budget without waiting out the
// interval.
type Report struct {
	ControlUID    string             `json:"control_uid,omitempty"`
	Admission     any                `json:"admission,omitempty"`
	Platform      string             `json:"platform,omitempty"`
	Generation    string             `json:"generation,omitempty"`
	Type          string             `json:"type"`
	Capacity      Capacity           `json:"capacity"`
	Sandboxes     []SandboxInfo      `json:"sandboxes"`
	DiskSnapshots []DiskSnapshotInfo `json:"disk_snapshots"`
	Memory        MemoryReport       `json:"memory"`
	Disk          DiskReport         `json:"disk"`
	// Templates is sent by macOS hosts, whose warm VMs change between hellos,
	// and by Linux daemons that follow their template's current tag, whose
	// templates and default tag change when the installer adds a tag.
	Templates          []TemplateInfo `json:"templates,omitempty"`
	DefaultTemplate    string         `json:"default_template,omitempty"`
	DefaultTemplateTag string         `json:"default_template_tag,omitempty"`
	// InstallableTemplates follows the default tag, which moves between
	// hellos (Hello.InstallableTemplates).
	InstallableTemplates []InstallTemplateArgs `json:"installable_templates,omitempty"`
}

type Command struct {
	Type string          `json:"type"`
	ID   string          `json:"id"`
	Op   string          `json:"op"`
	Args json.RawMessage `json:"args"`
}

// DefaultCPUGuaranteeMilli is the guarantee of a sandbox created without
// one: a quarter core.
const DefaultCPUGuaranteeMilli = 250

type CreateArgs struct {
	// A leased execution request must never create a VM after its owner expired.
	// Zero preserves the persistent agent-session protocol.
	ExpiresAtUnix int64  `json:"expires_at_unix,omitempty"`
	SandboxID     string `json:"sandbox_id"`
	Template      string `json:"template"`
	TemplateTag   string `json:"template_tag,omitempty"`
	// XcodeVersion is the Xcode a macOS sandbox asked for, which the host
	// selects in the guest before handing it over. Empty keeps the image's.
	XcodeVersion string `json:"xcode_version,omitempty"`
	VCPUs        int    `json:"vcpus"`
	MemoryMB     int    `json:"memory_mb"`
	// MemoryRequestMB is the memory the sandbox is guaranteed; MemoryMB is
	// its limit, the size the guest boots at. Between the two the guest
	// bursts into the node's free memory: its balloon holds MemoryMB −
	// MemoryRequestMB, which deflates when processes need it, and its VM's
	// cgroup protects only the request. Zero, or MemoryMB, means no burst.
	// It holds for the sandbox's life.
	MemoryRequestMB int    `json:"memory_request_mb,omitempty"`
	WorkspaceGB     int    `json:"workspace_gb"`
	Hostname        string `json:"hostname"`
	// CPUGuaranteeMilli is the CPU, in millicores, the sandbox is guaranteed
	// while it runs: its VM's cgroup weight against the node's other VMs.
	// Zero is DefaultCPUGuaranteeMilli. It holds for the sandbox's life.
	CPUGuaranteeMilli uint64 `json:"cpu_guarantee_milli,omitempty"`
	// FromDiskSnapshot names a saved disk snapshot to clone instead of the
	// template's disks. The sandbox cold boots on the clones.
	FromDiskSnapshot string `json:"from_disk_snapshot,omitempty"`
	// FromArchive downloads the sandbox's archived disks and kernel from
	// object storage instead. The sandbox cold boots on them.
	FromArchive *ArchiveSource `json:"from_archive,omitempty"`
	// RootfsSource is the source the server recorded for the disk snapshot
	// a cold boot (FromDiskSnapshot, or an archive without memory) starts
	// from. When the node's current template of that name reports the same
	// TemplateInfo.RootfsSource, the sandbox boots that template's kernel,
	// initramfs and tools drive and takes its tag, instead of the ones the
	// snapshot was saved with.
	RootfsSource string `json:"rootfs_source,omitempty"`
	// CacheImage names an ext4 image in the daemon's cache image directory.
	// A private writable clone of it is attached as the guest's third drive
	// (/dev/vdc) and discarded with the sandbox; disk snapshots and archives
	// never include it. Only cold-boot creates (FromDiskSnapshot) take it,
	// because Firecracker cannot add a drive to a restored memory snapshot.
	CacheImage string `json:"cache_image,omitempty"`
	// CacheGrant names a runner-cache volume's saved head instead: the
	// daemon has the node's runner-cache agent copy its master into the cache
	// image directory once (CACHE_IMAGES_GIB) and attaches it like
	// CacheImage. Not with CacheImage.
	CacheGrant *CacheGrant `json:"cache_grant,omitempty"`
	// Egress limits what the guest reaches over the network; nil leaves it
	// open. The node keeps it across resumes and restarts. Only a daemon
	// that says Hello.Egress enforces it.
	Egress *Egress `json:"egress,omitempty"`
}

// Egress is the whole of what a guest may reach: the addresses in CIDRs, and
// the addresses the names in Domains resolve to through the daemon's DNS
// filter. A domain is an exact name or `*.` and a suffix, which matches the
// suffix and its subdomains. Both empty is no network. Mode "observe" lets
// everything through and logs what "enforce" (the default, "") would have
// refused.
type Egress struct {
	CIDRs   []string `json:"cidrs,omitempty"`
	Domains []string `json:"domains,omitempty"`
	Mode    string   `json:"mode,omitempty"`
}

const (
	EgressEnforce = "enforce"
	EgressObserve = "observe"
)

// EgressLog is a FrameEgressLog: per sandbox, what its guest looked up and
// connected to.
type EgressLog struct {
	Type      string             `json:"type"`
	Sandboxes []EgressLogSandbox `json:"sandboxes"`
	// Dropped counts records the node had no room for since the last frame.
	Dropped int64 `json:"dropped,omitempty"`
}

type EgressLogSandbox struct {
	SandboxID string         `json:"sandbox_id"`
	Records   []EgressRecord `json:"records"`
	// Dropped is this sandbox's part of the frame's Dropped.
	Dropped int64 `json:"dropped,omitempty"`
}

// EgressRecord is one lookup or new connection, or, from a busy guest and
// from daemons that predate single records, several to one destination with
// one verdict. A "dns" record counts lookups of Host; a "connection" record
// counts new connections to Addr:Port over Protocol ("tcp", "udp" or
// "icmp"), with Host the name the guest last resolved Addr from, if any.
type EgressRecord struct {
	Kind     string `json:"kind"`
	Host     string `json:"host,omitempty"`
	Addr     string `json:"addr,omitempty"`
	Port     int    `json:"port,omitempty"`
	Protocol string `json:"protocol,omitempty"`
	// Verdict is "allowed", "denied", or "observed": refused by the policy
	// but let through in observe mode.
	Verdict     string `json:"verdict"`
	Count       int64  `json:"count"`
	FirstSeenMs int64  `json:"first_seen_ms"`
	LastSeenMs  int64  `json:"last_seen_ms"`
}

const (
	EgressDNS        = "dns"
	EgressConnection = "connection"

	EgressAllowed  = "allowed"
	EgressDenied   = "denied"
	EgressObserved = "observed"
)

// CacheGrant is the saved head of a runner-cache volume a sandbox may read: a
// one-way copy, nothing the sandbox writes reaches the volume. ID names the
// use for the agent's logs.
type CacheGrant struct {
	ID             string `json:"id"`
	Scope          string `json:"scope"`
	BaseGeneration int64  `json:"base_generation"`
	ImageDigest    string `json:"image_digest"`
	ContentDigest  string `json:"content_digest"`
}

type SandboxArgs struct {
	SandboxID string `json:"sandbox_id"`
}

// PauseArgs asks for a pause. SyncDisks flushes the guest's page cache to
// its disks first, which a later save_disks requires: a disk-only copy
// would otherwise miss writes that only the memory image holds.
type PauseArgs struct {
	SandboxID string `json:"sandbox_id"`
	SyncDisks bool   `json:"sync_disks,omitempty"`
	// Force, on macOS hosts, pauses even while the guest reports work, for a
	// sandbox past its lifetime whose commands the server cancelled. Hosts
	// that predate it ignore it and keep refusing.
	Force bool `json:"force,omitempty"`
}

// SaveDisksArgs asks for a paused sandbox's disks to be saved. Shutdown, on
// macOS hosts, shuts a resident VM's guest down cleanly instead of
// checkpointing it, so its file systems are unmounted on the saved disks;
// the sandbox can no longer resume. Hosts that predate it ignore it.
//
// Memory, on Linux nodes whose hello sets MemorySnapshots, keeps the
// sandbox's memory image and VM state beside the disks, so a create from
// the snapshot resumes its processes instead of booting. The image must be
// current: written by this Firecracker, with no cache image mounted.
type SaveDisksArgs struct {
	SandboxID  string `json:"sandbox_id"`
	SnapshotID string `json:"snapshot_id"`
	Shutdown   bool   `json:"shutdown,omitempty"`
	Memory     bool   `json:"memory,omitempty"`
}

type DiskSnapshotArgs struct {
	SnapshotID string `json:"snapshot_id"`
}

// ArchiveArgs asks for a paused sandbox's kernel and disks to be uploaded
// to object storage as one multipart object. PartURLs are presigned
// UploadPart URLs for parts 1..n of PartSize bytes each; the daemon holds
// no storage credentials. The sandbox stays on the node until the server
// deletes it.
type ArchiveArgs struct {
	SandboxID string   `json:"sandbox_id"`
	PartSize  int64    `json:"part_size"`
	PartURLs  []string `json:"part_urls"`
	// Memory asks for the memory image too, when it is current; the
	// answer's TailOffset then locates the disk stream for the restore.
	Memory bool `json:"memory,omitempty"`
	// LazyDisks asks, with Memory, for the rootfs and workspace to be
	// chunked like the memory image, so a restore reads them by range as
	// the guest touches them. Only daemons whose hello sets LazyDisks can
	// restore such an archive; the answer's LazyDisks says it was written so.
	LazyDisks bool `json:"lazy_disks,omitempty"`
	// Seal asks for the archive to be sealed (archive.Seal). Only daemons
	// whose hello sets SealedArchives do; the answer's Sealed says it was.
	Seal *ArchiveSeal `json:"seal,omitempty"`
	// Background paces the upload (the daemon's BACKGROUND_ARCHIVE_MIB_PER_SECOND):
	// the server uploads a paused sandbox early and keeps its jail as a
	// cache, so nobody waits for it, while warm restores and forced archives
	// share the node's bandwidth to the store.
	Background bool `json:"background,omitempty"`
}

// ArchiveSeal is the key the server derived for one archive from its
// account's tenant key, and the archive's ID, which the sealed bytes are
// bound to and which outlives the object's key.
type ArchiveSeal struct {
	Key []byte `json:"key"`
	ID  string `json:"id"`
}

// ArchiveDisksArgs asks for a disk snapshot's kernel and disks to be
// uploaded like ArchiveArgs. The snapshot stays on the node. The answer is
// an ArchiveResult.
type ArchiveDisksArgs struct {
	SnapshotID string   `json:"snapshot_id"`
	PartSize   int64    `json:"part_size"`
	PartURLs   []string `json:"part_urls"`
	// LazyDisks chunks the rootfs and workspace ahead of the disk stream,
	// as ArchiveArgs.LazyDisks does after a memory image, so a restore
	// boots on them while they arrive. Only daemons whose hello sets
	// LazyDiskSnapshots write or restore such an archive; the answer's
	// LazyDisks and TailOffset say it was written so.
	LazyDisks bool `json:"lazy_disks,omitempty"`
	// Seal is ArchiveArgs.Seal.
	Seal *ArchiveSeal `json:"seal,omitempty"`
}

// InstallTemplateArgs names a template tag and the template image that
// carries it (the installer image's /template files). RootfsBytes is the size
// the rootfs is grown to, as the installer's ROOTFS_SIZE.
//
// Artifact, instead of Image, installs a converted account image: the tar.gz
// of rootfs.ext4 and metadata.json that Tuist.Images.Builds stores. Its name
// is "img-" and the artifact's SHA-256, its tag that SHA-256's first 12 hex
// digits, so a template name names one artifact on every node, and it boots
// with the kernel, initramfs and tools drive of the default template's
// current tag.
type InstallTemplateArgs struct {
	Name        string            `json:"name"`
	Tag         string            `json:"tag"`
	Image       string            `json:"image,omitempty"`
	Artifact    *TemplateArtifact `json:"artifact,omitempty"`
	RootfsBytes int64             `json:"rootfs_bytes"`
}

// TemplateArtifact is a presigned GET URL for an account image artifact and
// the artifact's SHA-256 (lowercase hex). The URL is a credential: the daemon
// never logs or echoes it.
type TemplateArtifact struct {
	URL    string `json:"url"`
	SHA256 string `json:"sha256"`
}

// InstallTemplateResult: Installed is false when the node already had the
// tag (or another install finished it), DurationMs covers this call.
type InstallTemplateResult struct {
	Installed   bool  `json:"installed"`
	RootfsBytes int64 `json:"rootfs_bytes"`
	DurationMs  int64 `json:"duration_ms"`
}

// CopyDisksArgs asks for a disk snapshot to be filled from its archive. The
// archive must hold the template and workspace size given.
type CopyDisksArgs struct {
	SnapshotID  string         `json:"snapshot_id"`
	Template    string         `json:"template"`
	WorkspaceGB int            `json:"workspace_gb"`
	FromArchive *ArchiveSource `json:"from_archive"`
	// TemplateTag is the image a macOS snapshot was saved from, which its
	// overlay needs; the host pulls it when its template has moved on.
	TemplateTag string `json:"template_tag,omitempty"`
	// Bytes is the snapshot's DiskSnapshotInfo.Bytes, which a macOS host
	// admits against its disk budget before downloading.
	Bytes int64 `json:"bytes,omitempty"`
	// MemoryMB is the guest memory of a snapshot saved with memory, whose
	// archive carries the image's index; the copy keeps the disks only.
	MemoryMB int `json:"memory_mb,omitempty"`
}

// ArchiveSource is an archive to restore: a presigned GET URL and the size
// and SHA-256 the archive was uploaded with.
type ArchiveSource struct {
	URL    string `json:"url"`
	Bytes  int64  `json:"bytes"`
	SHA256 string `json:"sha256"`
	// TailOffset and TailSHA256, from the ArchiveResult, locate the disk
	// stream of an archive that holds a memory image or lazy disks ahead
	// of it.
	TailOffset int64  `json:"tail_offset,omitempty"`
	TailSHA256 string `json:"tail_sha256,omitempty"`
	// LazyDisks: the disk stream holds the disks' chunk indexes, not the
	// disks, which are read from the object by range.
	LazyDisks bool `json:"lazy_disks,omitempty"`
	// Seal opens an archive written sealed (ArchiveResult.Sealed).
	Seal *ArchiveSeal `json:"seal,omitempty"`
}

type ExecArgs struct {
	SandboxID string            `json:"sandbox_id"`
	Cmd       []string          `json:"cmd"`
	Env       map[string]string `json:"env"`
	Cwd       string            `json:"cwd"`
	TimeoutMs int64             `json:"timeout_ms"`
	// Claim makes the exec wait for a direct caller to supply one variable.
	Claim *ClaimArgs `json:"claim,omitempty"`
	// CPUGuaranteeMilli, when set, reweighs the VM's cgroup before the command
	// runs: a remote execution VM is prepared before its action is known, and
	// the guarantee is the action's.
	CPUGuaranteeMilli uint64 `json:"cpu_guarantee_milli,omitempty"`
	// WorkID, on a host whose hello sets ExecHolds, holds the sandbox for
	// that work, with no expiry, before the command runs, as hold_residency
	// does. IssuedAtMs orders it against other holds (Hello.ExecHolds).
	WorkID     string `json:"work_id,omitempty"`
	IssuedAtMs int64  `json:"issued_at_ms,omitempty"`
}

// ClaimArgs: the exec runs only once a caller presents the nonce whose
// SHA-256 is NonceSHA256, with the value of Env, within TimeoutMs.
type ClaimArgs struct {
	NonceSHA256 string `json:"nonce_sha256"`
	Env         string `json:"env"`
	TimeoutMs   int64  `json:"timeout_ms"`
	// Scope is the CAS scope the server authorized for a remote-execution
	// action: the claimed request must name it, and the node's blob cache
	// serves only it.
	Scope *ExecutionScope `json:"scope,omitempty"`
}

// ExecutionScope is one project's CAS: its endpoint, account and instance.
type ExecutionScope struct {
	Endpoint string `json:"endpoint"`
	Account  string `json:"account"`
	Instance string `json:"instance"`
}

type StartWorkerArgs struct {
	SandboxID string            `json:"sandbox_id"`
	Env       map[string]string `json:"env"`
	// Checkout is the session's repository checkout volume, when the server
	// granted one: the worker starts from the host's master of it and exports
	// the default branch's commit back when it exits.
	Checkout *CheckoutGrant `json:"checkout,omitempty"`
	// WorkID is the residency the server recorded for this worker. The
	// daemon echoes it in the worker's worker_exited, so a late exit of an
	// earlier worker never ends the residency of the one that followed it.
	WorkID string `json:"work_id,omitempty"`
}

// CheckoutGrant is the server's allocation of a repository's checkout volume
// for one sandbox session (`Tuist.Runners.CacheVolumes.allocate_sandbox_checkout`),
// the same fields a CI job's allocation carries, plus where the guest keeps the
// repository. The host trusts it as it trusts the rest of the command: it came
// from the server, never from the guest. Commit is the default branch's head as
// GitHub reported it; only an export of that commit moves the master.
type CheckoutGrant struct {
	ID               string `json:"id"`
	Scope            string `json:"scope"`
	Generation       int64  `json:"generation"`
	BaseGeneration   int64  `json:"base_generation"`
	ImageDigest      string `json:"image_digest,omitempty"`
	ContentDigest    string `json:"content_digest,omitempty"`
	UID              int    `json:"uid"`
	CloneURL         string `json:"clone_url"`
	DefaultBranch    string `json:"default_branch"`
	Commit           string `json:"commit"`
	DefaultBranchJob bool   `json:"default_branch_job"`
	MayStartMaster   bool   `json:"may_start_master"`
	VolumeKey        string `json:"volume_key"`
	// Path is the guest directory the repository goes in, which must not exist yet.
	Path string `json:"path"`
}

// DisksLoadingEnv is set for a worker that starts while its sandbox's disks
// still arrive from an archive, when each first read waits on object storage.
const DisksLoadingEnv = "SBX_DISKS_LOADING"

// The worker environment a host adds for a checkout grant. The guest copies
// the master's tree to CheckoutPathEnv before the worker's own work starts and,
// after it, exports the objects of CheckoutCommitEnv's commit to the host. On
// macOS both go through the VM's checkout share (CheckoutShareEnv), on Linux
// through vsock port CheckoutVsockPort on the host.
const (
	CheckoutPathEnv   = "SBX_CHECKOUT_PATH"
	CheckoutCommitEnv = "SBX_CHECKOUT_COMMIT"
	CheckoutShareEnv  = "SBX_CHECKOUT_SHARE"
	CheckoutVsockEnv  = "SBX_CHECKOUT_VSOCK"
	CheckoutVsockPort = 5002
	// CheckoutPreparedFile, inside the repository, marks a tree the host put in
	// the workspace image before the guest started (a prepared workspace). It
	// holds the master's commit and LFS objects as JSON ({"base","lfs"}), which
	// the guest takes as the state its export starts from. sbx-worker names it
	// too.
	CheckoutPreparedFile = ".git/sbx-checkout-prepared.json"
)

type CreateResult struct {
	BootMs int64 `json:"boot_ms"`
	// MemoryPending: the sandbox still reads its memory image or its disks
	// from the archive it was restored from, until EventMemoryLoaded.
	MemoryPending bool `json:"memory_pending,omitempty"`
	// CacheGeneration is the generation of the cache a CacheGrant attached:
	// the grant's, or an older one of its lineage when the node's agent kept
	// only that.
	CacheGeneration int64 `json:"cache_generation,omitempty"`
	// MemoryRestored: a create from a disk snapshot with memory, or from an
	// archive with memory, resumed the saved guest, processes included,
	// instead of cold booting.
	MemoryRestored bool `json:"memory_restored,omitempty"`
}

// OpenPortArgs admits one connection to Port on the sandbox's guest loopback.
// TicketSHA256 is the hex SHA-256 of the ticket the caller sends as its
// preface; the node keeps only the hash and honours it once, before
// ExpiresAtMs (Unix milliseconds).
//
// Session "new" makes the connection resumable: the answer names its
// session, and the relay connection carries framed records instead of raw
// bytes (tart-kubelet's sessions.go). A session ID resumes that session on a
// new relay connection, whichever op opened it.
type OpenPortArgs struct {
	SandboxID    string `json:"sandbox_id"`
	Port         int    `json:"port"`
	TicketSHA256 string `json:"ticket_sha256"`
	ExpiresAtMs  int64  `json:"expires_at_ms"`
	Session      string `json:"session,omitempty"`
}

// OpenPTYArgs admits one terminal in SandboxID (OpOpenPTY).
type OpenPTYArgs struct {
	SandboxID    string `json:"sandbox_id"`
	TicketSHA256 string `json:"ticket_sha256"`
	ExpiresAtMs  int64  `json:"expires_at_ms"`
}

// OpenReversePortArgs admits a reverse forward's listener on Port, or with
// ConnectionID one connection that listener announced.
type OpenReversePortArgs struct {
	SandboxID    string `json:"sandbox_id"`
	Port         int    `json:"port"`
	TicketSHA256 string `json:"ticket_sha256"`
	ExpiresAtMs  int64  `json:"expires_at_ms"`
	ConnectionID string `json:"connection_id,omitempty"`
	Session      string `json:"session,omitempty"`
}

// OpenPortResult is where the caller dials to present the ticket. Session
// is set when the connection is resumable; a host that predates sessions
// leaves it out and carries raw bytes.
type OpenPortResult struct {
	RelayHost string `json:"relay_host"`
	RelayPort int    `json:"relay_port"`
	Session   string `json:"session,omitempty"`
}

type ResumeResult struct {
	RestoreMs int64 `json:"restore_ms"`
}

type PauseResult struct {
	SnapshotMs  int64 `json:"snapshot_ms"`
	MemBytes    int64 `json:"mem_bytes"`
	DisksSynced bool  `json:"disks_synced"`
	// CPUMs is the VM's CPU time from its process's start to the pause,
	// as SandboxInfo.CPUMs reports it while it runs, so the server bills
	// the time since the last report. Absent when the daemon could not
	// read it.
	CPUMs int64 `json:"cpu_ms,omitempty"`
	// MemoryAnonBytes and MemoryFileBytes are the VM's resident memory at
	// the pause, as SandboxInfo reports it while it runs, so the server
	// bills the memory past its request up to the pause. Absent when the
	// daemon could not read it.
	MemoryAnonBytes uint64 `json:"memory_anon_bytes,omitempty"`
	MemoryFileBytes uint64 `json:"memory_file_bytes,omitempty"`
}

type SaveDisksResult struct {
	DurationMs int64 `json:"duration_ms"`
	// Bytes is the saved snapshot's DiskSnapshotInfo.Bytes, from macOS hosts.
	Bytes int64 `json:"bytes,omitempty"`
	// MemoryBytes is what the saved memory image allocates (SaveDisksArgs.Memory).
	MemoryBytes int64 `json:"memory_bytes,omitempty"`
}

type ArchivePart struct {
	PartNumber int    `json:"part_number"`
	ETag       string `json:"etag"`
}

// ArchiveResult lists the uploaded parts for the server to complete the
// upload with. Bytes and SHA256 describe the object; StoredBytes is the
// file data it holds before compression.
type ArchiveResult struct {
	Parts       []ArchivePart `json:"parts"`
	Bytes       int64         `json:"bytes"`
	SHA256      string        `json:"sha256"`
	StoredBytes int64         `json:"stored_bytes"`
	DisksSynced bool          `json:"disks_synced"`
	DurationMs  int64         `json:"duration_ms"`
	// With a memory image or lazy disks: where the disk stream starts and
	// its digest. With a memory image: the node's SnapshotCompat, and the
	// memory stored before compression.
	TailOffset  int64  `json:"tail_offset,omitempty"`
	TailSHA256  string `json:"tail_sha256,omitempty"`
	Compat      string `json:"compat,omitempty"`
	MemoryBytes int64  `json:"memory_bytes,omitempty"`
	// LazyDisks: the disks were chunked (ArchiveArgs.LazyDisks,
	// ArchiveDisksArgs.LazyDisks).
	LazyDisks bool `json:"lazy_disks,omitempty"`
	// Sealed: the archive was sealed with ArchiveArgs.Seal.
	Sealed bool `json:"sealed,omitempty"`
}

type ExecResult struct {
	ExitCode   int   `json:"exit_code"`
	DurationMs int64 `json:"duration_ms"`
	// CPUMs is the CPU time the VM's vCPUs ran on the host while the
	// command ran (SandboxInfo.CPUMs over the exec), which remote execution
	// records. It is time the host gave the guest, so it never counts steal
	// time. Omitted when the VM's CPU time cannot be read.
	CPUMs *int64 `json:"cpu_ms,omitempty"`
	// Unclaimed: a claimed exec expired before a caller claimed it.
	Unclaimed bool `json:"unclaimed,omitempty"`
}

type StartWorkerResult struct {
	ExecID string `json:"exec_id"`
}

func OKResult(id string, data any) Result {
	return Result{Type: FrameResult, ID: id, OK: true, Data: data}
}

func ErrorResult(id string, err error) Result {
	return Result{Type: FrameResult, ID: id, OK: false, Error: err.Error()}
}

// Decode parses one text frame into its typed struct. The returned value is
// one of *Hello, *Result, *Stream, *Event, *Report, *Command, *Reconnect or
// *EgressLog.
func Decode(data []byte) (any, error) {
	var env Envelope
	if err := json.Unmarshal(data, &env); err != nil {
		return nil, fmt.Errorf("decoding frame envelope: %w", err)
	}
	var target any
	switch env.Type {
	case FrameHello:
		target = &Hello{}
	case FrameResult:
		target = &Result{}
	case FrameStream:
		target = &Stream{}
	case FrameEvent:
		target = &Event{}
	case FrameReport:
		target = &Report{}
	case FrameCommand:
		target = &Command{}
	case FrameReconnect:
		target = &Reconnect{}
	case FrameEgressLog:
		target = &EgressLog{}
	case "":
		return nil, errors.New("frame has no type")
	default:
		return nil, fmt.Errorf("unknown frame type %q", env.Type)
	}
	if err := json.Unmarshal(data, target); err != nil {
		return nil, fmt.Errorf("decoding %s frame: %w", env.Type, err)
	}
	return target, nil
}
