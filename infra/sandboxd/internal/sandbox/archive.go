package sandbox

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"maps"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/pkg/archive"
	"github.com/tuist/tuist/infra/sandboxd/internal/firecracker"
	"github.com/tuist/tuist/infra/sandboxd/internal/lazydisk"
	"github.com/tuist/tuist/infra/sandboxd/internal/uffd"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
	"github.com/tuist/tuist/infra/sandboxd/internal/vm"
	"github.com/tuist/tuist/infra/sandboxd/internal/vsock"
)

// Archiving uploads a paused sandbox's kernel and disks to object storage so
// the server can delete it from the node; a later create with from_archive
// downloads them on any node. When the sandbox's memory image is current,
// the archive holds it too, ahead of the disks (archive/memory.go): a node
// with the same SnapshotCompat resumes the VM from it warm, serving its
// memory from the archive as the guest touches it, and any other node cold
// boots the disks.
const (
	restoreAttempts  = 3
	maxKernelBytes   = 512 << 20
	maxInitrdBytes   = 64 << 20
	maxToolsBytes    = 512 << 20
	maxRootfsBytes   = 256 << 30
	maxSnapshotBytes = 64 << 20

	// memSocket is where the memory server listens for Firecracker, in the
	// jail.
	memSocket = "/mem.sock"
	// Faults fetch the chunks a vCPU waits on, and the fill the rest,
	// taking a chunk a vCPU waits on first. A restored guest touches most
	// of its memory before its agent answers, so the memory gets every
	// stream until it is loaded and the disks' fill starts (lazydisks.go).
	memoryFaultWorkers = 8
	memoryFillWorkers  = 8
	// maxArchiveWorkingSet bounds the chunks an archive names for a warm
	// restore to fetch first: 1 GiB of 2 MiB chunks. Lists of about 2,000
	// chunks made restores slower per stored chunk than no list
	// (production, 2026-12-12): the guest answered before half of them
	// arrived, and the list named only about 40% of what it faulted on.
	maxArchiveWorkingSet = 512
	// maxConfigureWorkingSet is the most of those the chunks a restore's
	// configure faulted on take (restoreWorkingSet): it faulted on 130 at
	// the median and 350 at p90 (production, 2026-12-14).
	maxConfigureWorkingSet = 128
)

// A whole archive (a disk snapshot's, or one without memory) is downloaded
// before its boot, so its speed is the boot's. Linux nodes have a 1 Gbit/s
// link: on staging a 5.37 GB disk snapshot archive restored in 60 to 81 s
// with 8 streams and one decoder, and in 52 to 54 s, the link's speed, with
// 32 streams and a decoder per CPU, holding 470 MiB instead of 190 MiB at
// its peak (2026-12-07). Concurrent restores of one archive share its
// download (fetchArchive).
func init() {
	archive.DownloadStreams = 32
	archive.DecoderConcurrency = 0
}

var (
	ErrArchiveInterrupted = errors.New("archive interrupted by a resume or delete")
	ErrArchiveMismatch    = errors.New("archive does not match the requested sandbox")
)

var archivedFiles = []string{firecracker.KernelPath, firecracker.RootfsPath, firecracker.WorkspacePath}

// bootFiles are the initramfs and the tools drive of a sandbox that boots
// with them (template.Builder.ToolsDrive). They go wherever its kernel goes,
// when it has them: snapshots, archives and clones.
var bootFiles = map[string]int64{firecracker.InitrdPath: maxInitrdBytes, firecracker.ToolsPath: maxToolsBytes}

// presentBootFiles lists the boot files dir holds.
func presentBootFiles(dir string) []string {
	var names []string
	for _, name := range []string{firecracker.InitrdPath, firecracker.ToolsPath} {
		if vm.Exists(filepath.Join(dir, name)) {
			names = append(names, name)
		}
	}
	return names
}

// hasTools reports whether a jail boots through an initramfs with a tools
// drive; a cold boot of one without them runs its rootfs's own binaries.
func hasTools(root string) bool {
	return len(presentBootFiles(root)) == len(bootFiles)
}

// linkKernel hard links the kernel and the boot files in src into dst.
func linkKernel(src, dst string) error {
	for _, name := range append([]string{firecracker.KernelPath}, presentBootFiles(src)...) {
		if err := vm.HardLink(filepath.Join(src, name), filepath.Join(dst, name)); err != nil {
			return err
		}
	}
	return nil
}

// adoptCurrentBoot replaces the kernel and boot files a cold boot found in
// root, those of template tag `tag`, with the ones of the node's current
// template of that name when the server says the disks were saved from a
// rootfs of the same source (CreateArgs.RootfsSource) and the guest boots
// through the tools drive. The sandbox then runs the current guest binaries
// on its saved rootfs, and the returned tag is the one it boots.
func (m *Manager) adoptCurrentBoot(root, name, tag, source string, log *slog.Logger) (string, error) {
	if source == "" || !m.cfg.ToolsDrive {
		return tag, nil
	}
	current, err := m.resolveTemplate(name, "")
	if err != nil || current.Tag == tag || !current.HasTools() || current.RootfsSource() != source {
		return tag, nil
	}
	links := map[string]string{
		firecracker.KernelPath: current.Kernel(),
		firecracker.InitrdPath: current.Initrd(),
		firecracker.ToolsPath:  current.Tools(),
	}
	for name, src := range links {
		dst := filepath.Join(root, name)
		if err := os.Remove(dst); err != nil && !errors.Is(err, os.ErrNotExist) {
			return tag, err
		}
		if err := vm.HardLink(src, dst); err != nil {
			return tag, err
		}
	}
	log.Info("disk snapshot boots the current template's boot files", "saved_tag", tag, "tag", current.Tag, "rootfs_source", source)
	return current.Tag, nil
}

func defaultHTTPClient() *http.Client {
	return &http.Client{Transport: &http.Transport{
		Proxy:                 http.ProxyFromEnvironment,
		DialContext:           (&net.Dialer{Timeout: 30 * time.Second, KeepAlive: 30 * time.Second}).DialContext,
		TLSHandshakeTimeout:   30 * time.Second,
		ResponseHeaderTimeout: 2 * time.Minute,
		IdleConnTimeout:       90 * time.Second,
		MaxIdleConnsPerHost:   16,
	}}
}

// interruptArchive stops an archive of the sandbox, and keeps one about to
// start from running, ahead of a resume or delete.
func (sb *Sandbox) interruptArchive() {
	sb.mu.Lock()
	defer sb.mu.Unlock()
	sb.resumes++
	if sb.cancelArchive != nil {
		sb.cancelArchive()
	}
}

