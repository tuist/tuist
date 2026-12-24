package cachevolumes

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

var ErrConflict = errors.New("cache generation advanced")
var ErrPoisoned = errors.New("cache image failed write-back verification")

// ErrReleasePending reports a volume this host unmounted whose loop device
// another mount still holds: kubelet removes a pod's subPath mounts only on a
// retry after that unmount. The branch is intact; a later pass finishes it.
var ErrReleasePending = errors.New("loop device still has live references after detach")

// ErrWithheld discards a finished branch that must not replace the saved version.
var ErrWithheld = errors.New("cache branch withheld from publication")

// ErrUnchanged and ErrFull withhold a branch the job left as it found it, or
// one that ran out of space and may hold partial writes.
var ErrUnchanged = fmt.Errorf("%w: unchanged", ErrWithheld)
var ErrFull = fmt.Errorf("%w: out of space", ErrWithheld)

// ErrIdentical withholds a branch whose image is byte-identical to the master it
// was cloned from although the job reported changes: its writes never reached
// the host, and publishing it would only advance the generation.
var ErrIdentical = fmt.Errorf("%w: identical to its base", ErrWithheld)

// ImageTransfer is the same upload-before-fast-forward protocol used by macOS.
// URLs and infrastructure credentials never enter the workflow filesystem.
type ImageTransfer interface {
	Download(context.Context, Slot, string) error
	Publish(Slot, string, string, string) (int64, error)
}

// HeadReader reports the HEAD a local master's lineage has reached, or
// ErrConflict once that lineage was cleared or expired.
type HeadReader interface {
	Head(Slot) (Identity, error)
}

// LocalImages keeps immutable masters and reflinked private ext4 images on a
// dedicated host filesystem. A clone must fail rather than fall back to copying.
type LocalImages struct {
	Root         string
	SizeGB       int
	MinFreeBytes uint64
	// MaxVolumeBytes bounds guest usage reports; zero is DefaultMaxVolumeBytes.
	MaxVolumeBytes int64
	Transfer       ImageTransfer
	Clone          func(context.Context, string, string) error
	Observe        Observer
	Log            *slog.Logger // eviction lines; nil is slog.Default
	Run            func(context.Context, string, ...string) ([]byte, error)
	Mount          func(string, string) error
	Unmount        func(string, string) error
	Check          func(string, string) error
	// Trim returns the free blocks of a mounted branch to the host filesystem
	// (TrimFS) before it is verified and published. Nil skips trimming.
	Trim             func(string) error
	MeasureFS        func(string) (int64, int64, error)
	FreeBytes        func(string) (uint64, error)
	FreeBytesContext func(context.Context, string) (uint64, error)
	// ReclaimWait bounds rechecks for deferred filesystem reclamation after a
	// pressure eviction, before removing another master. Zero disables the wait.
	ReclaimWait time.Duration
	// Reclaim makes room in another cache sharing this filesystem, after local
	// masters have been evicted. It must preserve all active reservations.
	Reclaim func(context.Context, uint64) error
	// RefreshWithin, when positive, refreshes a stale master last used (cloned,
	// restored or published) within it to the new HEAD in the background instead
	// of removing it right away. Refreshes take this type's filesystem admission,
	// not APFSImages' reservations.
	RefreshWithin time.Duration
	// Replace, when set, is asked to fetch the HEAD that superseded a master used
	// in the last day. The stale master stays while it reports the fetch queued, so
	// jobs can mount it until its successor is local. It replaces RefreshWithin.
	Replace func(Identity) bool
	// Seed clones the host-built master of a checkout slot to the given path.
	Seed func(context.Context, Slot, string) error
	// Displace, when set, cancels speculative work that holds space on this
	// filesystem, so admission takes that space before it evicts a master.
	// Reports whether it cancelled anything.
	Displace func(context.Context) bool
	// InUse reports whether a job holds, or is attaching, a branch of a lineage
	// (Store.InUse). Pressure eviction takes those lineages' masters last.
	InUse func(scope string) bool
	// Unlisted reports whether the server's latest listing for this host leaves
	// out a lineage: its other holders keep their copies, so pressure eviction
	// takes this host's before the masters it is meant to hold, and a spare
	// prefetch may evict it. False while no listing is known.
	Unlisted func(scope string) bool
	// UnlistedRetention, when positive, keeps an Unlisted lineage whose master a
	// job used within it out of that first tier: it is evicted least recently
	// used with the listed masters, and a spare prefetch leaves it. Jobs land on
	// hosts the listing leaves out, and the next job of the lineage may too.
	UnlistedRetention time.Duration
	refresh           refresher
	fetching          sync.Map
	locks             sync.Map
	admission         contextMutex
}

func (b *LocalImages) command(name string, args ...string) ([]byte, error) {
	return b.commandContext(context.Background(), name, args...)
}
func (b *LocalImages) commandContext(ctx context.Context, name string, args ...string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Minute)
	defer cancel()
	run := b.Run
	if run == nil {
		run = func(ctx context.Context, name string, args ...string) ([]byte, error) {
			return exec.CommandContext(ctx, name, args...).CombinedOutput()
		}
	}
	out, err := run(ctx, name, args...)
	if err != nil {
		return nil, fmt.Errorf("%s operation failed: %w", name, err)
	}
	return out, nil
}
func (b *LocalImages) lock(scope string) func() {
	unlock, _ := b.lockContext(context.Background(), scope)
	return unlock
}
func (b *LocalImages) lockContext(ctx context.Context, scope string) (func(), error) {
	v, _ := b.locks.LoadOrStore(scope, &contextMutex{})
	mu := v.(*contextMutex)
	if err := mu.LockContext(ctx); err != nil {
		return nil, err
	}
	return mu.Unlock, nil
}
func (b *LocalImages) operation(slot Slot, operation, source string, work func() error) error {
	done := b.Observe.For(slot).Start(operation, source)
	err := work()
	done(err)
	return err
}
func (b *LocalImages) image(slot Slot) string { return filepath.Join(b.Root, "images", slot.ID+".img") }

// volumeBytes is the size of the slot's image: its allocation, else the host default.
func (b *LocalImages) volumeBytes(slot Slot) int64 {
	return slot.VolumeSize(int64(b.SizeGB) * 1_000_000_000)
}

func (b *LocalImages) maxVolumeBytes() int64 {
	if b.MaxVolumeBytes > 0 {
		return b.MaxVolumeBytes
	}
	return DefaultMaxVolumeBytes
}

// expectedBytes is what admission reserves for a job's copy (Identity.ExpectedBytes).
func (b *LocalImages) expectedBytes(slot Slot) int64 {
	return slot.ExpectedBytes(int64(b.SizeGB) * 1_000_000_000)
}

