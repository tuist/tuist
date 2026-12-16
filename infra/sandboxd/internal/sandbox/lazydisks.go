package sandbox

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/pkg/archive"
	"github.com/tuist/tuist/infra/sandboxd/internal/firecracker"
	"github.com/tuist/tuist/infra/sandboxd/internal/lazydisk"
	"github.com/tuist/tuist/infra/sandboxd/internal/vm"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

// An archive written with lazy disks (protocol.ArchiveArgs.LazyDisks)
// holds the rootfs and the workspace as chunks, like the memory image, and
// its disk stream only their indexes. A warm restore serves each disk to
// Firecracker through a FUSE mount over the disk's path in the jail
// (package lazydisk): a chunk the guest reads or writes first is fetched
// then, and a fill fetches the rest into a local file beside it,
// <disk>.fill. Once both are complete the files replace the mounts and
// Firecracker reopens its drives on them, so the sandbox depends on the
// archive and on FUSE only while the fill runs. Without FUSE, or after a
// restore through the mounts failed on this node, the restore fills the
// disks before it starts the VM, which is the old wait for the whole tail.
const (
	lazyDiskSuffix = ".fill"
	// Per disk. Eight streams on each disk of two restores on one node
	// OOM-killed the daemon in production (2026-11-18) while their fills
	// still went through the page cache.
	lazyDiskFillWorkers = 4
	// lazyDiskPauseWait bounds how long a pause waits, with the guest still
	// running, for the disks of a restore still filling, which it must hold
	// whole before it can save the sandbox. With the guest sync (up to 60 s)
	// and the snapshot it stays inside the server's 120 s pause call.
	lazyDiskPauseWait = 30 * time.Second
)

// ErrDisksLoading refuses a pause while a restore's disks still arrive from
// its archive; the guest keeps running and a later pause succeeds.
var ErrDisksLoading = errors.New("sandbox disks are still loading from its archive")

var lazyDiskNames = []string{firecracker.RootfsPath, firecracker.WorkspacePath}

// lazyDisks are a restored sandbox's disks while they still arrive.
type lazyDisks struct {
	disks []*lazyDisk
	// The fill waits for startFill, so a warm restore fetches its memory,
	// which every vCPU waits on, before the disks, which the guest reads
	// little of while it boots. The guest's own reads fetch their chunks
	// meanwhile.
	start     chan struct{}
	startOnce sync.Once
	// loaded is closed once both disks are complete, filled once the fill
	// ended, after which err holds why it failed, if it did.
	loaded, filled chan struct{}
	err            error
	// rootfsListed is the rootfs working set the archive named.
	rootfsListed []int
}

type lazyDisk struct {
	name   string
	file   *os.File
	remote *archive.RemoteMemory
	image  *lazydisk.Image
	mount  *lazydisk.Mount
}