// Archive uploads a paused sandbox's kernel, rootfs and workspace through
// the presigned part URLs. The sandbox stays on the node, paused; a resume
// or delete arriving meanwhile cancels the upload instead of waiting for it.
func (m *Manager) Archive(ctx context.Context, args protocol.ArchiveArgs) (res protocol.ArchiveResult, err error) {
	start := time.Now()
	defer func() { m.metrics.observe(protocol.OpArchive, err) }()
	sb, err := m.get(args.SandboxID)
	if err != nil {
		return res, err
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	sb.mu.Lock()
	resumes := sb.resumes
	sb.cancelArchive = cancel
	sb.mu.Unlock()
	defer func() {
		sb.mu.Lock()
		sb.cancelArchive = nil
		sb.mu.Unlock()
	}()

	sb.opMu.Lock()
	defer sb.opMu.Unlock()
	if !m.current(args.SandboxID, sb) {
		return res, fmt.Errorf("%w: %s", ErrNotFound, args.SandboxID)
	}
	sb.mu.Lock()
	meta := sb.meta
	interrupted := sb.resumes != resumes
	sb.mu.Unlock()
	if interrupted {
		return res, ErrArchiveInterrupted
	}
	if meta.State != protocol.StatePaused {
		return res, fmt.Errorf("%w: %s is %s", ErrNotPaused, args.SandboxID, meta.State)
	}
	// The memory image travels when the server can restore it and it is
	// the one the disks belong to, written by this Firecracker; otherwise
	// the restore cold boots anyway.
	withMemory := args.Memory && !meta.ColdBoot && meta.FirecrackerVersion == m.cfg.FirecrackerVersion && m.cfg.SnapshotCompat != ""
	// A cache clone never travels, and a guest that had it mounted cannot
	// resume without it; its disks cold boot elsewhere instead.
	if meta.CacheImage != "" {
		withMemory = false
	}
	// After a pause that did not sync, writes still in the guest's page
	// cache are only in the memory image: without it they would restore as
	// zeroed blocks, and with it the archive restores warm only
	// (createFromArchive).
	if !meta.DisksSynced && !withMemory {
		return res, fmt.Errorf("%w: %s", ErrDisksNotSynced, args.SandboxID)
	}

	sources, closeSources, err := openArchivedFiles(sb.root)
	if err != nil {
		return res, err
	}
	defer closeSources()
	header := archive.Header{
		Template: meta.Template, Tag: meta.Tag, WorkspaceGB: meta.WorkspaceGB,
		SourceSandbox: meta.ID, CreatedAt: time.Now().UTC(), DisksSynced: meta.DisksSynced,
	}
	if set := loadWorkingSet(sb.root, rootfsWorkingSetFile, int(maxRootfsBytes/archive.MemoryChunkSize)); len(set) > 0 {
		header.RootfsWorkingSet = set[:min(len(set), maxRootfsWorkingSet)]
	}
	var memory *archivedMemory
	if withMemory {
		if memory, err = openMemory(sb.root); err != nil {
			return res, err
		}
		defer memory.close()
		header.Memory = &archive.MemoryHeader{Size: memory.size, Compat: m.cfg.SnapshotCompat, WorkingSet: archiveWorkingSet(sb.root, memory.size), EgressResolved: meta.EgressResolved}
		header.CachePlaceholder = vm.Exists(filepath.Join(sb.root, firecracker.CachePath))
	}
	// Lazy disks need the tail the memory image leaves.
	res, yielded, err := m.upload(ctx, args.PartURLs, args.PartSize, args.Seal, header, sources, memory, memory != nil && args.LazyDisks, args.Background, start)
	if err != nil {
		if sb.resumesSince(resumes) {
			return res, ErrArchiveInterrupted
		}
		return res, err
	}
	m.log.Info("sandbox archived", "sandbox", args.SandboxID, "bytes", res.Bytes, "stored_bytes", res.StoredBytes, "memory_bytes", res.MemoryBytes, "tail_offset", res.TailOffset, "parts", len(res.Parts), "disks_synced", meta.DisksSynced, "background", args.Background, "yielded", yielded, "duration", time.Since(start))
	return res, nil
}

// ArchiveDisks uploads a disk snapshot's kernel, rootfs and workspace like
// Archive, so a sandbox can be created from it on any node. With LazyDisks
// the disks are chunked ahead of the disk stream, so a restore boots on
// them while they arrive instead of after downloading them. The files are
// opened under the snapshot lock and streamed after it is released: a
// delete or a newer save of the snapshot meanwhile only unlinks them, and
// the server discards an upload whose snapshot is gone.
func (m *Manager) ArchiveDisks(ctx context.Context, args protocol.ArchiveDisksArgs) (res protocol.ArchiveResult, err error) {
	start := time.Now()
	defer func() { m.metrics.observe(protocol.OpArchiveDisks, err) }()
	m.snapMu.Lock()
	snap, dir, err := m.loadDiskSnapshot(args.SnapshotID)
	var sources []archive.Source
	closeSources := func() {}
	var rootfsSet []int
	// A snapshot saved with memory takes it along, so a create from the
	// archive on any node of the same kind restores warm (createFromArchive)
	// and the node copy can go without losing it.
	var memory *archivedMemory
	if err == nil {
		sources, closeSources, err = openArchivedFiles(dir)
		rootfsSet = loadWorkingSet(dir, rootfsWorkingSetFile, int(maxRootfsBytes/archive.MemoryChunkSize))
	}
	if err == nil && snap.Memory != nil {
		if memory, err = openMemory(dir); err != nil {
			closeSources()
		}
	}
	m.snapMu.Unlock()
	if err != nil {
		return res, err
	}
	defer closeSources()
	// A save requires a synced pause, so the disks hold every write.
	header := archive.Header{
		Template: snap.Template, Tag: snap.Tag, WorkspaceGB: snap.WorkspaceGB,
		SourceSandbox: snap.SourceSandbox, CreatedAt: time.Now().UTC(), DisksSynced: true,
	}
	if len(rootfsSet) > 0 {
		header.RootfsWorkingSet = rootfsSet[:min(len(rootfsSet), maxRootfsWorkingSet)]
	}
	if memory != nil {
		defer memory.close()
		header.Memory = &archive.MemoryHeader{Size: memory.size, Compat: snap.Memory.Compat, WorkingSet: archiveWorkingSet(dir, memory.size)}
		header.CachePlaceholder = snap.Memory.CachePlaceholder
	}
	res, _, err = m.upload(ctx, args.PartURLs, args.PartSize, args.Seal, header, sources, memory, args.LazyDisks, false, start)
	if err != nil {
		return res, err
	}
	m.log.Info("disk snapshot archived", "snapshot", args.SnapshotID, "bytes", res.Bytes, "stored_bytes", res.StoredBytes, "memory_bytes", res.MemoryBytes, "parts", len(res.Parts), "lazy_disks", res.LazyDisks, "rootfs_working_set", len(header.RootfsWorkingSet), "duration", time.Since(start))
	return res, nil
}

func openArchivedFiles(dir string) ([]archive.Source, func(), error) {
	sources := make([]archive.Source, 0, len(archivedFiles))
	closeAll := func() {
		for _, source := range sources {
			source.File.Close()
		}
	}
	for _, name := range slices.Concat(archivedFiles, presentBootFiles(dir)) {
		file, err := os.OpenFile(filepath.Join(dir, name), os.O_RDONLY|syscall.O_NOFOLLOW, 0)
		if err != nil {
			closeAll()
			return nil, nil, err
		}
		sources = append(sources, archive.Source{Name: name, File: file})
	}
	return sources, closeAll, nil
}

// archivedMemory is a paused sandbox's memory image and VM state, open for
// an archive.
type archivedMemory struct {
	mem, snapshot *os.File
	size          int64
}

func openMemory(root string) (*archivedMemory, error) {
	mem, err := os.OpenFile(filepath.Join(root, firecracker.MemPath), os.O_RDONLY|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return nil, err
	}
	snapshot, err := os.OpenFile(filepath.Join(root, firecracker.SnapshotPath), os.O_RDONLY|syscall.O_NOFOLLOW, 0)
	if err != nil {
		mem.Close()
		return nil, err
	}
	info, err := mem.Stat()
	if err != nil {
		mem.Close()
		snapshot.Close()
		return nil, err
	}
	return &archivedMemory{mem: mem, snapshot: snapshot, size: info.Size()}, nil
}

// archiveWorkingSet maps the jail's last working set (workingSetFile, in
// 64 KiB resume chunks) onto the archive's 2 MiB memory chunks, keeping the
// order the guest first touched them. A warm restore waits for most of the
// stored memory before its agent answers (about 75% in production,
// 2026-12-11) and the fill takes chunks in address order, so fetching the
// chunks a resume faulted on first gets the guest running sooner. It only
// holds what the last resume faulted on before it answered, so the fill
// still follows it.
//
// A jail restored from an archive has archiveWorkingSetFile instead, already
// in archive chunks; once a local resume writes workingSetFile after it,
// the newer of the two says what the guest touches now.
func archiveWorkingSet(root string, size int64) []int {
	if newerFile(root, archiveWorkingSetFile, workingSetFile) {
		set := loadWorkingSet(root, archiveWorkingSetFile, int((size+archive.MemoryChunkSize-1)/archive.MemoryChunkSize))
		return set[:min(len(set), maxArchiveWorkingSet)]
	}
	set := loadWorkingSet(root, workingSetFile, int((size+resumeChunkSize-1)/resumeChunkSize))
	per := int(archive.MemoryChunkSize / resumeChunkSize)
	seen := make(map[int]bool, len(set))
	var chunks []int
	for _, i := range set {
		if c := i / per; !seen[c] {
			seen[c] = true
			chunks = append(chunks, c)
			if len(chunks) == maxArchiveWorkingSet {
				break
			}
		}
	}
	return chunks
}

// newerFile reports whether the jail's file name exists and was written
// after other, or other does not exist.
func newerFile(root, name, other string) bool {
	a, err := os.Lstat(filepath.Join(root, name))
	if err != nil {
		return false
	}
	b, err := os.Lstat(filepath.Join(root, other))
	return err != nil || a.ModTime().After(b.ModTime())
}

func (a *archivedMemory) close() {
	a.mem.Close()
	a.snapshot.Close()
}

// upload streams the archive through the presigned parts: the memory
// image's chunks first when there is one, then with lazyDisks the rootfs's
// and the workspace's chunks, then the disk stream, which also carries the
// VM state and the chunk indexes. After any chunks the disk stream is hashed
// on its own, so a restore can read and check just this tail. With sealArgs, every
// byte is sealed before it leaves the node (archive.Seal). A background
// upload is paced (Uploader.Pace) and holds its parts back while a restore
// on the node streams from the store (Uploader.YieldTo), answering how long
// it held them.
func (m *Manager) upload(ctx context.Context, partURLs []string, partSize int64, sealArgs *protocol.ArchiveSeal, header archive.Header, sources []archive.Source, memory *archivedMemory, lazyDisks, background bool, start time.Time) (res protocol.ArchiveResult, yielded time.Duration, err error) {
	seal, err := archiveSeal(sealArgs)
	if err != nil {
		return res, 0, err
	}
	uploader, err := archive.NewUploader(ctx, m.http, partURLs, partSize)
	if err != nil {
		return res, 0, err
	}
	if background {
		uploader.Pace(m.cfg.BackgroundArchiveBytesPerSecond)
		uploader.YieldTo(m.restoreStreaming, backgroundArchiveYieldBudget)
		defer func() { yielded = uploader.Yielded() }()
	}
	var tail io.Writer = uploader
	tailHash := sha256.New()
	var tailOffset, memoryBytes, diskBytes int64
	if memory != nil {
		var index archive.MemoryIndex
		index, memoryBytes, err = archive.WriteChunksSealed(uploader, 0, memory.mem, seal)
		var indexFile *os.File
		if err == nil {
			indexFile, err = tempFileWith(index.Marshal())
		}
		if err != nil {
			uploader.Close()
			return res, 0, err
		}
		defer indexFile.Close()
		sources = append(sources, archive.Source{Name: firecracker.SnapshotPath, File: memory.snapshot}, archive.Source{Name: archive.MemoryIndexName, File: indexFile})
	}
	if lazyDisks {
		var closeIndexes func()
		sources, diskBytes, closeIndexes, err = writeLazyDisks(uploader, sources, seal)
		if err != nil {
			uploader.Close()
			return res, 0, err
		}
		defer closeIndexes()
	}
	if memory != nil || lazyDisks {
		tailOffset = uploader.Bytes()
		tail = io.MultiWriter(uploader, tailHash)
	}
	var stored int64
	if seal != nil {
		sealed := seal.Writer(tail)
		if stored, err = archive.Write(sealed, header, sources); err == nil {
			err = sealed.Close()
		}
	} else {
		stored, err = archive.Write(tail, header, sources)
	}
	if closeErr := uploader.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return res, 0, err
	}
	parts := make([]protocol.ArchivePart, 0, len(uploader.Parts()))
	for _, part := range uploader.Parts() {
		parts = append(parts, protocol.ArchivePart{PartNumber: part.PartNumber, ETag: part.ETag})
	}
	res = protocol.ArchiveResult{
		Parts: parts, Bytes: uploader.Bytes(), SHA256: uploader.SHA256(), StoredBytes: stored + memoryBytes + diskBytes,
		DisksSynced: header.DisksSynced, DurationMs: time.Since(start).Milliseconds(), Sealed: seal != nil,
	}
	if memory != nil || lazyDisks {
		res.TailOffset, res.TailSHA256, res.LazyDisks = tailOffset, hex.EncodeToString(tailHash.Sum(nil)), lazyDisks
	}
	if memory != nil {
		res.Compat, res.MemoryBytes = header.Memory.Compat, memoryBytes
	}
	return res, 0, nil
}

