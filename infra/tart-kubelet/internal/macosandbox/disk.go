package macosandbox

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
)

// Disk admission reserves complete writable root disks (including APFS clone
// growth) and two memory images per VM, and what each disk snapshot holds.
// Half the filesystem stays outside the sandbox budget; the free-space check
// also protects current CI disk use. next is the ceiling of a VM or snapshot
// not yet cloned, so not in vms or snapshots.
func diskRoom(vms []tart.VM, snapshots, total, free uint64, nextMemoryMB int, next uint64) error {
	ceiling := next + snapshots
	for _, vm := range vms {
		if !isSandboxVM(vm.Name) {
			continue
		}
		if vm.Disk <= 0 || vm.Memory <= 0 || vm.Disk > 10000 || vm.Memory > 24576 {
			return errors.New("unknown sandbox disk ceiling")
		}
		// Tart JSON reports decimal GB; round the parsed whole GB upward.
		ceiling += sandboxCeiling((uint64(vm.Disk)+1)*1_000_000_000, vm.Memory)
	}
	const reserve = 20 * 1024 * 1024 * 1024
	if ceiling > total/2 || free < uint64(nextMemoryMB)*2*1024*1024+reserve {
		return fmt.Errorf("%w: sandbox disk reserve", ErrCapacity)
	}
	return nil
}

// sandboxCeiling is what diskRoom reserves for one sandbox VM: its writable
// root disk and two memory images.
func sandboxCeiling(rootDisk uint64, memoryMB int) uint64 {
	return rootDisk + uint64(memoryMB)*2*1024*1024 + 128*1024*1024
}

// diskReport gives the server what diskRoom decides with, so placement
// skips a host whose disk cannot take another sandbox instead of sending
// it a create the host refuses: half the filesystem as the budget, and
// the free space.
func diskReport(home string) protocol.DiskReport {
	var fs syscall.Statfs_t
	if syscall.Statfs(home, &fs) != nil {
		return protocol.DiskReport{}
	}
	total := uint64(fs.Blocks) * uint64(fs.Bsize)
	return protocol.DiskReport{TotalBytes: total, AvailableBytes: uint64(fs.Bavail) * uint64(fs.Bsize), BudgetBytes: total / 2}
}

// logStoredBytes logs what a saved sandbox VM's files hold on the host's
// disk, to size an archive of it. A clone of a stacked image gets an empty
// `overlay.asif` and reads everything else from the content store, so its
// allocated bytes are the session's own writes; the checkpoint is beside it.
func logStoredBytes(dir, id string) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	fields := []any{"sandbox_id", id}
	var total int64
	for _, entry := range entries {
		info, err := entry.Info()
		if err != nil || !info.Mode().IsRegular() {
			continue
		}
		stat, ok := info.Sys().(*syscall.Stat_t)
		if !ok {
			continue
		}
		allocated := int64(stat.Blocks) * 512
		total += allocated
		if allocated >= 1<<20 {
			fields = append(fields, entry.Name(), allocated)
		}
		if entry.Name() == "overlay.asif" {
			fields = append(fields, "overlay_size", info.Size())
		}
	}
	slog.Info("macOS sandbox saved disk usage", append(fields, "total_bytes", total)...)
}

// rootDisk is the root disk ceiling diskRoom reserves per sandbox, the
// largest of the sandbox VMs in vms, or 0 when none reports its disk. Every
// sandbox VM is a clone of the template image, whose own size Tart may not
// report (a stacked image's `Disk` can be null).
func rootDisk(vms []tart.VM) int64 {
	var largest int64
	for _, vm := range vms {
		if isSandboxVM(vm.Name) && vm.Disk > 0 {
			largest = max(largest, (int64(vm.Disk)+1)*1_000_000_000)
		}
	}
	return largest
}