// newBytes is what a job's copy is expected to allocate: its expected size,
// less the blocks it shares with the local master it clones (its base, else the
// newest older generation). A branch that starts empty shares nothing.
func (b *LocalImages) newBytes(slot Slot) int64 {
	expected := b.expectedBytes(slot)
	if slot.BaseGeneration <= 0 {
		return expected
	}
	master := b.master(slot)
	if _, err := os.Stat(master); err != nil {
		if master, _ = b.olderMaster(slot); master == "" {
			return expected
		}
	}
	return max(0, expected-allocatedBytes(master))
}

// attachBytes is the free space an attach needs: the host floor, raised by as
// much as the job is expected to allocate beyond the default size. With a 40 GB
// floor and 20 GB default that is the larger of 40 GB and the new bytes plus
// 20 GB.
func (b *LocalImages) attachBytes(slot Slot) uint64 {
	return b.MinFreeBytes + uint64(max(0, b.newBytes(slot)-int64(b.SizeGB)*1_000_000_000))
}

// growClone extends a private copy smaller than the slot's capacity before it
// is exposed; never shrinks. A copy that cannot grow keeps its size, and a
// server that sends no capacity never changes it.
func (b *LocalImages) growClone(slot Slot, path string) {
	info, err := os.Stat(path)
	if err != nil || slot.VolumeBytes <= 0 || info.Size() >= slot.VolumeBytes {
		return
	}
	_ = b.operation(slot, "grow", "image", func() error { return os.Truncate(path, slot.VolumeBytes) })
}

// filesystemSmaller reports whether the image's ext4 filesystem leaves more
// than the tail resize2fs may skip unused, so it must grow once mounted.
func filesystemSmaller(image string) bool {
	info, err := os.Stat(image)
	if err != nil {
		return false
	}
	size, err := ext4Bytes(image)
	return err == nil && size+64<<20 < info.Size()
}

// ext4Bytes reads the filesystem size from an ext4 superblock.
func ext4Bytes(image string) (int64, error) {
	f, err := os.Open(image)
	if err != nil {
		return 0, err
	}
	defer f.Close()
	var sb [1024]byte
	if _, err = f.ReadAt(sb[:], 1024); err != nil {
		return 0, err
	}
	if binary.LittleEndian.Uint16(sb[0x38:]) != 0xEF53 || binary.LittleEndian.Uint32(sb[0x18:]) > 6 {
		return 0, errors.New("not an ext4 filesystem")
	}
	blocks := uint64(binary.LittleEndian.Uint32(sb[0x04:]))
	if binary.LittleEndian.Uint32(sb[0x60:])&0x80 != 0 {
		blocks |= uint64(binary.LittleEndian.Uint32(sb[0x150:])) << 32
	}
	return int64(blocks << (10 + binary.LittleEndian.Uint32(sb[0x18:]))), nil
}
func (b *LocalImages) master(slot Slot) string {
	return filepath.Join(b.Root, "masters", slot.Scope, fmt.Sprintf("%020d-%s.img", slot.BaseGeneration, slot.ContentDigest))
}
func (b *LocalImages) clone(src, dst string) error {
	return b.cloneContext(context.Background(), src, dst)
}
func (b *LocalImages) cloneContext(ctx context.Context, src, dst string) error {
	if b.Clone != nil {
		return b.Clone(ctx, src, dst)
	}
	_, err := b.commandContext(ctx, "cp", "--reflink=always", "--", src, dst)
	return err
}
func syncFile(path string) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	return f.Sync()
}
func durableRename(src, dst string) error {
	if err := syncFile(src); err != nil {
		return err
	}
	if err := os.Rename(src, dst); err != nil {
		return err
	}
	return syncFile(filepath.Dir(dst))
}
func (b *LocalImages) Probe() error {
	marker := filepath.Join(b.Root, ".backend")
	if data, err := os.ReadFile(marker); err == nil {
		if string(data) != "local-image-v1" {
			return errors.New("unsupported cache backend")
		}
	} else if !os.IsNotExist(err) {
		return err
	} else {
		journals, err := filepath.Glob(filepath.Join(b.Root, "state", "*.json"))
		if err != nil {
			return err
		}
		if len(journals) > 0 {
			return errors.New("refusing legacy cache journals; use a new cache filesystem")
		}
		if err = os.WriteFile(marker, []byte("local-image-v1"), 0600); err != nil {
			return err
		}
		if err = syncFile(marker); err != nil {
			return err
		}
	}
	for _, dir := range []string{"images", "masters"} {
		if err := os.MkdirAll(filepath.Join(b.Root, dir), 0700); err != nil {
			return err
		}
	}
	// Test the actual cache mount, not an assumption about the host's root FS.
	f, err := os.CreateTemp(b.Root, ".reflink-probe-")
	if err != nil {
		return err
	}
	src := f.Name()
	defer os.Remove(src)
	defer os.Remove(src + ".clone")
	if _, err = f.WriteString("reflink"); err != nil {
		f.Close()
		return err
	}
	if err = f.Close(); err != nil {
		return err
	}
	return b.clone(src, src+".clone")
}

func (b *LocalImages) freeBytes(ctx context.Context) (uint64, error) {
	if b.FreeBytesContext != nil {
		return b.FreeBytesContext(ctx, b.Root)
	}
	return b.FreeBytes(b.Root)
}

// waitForReclaim gives deferred inode cleanup time to make deleted blocks
// available. Never count an unlinked file's bytes: live reflinks can retain them.
func (b *LocalImages) waitForReclaim(ctx context.Context, minimum uint64) error {
	if b.ReclaimWait <= 0 {
		return nil
	}
	deadline := time.NewTimer(b.ReclaimWait)
	defer deadline.Stop()
	tick := time.NewTicker(10 * time.Millisecond)
	defer tick.Stop()
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		free, err := b.freeBytes(ctx)
		if err != nil || free >= minimum {
			return err
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-deadline.C:
			return nil
		case <-tick.C:
		}
	}
}

// Reflinks share physical extents, so admission uses filesystem free space,
// exactly like the APFS manager, rather than summing logical image sizes.
func (b *LocalImages) reserve(ctx context.Context) error {
	return b.reserveBytes(ctx, b.MinFreeBytes)
}