// writeLazyDisks writes the rootfs and the workspace among sources to the
// object as chunks, and answers the sources with each of them replaced by
// its chunk index, and how many bytes of the disks it stored.
func writeLazyDisks(uploader *archive.Uploader, sources []archive.Source, seal *archive.Seal) ([]archive.Source, int64, func(), error) {
	var indexes []*os.File
	closeIndexes := func() {
		for _, f := range indexes {
			f.Close()
		}
	}
	var stored int64
	out := make([]archive.Source, 0, len(sources))
	for _, src := range sources {
		if src.Name != firecracker.RootfsPath && src.Name != firecracker.WorkspacePath {
			out = append(out, src)
			continue
		}
		index, n, err := archive.WriteChunksSealed(uploader, uploader.Bytes(), src.File, seal)
		var indexFile *os.File
		if err == nil {
			indexFile, err = tempFileWith(index.Marshal())
		}
		if err != nil {
			closeIndexes()
			return nil, stored, nil, fmt.Errorf("archiving %s: %w", src.Name, err)
		}
		indexes = append(indexes, indexFile)
		stored += n
		out = append(out, archive.Source{Name: archive.DiskIndexName(src.Name), File: indexFile})
	}
	return out, stored, closeIndexes, nil
}

// archiveSeal answers the archive.Seal of an archive command's or
// source's seal, nil for an unsealed archive.
func archiveSeal(s *protocol.ArchiveSeal) (*archive.Seal, error) {
	if s == nil {
		return nil, nil
	}
	return archive.NewSeal(s.Key, s.ID)
}