// openLazyDisks prepares the disks of a restore from their indexes in root,
// a jail's or a disk snapshot copy's, each mounted over its path when mount
// is set. Their fill starts with startFill.
func (m *Manager) openLazyDisks(root string, src *protocol.ArchiveSource, workspaceGB, uid int, mount bool) (ld *lazyDisks, err error) {
	ld = &lazyDisks{start: make(chan struct{}), loaded: make(chan struct{}), filled: make(chan struct{})}
	defer func() {
		if err != nil {
			ld.close()
		}
	}()
	seal, err := archiveSeal(src.Seal)
	if err != nil {
		return nil, err
	}
	for _, name := range lazyDiskNames {
		indexPath := filepath.Join(root, archive.DiskIndexName(name))
		data, err := os.ReadFile(indexPath)
		if err != nil {
			return nil, err
		}
		index, err := archive.ParseMemoryIndex(data, src.TailOffset)
		if err != nil {
			return nil, err
		}
		if name == firecracker.WorkspacePath && index.Size != int64(workspaceGB)<<30 {
			return nil, fmt.Errorf("%w: workspace image is %d bytes", ErrArchiveMismatch, index.Size)
		}
		if name == firecracker.RootfsPath && index.Size > maxRootfsBytes {
			return nil, fmt.Errorf("%w: rootfs image is %d bytes", archive.ErrInvalid, index.Size)
		}
		remote, err := archive.NewRemoteMemorySealed(m.http, src.URL, index, seal)
		if err != nil {
			return nil, err
		}
		disk := &lazyDisk{name: name, remote: remote}
		ld.disks = append(ld.disks, disk)
		path := filepath.Join(root, name)
		if disk.file, err = os.OpenFile(path+lazyDiskSuffix, os.O_CREATE|os.O_EXCL|os.O_RDWR|syscall.O_NOFOLLOW, 0o600); err != nil {
			return nil, err
		}
		if err := vm.Chown(path+lazyDiskSuffix, uid, uid); err != nil {
			return nil, err
		}
		if disk.image, err = lazydisk.New(disk.file, remote); err != nil {
			return nil, err
		}
		_ = os.Remove(indexPath)
		if !mount {
			continue
		}
		// The mount covers a placeholder at the disk's path, which the
		// filled file replaces.
		placeholder, err := os.OpenFile(path, os.O_CREATE|os.O_TRUNC|os.O_WRONLY|syscall.O_NOFOLLOW, 0o600)
		if err != nil {
			return nil, err
		}
		placeholder.Close()
		if err := vm.Chown(path, uid, uid); err != nil {
			return nil, err
		}
		if disk.mount, err = lazydisk.MountImage(path, disk.image, uint32(uid), uint32(uid)); err != nil { //nolint:gosec // Slot uids are small and positive.
			return nil, fmt.Errorf("mounting %s: %w", name, err)
		}
	}
	go ld.fill()
	return ld, nil
}

// startFill lets the fill begin; later calls do nothing.
func (ld *lazyDisks) startFill() { ld.startOnce.Do(func() { close(ld.start) }) }

func (ld *lazyDisks) fill() {
	defer close(ld.filled)
	<-ld.start
	errs := make(chan error, len(ld.disks))
	for _, disk := range ld.disks {
		go func() { errs <- disk.image.Fill(lazyDiskFillWorkers) }()
	}
	var err error
	for range ld.disks {
		err = errors.Join(err, <-errs)
	}
	if err != nil {
		ld.err = err
		return
	}
	close(ld.loaded)
}

// wait waits until both disks are complete, the fill failed, or ctx ends.
func (ld *lazyDisks) wait(ctx context.Context) error {
	select {
	case <-ld.filled:
		return ld.err
	case <-ctx.Done():
		return ctx.Err()
	}
}

// install moves the complete disks to their paths, under any mount, which
// it detaches: a Firecracker that has a disk open keeps using it through
// the mount until it reopens the drive.
func (ld *lazyDisks) install(root string) error {
	for _, disk := range ld.disks {
		if disk.mount != nil {
			if err := disk.mount.Detach(); err != nil {
				return fmt.Errorf("unmounting %s: %w", disk.name, err)
			}
		}
		if err := disk.image.Sync(); err != nil {
			return err
		}
		path := filepath.Join(root, disk.name)
		if err := os.Rename(path+lazyDiskSuffix, path); err != nil {
			return err
		}
	}
	return nil
}

// release stops the images once the mounts' last users closed them: a
// Firecracker that still has a disk open through its mount keeps reading
// and writing the complete local file through it until it exits.
func (ld *lazyDisks) release() {
	for _, disk := range ld.disks {
		if disk.mount != nil {
			<-disk.mount.Done()
		}
	}
	ld.close()
}

// close detaches the mounts and stops fetching, without waiting for the
// mounts' users.
func (ld *lazyDisks) close() {
	// A fill that never started ends at once on the closed images.
	ld.startFill()
	for _, disk := range ld.disks {
		if disk.mount != nil {
			_ = disk.mount.Detach()
		}
		if disk.image != nil {
			disk.image.Close()
		}
		if disk.file != nil {
			disk.file.Close()
		}
		disk.remote.Close()
	}
}