// learnRootDisk records the root disk ceiling for the host's report: the
// largest cached template image's size when Tart reports it, otherwise that
// of a sandbox VM already on the host. Every template is a runner image of
// the same disk size, so one ceiling covers them all. checkDisk refreshes it on every create,
// resume and save.
func (t *TartRuntime) learnRootDisk(ctx context.Context) error {
	vms, err := t.Client.List(ctx)
	if err != nil {
		return err
	}
	images := map[string]bool{}
	for _, image := range t.Templates.Images() {
		images[image] = true
	}
	var largest int64
	for _, vm := range vms {
		if vm.Source == "OCI" && images[vm.Name] && vm.Disk > 0 {
			largest = max(largest, (int64(vm.Disk)+1)*1_000_000_000)
		}
	}
	if largest > 0 {
		t.rootfs.Store(largest)
		return nil
	}
	for _, vm := range vms {
		if !strings.HasPrefix(vm.Name, sandboxVMPrefix) {
			continue
		}
		detail, err := t.Client.Get(ctx, vm.Name)
		if err != nil {
			return err
		}
		if detail != nil {
			if size := rootDisk([]tart.VM{*detail}); size > 0 {
				t.rootfs.Store(size)
				return nil
			}
		}
	}
	return nil
}
func isSandboxVM(name string) bool {
	return strings.HasPrefix(name, sandboxVMPrefix) || strings.HasPrefix(name, warmVMPrefix)
}

func (t *TartRuntime) checkDisk(ctx context.Context, r *Record) error {
	return t.admitDisk(ctx, t.client(r), r.MemoryMB, 0)
}

// roomForClone checks the disk for a VM not cloned yet, counting it at the
// template's root disk once known. Warm checks it before cloning, and the
// warm-host label follows it, so a host without room is neither offered warm
// Pods nor clones and deletes a VM for each one it refuses.
func (t *TartRuntime) roomForClone(ctx context.Context, c *tart.Client, memoryMB int) error {
	return t.admitDisk(ctx, c, memoryMB, sandboxCeiling(uint64(max(t.rootfs.Load(), 0)), memoryMB))
}

// filesystemSize answers the size and free space of the filesystem at path.
// A variable so tests can stand in a host-sized disk.
var filesystemSize = func(path string) (total, free uint64, err error) {
	var fs syscall.Statfs_t
	if err = syscall.Statfs(path, &fs); err != nil {
		return 0, 0, err
	}
	return uint64(fs.Blocks) * uint64(fs.Bsize), uint64(fs.Bavail) * uint64(fs.Bsize), nil
}

func (t *TartRuntime) admitDisk(ctx context.Context, c *tart.Client, memoryMB int, next uint64) error {
	total, free, err := filesystemSize(t.Client.HomeDir)
	if err != nil {
		return err
	}
	vms, err := c.ListLocal(ctx)
	if err != nil {
		return err
	}
	// list omits CPU/RAM; get supplies the configured memory ceiling.
	for i, vm := range vms {
		if !isSandboxVM(vm.Name) {
			continue
		}
		detail, err := c.Get(ctx, vm.Name)
		if err != nil {
			return err
		}
		if detail == nil {
			return errors.New("sandbox disappeared during disk admission")
		}
		vms[i] = *detail
	}
	if size := rootDisk(vms); size > 0 {
		t.rootfs.Store(size)
	}
	snapshots, err := t.DiskSnapshots()
	if err != nil {
		return err
	}
	return diskRoom(vms, snapshotBytes(snapshots), total, free, memoryMB, next)
}

func snapshotBytes(snapshots []protocol.DiskSnapshotInfo) uint64 {
	var total uint64
	for _, s := range snapshots {
		total += uint64(max(s.Bytes, 0))
	}
	return total
}

// hasImage reports whether the store has cached image. `tart get` opens only
// local VMs, so it is read from `tart list`, which names a cached image by the
// reference it was pulled as.
func hasImage(ctx context.Context, c *tart.Client, image string) (bool, error) {
	vms, err := c.List(ctx)
	if err != nil {
		return false, err
	}
	for _, vm := range vms {
		if vm.Source == "OCI" && vm.Name == image {
			return true, nil
		}
	}
	return false, nil
}