// tempFileWith is an unlinked file holding data, for archive.Write.
func tempFileWith(data []byte) (*os.File, error) {
	f, err := os.CreateTemp("", "sandboxd-archive-")
	if err != nil {
		return nil, err
	}
	_ = os.Remove(f.Name())
	if _, err := f.Write(data); err != nil {
		f.Close()
		return nil, err
	}
	return f, nil
}

func (sb *Sandbox) resumesSince(resumes uint64) bool {
	sb.mu.Lock()
	defer sb.mu.Unlock()
	return sb.resumes != resumes
}

// backgroundArchiveYieldBudget bounds how long one background archive holds
// its parts back for restores (restoreStreaming), so it still finishes,
// well inside the server's 31-minute archive call, on a node that restores
// all the time. A restore's memory took 15 s at p50 and 37 s at p90 on
// 2026-12-05.
const backgroundArchiveYieldBudget = 10 * time.Minute

// restoreStreaming reports whether a restore on the node is downloading its
// archive or still faulting its memory in from the store: someone waits for
// it, and a background archive uploading beside it slowed the memory from
// 3.8 to 6.2 ms a stored chunk on 2026-12-04. Disks still filling after
// the guest answers do not count; they fill for minutes after every
// restore.
func (m *Manager) restoreStreaming() bool {
	if m.restoring.Load() > 0 {
		return true
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	for _, sb := range m.sandboxes {
		sb.mu.Lock()
		pending := sb.memoryPending
		sb.mu.Unlock()
		if pending {
			return true
		}
	}
	return false
}

// createFromArchive is Create's path for a sandbox restored from an
// archive: the jail gets the archived kernel and disks, downloaded and
// checked against the size and checksum they were uploaded with, and the VM
// cold boots on them. The caller holds sb.opMu and discards the sandbox when
// this fails; the archive itself is never touched.
func (m *Manager) createFromArchive(ctx context.Context, sb *Sandbox, args protocol.CreateArgs, log *slog.Logger) (res protocol.CreateResult, err error) {
	m.restoring.Add(1)
	defer m.restoring.Add(-1)
	src := args.FromArchive
	if src.URL == "" || src.Bytes <= 0 || src.SHA256 == "" {
		return res, errors.New("from_archive needs a URL, a size and a checksum")
	}
	// The store's host, never the signed URL, tells an in-rack restore
	// from one of an archive offloaded to account storage.
	if u, err := url.Parse(src.URL); err == nil {
		log = log.With("store", u.Hostname())
	}
	slot, err := m.slots.Allocate()
	if err != nil {
		return res, err
	}
	sb.mu.Lock()
	sb.meta.Slot = slot
	template := sb.meta.Template
	sb.mu.Unlock()
	uid := m.cfg.UIDBase + slot
	if err := os.RemoveAll(vm.JailDir(m.cfg.JailBase, args.SandboxID)); err != nil {
		return res, err
	}
	if err := vm.Prepare(sb.root, uid, uid); err != nil {
		return res, err
	}
	header, err := m.fetchArchive(ctx, src, sb.root, template, args.WorkspaceGB, args.MemoryMB, log)
	if err != nil {
		return res, err
	}
	for _, name := range slices.Concat(archivedFiles, presentBootFiles(sb.root)) {
		if src.LazyDisks && (name == firecracker.RootfsPath || name == firecracker.WorkspacePath) {
			continue
		}
		if err := vm.Chown(filepath.Join(sb.root, name), uid, uid); err != nil {
			return res, err
		}
	}
	// After the chown above: the adopted files are the template's own.
	// A memory image needs the kernel it was saved with.
	tag := header.Tag
	if header.Memory == nil {
		if tag, err = m.adoptCurrentBoot(sb.root, template, header.Tag, args.RootfsSource, log); err != nil {
			return res, err
		}
	}
	sb.mu.Lock()
	sb.meta.Tag = tag
	sb.mu.Unlock()
	log = log.With("slot", slot, "from_archive", true)
	// Create took a cache image only for an archive without memory, which
	// the archive's header confirms; it cold boots below.
	if args.CacheImage != "" {
		if header.Memory != nil {
			return res, fmt.Errorf("%w: the archive holds a memory image", ErrCacheImage)
		}
		if err := m.attachCacheImage(args.CacheImage, sb.root, uid); err != nil {
			return res, err
		}
		sb.mu.Lock()
		sb.meta.CacheImage = args.CacheImage
		sb.mu.Unlock()
	}
	if header.Memory != nil {
		if header.Memory.Compat == m.cfg.SnapshotCompat && header.Memory.Size == int64(args.MemoryMB)<<20 {
			if header.CachePlaceholder {
				if err := m.cachePlaceholder(sb.root, uid); err != nil {
					return res, err
				}
			}
			sb.mu.Lock()
			sb.meta.EgressResolved = header.Memory.EgressResolved
			sb.mu.Unlock()
			res, err = m.warmCreate(ctx, sb, src, header.Memory.WorkingSet, header.RootfsWorkingSet, args.WorkspaceGB, uid, log)
			res.MemoryRestored = err == nil
			sb.mu.Lock()
			memoryLoaded := !sb.memoryPending
			sb.mu.Unlock()
			// A guest that never answers after its memory loaded would
			// fail every restore the same way, so its disks cold boot
			// instead. Synced disks hold its files without the memory.
			// Unsynced ones do so only once all of its memory was on the
			// node, so the guest hung rather than waited on its pages: the
			// boot is then a power cut that loses what it had not written
			// back, as on a local resume of such an image. Neither boots
			// when that guest's Firecracker did not die and may still write
			// the disks: the create fails and leaves the archive.
			//
			// A VM state Firecracker refuses to load (a node whose KVM
			// cannot set its MSRs, which the compatibility key missed)
			// never ran the guest, so synced disks cold boot as on a node
			// of another kind; unsynced ones keep the archive for a node
			// that loads it.
			hung := errors.Is(err, vsock.ErrAgentNotReady) && (header.DisksSynced || memoryLoaded)
			refused := loadRefused(err) && header.DisksSynced
			if err == nil || errors.Is(err, ErrVMNotKilled) || ctx.Err() != nil || (!hung && !refused) {
				return res, err
			}
			log.Warn("archived memory did not resume; cold booting the disks", "error", err, "disks_synced", header.DisksSynced)
			return m.coldCreateAfterWarm(ctx, sb, log)
		}
		// Its disks miss what the guest had not synced; only the memory
		// image holds it.
		if !header.DisksSynced {
			return res, fmt.Errorf("%w: compat %s, node %s", ErrArchiveNeedsWarmRestore, header.Memory.Compat, m.cfg.SnapshotCompat)
		}
		log.Warn("archived memory needs another kind of node; cold booting the disks", "compat", header.Memory.Compat, "node_compat", m.cfg.SnapshotCompat)
		for _, name := range []string{firecracker.SnapshotPath, archive.MemoryIndexName} {
			_ = os.Remove(filepath.Join(sb.root, name))
		}
	}
	// Downloading whole disks before the boot took a minute for a project's
	// disk snapshot and can outlast the server's restore deadline, so they
	// arrive through their mounts as the guest reads them, as after a warm
	// restore. The rootfs chunks the last such boot faulted on come first.
	if src.LazyDisks && lazydisk.Supported() {
		disks, err := m.openLazyDisks(sb.root, src, args.WorkspaceGB, uid, true)
		if err != nil {
			return res, err
		}
		disks.prefetchRootfs(header.RootfsWorkingSet)
		sb.mu.Lock()
		sb.lazy, sb.disksPending = disks, true
		sb.mu.Unlock()
		return m.coldCreateAfterWarm(ctx, sb, log)
	}
	if src.LazyDisks {
		if err := m.fillDisks(ctx, sb.root, src, args.WorkspaceGB, uid, log); err != nil {
			return res, err
		}
	}
	return m.coldCreate(ctx, sb, log)
}

// downloadArchive extracts an archive's kernel and disks into dir, checked
// against the size and checksum it was uploaded with, and checks that it
// holds the template and workspace size asked for. An archive with memory is
// read from its disk stream on, which also holds the VM state and the memory
// index: the memory ahead of it is fetched later, and only by a warm restore.
// A failed attempt removes what it extracted; dir is left without the
// archived files on error.
func (m *Manager) downloadArchive(ctx context.Context, src *protocol.ArchiveSource, dir, template string, workspaceGB, memoryMB int, log *slog.Logger) (archive.Header, error) {
	limits := map[string]int64{
		firecracker.KernelPath:    maxKernelBytes,
		firecracker.RootfsPath:    maxRootfsBytes,
		firecracker.WorkspacePath: int64(workspaceGB) << 30,
	}
	optional := maps.Clone(bootFiles)
	offset, size, sum := int64(0), src.Bytes, src.SHA256
	if src.TailOffset > 0 {
		if src.TailOffset >= src.Bytes || src.TailSHA256 == "" {
			return archive.Header{}, errors.New("from_archive has a tail outside the archive")
		}
		offset, size, sum = src.TailOffset, src.Bytes-src.TailOffset, src.TailSHA256
		// Only an archive with a memory image has them, which its header
		// says; a disk snapshot's lazy disks leave a tail without.
		optional[firecracker.SnapshotPath] = maxSnapshotBytes
		optional[archive.MemoryIndexName] = archive.MaxMemoryIndexBytes(int64(memoryMB) << 20)
		// The disk stream holds the disks' indexes; the disks are read
		// from the object ahead of it.
		if src.LazyDisks {
			delete(limits, firecracker.RootfsPath)
			delete(limits, firecracker.WorkspacePath)
			limits[archive.DiskIndexName(firecracker.RootfsPath)] = archive.MaxMemoryIndexBytes(maxRootfsBytes)
			limits[archive.DiskIndexName(firecracker.WorkspacePath)] = archive.MaxMemoryIndexBytes(int64(workspaceGB) << 30)
		}
	} else if src.LazyDisks {
		return archive.Header{}, errors.New("from_archive has lazy disks without a tail")
	}
	removeFiles := func() {
		for name := range limits {
			_ = os.Remove(filepath.Join(dir, name))
		}
		for name := range optional {
			_ = os.Remove(filepath.Join(dir, name))
		}
	}
	seal, err := archiveSeal(src.Seal)
	if err != nil {
		return archive.Header{}, err
	}
	start := time.Now()
	var header archive.Header
	for attempt := 1; ; attempt++ {
		err := archive.DownloadRange(ctx, m.http, src.URL, offset, size, sum, func(r io.Reader) error {
			if seal != nil {
				r = seal.Reader(r)
			}
			var extractErr error
			header, extractErr = archive.ExtractOptional(r, dir, limits, optional)
			if extractErr == nil && header.Memory != nil {
				for _, name := range []string{firecracker.SnapshotPath, archive.MemoryIndexName} {
					if !vm.Exists(filepath.Join(dir, name)) {
						extractErr = fmt.Errorf("%w: missing %s", archive.ErrInvalid, name)
					}
				}
			}
			return extractErr
		})
		if err == nil {
			break
		}
		removeFiles()
		if attempt == restoreAttempts || ctx.Err() != nil || errors.Is(err, archive.ErrInvalid) {
			return header, fmt.Errorf("restoring archive: %w", err)
		}
		log.Warn("archive download failed, retrying", "attempt", attempt, "error", err)
	}
	if header.Template != template || header.WorkspaceGB != workspaceGB {
		removeFiles()
		return header, fmt.Errorf("%w: it holds template %s with a %d GB workspace", ErrArchiveMismatch, header.Template, header.WorkspaceGB)
	}
	if size := vm.FileSize(filepath.Join(dir, firecracker.WorkspacePath)); !src.LazyDisks && size != int64(workspaceGB)<<30 {
		removeFiles()
		return header, fmt.Errorf("%w: workspace image is %d bytes", ErrArchiveMismatch, size)
	}
	log.Info("archive downloaded", "bytes", size, "source_sandbox", header.SourceSandbox, "download", time.Since(start))
	return header, nil
}

// sharedDownload is one download of a whole archive that the concurrent
// restores of it on this node wait on and clone from.
type sharedDownload struct {
	done   chan struct{}
	dir    string
	header archive.Header
	err    error
	// leaderGone is set when the download failed because the restore that
	// ran it went away, which says nothing about the archive.
	leaderGone bool
	// users counts the restores that still clone from dir; the last one
	// removes it.
	users int
}

// fetchArchive fills dir like downloadArchive. A burst of spawns of one
// project creates several sandboxes from the same disk snapshot archive on
// a node at once, and each downloading it on its own split the node's
// bandwidth between them: four 4.2 GB downloads took three minutes each
// instead of 40 s, and some outlasted the server's restore deadline
// (2026-11-28). So an archive without memory is downloaded once per node
// into the disk snapshot directory, and each restore asking for it
// meanwhile reflinks its files from there. An archive with memory, which
// restores only its tail and then serves its memory by range, downloads
// on its own.
func (m *Manager) fetchArchive(ctx context.Context, src *protocol.ArchiveSource, dir, template string, workspaceGB, memoryMB int, log *slog.Logger) (archive.Header, error) {
	if src.TailOffset > 0 || src.LazyDisks || m.cfg.SnapshotDir == "" {
		return m.downloadArchive(ctx, src, dir, template, workspaceGB, memoryMB, log)
	}
	// The template and workspace size bound what the download accepts, so
	// only restores asking for the same ones share it.
	key := fmt.Sprintf("%s/%d/%s/%d", src.SHA256, src.Bytes, template, workspaceGB)
	for {
		m.downloadsMu.Lock()
		d, running := m.downloads[key]
		if !running {
			d = &sharedDownload{done: make(chan struct{})}
			if m.downloads == nil {
				m.downloads = map[string]*sharedDownload{}
			}
			m.downloads[key] = d
		}
		d.users++
		m.downloadsMu.Unlock()

		start := time.Now()
		if running {
			select {
			case <-d.done:
			case <-ctx.Done():
				m.releaseDownload(d)
				return archive.Header{}, fmt.Errorf("restoring archive: %w", ctx.Err())
			}
		} else {
			m.runSharedDownload(ctx, key, d, src, template, workspaceGB, log)
		}
		if d.err != nil {
			m.releaseDownload(d)
			// Another restore's deadline or delete ended the download it
			// ran; this one downloads again while it has time.
			if running && d.leaderGone && ctx.Err() == nil {
				continue
			}
			return d.header, d.err
		}
		err := m.cloneArchivedFiles(d.dir, dir)
		m.releaseDownload(d)
		if err != nil {
			return d.header, fmt.Errorf("restoring archive: %w", err)
		}
		if running {
			log.Info("archive download shared", "bytes", src.Bytes, "source_sandbox", d.header.SourceSandbox, "wait", time.Since(start))
		}
		return d.header, nil
	}
}

// runSharedDownload downloads the archive into a directory of its own and
// publishes the outcome to the restores waiting on d. Arrivals after it
// ends start a new download.
func (m *Manager) runSharedDownload(ctx context.Context, key string, d *sharedDownload, src *protocol.ArchiveSource, template string, workspaceGB int, log *slog.Logger) {
	defer func() {
		m.downloadsMu.Lock()
		delete(m.downloads, key)
		m.downloadsMu.Unlock()
		close(d.done)
	}()
	if err := os.MkdirAll(m.cfg.SnapshotDir, 0o700); err != nil {
		d.err = err
		return
	}
	// Recover removes one a crash left with the other .tmp-* entries.
	dir, err := os.MkdirTemp(m.cfg.SnapshotDir, diskSnapshotTmpPrefix+"archive-")
	if err != nil {
		d.err = err
		return
	}
	d.dir = dir
	d.header, d.err = m.downloadArchive(ctx, src, dir, template, workspaceGB, 0, log)
	d.leaderGone = d.err != nil && ctx.Err() != nil
}

// releaseDownload drops a restore's hold on d's files, removing them after
// the last one.
func (m *Manager) releaseDownload(d *sharedDownload) {
	m.downloadsMu.Lock()
	d.users--
	last := d.users == 0
	m.downloadsMu.Unlock()
	if last && d.dir != "" {
		_ = os.RemoveAll(d.dir)
	}
}

// cloneArchivedFiles fills dst with clones of the archived files in src,
// leaving none of them in dst on error.
func (m *Manager) cloneArchivedFiles(src, dst string) error {
	names := slices.Concat(archivedFiles, presentBootFiles(src))
	for _, name := range names {
		if err := m.cloneFile(filepath.Join(src, name), filepath.Join(dst, name)); err != nil {
			for _, name := range names {
				_ = os.Remove(filepath.Join(dst, name))
			}
			return err
		}
	}
	return nil
}

// warmCreate resumes an archived sandbox from its VM state, its memory
// served from the archive by userfaultfd: the guest runs as soon as the
// state loads, each first touch of a page fetches its chunk, and a fill
// fetches the rest, after which the memory is released and the VM no
// longer depends on this process. Until every chunk is on the node the sandbox depends on
// the archive, so the server keeps it until EventMemoryLoaded; a chunk that
// cannot be fetched kills the VM, which could never run on without it.
func (m *Manager) warmCreate(ctx context.Context, sb *Sandbox, src *protocol.ArchiveSource, workingSet, rootfsSet []int, workspaceGB, uid int, log *slog.Logger) (protocol.CreateResult, error) {
	var disks *lazyDisks
	if src.LazyDisks {
		if !lazydisk.Supported() {
			if err := m.fillDisks(ctx, sb.root, src, workspaceGB, uid, log); err != nil {
				return protocol.CreateResult{}, err
			}
		} else {
			var err error
			if disks, err = m.openLazyDisks(sb.root, src, workspaceGB, uid, true); err != nil {
				return protocol.CreateResult{}, err
			}
			disks.prefetchRootfs(rootfsSet)
			sb.mu.Lock()
			sb.lazy, sb.disksPending = disks, true
			sb.mu.Unlock()
		}
	}
	data, err := os.ReadFile(filepath.Join(sb.root, archive.MemoryIndexName))
	if err != nil {
		return protocol.CreateResult{}, err
	}
	index, err := archive.ParseMemoryIndex(data, src.TailOffset)
	if err != nil {
		return protocol.CreateResult{}, err
	}
	prefetch := storedWorkingSet(index, workingSet)
	seal, err := archiveSeal(src.Seal)
	if err != nil {
		return protocol.CreateResult{}, err
	}
	memory, err := archive.NewRemoteMemorySealed(m.http, src.URL, index, seal)
	if err != nil {
		return protocol.CreateResult{}, err
	}
	server, err := uffd.Listen(filepath.Join(sb.root, memSocket))
	if err == nil {
		if err = vm.Chown(filepath.Join(sb.root, memSocket), uid, uid); err != nil {
			server.Close()
		}
	}
	if err != nil {
		memory.Close()
		return protocol.CreateResult{}, err
	}
	// With Diff snapshots on, every chunk the restore installs is also
	// written to the jail's memory file: once all are there, that file is
	// the guest's memory at restore, and the first pause writes only what
	// the guest changed since, merged onto a clone of it.
	var source uffd.Source = memory
	var base *baseSource
	if m.cfg.DiffSnapshots {
		if base, err = newBaseSource(memory, filepath.Join(sb.root, firecracker.MemPath)); err != nil {
			log.Warn("creating the memory base for diff snapshots failed; the first pause takes a full one", "error", err)
			base = nil
		} else {
			source = base
		}
	}
	serveCtx, stopServing := context.WithCancel(context.Background())
	served := make(chan error, 1)
	started := time.Now()
	// Set once the memory is released, which may come before the restore
	// below returns; under sb.mu.
	released := false
	loading := make(chan struct{})
	stopped := make(chan struct{})
	go func() {
		defer memory.Close()
		if base != nil {
			defer base.Close()
		}
		err := server.Serve(serveCtx, source, uffd.Options{
			FaultWorkers: memoryFaultWorkers, FillWorkers: memoryFillWorkers, Release: true,
			Prefetch: prefetch, PrefetchWorkers: memoryFillWorkers,
			OnLoaded: func(stats uffd.Stats) {
				if stats.Released {
					// The VM no longer needs this process, so a handover
					// can keep it running.
					sb.mu.Lock()
					released = true
					sb.memoryServed = nil
					sb.mu.Unlock()
				}
				if base != nil {
					m.trackFromBase(sb, base)
				}
				m.memoryLoaded(sb, stats, time.Since(started))
				close(loading)
				if disks != nil {
					disks.startFill()
				}
			},
		})
		if err != nil && !errors.Is(err, uffd.ErrProcessGone) {
			close(stopped)
		}
		served <- err
	}()
	sb.mu.Lock()
	sb.memoryPending = true
	sb.memoryLoading = loading
	sb.memoryStopped = stopped
	sb.memoryServer = server
	sb.mu.Unlock()
	inst, _, err := m.restoreWith(ctx, sb, log, memSocket, false, nil, false)
	sb.mu.Lock()
	sb.memoryLoading = nil
	sb.memoryStopped = nil
	sb.memoryServer = nil
	configureStarted := sb.configureStarted
	sb.configureStarted = time.Time{}
	sb.mu.Unlock()
	if err != nil {
		stopServing()
		server.Close()
		// A memory server that stopped first left the guest's faults
		// unserved, which is why it did not answer.
		if serveErr := <-served; serveErr != nil && !errors.Is(serveErr, uffd.ErrProcessGone) {
			log.Warn("the archived memory's server stopped during the restore", "error", serveErr)
		}
		return protocol.CreateResult{}, err
	}
	if disks != nil {
		go m.serveLazyDisks(sb, disks, inst, log)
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
				m.memoryFailed(sb, inst, fmt.Errorf("restoring memory from the archive: %w", err))
			}
		}
	}()
	sb.mu.Lock()
	if !released {
		sb.memoryServed = inst
	}
	sb.meta.State = protocol.StateRunning
	sb.meta.Generation = 0
	sb.meta.FirecrackerVersion = m.cfg.FirecrackerVersion
	sb.meta.Error = ""
	err = sb.meta.Save(sb.root)
	sb.mu.Unlock()
	if err != nil {
		return protocol.CreateResult{}, err
	}
	_ = os.Remove(filepath.Join(sb.root, archive.MemoryIndexName))
	m.refreshGauges()
	stats := server.Stats()
	// How well the archived working set predicted this restore: of the
	// chunks the guest faulted on before it answered, those the list named
	// (it was right but not yet fetched) and the rest (it missed them).
	listed := 0
	for _, i := range prefetch {
		if server.Touched(i) {
			listed++
		}
	}
	touched := server.TouchedCount()
	log.Info("sandbox resumed from its archived memory", "restore", time.Since(started), "pid", inst.PID(),
		"chunks", stats.Chunks, "stored_chunks", memory.StoredChunks(), "faulted", stats.Faulted, "filled", stats.Filled,
		"prefetch", len(prefetch), "prefetched", stats.Prefetched, "touched", touched, "touched_listed", listed, "touched_unlisted", touched-listed,
		"faults", stats.Faults, "fault_wait", stats.FaultWait, "fault_queue", stats.FaultQueue, "fault_read", stats.FaultRead,
		"fault_wait_max", stats.FaultWaitMax, "yield_wait", stats.YieldWait, "read", stats.Read, "bytes", stats.Bytes)
	var configured []int
	if !configureStarted.IsZero() {
		configured = server.TouchedSince(configureStarted)
	}
	if err := saveWorkingSet(sb.root, archiveWorkingSetFile, restoreWorkingSet(server.WorkingSet(), configured, prefetch, server.Touched)); err != nil {
		log.Warn("saving the restore's memory working set failed", "error", err)
	}
	return protocol.CreateResult{BootMs: time.Since(started).Milliseconds(), MemoryPending: true}, nil
}