// rootfsWorkingSetFile holds, in the jail, the rootfs chunks the guest
// faulted on while its last restore from an archive attached, in the
// format of workingSetFile, for the next archive to carry. Configure
// waited on rootfs chunks for 84% of its time at the median after such a
// restore (production, 2026-12-13): about 4 chunks, and up to 68 at p90.
const rootfsWorkingSetFile = "/rootfs.archive.ws"

// maxRootfsWorkingSet bounds that list: 256 MiB of 2 MiB chunks. The
// prefetch shares the archive store with a restore's memory faults, which
// every vCPU waits on, so it stays small and uses rootfsPrefetchWorkers.
const (
	maxRootfsWorkingSet   = 128
	rootfsPrefetchWorkers = 2
)

func (ld *lazyDisks) disk(name string) *lazyDisk {
	for _, disk := range ld.disks {
		if disk.name == name {
			return disk
		}
	}
	return nil
}

// prefetchRootfs fetches the rootfs chunks an archive named ahead of the
// fill, which waits for the memory.
func (ld *lazyDisks) prefetchRootfs(chunks []int) {
	chunks = chunks[:min(len(chunks), maxRootfsWorkingSet)]
	ld.rootfsListed = chunks
	if disk := ld.disk(firecracker.RootfsPath); disk != nil && len(chunks) > 0 {
		go disk.image.Prefetch(chunks, rootfsPrefetchWorkers)
	}
}

// rootfsWorkingSet is what this restore leaves for the next archive: the
// rootfs chunks the guest faulted on, in order, then the listed ones the
// prefetch fetched first, so each archive's list keeps what the previous
// one named.
func (ld *lazyDisks) rootfsWorkingSet() []int {
	disk := ld.disk(firecracker.RootfsPath)
	if disk == nil {
		return nil
	}
	set := disk.image.Faults()
	seen := make(map[int]bool, len(set))
	for _, i := range set {
		seen[i] = true
	}
	for _, i := range ld.rootfsListed {
		if !seen[i] {
			seen[i] = true
			set = append(set, i)
		}
	}
	return set[:min(len(set), maxRootfsWorkingSet)]
}

// faults counts, per disk, the chunks fetched for the guest's reads and
// writes and how long those waited.
func (ld *lazyDisks) faults() []diskFaults {
	var out []diskFaults
	for _, disk := range ld.disks {
		_, faulted, _ := disk.image.Stats()
		out = append(out, diskFaults{disk.name, faulted, disk.image.FaultWait()})
	}
	return out
}

type diskFaults struct {
	name   string
	chunks int64
	waited time.Duration
}

// faultsSince logs what the guest faulted on each disk since before, as
// <prefix>_<disk>_faults and <prefix>_<disk>_wait.
func (ld *lazyDisks) faultsSince(prefix string, before []diskFaults) []any {
	var out []any
	for i, now := range ld.faults() {
		key := prefix + "_" + strings.TrimSuffix(strings.TrimPrefix(now.name, "/"), ".ext4")
		out = append(out, key+"_faults", now.chunks-before[i].chunks, key+"_wait", now.waited-before[i].waited)
	}
	return out
}

func (ld *lazyDisks) rootfsPrefetched() int64 {
	if disk := ld.disk(firecracker.RootfsPath); disk != nil {
		return disk.image.Prefetched()
	}
	return 0
}

func (ld *lazyDisks) stats() []any {
	var out []any
	for _, disk := range ld.disks {
		chunks, faulted, filled := disk.image.Stats()
		out = append(out, disk.name, fmt.Sprintf("%d chunks, %d faulted, %d filled", chunks, faulted, filled))
	}
	return out
}

// fillDisks fills the disks of a restore before its VM starts, for a node
// that cannot or should not mount them, or of a disk snapshot copy in root.
func (m *Manager) fillDisks(ctx context.Context, root string, src *protocol.ArchiveSource, workspaceGB, uid int, log *slog.Logger) error {
	start := time.Now()
	ld, err := m.openLazyDisks(root, src, workspaceGB, uid, false)
	if err != nil {
		return err
	}
	defer ld.close()
	ld.startFill()
	if err := ld.wait(ctx); err != nil {
		return fmt.Errorf("restoring the disks from the archive: %w", err)
	}
	if err := ld.install(root); err != nil {
		return err
	}
	log.Info("archived disks downloaded", "download", time.Since(start))
	return nil
}