// reserveSpare admits work into free space, evicting for it only masters of
// lineages the server no longer lists for this host (Unlisted) that no job holds
// or is attaching and no refresh is writing. It never cancels speculative work,
// reclaims a sharing cache or evicts a listed lineage, so a listed download
// cannot push out what this host is meant to hold.
func (b *LocalImages) reserveSpare(ctx context.Context, minimum uint64) error {
	if err := b.admission.LockContext(ctx); err != nil {
		return err
	}
	defer b.admission.Unlock()
	if b.FreeBytes == nil && b.FreeBytesContext == nil {
		return errors.New("missing filesystem admission")
	}
	free, err := b.freeBytes(ctx)
	if err != nil {
		return err
	}
	if free < minimum && b.Unlisted != nil {
		candidates, err := b.evictionOrder(true)
		if err != nil {
			return err
		}
		for _, candidate := range candidates {
			if free >= minimum {
				break
			}
			// An unlisted master ranked idle was used within UnlistedRetention.
			if candidate.reason == "in_use" || candidate.reason == EvictIdle || !b.Unlisted(filepath.Base(filepath.Dir(candidate.path))) || b.refreshing(candidate.path) {
				continue
			}
			if _, err := os.Stat(candidate.path); os.IsNotExist(err) {
				continue
			}
			if err = b.evictForRoom(ctx, candidate.path, candidate.reason, minimum, free); err != nil {
				return err
			}
			if free, err = b.freeBytes(ctx); err != nil {
				return err
			}
		}
	}
	if free < minimum {
		return fmt.Errorf("%w: needs %d bytes free, has %d", ErrCapacity, minimum, free)
	}
	return nil
}

func (b *LocalImages) reserveBytes(ctx context.Context, minimum uint64) error {
	return b.admit(ctx, minimum, false)
}

// admit makes minimum free, evicting masters least likely to be cloned soon. An
// optional admission (a checkout's room) evicts only masters no job holds or is
// attaching, and neither cancels speculative work nor reclaims checkouts: a job
// runs without a checkout, but not without the volume another job is using.
func (b *LocalImages) admit(ctx context.Context, minimum uint64, optional bool) error {
	if err := b.admission.LockContext(ctx); err != nil {
		return err
	}
	defer b.admission.Unlock()
	if b.FreeBytes == nil && b.FreeBytesContext == nil {
		return errors.New("missing filesystem admission")
	}
	free, err := b.freeBytes(ctx)
	if err != nil {
		return err
	}
	if free < minimum && !optional && b.Displace != nil && b.Displace(ctx) {
		if free, err = b.freeBytes(ctx); err != nil {
			return err
		}
	}
	candidates, err := b.evictionOrder(free < minimum)
	if err != nil {
		return err
	}
	for _, candidate := range candidates {
		path := candidate.path
		info, err := os.Stat(path)
		if os.IsNotExist(err) {
			continue
		}
		if err != nil {
			return err
		}
		reason := candidate.reason
		if optional && reason == "in_use" {
			continue
		}
		if free >= minimum {
			if time.Since(info.ModTime()) < 7*24*time.Hour {
				continue
			}
			reason = "expired"
		}
		if b.refreshing(path) {
			continue
		}
		if err = b.evictForRoom(ctx, path, reason, minimum, free); err != nil {
			return err
		}
		free, err = b.freeBytes(ctx)
		if err != nil {
			return err
		}
	}
	if free < minimum && !optional && b.Reclaim != nil {
		if err := b.Reclaim(ctx, minimum); err != nil {
			return err
		}
		free, err = b.freeBytes(ctx)
		if err != nil {
			return err
		}
	}
	if free < minimum {
		return ErrCapacity
	}
	return nil
}

// evictForRoom removes a master under its lineage lock to make room for minimum.
func (b *LocalImages) evictForRoom(ctx context.Context, path, reason string, minimum, free uint64) error {
	unlock, err := b.lockContext(ctx, filepath.Base(filepath.Dir(path)))
	if err != nil {
		return err
	}
	defer unlock()
	done := b.Observe.With(masterSubject(path)).Start("evict", reason)
	err = b.evictMaster(path, reason, append([]any{"needed_bytes", minimum, "free_bytes", free}, SubjectFrom(ctx).ForFields()...)...)
	done(err)
	if err == nil && free < minimum {
		err = b.waitForReclaim(ctx, minimum)
	}
	return err
}

// Relieve evicts masters in eviction order while free space is below minimum,
// which happens once running jobs wrote more than admission reserved for them.
// Unlike admission it never takes a lineage a job holds or is attaching (InUse),
// a refresh in flight, or another cache's space. Reports how many it evicted.
func (b *LocalImages) Relieve(ctx context.Context, minimum uint64) (int, error) {
	if err := b.admission.LockContext(ctx); err != nil {
		return 0, err
	}
	defer b.admission.Unlock()
	free, err := b.freeBytes(ctx)
	if err != nil || free >= minimum {
		return 0, err
	}
	candidates, err := b.evictionOrder(true)
	if err != nil {
		return 0, err
	}
	evicted := 0
	for _, candidate := range candidates {
		if free >= minimum {
			break
		}
		if candidate.reason == "in_use" || b.refreshing(candidate.path) {
			continue
		}
		if _, err := os.Stat(candidate.path); os.IsNotExist(err) {
			continue
		} else if err != nil {
			return evicted, err
		}
		if err = b.evictForRoom(ctx, candidate.path, candidate.reason, minimum, free); err != nil {
			return evicted, err
		}
		evicted++
		if free, err = b.freeBytes(ctx); err != nil {
			return evicted, err
		}
	}
	return evicted, nil
}

type evictionCandidate struct {
	path   string
	reason string
}

// evictionOrder lists the installed masters least likely to be cloned soon
// first: generations a newer local master of their lineage supersedes, then
// speculative copies no job has cloned, then lineages the server no longer
// lists for this host (Unlisted), then the rest least recently used first. Lineages a job holds or is attaching go last: their clones share the
// masters' blocks, so removing them frees little, and an attaching job would
// lose its base. Without pressure only the age of each master matters, so the
// journal is not read.
func (b *LocalImages) evictionOrder(pressure bool) ([]evictionCandidate, error) {
	paths, err := filepath.Glob(filepath.Join(b.Root, "masters", "*", "*.img"))
	if err != nil {
		return nil, err
	}
	newest := map[string]int64{}
	for _, path := range paths {
		scope := filepath.Base(filepath.Dir(path))
		if generation, ok := masterGeneration(path); ok && generation > newest[scope] {
			newest[scope] = generation
		}
	}
	type ranked struct {
		evictionCandidate
		inUse  bool
		tier   int
		usedAt time.Time
	}
	inUse := map[string]bool{}
	var masters []ranked
	for _, path := range paths {
		info, err := os.Stat(path)
		if os.IsNotExist(err) {
			continue
		}
		if err != nil {
			return nil, err
		}
		scope := filepath.Base(filepath.Dir(path))
		held, known := inUse[scope]
		if !known {
			held = pressure && b.InUse != nil && b.InUse(scope)
			inUse[scope] = held
		}
		master := ranked{evictionCandidate: evictionCandidate{path: path, reason: EvictIdle}, inUse: held, tier: 3, usedAt: info.ModTime()}
		if generation, ok := masterGeneration(path); ok && generation < newest[scope] {
			master.tier, master.reason = 0, EvictSuperseded
		} else if speculative(path) {
			master.tier, master.reason = 1, "speculative"
		} else if pressure && b.Unlisted != nil && b.Unlisted(scope) &&
			(b.UnlistedRetention <= 0 || time.Since(info.ModTime()) > b.UnlistedRetention) {
			master.tier, master.reason = 2, EvictUnlisted
		}
		if held {
			master.reason = "in_use"
		}
		masters = append(masters, master)
	}
	sort.SliceStable(masters, func(i, j int) bool {
		a, c := masters[i], masters[j]
		if a.inUse != c.inUse {
			return !a.inUse
		}
		if a.tier != c.tier {
			return a.tier < c.tier
		}
		return a.usedAt.Before(c.usedAt)
	})
	candidates := make([]evictionCandidate, len(masters))
	for i, master := range masters {
		candidates[i] = master.evictionCandidate
	}
	return candidates, nil
}