// loadRefused reports whether Firecracker answered a snapshot load with a
// client error: it built no microVM, so the guest never ran.
func loadRefused(err error) bool {
	var apiErr *firecracker.APIError
	return errors.As(err, &apiErr) && apiErr.Path == "/snapshot/load" && apiErr.Status >= 400 && apiErr.Status < 500
}

// coldCreateAfterWarm boots the kernel on a restore's disks once its
// archived memory did not resume, or when it has none. Disks still arriving
// through their mounts keep arriving as after a warm restore, so the archive
// stays until they are all on the node. Their fill starts once the guest
// answers: until then the chunks the boot reads get the bandwidth.
func (m *Manager) coldCreateAfterWarm(ctx context.Context, sb *Sandbox, log *slog.Logger) (protocol.CreateResult, error) {
	// The placeholder only stood in for the VM state's drive.
	for _, name := range []string{firecracker.SnapshotPath, firecracker.MemPath, archive.MemoryIndexName, memSocket, firecracker.CachePath} {
		_ = os.Remove(filepath.Join(sb.root, name))
	}
	sb.mu.Lock()
	sb.memoryPending = false
	disks := sb.lazy
	sb.mu.Unlock()
	res, err := m.coldCreate(ctx, sb, log)
	if err != nil || disks == nil {
		return res, err
	}
	disks.startFill()
	sb.mu.Lock()
	inst := sb.inst
	sb.mu.Unlock()
	go m.serveLazyDisks(sb, disks, inst, log)
	res.MemoryPending = true
	return res, nil
}