// serveLazyDisks follows a warm restore's mounted disks: once both are
// complete it installs them and has Firecracker reopen its drives on them;
// a disk that cannot be fetched kills the VM, as missing memory does.
func (m *Manager) serveLazyDisks(sb *Sandbox, ld *lazyDisks, inst vm.Instance, log *slog.Logger) {
	start := time.Now()
	select {
	case <-ld.filled:
	case <-inst.Done():
		return
	}
	sb.opMu.Lock()
	defer sb.opMu.Unlock()
	sb.mu.Lock()
	current := sb.lazy == ld && sb.inst == inst
	sb.mu.Unlock()
	if !current {
		// A pause or delete settled them.
		return
	}
	if ld.err != nil {
		m.memoryFailed(sb, inst, ld.err)
		m.dropLazyDisks(sb)
		return
	}
	if err := ld.install(sb.root); err != nil {
		m.memoryFailed(sb, inst, err)
		m.dropLazyDisks(sb)
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	var patchErr error
	for _, drive := range []firecracker.DrivePatch{
		{DriveID: firecracker.RootDriveID, PathOnHost: inst.GuestPath(firecracker.RootfsPath)},
		{DriveID: firecracker.WorkspaceDriveID, PathOnHost: inst.GuestPath(firecracker.WorkspacePath)},
	} {
		if patchErr = inst.API().PatchDrive(ctx, drive); patchErr != nil {
			break
		}
	}
	sb.mu.Lock()
	sb.lazy = nil
	sb.mu.Unlock()
	log.Info("sandbox disks loaded from its archive", append([]any{"elapsed", time.Since(start), "reopened", patchErr == nil}, ld.stats()...)...)
	if patchErr != nil {
		// The drives stay on the mounts, which serve the installed files,
		// until this Firecracker exits.
		log.Warn("firecracker did not reopen the restored disks; serving them through FUSE until it exits", "error", patchErr)
	}
	go ld.release()
	m.restorePartLoaded(sb, false)
}

// awaitLazyDisks waits, for a pause, until a restore's disks are complete,
// up to lazyDiskPauseWait. It runs before the pause stops the guest and
// outside opMu, so a fill that takes longer refuses the pause and leaves the
// guest running rather than stopping it on disks it may never get whole, and
// a delete meanwhile is not held up.
func (m *Manager) awaitLazyDisks(ctx context.Context, id string, sb *Sandbox) error {
	sb.mu.Lock()
	ld := sb.lazy
	sb.mu.Unlock()
	if ld == nil {
		return nil
	}
	// The pause needs the disks whole now, and its snapshot reads the
	// memory still missing anyway.
	ld.startFill()
	ctx, cancel := context.WithTimeout(ctx, lazyDiskPauseWait)
	defer cancel()
	select {
	case <-ld.filled:
		// A failed fill stops the VM through serveLazyDisks.
		return ld.err
	case <-ctx.Done():
		return fmt.Errorf("%w: %s", ErrDisksLoading, id)
	}
}

// settleLazyDisks installs the disks of a restore, which awaitLazyDisks saw
// complete, once its VM is gone, for a pause, which must save them whole.
func (m *Manager) settleLazyDisks(ctx context.Context, sb *Sandbox) error {
	sb.mu.Lock()
	ld := sb.lazy
	sb.mu.Unlock()
	if ld == nil {
		return nil
	}
	err := ld.wait(ctx)
	if err == nil {
		err = ld.install(sb.root)
	}
	go ld.release()
	sb.mu.Lock()
	sb.lazy = nil
	sb.mu.Unlock()
	return err
}

// dropLazyDisks stops the disks of a restore still filling, for a delete
// or a VM that died.
func (m *Manager) dropLazyDisks(sb *Sandbox) {
	sb.mu.Lock()
	ld := sb.lazy
	sb.lazy = nil
	sb.mu.Unlock()
	if ld != nil {
		ld.close()
	}
}