// Preparation is background work, but a cold image must still leave the CI
// disk floor intact. An already-cached immutable image needs no registry pull,
// and one the CI store at ciStore holds is cloned from it (seedImage).
//
// sibling is another release of image's template the caller knows, such as
// the template's current image for a restore of an earlier one, or "". When
// the store holds it stacked, image very likely shares its base, so the pull
// writes only an overlay (about 7 GB) and the floor is pullFloor's overlay
// one.
func ensureImage(ctx context.Context, c *tart.Client, ciStore string, mirrors ImageMirrors, image, sibling string) error {
	cached, overlay, err := stageImage(ctx, c, ciStore, mirrors, image, sibling)
	if err != nil || cached {
		return err
	}
	return pullImage(ctx, c, mirrors, image, overlay)
}

// stageImage is ensureImage up to the pull, which is quick: whether image is
// cached (already, or cloned from the CI store), and otherwise whether the
// pull writes only an overlay. ErrCapacity when a pull would breach the floor.
func stageImage(ctx context.Context, c *tart.Client, ciStore string, mirrors ImageMirrors, image, sibling string) (cached, overlay bool, err error) {
	// A background pull through a mirror (PrepareRestore) left its record
	// under the mirror's name.
	if _, err = mirrors.adoptMirrorPull(c.HomeDir, image); err != nil {
		return false, false, err
	}
	if cached, err = hasImage(ctx, c, image); err != nil || cached {
		return cached, false, err
	}
	if err = seedImage(ctx, ciStore, c.HomeDir, image); err != nil {
		if ctx.Err() != nil {
			return false, false, ctx.Err()
		}
		slog.Info("macOS sandbox template not cloned from the CI store", "image", image, "reason", err)
	} else if cached, err = hasImage(ctx, c, image); err != nil {
		return false, false, err
	} else if cached {
		slog.Info("cloned macOS sandbox template from the CI store", "image", image)
		return true, false, nil
	}
	total, free, err := filesystemSize(c.HomeDir)
	if err != nil {
		return false, false, err
	}
	overlay = sibling != "" && sibling != image && holdsStacked(c.HomeDir, sibling)
	if free < pullFloor(total, overlay) {
		return false, false, fmt.Errorf("%w: template disk floor", ErrCapacity)
	}
	return false, overlay, nil
}

func pullImage(ctx context.Context, c *tart.Client, mirrors ImageMirrors, image string, overlay bool) error {
	// A cold Xcode image at background QoS can exceed the CI client's normal
	// twenty-minute deadline. The store is isolated and eviction runs separately.
	// A caller that allows longer sets c.PullTimeout (an archived image's
	// background pull, archivePullTimeout).
	copy := *c
	copy.PullTimeout = max(copy.PullTimeout, templatePreparationTimeout)
	started := time.Now()
	slog.Info("preparing macOS sandbox template", "image", image)
	err := mirrors.pull(tart.InBackground(ctx), &copy, image)
	if err == nil {
		slog.Info("prepared macOS sandbox template", "image", image, "overlay_only", overlay, "duration", time.Since(started))
	}
	return err
}

// imageCollectInterval spaces collectImages' passes. Runner images are
// released several times a day; each release leaves one image behind.
var imageCollectInterval = 30 * time.Minute