// memoryLoaded reports that a warm restore's memory is all on the node.
func (m *Manager) memoryLoaded(sb *Sandbox, stats uffd.Stats, elapsed time.Duration) {
	sb.mu.Lock()
	id := sb.meta.ID
	sb.mu.Unlock()
	m.log.Info("sandbox memory loaded from its archive", "sandbox", id, "elapsed", elapsed,
		"chunks", stats.Chunks, "faulted", stats.Faulted, "filled", stats.Filled, "prefetched", stats.Prefetched, "zero", stats.Zero, "faults", stats.Faults, "bytes", stats.Bytes, "released", stats.Released,
		"fault_wait", stats.FaultWait, "fault_queue", stats.FaultQueue, "fault_read", stats.FaultRead, "fault_wait_max", stats.FaultWaitMax,
		"yield_wait", stats.YieldWait, "read", stats.Read)
	m.restorePartLoaded(sb, true)
}

// restoreWorkingSet is what a restore from archive leaves for the next
// archive to fetch first, at most maxArchiveWorkingSet chunks: the chunks
// the guest faulted on before configure (touched, in touch order), then up
// to maxConfigureWorkingSet it faulted on from configure on (configured),
// then the listed chunks it did not fault on, which the prefetch fetched
// before the guest reached them. Leaving those out would make each
// archive's list drop the chunks the previous one named.
//
// Configure's chunks get room of their own: guests touched 900 to 3,500
// chunks before answering, so a list in touch order ended before them, and
// configure then waited on about 130 chunks at the median read from the
// store (production, 2026-12-14).
func restoreWorkingSet(touched, configured, prefetch []int, wasTouched func(int) bool) []int {
	configured = configured[:min(len(configured), maxConfigureWorkingSet)]
	inConfigure := make(map[int]bool, len(configured))
	for _, i := range configured {
		inConfigure[i] = true
	}
	set := make([]int, 0, maxArchiveWorkingSet)
	for _, i := range touched {
		if len(set) == maxArchiveWorkingSet-len(configured) {
			break
		}
		if !inConfigure[i] {
			set = append(set, i)
		}
	}
	set = append(set, configured...)
	for _, i := range prefetch {
		if len(set) == maxArchiveWorkingSet {
			break
		}
		if !wasTouched(i) {
			set = append(set, i)
		}
	}
	return set
}