// masterGeneration parses the generation from a master's file name.
func masterGeneration(path string) (int64, bool) {
	name := filepath.Base(path)
	if len(name) < 21 || name[20] != '-' {
		return 0, false
	}
	generation, err := strconv.ParseInt(name[:20], 10, 64)
	return generation, err == nil
}

// A spare prefetch of a lineage with no copy on this host marks its master
// speculative until a job clones it.
func speculative(master string) bool {
	_, err := os.Stat(master + ".spare")
	return err == nil
}

// markUsed records that a job cloned the master. The caller holds the scope lock.
func markUsed(master string) {
	_ = os.Chtimes(master, time.Now(), time.Now())
	_ = os.Remove(master + ".spare")
	_ = os.Remove(master + refreshedSuffix)
}

func (b *LocalImages) Attach(ctx context.Context, slot Slot, path string) (err error) {
	source := "empty"
	if slot.BaseGeneration > 0 {
		source = "unknown"
	}
	start := time.Now()
	defer func() {
		observed := slot
		observed.MountedGeneration = b.MountedGeneration(slot)
		observed.ColdReason = b.ColdReason(slot)
		b.Observe.For(observed).Report("attach", source, start, err)
	}()
	ctx = WithSubject(ctx, SubjectOf(slot))
	image := b.image(slot)
	if _, err := os.Stat(image); os.IsNotExist(err) {
		if err = b.operation(slot, "admission", "none", func() error { return b.reserveBytes(ctx, b.attachBytes(slot)) }); err != nil {
			return err
		}
		// A checkout clone holds the job's whole workspace, so free space must cover
		// what it can grow to, as the reserve covers one custom volume. Attach
		// eviction keeps only the reserve free, so a checkout evicts idle masters for
		// the rest; being optional, it never takes one a job holds.
		if slot.Kind == KindCheckout {
			if err = b.operation(slot, "admission", "none", func() error { return b.admit(ctx, CheckoutCapacity, true) }); err != nil {
				return err
			}
		}
		tmp := image + ".tmp"
		_ = os.Remove(tmp)
		_ = os.Remove(image + ".base")
		_ = os.Remove(image + ".cold")
		cold := false
		if slot.BaseGeneration > 0 {
			if !regexp.MustCompile(`^[a-f0-9]{64}$`).MatchString(slot.ContentDigest) {
				return errors.New("invalid master digest")
			}
			waited := b.Observe.For(slot).Start("master_wait", "none")
			unlock, lockErr := b.lockContext(ctx, slot.Scope)
			waited(lockErr)
			if lockErr != nil {
				return lockErr
			}
			err = b.cloneLocal(ctx, slot, image, tmp, &source)
			unlock()
			if errors.Is(err, errNoLocalCopy) {
				// A job never waits for a download: it starts empty, the HEAD is fetched
				// in the background, and this branch is withheld from publication unless
				// the server lets it replace the saved version.
				source, cold, err = "cold", true, os.WriteFile(image+".cold", []byte(b.coldReason(slot)), 0600)
			} else if err == nil {
				b.growClone(slot, tmp)
			}
		}
		switch {
		case err != nil, slot.BaseGeneration > 0 && !cold:
		case slot.Kind == KindCheckout:
			// Never fall back to an empty image: the guest mounts it over its workspace.
			if b.Seed == nil {
				err = errors.New("checkout seeding unavailable")
			} else {
				source = "local"
				err = b.operation(slot, "clone", "local", func() error { return b.Seed(ctx, slot, tmp) })
			}
		default:
			var f *os.File
			f, err = os.OpenFile(tmp, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
			if err == nil {
				err = f.Truncate(b.volumeBytes(slot))
				closeErr := f.Close()
				if err == nil {
					err = closeErr
				}
			}
			if err == nil {
				args := []string{"-F", "-m", "0"}
				if guestMounted(slot) {
					args = dockerFormatArgs
				}
				err = b.operation(slot, "format", "empty", func() error {
					_, err := b.commandContext(ctx, "mkfs.ext4", append(append([]string{}, args...), tmp)...)
					return err
				})
			}
		}
		if err != nil {
			_ = os.Remove(tmp)
			return err
		}
		if err = durableRename(tmp, image); err != nil {
			return err
		}
	} else if err != nil {
		return err
	}
	if source == "unknown" {
		source = "local"
	}
	if slot.Kind == KindDocker {
		return b.operation(slot, "mount", "none", func() error { return b.exposeImage(slot, path, DockerImageName) })
	}
	if slot.Mount == MountGuest {
		return b.operation(slot, "mount", "none", func() error { return b.exposeGuest(slot, path) })
	}
	grow := filesystemSmaller(image)
	device, err := b.deviceContext(ctx, image)
	if err != nil {
		return err
	}
	if device == "" {
		out, e := b.commandContext(ctx, "losetup", "--find", "--show", "--nooverlap", image)
		if e != nil {
			return e
		}
		device = strings.TrimSpace(string(out))
	}
	if !loopDevice.MatchString(device) {
		return errors.New("invalid loop device")
	}
	if err = ctx.Err(); err != nil {
		return err
	}
	if err = b.operation(slot, "mount", "none", func() error { return b.Mount(device, path) }); err != nil {
		return err
	}
	if grow {
		// Online growth to fill a copy extended before exposure. On failure the
		// job keeps the old size.
		_ = b.operation(slot, "grow", "filesystem", func() error { _, err := b.commandContext(ctx, "resize2fs", device); return err })
	}
	if err = ctx.Err(); err != nil {
		return err
	}
	if err = writeMarker(slot, path); err != nil {
		return err
	}
	b.recordBaseline(slot, path)
	return nil
}

// guestMounted reports a branch the job's VM loop-mounts: a Docker data root
// or a MountGuest custom volume. The host never mounts either.
func guestMounted(slot Slot) bool { return slot.Kind == KindDocker || slot.Mount == MountGuest }

var loopDevice = regexp.MustCompile(`^/dev/loop[0-9]+$`)

func (b *LocalImages) device(image string) (string, error) {
	return b.deviceContext(context.Background(), image)
}
func (b *LocalImages) deviceContext(ctx context.Context, image string) (string, error) {
	if _, err := os.Stat(image); os.IsNotExist(err) {
		return "", nil
	} else if err != nil {
		return "", err
	}
	// --associated compares the backing inode/device, surviving agent mount
	// namespace changes where the same file has a different path spelling.
	out, err := b.commandContext(ctx, "losetup", "--json", "--list", "--associated", image, "--output", "NAME")
	if err != nil {
		return "", err
	}
	var list struct {
		Devices []struct {
			Name string `json:"name"`
		} `json:"loopdevices"`
	}
	if err = json.Unmarshal(out, &list); err != nil {
		return "", err
	}
	if len(list.Devices) > 1 {
		return "", errors.New("image has multiple loop mappings")
	}
	if len(list.Devices) == 0 {
		return "", nil
	}
	device := list.Devices[0].Name
	if !loopDevice.MatchString(device) {
		return "", errors.New("invalid loop device")
	}
	return device, nil
}
func writeMarker(slot Slot, path string) error {
	root, err := openPodDir(path)
	if err != nil {
		return err
	}
	defer root.Close()
	return writeMarkerIn(slot, root)
}
func writeMarkerIn(slot Slot, root *os.Root) error {
	if err := root.Remove(".tuist-volume"); err != nil && !os.IsNotExist(err) {
		return err
	}
	f, err := root.OpenFile(".tuist-volume", os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0644)
	if err != nil {
		return err
	}
	_, err = f.WriteString(slot.ID)
	closeErr := f.Close()
	if err != nil {
		return err
	}
	return closeErr
}
func (b *LocalImages) Measure(slot Slot, path string) (int64, int64, error) {
	if slot.Kind == KindDocker {
		return b.measureDocker(slot)
	}
	if slot.Mount == MountGuest {
		return measureGuest(path)
	}
	return b.MeasureFS(path)
}
func (b *LocalImages) detach(slot Slot, path string) error {
	// The guest mounted the image inside its VM; the host never did.
	if guestMounted(slot) {
		return nil
	}
	device, err := b.device(b.image(slot))
	if err != nil {
		return err
	}
	if device == "" {
		return nil
	}
	if err = b.Unmount(device, path); err != nil {
		return err
	}
	_, err = b.command("losetup", "--detach", device)
	if err != nil {
		return err
	}
	// LOOP_CLR_FD may only mark a busy device for deferred destruction. Never
	// compress or delete its image while another mount can still write to it.
	remaining, err := b.device(b.image(slot))
	if err != nil {
		return err
	}
	if remaining != "" {
		return ErrReleasePending
	}
	return nil
}
func (b *LocalImages) Seal(slot Slot, path string) (err error) {
	done := b.Observe.For(slot).Start("publish", "none")
	defer func() { done(err) }()
	if slot.Kind == KindDocker {
		return b.sealDocker(slot, path)
	}
	if slot.Mount == MountGuest {
		return b.sealGuest(slot, path)
	}
	if b.Cold(slot) && !slot.PublishCold {
		return ErrWithheld
	}
	// A verified or detaching branch is already unmounted and passed these checks;
	// verify rejects one whose verification was interrupted.
	_, verified := os.Stat(b.image(slot) + ".verified")
	_, checking := os.Stat(b.image(slot) + ".checking")
	_, detaching := os.Stat(b.image(slot) + ".detaching")
	if os.IsNotExist(verified) && os.IsNotExist(checking) && os.IsNotExist(detaching) {
		if err := b.withheld(slot, path); err != nil {
			if errors.Is(err, ErrUnchanged) {
				b.keepUnchanged(slot, func() error {
					// A retried seal must withhold this branch again, never publish it.
					defer os.Remove(b.image(slot) + ".verified")
					return b.verify(slot, path)
				})
			}
			return err
		}
	}
	if err := b.verify(slot, path); err != nil {
		return err
	}
	return b.publish(slot)
}

// trim hands the blocks a job freed back to the host filesystem while the
// branch is still mounted. Branches are mounted without discard, so without it
// an image keeps every block it ever wrote, and its master, its archive and
// every clone carry the job's deleted data. verify calls it right after the
// write-back check: that syncfs committed the frees TrimFS needs, and TrimFS
// must not consume a write-back error before the check sees it. The loop
// driver punches holes in the branch file only; a reflinked master keeps its
// shared extents. A failed trim publishes the branch untrimmed.
func (b *LocalImages) trim(slot Slot, path string) {
	if b.Trim == nil {
		return
	}
	_ = b.operation(slot, "trim", "none", func() error { return b.Trim(path) })
}

func (b *LocalImages) publish(slot Slot) error {
	archive := b.image(slot) + ".zst"
	defer os.Remove(archive)
	compressDone := b.Observe.For(slot).Start("compress", "none")
	digest, content, err := CompressImage(b.image(slot), archive)
	compressDone(err)
	if err != nil {
		return err
	}
	if slot.BaseGeneration > 0 && content == slot.ContentDigest {
		return ErrIdentical
	}
	slot.Paths = recordedPaths(b.image(slot))
	uploadDone := b.Observe.For(slot).Start("upload", "none")
	generation, err := b.Transfer.Publish(slot, archive, digest, content)
	uploadDone(err)
	if errors.Is(err, ErrConflict) {
		return nil
	}
	if err != nil {
		return err
	}
	// The server accepted this image. Only now may it become a local master.
	// Generation-named files make a crash between clone/rename harmless and never
	// let a late publisher replace a newer master's bytes.
	slot.BaseGeneration = generation
	slot.ContentDigest = content
	unlock := b.lock(slot.Scope)
	defer unlock()
	return b.installBranch(slot)
}

// installBranch makes the slot's branch the master of its generation. The
// caller holds the scope lock.
func (b *LocalImages) installBranch(slot Slot) error {
	master := b.master(slot)
	if err := os.MkdirAll(filepath.Dir(master), 0700); err != nil {
		return err
	}
	tmp := master + ".tmp"
	_ = os.Remove(tmp)
	if err := b.clone(b.image(slot), tmp); err != nil {
		return err
	}
	if err := durableRename(tmp, master); err != nil {
		return err
	}
	return b.recordMaster(slot, master)
}

// keepUnchanged installs a branch the job left unchanged as the master of its
// base generation when this host no longer holds that master, as when admission
// evicted it while the job ran. The branch is a clone of that master, so the
// lineage stays warm here without a download. Only a job that may publish seals
// a branch, and verify checks it as publication would. A branch cloned from an
// older generation, or started empty, never holds its base's content.
func (b *LocalImages) keepUnchanged(slot Slot, verify func() error) {
	if slot.BaseGeneration <= 0 || !validHead(slot.Identity) || !scopePattern.MatchString(slot.Scope) || b.HasMaster(slot.Identity) || b.MountedGeneration(slot) != 0 || b.Cold(slot) {
		return
	}
	_ = b.operation(slot, "keep", "unchanged", func() error {
		if err := verify(); err != nil {
			return err
		}
		unlock := b.lock(slot.Scope)
		defer unlock()
		if b.HasMaster(slot.Identity) {
			return nil
		}
		if err := b.installBranch(slot); err != nil {
			return err
		}
		now := time.Now()
		return os.Chtimes(b.master(slot), now, now)
	})
}

// The guard is durable before consuming one-shot kernel write-back errors.
// A crash or failure during verification permanently disqualifies this branch.
// Successful verification survives upload retries without remounting the image.
// A branch that passed its checks while another mount still holds its loop
// device is `.detaching` until that mount goes, then verified.
func (b *LocalImages) verify(slot Slot, path string) error {
	image := b.image(slot)
	if _, err := os.Stat(image + ".checking"); err == nil {
		return ErrPoisoned
	} else if !os.IsNotExist(err) {
		return err
	}
	if _, err := os.Stat(image + ".verified"); err == nil {
		return b.detach(slot, path)
	} else if !os.IsNotExist(err) {
		return err
	}
	if _, err := os.Stat(image + ".detaching"); err == nil {
		if err := b.detach(slot, path); err != nil {
			return err
		}
		return durableRename(image+".detaching", image+".verified")
	} else if !os.IsNotExist(err) {
		return err
	}
	if err := os.WriteFile(image+".checking", nil, 0600); err != nil {
		return err
	}
	if err := syncFile(image + ".checking"); err != nil {
		return err
	}
	if err := syncFile(filepath.Dir(image)); err != nil {
		return err
	}
	device, err := b.device(image)
	if err != nil || device == "" {
		return errors.Join(ErrPoisoned, err)
	}
	check := b.Check
	if check == nil {
		check = CheckFilesystem
	}
	if err := check(device, path); err != nil {
		return errors.Join(ErrPoisoned, err)
	}
	b.trim(slot, path)
	if err := recordPaths(image, path); err != nil {
		return err
	}
	if err := b.detach(slot, path); errors.Is(err, ErrReleasePending) {
		if err := durableRename(image+".checking", image+".detaching"); err != nil {
			return err
		}
		return ErrReleasePending
	} else if err != nil {
		return errors.Join(ErrPoisoned, err)
	}
	return durableRename(image+".checking", image+".verified")
}

func (b *LocalImages) Delete(slot Slot, path string) error {
	suffixes := []string{"", ".tmp", ".zst", ".gz", ".checking", ".detaching", ".verified", ".entries", ".base", ".cold", ".paths", ".paths.tmp"}
	if guestMounted(slot) {
		return b.releaseExposed(slot, path, suffixes)
	}
	if err := b.detach(slot, path); err != nil {
		return err
	}
	for _, suffix := range suffixes {
		if err := os.Remove(b.image(slot) + suffix); err != nil && !os.IsNotExist(err) {
			return err
		}
	}
	return removeMountpoint(path)
}
func removeMountpoint(path string) error {
	if err := os.Remove(path); err != nil && !os.IsNotExist(err) {
		return err
	}
	_ = os.Remove(filepath.Dir(path))
	return nil
}

// Keep releases the private branch only after its sealed journal is durable and
// the server has acknowledged publication. The immutable local master is evictable.
func (b *LocalImages) Keep(slot Slot, path string) error {
	suffixes := []string{"", ".zst", ".verified", ".entries", ".base", ".cold", ".paths"}
	if guestMounted(slot) {
		return b.releaseExposed(slot, path, suffixes)
	}
	if err := b.detach(slot, path); err != nil {
		return err
	}
	for _, suffix := range suffixes {
		if err := os.Remove(b.image(slot) + suffix); err != nil && !os.IsNotExist(err) {
			return err
		}
	}
	return nil
}
func (b *LocalImages) recordMaster(slot Slot, master string) error {
	data, err := json.Marshal(slot)
	if err != nil {
		return err
	}
	if err = os.WriteFile(master+".json.tmp", data, 0600); err != nil {
		return err
	}
	return durableRename(master+".json.tmp", master+".json")
}
func (b *LocalImages) Maintain() error {
	heads, _ := b.Transfer.(HeadReader)
	b.removeStaleStaging()
	files, err := filepath.Glob(filepath.Join(b.Root, "masters", "*", "*.img"))
	if err != nil {
		return err
	}
	// One unreachable lineage must not stop the remaining masters from being
	// validated or evicted.
	var failures []error
	for _, path := range files {
		if _, queued := b.refresh.pending.Load(path); queued || b.refreshing(path) {
			continue
		}
		failures = append(failures, b.maintainMaster(path, heads))
	}
	return errors.Join(failures...)
}

// maintainMaster asks the server for the lineage's HEAD without the scope lock,
// so a job cloning that lineage never waits on the request, then re-checks the
// master under the lock before acting on the answer.
func (b *LocalImages) maintainMaster(path string, heads HeadReader) error {
	scope := filepath.Base(filepath.Dir(path))
	var slot Slot
	var head Identity
	var headErr error
	idle := false
	if info, err := os.Stat(path); err == nil {
		idle = time.Since(info.ModTime()) >= 7*24*time.Hour
	}
	if heads != nil && !idle {
		data, err := os.ReadFile(path + ".json")
		if err == nil {
			if err = json.Unmarshal(data, &slot); err != nil {
				return err
			}
			head, headErr = heads.Head(slot)
		} else if !os.IsNotExist(err) {
			return err
		}
	}
	unlock := b.lock(scope)
	defer unlock()
	info, err := os.Stat(path)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	if time.Since(info.ModTime()) >= 7*24*time.Hour {
		return b.evictMaster(path, EvictExpired)
	}
	if heads == nil {
		return nil
	}
	if _, err = os.Stat(path + ".json"); os.IsNotExist(err) {
		return b.evictMaster(path, EvictNoMetadata)
	} else if err != nil {
		return err
	}
	if slot.Scope == "" {
		// The sidecar appeared after the unlocked read; check it next round.
		return nil
	}
	if errors.Is(headErr, ErrConflict) {
		return b.evictMaster(path, EvictConflict)
	}
	if headErr != nil {
		return headErr
	}
	if head.BaseGeneration == slot.BaseGeneration {
		return nil
	}
	if b.Replace != nil {
		next := slot.Identity
		next.BaseGeneration, next.ImageDigest, next.ContentDigest = head.BaseGeneration, head.ImageDigest, head.ContentDigest
		if head.BaseGeneration > slot.BaseGeneration && validHead(next) && !b.HasMaster(next) {
			// Until its successor is local, a superseded master stays as the
			// lineage's older copy, which a job mounts instead of starting empty;
			// expiry and pressure eviction still remove it. Removing it once its
			// last use was a day old, or when its successor could not be queued,
			// sent 411 of 437 superseded cold attaches in the week to 2026-12-15
			// to a host that had used the lineage within seven days.
			//
			// Only a master used in the last day asks for its successor. As in
			// queueRefresh, a master no job here cloned since it was fetched in
			// the background is not followed either, or every host that used a
			// lineage once follows each generation it publishes.
			if time.Since(info.ModTime()) < 24*time.Hour && (slot.Kind == KindDocker || !(speculative(path) || refreshed(path))) {
				b.Replace(next)
			}
			return nil
		}
		return b.evictMaster(path, EvictSuperseded, "head_generation", head.BaseGeneration)
	}
	if b.queueRefresh(path, slot, head, info.ModTime()) {
		return nil
	}
	return b.evictMaster(path, EvictSuperseded, "head_generation", head.BaseGeneration)
}

// evictMaster removes a master and logs why.
func (b *LocalImages) evictMaster(path, reason string, fields ...any) error {
	bytes := allocatedBytes(path)
	if err := removeMaster(path); err != nil {
		return err
	}
	// Remembered beside the lineage's masters so a job that later finds no copy
	// here can say why it started empty (coldReason).
	_ = os.WriteFile(filepath.Join(filepath.Dir(path), evictedFile), []byte(reason), 0600)
	b.logEviction(path, bytes, reason, fields...)
	return nil
}

// evictedFile, in a lineage's masters directory, holds the reason its most
// recent master was evicted. It is not an image, so no master glob matches it.
const evictedFile = "evicted"

// coldReason is why the slot's lineage has no copy on this host: a download of
// it is in flight, the host evicted its last master, or neither is known.
func (b *LocalImages) coldReason(slot Slot) string {
	downloading := false
	b.fetching.Range(func(key, _ any) bool {
		downloading = strings.HasPrefix(filepath.Base(key.(string)), slot.Scope+"-")
		return !downloading
	})
	if downloading {
		return ColdDownloading
	}
	if data, err := os.ReadFile(filepath.Join(b.Root, "masters", slot.Scope, evictedFile)); err == nil && evictionReasons[string(data)] {
		return ColdEvicted + string(data)
	}
	return ColdNotOnHost
}

// logEviction names the evicted master by scope and generation only.
func (b *LocalImages) logEviction(path string, bytes int64, reason string, fields ...any) {
	subject := masterSubject(path)
	values := []any{"scope", subject.Scope, "generation", subject.Generation, "bytes", bytes, "reason", reason}
	logger(b.Log).Info("cache master evicted", append(values, fields...)...)
}

// olderMaster is the newest master of the slot's lineage older than its base,
// with its generation, or "" when this host holds none.
func (b *LocalImages) olderMaster(slot Slot) (string, int64) {
	if !scopePattern.MatchString(slot.Scope) {
		return "", 0
	}
	paths, err := filepath.Glob(filepath.Join(b.Root, "masters", slot.Scope, "*.img"))
	if err != nil {
		return "", 0
	}
	best, newest := "", int64(0)
	for _, path := range paths {
		generation, ok := masterGeneration(path)
		if !ok || generation <= newest || generation >= slot.BaseGeneration {
			continue
		}
		best, newest = path, generation
	}
	return best, newest
}

var errNoLocalCopy = errors.New("no local copy of the lineage")

// cloneLocal clones the slot's base master, or the newest older master of the
// same lineage, into tmp. The caller holds the scope lock; nothing here touches
// the network.
func (b *LocalImages) cloneLocal(ctx context.Context, slot Slot, image, tmp string, source *string) error {
	master := b.master(slot)
	mounted := slot.BaseGeneration
	if _, err := os.Stat(master); os.IsNotExist(err) {
		older, generation := b.olderMaster(slot)
		if older == "" {
			return errNoLocalCopy
		}
		*source, master, mounted = "older", older, generation
	} else if err != nil {
		return err
	}
	if *source == "unknown" {
		*source = "local"
	}
	if err := b.operation(slot, "clone", "local", func() error { return b.cloneContext(ctx, master, tmp) }); err != nil {
		return err
	}
	if mounted != slot.BaseGeneration {
		// Durable before the branch exists: a branch that lost it would pass for a
		// clone of its base.
		if err := os.WriteFile(image+".base", []byte(strconv.FormatInt(mounted, 10)), 0600); err != nil {
			return err
		}
		if err := syncFile(image + ".base"); err != nil {
			return err
		}
	}
	markUsed(master)
	return nil
}

// MountedGeneration is the older generation a branch was cloned from when its
// own base was not on this host, or 0 when it was cloned from its base.
func (b *LocalImages) MountedGeneration(slot Slot) int64 {
	data, err := os.ReadFile(b.image(slot) + ".base")
	if err != nil {
		return 0
	}
	generation, err := strconv.ParseInt(string(data), 10, 64)
	if err != nil || generation <= 0 || generation >= slot.BaseGeneration {
		return 0
	}
	return generation
}

// Cold reports whether a warm identity's branch started empty because no copy
// of its lineage was on this host.
func (b *LocalImages) Cold(slot Slot) bool {
	if slot.BaseGeneration <= 0 {
		return false
	}
	_, err := os.Stat(b.image(slot) + ".cold")
	return err == nil
}

// ColdReason is why a cold branch started empty, as its marker recorded it, or
// "" when it is not cold or an older agent left the marker empty.
func (b *LocalImages) ColdReason(slot Slot) string {
	if !b.Cold(slot) {
		return ""
	}
	data, err := os.ReadFile(b.image(slot) + ".cold")
	if err != nil {
		return ""
	}
	return string(data)
}

// ErrNoMaster is CloneMaster's answer when this host holds no master of the
// identity, and ErrInvalidMaster when the identity names no saved head.
var (
	ErrNoMaster      = errors.New("no local master")
	ErrInvalidMaster = errors.New("invalid master identity")
)

// CloneMaster reflinks the immutable master of a saved head to dst, under the
// scope lock that eviction takes too, or the newest older master of its
// lineage when the host holds only that, as a job's clone would. It returns
// the generation it chose. When held reports that the caller already has a
// copy of that generation, it clones nothing. dst must be on this filesystem
// and not exist. It never fetches: a host without a master of the lineage
// answers ErrNoMaster.
func (b *LocalImages) CloneMaster(ctx context.Context, identity Identity, dst string, held func(int64) bool) (int64, bool, error) {
	if identity.BaseGeneration <= 0 || !validHead(identity) || !scopePattern.MatchString(identity.Scope) {
		return 0, false, ErrInvalidMaster
	}
	unlock, err := b.lockContext(ctx, identity.Scope)
	if err != nil {
		return 0, false, err
	}
	defer unlock()
	master, generation := b.master(Slot{Identity: identity}), identity.BaseGeneration
	if _, err := os.Stat(master); os.IsNotExist(err) {
		if master, generation = b.olderMaster(Slot{Identity: identity}); master == "" {
			return 0, false, ErrNoMaster
		}
	} else if err != nil {
		return 0, false, err
	}
	if held != nil && held(generation) {
		markUsed(master)
		return generation, false, nil
	}
	if err := b.cloneContext(ctx, master, dst); err != nil {
		return 0, false, err
	}
	markUsed(master)
	return generation, true, nil
}

// HasMaster reports whether the immutable master a warm identity clones from is
// already on this host.
func (b *LocalImages) HasMaster(identity Identity) bool {
	if identity.BaseGeneration <= 0 || !validHead(identity) || !scopePattern.MatchString(identity.Scope) {
		return false
	}
	_, err := os.Stat(b.master(Slot{Identity: identity}))
	return err == nil
}

// HoldsLineage reports whether this host holds the identity's master or an
// older master of its lineage, which a job clones instead of starting empty.
func (b *LocalImages) HoldsLineage(identity Identity) bool {
	if b.HasMaster(identity) {
		return true
	}
	older, _ := b.olderMaster(Slot{Identity: identity})
	return older != ""
}

// Prefetch restores only a validated immutable master. It cannot mount a job's
// directory or publish that job's private changes after cold fallback.
func (b *LocalImages) Prefetch(ctx context.Context, slot Slot) error {
	if slot.BaseGeneration <= 0 || !validHead(slot.Identity) || !scopePattern.MatchString(slot.Scope) {
		return errors.New("invalid prefetch identity")
	}
	ctx = WithSubject(ctx, SubjectOf(slot))
	if err := b.reserve(ctx); err != nil {
		return err
	}
	return b.prefetch(ctx, slot, false)
}

// PrefetchSpare restores a master like Prefetch, but only into free space above
// the reserve: it never evicts a master or reclaims checkouts, so a speculative
// download cannot push out masters jobs on this host still read. Its master of a
// lineage no job used here is speculative until a job clones it.
//
// The floor it leaves is at least a checkout volume's capacity, which a job's
// checkout needs free and never evicts for: spare downloads that filled the
// space down to the reserve kept hosts below what a checkout needs.
func (b *LocalImages) PrefetchSpare(ctx context.Context, slot Slot) error {
	if slot.BaseGeneration <= 0 || !validHead(slot.Identity) || !scopePattern.MatchString(slot.Scope) {
		return errors.New("invalid prefetch identity")
	}
	ctx = WithSubject(ctx, SubjectOf(slot))
	floor := max(b.MinFreeBytes, uint64(CheckoutCapacity))
	if err := b.reserveSpare(ctx, floor+uint64(slot.RestoreBytes(int64(b.SizeGB)*1_000_000_000))); err != nil {
		return err
	}
	return b.prefetch(ctx, slot, true)
}

// prefetch restores the slot's master in the background. A spare prefetch of a
// lineage without a used copy here installs a speculative master, which pressure
// eviction takes before the masters jobs used.
func (b *LocalImages) prefetch(ctx context.Context, slot Slot, spare bool) error {
	return b.fetchMaster(ctx, slot, false, func(master, older string) error {
		if !spare {
			return nil
		}
		if older == "" || speculative(older) {
			_ = os.WriteFile(master+".spare", nil, 0600)
			return nil
		}
		// A background successor of a used master (Replace) is a refresh: it is
		// not followed again until a job clones it, and it ages out with the
		// older copy's last use rather than with its download.
		_ = os.WriteFile(master+refreshedSuffix, nil, 0600)
		if info, err := os.Stat(older); err == nil {
			return os.Chtimes(master, info.ModTime(), info.ModTime())
		}
		return nil
	})
}

type masterFetch struct {
	done chan struct{}
	err  error
}

// fetchMaster downloads the slot's master into staging without the scope lock,
// so jobs and maintenance keep using the lineage's local masters while it runs,
// then installs it under the lock and calls installed there with the newest
// older master. With wait set, concurrent callers wait for that installation
// or their own context without canceling the fetch they joined; otherwise they
// leave it to the active fetch. Only the installing caller runs installed.
func (b *LocalImages) fetchMaster(ctx context.Context, slot Slot, wait bool, installed func(master, older string) error) (err error) {
	master := b.master(slot)
	if _, err := os.Stat(master); err == nil {
		return nil
	} else if !os.IsNotExist(err) {
		return err
	}
	staging := filepath.Join(b.Root, "staging")
	if err := os.MkdirAll(staging, 0700); err != nil {
		return err
	}
	// One name per saved version, so the next attempt resumes the archive an
	// interrupted one left beside it. Maintenance removes it once abandoned.
	download := filepath.Join(staging, fmt.Sprintf("%s-%d-%s.img", slot.Scope, slot.BaseGeneration, slot.ContentDigest))
	fetch := &masterFetch{done: make(chan struct{})}
	if active, busy := b.fetching.LoadOrStore(download, fetch); busy {
		if !wait {
			return nil
		}
		pending := active.(*masterFetch)
		select {
		case <-pending.done:
			return pending.err
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	defer func() {
		fetch.err = err
		b.fetching.Delete(download)
		close(fetch.done)
	}()
	// Another fetch may have finished between the first stat and registration.
	if _, err := os.Stat(master); err == nil {
		return nil
	} else if !os.IsNotExist(err) {
		return err
	}
	_ = os.Remove(download)
	defer os.Remove(download)
	if err := b.operation(slot, "restore", "remote", func() error { return b.Transfer.Download(ctx, slot, download) }); err != nil {
		return err
	}
	unlock, err := b.lockContext(ctx, slot.Scope)
	if err != nil {
		return err
	}
	defer unlock()
	if _, err := os.Stat(master); err == nil {
		return nil
	}
	if err = os.MkdirAll(filepath.Dir(master), 0700); err != nil {
		return err
	}
	older, _ := b.olderMaster(slot)
	if err = durableRename(download, master); err != nil {
		return err
	}
	if err = b.recordMaster(slot, master); err != nil {
		return err
	}
	return installed(master, older)
}

// removeStaleStaging deletes downloads a crash left in staging. A live download
// keeps writing, so its file stays younger than the cutoff.
func (b *LocalImages) removeStaleStaging() {
	files, _ := filepath.Glob(filepath.Join(b.Root, "staging", "*"))
	for _, path := range files {
		if info, err := os.Stat(path); err == nil && time.Since(info.ModTime()) >= time.Hour {
			_ = os.Remove(path)
		}
	}
}