// collectImages removes, every imageCollectInterval while the control Pod
// that configured them stays current, the cached images nothing on the host
// clones any more. Until 2026-11-30 nothing did: rack hosts held 80 images in
// this store, every template image seeded since 2026-11-06, and about 590 GB
// of their disk files no longer shared blocks with the CI store, which had
// collected its copies. That kept rack hosts at the 15% free floor below which
// background cache prefetch stops.
func (m *Manager) collectImages(ctx context.Context, t *TartRuntime, configured []string) {
	for {
		if keep, err := m.usedImages(t.Client.HomeDir, configured); err != nil {
			slog.Warn("macOS sandbox images not collected", "error", err)
		} else {
			for _, image := range t.heldArchiveImages() {
				keep[image] = true
			}
			if err := t.collectImages(ctx, keep); err != nil && ctx.Err() == nil {
				slog.Warn("macOS sandbox images not collected", "error", err)
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(imageCollectInterval):
		}
	}
}

// archiveImagesFile, under the service root, holds the images the server
// last named with KeepImages, one per line.
const archiveImagesFile = "archive-images"

// KeepImages replaces the images the server's archives were made on, which
// the collector keeps (usedImages) so a restore finds its image cached.
// Until 2026-11-30 nothing was collected; from then until this list existed,
// a restore of an archive made on an earlier release pulled that image again,
// 3 to 7.5 minutes of the slowest restores of the week to 2026-12-06. Only
// digest-pinned references are kept: a tag could name other content later.
func (m *Manager) KeepImages(images []string) error {
	kept := make([]string, 0, len(images))
	for _, image := range images {
		repo, digest, pinned := strings.Cut(image, "@")
		if pinned && repo != "" && strings.HasPrefix(digest, "sha256:") && len(digest) == len("sha256:")+64 && !strings.ContainsAny(image, "\n\r") {
			kept = append(kept, image)
		}
	}
	m.Gate.Lock()
	defer m.Gate.Unlock()
	if m.ArchiveImagesFile != "" {
		if err := atomicFile(m.ArchiveImagesFile, []byte(strings.Join(kept, "\n"))); err != nil {
			return err
		}
	}
	m.archiveImages, m.archiveImagesRead = kept, true
	return nil
}

// archivedImagesLocked is the last KeepImages list, read from its file after
// a restart until the server sends the next one. Gate must be held.
func (m *Manager) archivedImagesLocked() []string {
	if !m.archiveImagesRead && m.ArchiveImagesFile != "" {
		if data, err := os.ReadFile(m.ArchiveImagesFile); err == nil {
			m.archiveImages = strings.Fields(string(data))
		}
		m.archiveImagesRead = true
	}
	return m.archiveImages
}

// usedImages are the images the host may still clone: the configured
// templates' (prepared or not yet), the prepared ones' (the previous default
// while a new one is prepared), the image of every sandbox, warm VM and disk
// snapshot on the host, and those images the server's archives were made on
// (KeepImages) whose base the store holds for one of the others
// (sharesHeldBase). A restore of anything else first prepares its image again
// (cloneArchived).
func (m *Manager) usedImages(store string, configured []string) (map[string]bool, error) {
	keep := map[string]bool{}
	add := func(image string) {
		if image != "" {
			keep[image] = true
		}
	}
	for _, image := range configured {
		add(image)
	}
	for _, image := range m.Templates.Images() {
		add(image)
	}
	m.Gate.Lock()
	archived := m.archivedImagesLocked()
	for _, r := range m.records {
		add(r.TemplateTag)
	}
	for _, w := range m.warm {
		if w.rec != nil {
			add(w.rec.TemplateTag)
		}
	}
	m.Gate.Unlock()
	snapshots, err := m.Runtime.DiskSnapshots()
	if err != nil {
		return nil, err
	}
	for _, s := range snapshots {
		add(s.TemplateTag)
	}
	held := map[string]bool{}
	for image := range keep {
		if record, ok := cachedRecord(store, image); ok {
			contents, _ := recordContents(record)
			for _, hex := range contents {
				held[hex] = true
			}
		}
	}
	for _, image := range archived {
		if sharesHeldBase(store, image, held) {
			add(image)
		}
	}
	return keep, nil
}

// sharesHeldBase reports whether image is cached and its base, its largest
// disk file, is one held names, so keeping it costs only its overlay. An
// archive's image on an earlier base would keep that whole base: on
// 2026-12-07 the images of the week's archives held about 453 GB per host
// beyond the current ones, all but 19 GB of it on bases no current image used.
func sharesHeldBase(store, image string, held map[string]bool) bool {
	record, ok := cachedRecord(store, image)
	if !ok {
		return false
	}
	contents, err := recordContents(record)
	if err != nil {
		return false
	}
	base, largest := "", int64(-1)
	for _, hex := range contents {
		info, err := os.Stat(filepath.Join(store, "cache", "content", "sha256", hex))
		if err != nil {
			return false
		}
		if info.Size() > largest {
			base, largest = hex, info.Size()
		}
	}
	return held[base]
}

// collectImages deletes the store's cached images keep does not name. Local
// VMs are never touched. `tart delete` of a cached image runs Tart's
// collection (`prune --gc`): it removes the content-store files that no local
// VM's or cached image's manifest names, so a sandbox or snapshot keeps its
// base, and every digest record without Tart's `.explicitly-pulled` mark that
// no tag links to. A digest pull marks its record and seedImage clones the
// mark with CI's, but nothing ever collected this store before, so the marks
// of the images kept are made sure of first. A clone that has chosen its
// image holds images, and the pass waits for the next one rather than for it.
func (t *TartRuntime) collectImages(ctx context.Context, keep map[string]bool) error {
	if len(keep) == 0 {
		return errors.New("no image to keep")
	}
	if !t.images.TryLock() {
		return nil
	}
	defer t.images.Unlock()
	if t.archivePullRunning() {
		return nil
	}
	vms, err := t.Client.List(ctx)
	if err != nil {
		return err
	}
	for _, vm := range vms {
		if vm.Source != "OCI" || !keep[vm.Name] {
			continue
		}
		// A record elsewhere, such as one Tart keeps by tag, has no mark to
		// make sure of here.
		if record, ok := cachedRecord(t.Client.HomeDir, vm.Name); ok && isDir(record) {
			mark := filepath.Join(record, ".explicitly-pulled")
			if _, err := os.Lstat(mark); os.IsNotExist(err) {
				if err := os.WriteFile(mark, nil, 0600); err != nil {
					return err
				}
			} else if err != nil {
				return err
			}
		}
	}
	_, before, _ := filesystemSize(t.Client.HomeDir)
	var removed []string
	for _, vm := range vms {
		if vm.Source != "OCI" || keep[vm.Name] {
			continue
		}
		if err := t.Client.Delete(ctx, vm.Name); err != nil {
			slog.Warn("could not remove an unused macOS sandbox image", "image", vm.Name, "error", err)
			continue
		}
		removed = append(removed, vm.Name)
	}
	if len(removed) > 0 {
		_, after, _ := filesystemSize(t.Client.HomeDir)
		slog.Info("removed unused macOS sandbox images", "removed", len(removed), "images", removed, "freed_bytes", int64(after)-int64(before))
	}
	return nil
}

// pullFloor is the free space a template pull needs before it starts. A cold
// runner image is roughly 60 GiB, so it reserves 100 GiB beyond the 30% free
// floor of CI image preparation. An overlay over a base the store holds keeps
// the 15% floor CI staging keeps for one (podagent roomToPull) plus 8 GiB;
// should the release have rebuilt its base, the whole image still leaves a
// rack host near 11% free, above DiskPressure's 10%. On 2026-11-30 rack hosts
// had 15 to 23% free, so without it no restore of an earlier release could
// pull, and 4 of the 12 archive restores of the 48 hours before needed one.
func pullFloor(total uint64, overlay bool) uint64 {
	const gib = 1024 * 1024 * 1024
	if overlay {
		return total*15/100 + 8*gib
	}
	return total*3/10 + 100*gib
}

// holdsStacked reports whether the store caches image as a stacked image with
// every disk file its manifest names, so a release sharing its base pulls
// only an overlay.
func holdsStacked(store, image string) bool {
	record, ok := cachedRecord(store, image)
	if !ok {
		return false
	}
	contents, err := recordContents(record)
	if err != nil || len(contents) == 0 {
		return false
	}
	for _, hex := range contents {
		if _, err := os.Stat(filepath.Join(store, "cache", "content", "sha256", hex)); err != nil {
			return false
		}
	}
	return true
}

func isDir(path string) bool {
	info, err := os.Stat(path)
	return err == nil && info.IsDir()
}

// cachedRecord is where the store keeps the digest-pinned image's cached OCI
// record, `cache/OCIs/<host>/<repository>/sha256:<hex>`.
func cachedRecord(store, image string) (string, bool) {
	host, reference, ok := strings.Cut(image, "/")
	if !ok {
		return "", false
	}
	repository, digest, ok := strings.Cut(reference, "@")
	if !ok || !strings.HasPrefix(digest, "sha256:") {
		return "", false
	}
	return filepath.Join(store, "cache", "OCIs", tartHost(host), repository, digest), true
}