// storedWorkingSet keeps the working set's chunks that the archive stores:
// a chunk of zeros needs no fetch, and the header may name chunks past the
// image.
func storedWorkingSet(index archive.MemoryIndex, set []int) []int {
	stored := make([]int, 0, min(len(set), maxArchiveWorkingSet))
	for _, i := range set {
		if len(stored) == maxArchiveWorkingSet {
			break
		}
		if i >= 0 && i < len(index.Chunks) && index.Chunks[i].Length > 0 {
			stored = append(stored, i)
		}
	}
	return stored
}

// baseSource writes every chunk a warm restore installs into the jail's
// memory file, leaving all-zero chunks as holes. A write that fails only
// costs the Diff: the restore goes on.
type baseSource struct {
	uffd.Source
	file   *os.File
	failed atomic.Bool
}

func newBaseSource(src uffd.Source, path string) (*baseSource, error) {
	_ = os.Remove(path)
	f, err := os.OpenFile(path, os.O_RDWR|os.O_CREATE|os.O_EXCL|syscall.O_NOFOLLOW, 0o600)
	if err != nil {
		return nil, err
	}
	if err := f.Truncate(src.Size()); err != nil {
		f.Close()
		_ = os.Remove(path)
		return nil, err
	}
	return &baseSource{Source: src, file: f}, nil
}

func (b *baseSource) Chunk(ctx context.Context, i int) ([]byte, error) {
	data, err := b.Source.Chunk(ctx, i)
	if err == nil && data != nil && !b.failed.Load() {
		if _, werr := b.file.WriteAt(data, int64(i)*b.ChunkSize()); werr != nil {
			b.failed.Store(true)
		}
	}
	return data, err
}

func (b *baseSource) Close() error { return b.file.Close() }

// trackFromBase lets the next pause take a Diff once a warm restore's
// memory is all in the jail's memory file. The VM was loaded with dirty-page
// tracking, so every page the guest wrote since is in the Diff; pages the
// restore installed match the file. A VM paused meanwhile keeps its Full
// snapshot: its pause already replaced the file, or failed after clearing
// the dirty log.
func (m *Manager) trackFromBase(sb *Sandbox, base *baseSource) {
	if base.failed.Load() {
		m.log.Warn("writing the memory base for diff snapshots failed; the next pause takes a full one", "sandbox", sb.meta.ID)
		return
	}
	sb.mu.Lock()
	defer sb.mu.Unlock()
	// A snapshot asked for meanwhile, even one that failed, cleared the
	// dirty log, so pages changed before it are in neither the base nor
	// a later Diff.
	if sb.meta.State != protocol.StateRunning || sb.inst == nil || sb.snapshotted == sb.inst {
		return
	}
	sb.meta.MemoryTracked = true
	if err := sb.meta.Save(sb.root); err != nil {
		m.log.Error("saving a restored sandbox's metadata", "sandbox", sb.meta.ID, "error", err)
	}
}

// restorePartLoaded records that a warm restore's memory, or its disks,
// are all on the node, and tells the server once both are, so it deletes
// the archive.
func (m *Manager) restorePartLoaded(sb *Sandbox, memory bool) {
	sb.mu.Lock()
	pending := sb.memoryPending || sb.disksPending
	if memory {
		sb.memoryPending = false
	} else {
		sb.disksPending = false
	}
	loaded := pending && !sb.memoryPending && !sb.disksPending
	id := sb.meta.ID
	sb.mu.Unlock()
	if loaded {
		m.events(protocol.Event{Type: protocol.FrameEvent, Event: protocol.EventMemoryLoaded, SandboxID: id})
	}
}

// memoryFailed kills a VM whose memory can no longer be served: its vCPUs
// would wait on the missing pages forever.
func (m *Manager) memoryFailed(sb *Sandbox, inst vm.Instance, err error) {
	sb.mu.Lock()
	current := sb.inst == inst
	sb.mu.Unlock()
	if !current {
		return
	}
	sb.detach()
	killCtx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	_ = inst.Kill(killCtx)
	m.markDied(sb, err.Error(), "unusable")
}
