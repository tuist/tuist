package cachevolumes

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func newAPFS(t *testing.T) (*APFSImages, *testTransfer) {
	t.Helper()
	remote := &testTransfer{generation: 1}
	b := &APFSImages{LocalImages: LocalImages{Root: t.TempDir(), SizeGB: 20, MinFreeBytes: 40_000_000_000, Transfer: remote, FreeBytes: func(string) (uint64, error) { return 1 << 40, nil }}, Create: func(_ context.Context, path string, size int64) error {
		if size != 20_000_000_000 {
			t.Fatal(size)
		}
		return os.WriteFile(path, []byte("cold APFS"), 0600)
	}, Verify: func(string) (int64, error) { return 1 << 40, nil }}
	b.Run = func(_ context.Context, name string, args ...string) ([]byte, error) {
		if name != "cp" || args[0] != "-c" {
			t.Fatalf("unexpected %s %v", name, args)
		}
		data, err := os.ReadFile(args[1])
		if err != nil {
			return nil, err
		}
		return nil, os.WriteFile(args[2], data, 0600)
	}
	if err := b.Init(); err != nil {
		t.Fatal(err)
	}
	return b, remote
}
func apfsPath(t *testing.T, b *APFSImages, slot Slot) string {
	t.Helper()
	path := filepath.Join(b.Root, "pods", slot.PodUID, slot.Scope)
	if err := os.MkdirAll(path, 0755); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestAPFSAdmitsWhatTheJobIsExpectedToWrite(t *testing.T) {
	for _, tc := range []struct {
		name string
		head int64
		warm bool
		free uint64
		fits bool
	}{
		{name: "empty start fits its default", free: 5_000_000_000, fits: true},
		{name: "empty start does not fit", free: 4_999_999_999},
		{name: "small head fits its growth margin", head: 700_000_000, warm: true, free: 2_700_000_000, fits: true},
		{name: "small head does not fit", head: 700_000_000, warm: true, free: 2_699_999_999},
		{name: "large head fits half again", head: 10_000_000_000, warm: true, free: 15_000_000_000, fits: true},
		{name: "large head does not fit", head: 10_000_000_000, warm: true, free: 14_999_999_999},
		{name: "head near the capacity needs the capacity", head: 18_000_000_000, warm: true, free: 20_000_000_000, fits: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			b, _ := newAPFS(t)
			b.FreeBytes = func(string) (uint64, error) { return tc.free, nil }
			slot := Slot{Identity: identity(first), PodUID: "pod"}
			if tc.warm {
				slot = warmSlot(first, "pod")
			}
			slot.VolumeBytes, slot.HeadSizeBytes = 20_000_000_000, tc.head

			err := b.Attach(context.Background(), slot, apfsPath(t, b, slot))
			if tc.fits && err != nil {
				t.Fatalf("refused with %d bytes free: %v", tc.free, err)
			}
			if !tc.fits && !errors.Is(err, ErrCapacity) {
				t.Fatalf("admitted with %d bytes free: %v", tc.free, err)
			}
		})
	}
}
func detached(t *testing.T, path, id string) {
	t.Helper()
	usage, _ := json.Marshal(map[string]any{"id": id, "used_bytes": 3, "capacity_bytes": 20_000_000_000})
	if err := os.WriteFile(filepath.Join(path, ".usage"), usage, 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(path, ".detached"), []byte(id), 0644); err != nil {
		t.Fatal(err)
	}
}

func TestAPFSColdWarmIsolationAndRetry(t *testing.T) {
	b, remote := newAPFS(t)
	slot := Slot{Identity: identity(first), PodUID: "pod"}
	path := apfsPath(t, b, slot)
	if err := b.Attach(context.Background(), slot, path); err != nil {
		t.Fatal(err)
	}
	exposed := filepath.Join(path, "cache.sparseimage")
	if err := os.WriteFile(exposed, []byte("saved data"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := b.Attach(context.Background(), slot, path); err != nil {
		t.Fatal(err)
	}
	if data, _ := os.ReadFile(exposed); string(data) != "saved data" {
		t.Fatal("retry reformatted image")
	}
	detached(t, path, slot.ID)
	remote.fail = true
	if err := b.Seal(slot, path); err == nil {
		t.Fatal("accepted failed upload")
	}
	masters, _ := filepath.Glob(filepath.Join(b.Root, "masters", "*", "*.img"))
	if len(masters) != 0 {
		t.Fatal("failed upload became master")
	}
	remote.fail = false
	if err := b.Seal(slot, path); err != nil {
		t.Fatal(err)
	}
	masters, _ = filepath.Glob(filepath.Join(b.Root, "masters", "*", "*.img"))
	if len(masters) != 1 {
		t.Fatal(masters)
	}
	content := strings.TrimSuffix(strings.SplitN(filepath.Base(masters[0]), "-", 2)[1], ".img")
	next := slot
	next.ID = second
	next.PodUID = "next"
	next.BaseGeneration = 1
	next.ImageDigest = strings.Repeat("b", 40)
	next.ContentDigest = content
	secondPath := apfsPath(t, b, next)
	if err := b.Attach(context.Background(), next, secondPath); err != nil {
		t.Fatal(err)
	}
	if remote.downloads != 0 {
		t.Fatal("local warm master downloaded")
	}
	if data, _ := os.ReadFile(filepath.Join(secondPath, "cache.sparseimage")); string(data) != "saved data" {
		t.Fatal(string(data))
	}
	_ = os.WriteFile(filepath.Join(secondPath, "cache.sparseimage"), []byte("private changes"), 0600)
	if data, _ := os.ReadFile(masters[0]); string(data) != "saved data" {
		t.Fatal("private write mutated master")
	}
	if err := b.Keep(slot, path); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(exposed); !os.IsNotExist(err) {
		t.Fatal("private image retained")
	}
}

func TestAPFSNoPublicationWithoutCleanDetach(t *testing.T) {
	for _, reason := range []string{"missing", "wrong lease", "failed verification", "interrupted verification"} {
		t.Run(reason, func(t *testing.T) {
			b, remote := newAPFS(t)
			slot := Slot{Identity: identity(first), PodUID: "p"}
			path := apfsPath(t, b, slot)
			if err := b.Attach(context.Background(), slot, path); err != nil {
				t.Fatal(err)
			}
			switch reason {
			case "wrong lease":
				detached(t, path, "other")
			case "failed verification":
				detached(t, path, slot.ID)
				b.Verify = func(string) (int64, error) { return 0, errors.New("disk failure") }
			case "interrupted verification":
				detached(t, path, slot.ID)
				_ = os.WriteFile(b.image(slot)+".checking", nil, 0600)
			}
			if err := b.Seal(slot, path); !errors.Is(err, ErrPoisoned) {
				t.Fatal(err)
			}
			if remote.uploads != 0 {
				t.Fatal("unsafe image uploaded")
			}
		})
	}
}
func TestAPFSClearConflictNeverInstallsMaster(t *testing.T) {
	b, remote := newAPFS(t)
	remote.conflict = true
	slot := Slot{Identity: identity(first), PodUID: "p"}
	path := apfsPath(t, b, slot)
	if err := b.Attach(context.Background(), slot, path); err != nil {
		t.Fatal(err)
	}
	detached(t, path, slot.ID)
	if err := b.Seal(slot, path); err != nil {
		t.Fatal(err)
	}
	files, _ := filepath.Glob(filepath.Join(b.Root, "masters", "*", "*.img"))
	if len(files) != 0 {
		t.Fatal(files)
	}
}
func TestAPFSMarkerDoesNotEscapeShare(t *testing.T) {
	root := t.TempDir()
	outside := t.TempDir()
	_ = os.WriteFile(filepath.Join(outside, ".detached"), []byte(first), 0600)
	_ = os.Symlink(outside, filepath.Join(root, "scope"))
	if APFSMarker(filepath.Join(root, "scope"), ".detached", first) {
		t.Fatal("followed scope symlink outside VM share")
	}
}

func TestAPFSRefusesReplacedGuestImage(t *testing.T) {
	b, _ := newAPFS(t)
	slot := Slot{Identity: identity(first), PodUID: "pod"}
	path := apfsPath(t, b, slot)
	if err := b.Attach(context.Background(), slot, path); err != nil {
		t.Fatal(err)
	}
	exposed := filepath.Join(path, "cache.sparseimage")
	// Keep the old inode allocated so the replacement cannot reuse it.
	if err := os.Rename(exposed, exposed+".original"); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(exposed, []byte("different inode"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := b.Attach(context.Background(), slot, path); err == nil {
		t.Fatal("accepted replaced guest image")
	}
}

func TestAPFSCancelledCreationNeverExposesImage(t *testing.T) {
	b, _ := newAPFS(t)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	b.Create = func(_ context.Context, path string, _ int64) error {
		if err := os.WriteFile(path, []byte("partial"), 0600); err != nil {
			return err
		}
		cancel()
		return nil
	}
	slot := Slot{Identity: identity(first), PodUID: "pod"}
	path := apfsPath(t, b, slot)
	if err := b.Attach(ctx, slot, path); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	for _, file := range []string{b.image(slot), b.image(slot) + ".sparseimage", filepath.Join(path, "cache.sparseimage")} {
		if _, err := os.Stat(file); !os.IsNotExist(err) {
			t.Fatalf("cancelled creation left %s: %v", file, err)
		}
	}
}

func TestAPFSAdmissionDoesNotHoldGuardDuringCreation(t *testing.T) {
	b, _ := newAPFS(t)
	reserved := false
	b.Reserve = func(context.Context, Slot) (func(bool), error) {
		reserved = true
		return func(retain bool) { reserved = retain }, nil
	}
	original := b.Create
	b.Create = func(ctx context.Context, path string, bytes int64) error {
		if !reserved {
			t.Fatal("creation was not reserved")
		}
		return original(ctx, path, bytes)
	}
	slot := Slot{Identity: identity(first), PodUID: "pod"}
	if err := b.Attach(context.Background(), slot, apfsPath(t, b, slot)); err != nil {
		t.Fatal(err)
	}
	if !reserved {
		t.Fatal("live guest lost its reservation")
	}
}

func TestAPFSEmptyStartIsWarmedByPrefetchForTheNextJob(t *testing.T) {
	b, _ := newAPFS(t)
	remote := &cancelTransfer{ready: true}
	b.Transfer = remote
	slot := Slot{Identity: identity(first), PodUID: "pod"}
	slot.BaseGeneration = 1
	slot.ImageDigest = strings.Repeat("b", 40)
	slot.ContentDigest = strings.Repeat("c", 64)
	if err := b.Attach(context.Background(), slot, apfsPath(t, b, slot)); err != nil || !b.Cold(slot) || remote.downloads != 0 {
		t.Fatal("the first job did not start empty without a download", err, remote.downloads)
	}
	if err := b.Prefetch(context.Background(), slot); err != nil {
		t.Fatal(err)
	}
	slot.ID = second
	slot.PodUID = "next"
	if err := b.Attach(context.Background(), slot, apfsPath(t, b, slot)); err != nil {
		t.Fatal(err)
	}
	if remote.downloads != 1 || b.Cold(slot) {
		t.Fatalf("next job did not clone the prefetched copy: %d downloads", remote.downloads)
	}
}

type cancelTransfer struct {
	cancelled chan struct{}
	ready     bool
	downloads int
	lastID    string
}

func (r *cancelTransfer) Download(ctx context.Context, slot Slot, path string) error {
	r.downloads++
	r.lastID = slot.ID
	if r.ready {
		return os.WriteFile(path, []byte("master"), 0600)
	}
	<-ctx.Done()
	close(r.cancelled)
	return ctx.Err()
}
func (*cancelTransfer) Publish(Slot, string, string, string) (int64, error) {
	panic("unexpected publication")
}

func TestAPFSRejectsUnboundAndInvalidUsage(t *testing.T) {
	for _, contents := range []string{
		`{"id":"other","used_bytes":3,"capacity_bytes":20}`,
		`{"id":"lease","used_bytes":21,"capacity_bytes":20}`,
		`{"id":"lease","used_bytes":-1,"capacity_bytes":20}`,
		`{"id":"lease","used_bytes":1,"capacity_bytes":21}`,
	} {
		path := filepath.Join(t.TempDir(), "volume")
		_ = os.Mkdir(path, 0755)
		_ = os.WriteFile(filepath.Join(path, ".usage"), []byte(contents), 0600)
		if _, err := APFSUsage(path, "lease", 20); err == nil {
			t.Fatal("accepted invalid usage", contents)
		}
	}
}

func TestAPFSPrefetchReservesOnceWithoutChangingTransferIdentity(t *testing.T) {
	b, _ := newAPFS(t)
	remote := &cancelTransfer{ready: true}
	b.Transfer = remote
	reserved := false
	b.FreeBytes = func(string) (uint64, error) {
		if reserved {
			return 30_000_000_000, nil
		}
		return 50_000_000_000, nil
	}
	b.Reserve = func(_ context.Context, slot Slot) (func(bool), error) {
		if slot.ID != "prefetch" {
			t.Fatal("background work reused a guest reservation", slot.ID)
		}
		reserved = true
		return func(retain bool) {
			if retain {
				t.Error("background reservation retained")
			}
			reserved = false
		}, nil
	}
	slot := Slot{Identity: identity(first)}
	slot.BaseGeneration = 1
	slot.ImageDigest = strings.Repeat("b", 40)
	slot.ContentDigest = strings.Repeat("c", 64)
	if b.HasMaster(slot.Identity) {
		t.Fatal("reported a master before prefetch")
	}
	if err := b.Prefetch(context.Background(), slot); err != nil {
		t.Fatal(err)
	}
	if reserved || remote.downloads != 1 || remote.lastID != slot.ID {
		t.Fatal("prefetch reservation leaked", reserved, remote.downloads)
	}
	if !b.HasMaster(slot.Identity) {
		t.Fatal("prefetched master not reported")
	}
	next := slot.Identity
	next.BaseGeneration = 2
	if b.HasMaster(next) || b.HasMaster(Identity{Scope: slot.Scope}) {
		t.Fatal("reported a master for another generation or a cold identity")
	}
}

func TestAPFSSparePrefetchUsesOnlyFreeSpace(t *testing.T) {
	b, _ := newAPFS(t)
	remote := &cancelTransfer{ready: true}
	b.Transfer = remote
	resident := Slot{Identity: identity(first)}
	resident.Scope = strings.Repeat("d", 64)
	resident.BaseGeneration = 1
	resident.ImageDigest = strings.Repeat("b", 40)
	resident.ContentDigest = strings.Repeat("c", 64)
	master := b.master(resident)
	if err := os.MkdirAll(filepath.Dir(master), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(master, []byte("resident"), 0600); err != nil {
		t.Fatal(err)
	}
	free := uint64(30_000_000_000)
	b.FreeBytes = func(string) (uint64, error) { return free, nil }
	wanted := Slot{Identity: identity(first)}
	wanted.BaseGeneration = 1
	wanted.ImageDigest = strings.Repeat("b", 40)
	wanted.ContentDigest = strings.Repeat("c", 64)

	if err := b.PrefetchSpare(context.Background(), wanted); !errors.Is(err, ErrCapacity) {
		t.Fatal("speculative prefetch without room", err)
	}
	if !b.HasMaster(resident.Identity) || remote.downloads != 0 {
		t.Fatal("speculative prefetch evicted a resident master or downloaded")
	}
	free = 50_000_000_000
	if err := b.PrefetchSpare(context.Background(), wanted); err != nil {
		t.Fatal(err)
	}
	if !b.HasMaster(wanted.Identity) || !b.HasMaster(resident.Identity) {
		t.Fatal("speculative prefetch did not install beside the resident master")
	}
}

// A listed download may take the room of lineages the server no longer lists
// for this host, but never of a listed lineage or one a job holds.
func TestAPFSSparePrefetchEvictsOnlyUnlistedIdleMasters(t *testing.T) {
	b, _ := newAPFS(t)
	remote := &cancelTransfer{ready: true}
	b.Transfer = remote
	resident := func(scope byte) string {
		slot := Slot{Identity: identity(first)}
		slot.Scope = strings.Repeat(string(scope), 64)
		slot.BaseGeneration = 1
		slot.ImageDigest = strings.Repeat("b", 40)
		slot.ContentDigest = strings.Repeat("c", 64)
		master := b.master(slot)
		if err := os.MkdirAll(filepath.Dir(master), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(master, []byte("resident"), 0600); err != nil {
			t.Fatal(err)
		}
		return master
	}
	listed, unlisted, held := resident('d'), resident('e'), resident('f')
	// Each unlisted master holds 20 GB; the download needs 40 GB.
	b.FreeBytes = func(string) (uint64, error) {
		free := uint64(10_000_000_000)
		for _, master := range []string{unlisted, held} {
			if _, err := os.Stat(master); os.IsNotExist(err) {
				free += 20_000_000_000
			}
		}
		return free, nil
	}
	b.Unlisted = func(scope string) bool { return scope[0] == 'e' || scope[0] == 'f' }
	b.InUse = func(scope string) bool { return scope[0] == 'f' }
	wanted := Slot{Identity: identity(first)}
	wanted.BaseGeneration = 1
	wanted.ImageDigest = strings.Repeat("b", 40)
	wanted.ContentDigest = strings.Repeat("c", 64)

	if err := b.PrefetchSpare(context.Background(), wanted); !errors.Is(err, ErrCapacity) {
		t.Fatal("listed prefetch admitted without room or evicted a held lineage", err)
	}
	if _, err := os.Stat(unlisted); !os.IsNotExist(err) {
		t.Fatal("listed prefetch kept an unlisted idle master while short of room")
	}
	for _, master := range []string{listed, held} {
		if _, err := os.Stat(master); err != nil {
			t.Fatal("listed prefetch evicted a listed or held master", master)
		}
	}

	b.InUse = func(string) bool { return false }
	if err := b.PrefetchSpare(context.Background(), wanted); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(listed); err != nil || !b.HasMaster(wanted.Identity) {
		t.Fatal("listed prefetch did not install beside the listed master")
	}
}

// Pressure eviction takes a lineage the server no longer lists for this host
// before a listed one, even one used less recently.
func TestAPFSPressureEvictsUnlistedBeforeListedMasters(t *testing.T) {
	b, _ := newAPFS(t)
	write := func(scope byte, used time.Time) string {
		slot := Slot{Identity: identity(first)}
		slot.Scope = strings.Repeat(string(scope), 64)
		slot.BaseGeneration = 1
		slot.ImageDigest = strings.Repeat("b", 40)
		slot.ContentDigest = strings.Repeat("c", 64)
		master := b.master(slot)
		if err := os.MkdirAll(filepath.Dir(master), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(master, []byte("resident"), 0600); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(master, used, used); err != nil {
			t.Fatal(err)
		}
		return master
	}
	listed := write('d', time.Now().Add(-48*time.Hour))
	unlisted := write('e', time.Now().Add(-time.Hour))
	b.Unlisted = func(scope string) bool { return scope[0] == 'e' }
	candidates, err := b.evictionOrder(true)
	if err != nil {
		t.Fatal(err)
	}
	if len(candidates) != 2 || candidates[0].path != unlisted || candidates[0].reason != EvictUnlisted || candidates[1].path != listed {
		t.Fatalf("eviction order %+v", candidates)
	}
}

// With UnlistedRetention, an unlisted lineage a job used within it is no longer
// taken first: it falls back to least recently used, behind a listed master
// idle for longer, and a spare prefetch leaves it alone. Jobs land on hosts the
// listing leaves out, and evicting their copies within the hour sent the next
// job of the lineage there cold.
func TestAPFSUnlistedRetentionKeepsRecentlyUsedCopies(t *testing.T) {
	b, _ := newAPFS(t)
	write := func(scope byte, used time.Time) string {
		slot := Slot{Identity: identity(first)}
		slot.Scope = strings.Repeat(string(scope), 64)
		slot.BaseGeneration = 1
		slot.ImageDigest = strings.Repeat("b", 40)
		slot.ContentDigest = strings.Repeat("c", 64)
		master := b.master(slot)
		if err := os.MkdirAll(filepath.Dir(master), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(master, []byte("resident"), 0600); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(master, used, used); err != nil {
			t.Fatal(err)
		}
		return master
	}
	listed := write('d', time.Now().Add(-48*time.Hour))
	recent := write('e', time.Now().Add(-time.Hour))
	stale := write('f', time.Now().Add(-30*time.Hour))
	b.Unlisted = func(scope string) bool { return scope[0] == 'e' || scope[0] == 'f' }
	b.UnlistedRetention = 24 * time.Hour

	candidates, err := b.evictionOrder(true)
	if err != nil {
		t.Fatal(err)
	}
	if len(candidates) != 3 || candidates[0].path != stale || candidates[0].reason != EvictUnlisted ||
		candidates[1].path != listed || candidates[2].path != recent || candidates[2].reason != EvictIdle {
		t.Fatalf("eviction order %+v", candidates)
	}

	// Short of room, a spare prefetch takes the stale unlisted copy and keeps
	// the recently used one.
	b.Transfer = &cancelTransfer{ready: true}
	b.FreeBytes = func(string) (uint64, error) {
		free := uint64(10_000_000_000)
		for _, master := range []string{recent, stale} {
			if _, err := os.Stat(master); os.IsNotExist(err) {
				free += 20_000_000_000
			}
		}
		return free, nil
	}
	wanted := Slot{Identity: identity(first)}
	wanted.BaseGeneration = 1
	wanted.ImageDigest = strings.Repeat("b", 40)
	wanted.ContentDigest = strings.Repeat("c", 64)
	if err := b.PrefetchSpare(context.Background(), wanted); !errors.Is(err, ErrCapacity) {
		t.Fatal("spare prefetch admitted without room", err)
	}
	if _, err := os.Stat(stale); !os.IsNotExist(err) {
		t.Fatal("spare prefetch kept an unlisted copy idle past the retention")
	}
	if _, err := os.Stat(recent); err != nil {
		t.Fatal("spare prefetch evicted an unlisted copy used within the retention")
	}
}

// A download keeps its archive beside the restored image, so a prefetch is
// admitted with room for both at the volume's own size.
func TestAPFSPrefetchAdmissionFollowsVolumeSize(t *testing.T) {
	b, _ := newAPFS(t)
	remote := &cancelTransfer{ready: true}
	b.Transfer = remote
	slot := func(generation, size int64) Slot {
		s := Slot{Identity: identity(first)}
		s.BaseGeneration = generation
		s.VolumeBytes = size
		s.ImageDigest = strings.Repeat("b", 40)
		s.ContentDigest = strings.Repeat("c", 64)
		return s
	}
	free := uint64(25_000_000_000)
	b.FreeBytes = func(string) (uint64, error) { return free, nil }
	if err := b.PrefetchSpare(context.Background(), slot(1, 10_000_000_000)); err != nil {
		t.Fatalf("a 10 GB volume's prefetch needs 20 GB, not a fixed 40 GB: %v", err)
	}
	free = 60_000_000_000
	if err := b.PrefetchSpare(context.Background(), slot(2, 50_000_000_000)); !errors.Is(err, ErrCapacity) {
		t.Fatalf("a 50 GB volume's prefetch ignored its archive headroom: %v", err)
	}
	var reclaimed uint64
	b.Reclaim = func(_ context.Context, minimum uint64) error {
		reclaimed, free = minimum, minimum
		return nil
	}
	if err := b.Prefetch(context.Background(), slot(2, 50_000_000_000)); err != nil {
		t.Fatal(err)
	}
	if reclaimed != 100_000_000_000 || remote.downloads != 2 {
		t.Fatalf("requested prefetch reclaimed %d bytes for a 50 GB volume", reclaimed)
	}
}

func TestAPFSCheckoutSeedsFromTheHostMasterAndNeverFormats(t *testing.T) {
	b, _ := newAPFS(t)
	b.Create = func(context.Context, string, int64) error { t.Fatal("a checkout must never start empty"); return nil }
	b.Seed = func(_ context.Context, slot Slot, dst string) error {
		if slot.Kind != KindCheckout || slot.Generation != 3 {
			t.Fatalf("unexpected seed request %+v", slot.Identity)
		}
		return os.WriteFile(dst, []byte("checkout"), 0600)
	}
	slot := Slot{Identity: identity(first), PodUID: "pod"}
	slot.Kind, slot.Generation = KindCheckout, 3
	path := apfsPath(t, b, slot)
	if err := b.Attach(context.Background(), slot, path); err != nil {
		t.Fatal(err)
	}
	if data, err := os.ReadFile(filepath.Join(path, "cache.sparseimage")); err != nil || string(data) != "checkout" {
		t.Fatalf("exposed %q, %v", data, err)
	}
}

func TestAPFSCheckoutWithoutSeedFailsInsteadOfFormatting(t *testing.T) {
	b, _ := newAPFS(t)
	b.Create = func(context.Context, string, int64) error { t.Fatal("a checkout must never start empty"); return nil }
	slot := Slot{Identity: identity(first), PodUID: "pod"}
	slot.Kind = KindCheckout
	if err := b.Attach(context.Background(), slot, apfsPath(t, b, slot)); err == nil {
		t.Fatal("expected an error without a seed")
	}
}

func TestCheckoutIdentitiesNeverPublishOrCarryHeads(t *testing.T) {
	checkout := identity(first)
	checkout.Kind, checkout.CanPublish = KindCheckout, false
	if !valid(checkout, "pod", "uid", DefaultMaxVolumeBytes) {
		t.Fatal("a checkout identity is valid")
	}
	publishing := checkout
	publishing.CanPublish = true
	headed := checkout
	headed.BaseGeneration, headed.ImageDigest, headed.ContentDigest = 1, strings.Repeat("b", 40), strings.Repeat("c", 64)
	unknown := identity(first)
	unknown.Kind = "other"
	custom := identity(first)
	custom.Generation = 2
	for _, invalid := range []Identity{publishing, headed, unknown, custom} {
		if valid(invalid, "pod", "uid", DefaultMaxVolumeBytes) {
			t.Fatalf("accepted %+v", invalid)
		}
	}
}

func TestAPFSCheckoutCloneAdmitsOnItsGrowthBudget(t *testing.T) {
	for _, tc := range []struct {
		name         string
		free         uint64
		wantCapacity bool
	}{
		{name: "growth budget fits", free: CheckoutGrowthBytes},
		{name: "growth budget does not fit", free: CheckoutGrowthBytes - 1, wantCapacity: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			b, _ := newAPFS(t)
			b.FreeBytes = func(string) (uint64, error) { return tc.free, nil }
			b.Seed = func(_ context.Context, _ Slot, dst string) error { return os.WriteFile(dst, []byte("checkout"), 0600) }
			slot := Slot{Identity: identity(first), PodUID: "pod"}
			slot.Kind, slot.Generation = KindCheckout, 3
			err := b.Attach(context.Background(), slot, apfsPath(t, b, slot))
			if tc.wantCapacity {
				if !errors.Is(err, ErrCapacity) {
					t.Fatalf("expected capacity rejection, got %v", err)
				}
			} else if err != nil {
				t.Fatal(err)
			}
		})
	}
}

type testDisks struct {
	attached map[string]string
	released bool
}

func (d *testDisks) Attach(_ context.Context, slot Slot, image string) error {
	d.attached[slot.ID] = image
	return nil
}
func (d *testDisks) Released(Slot) bool { return d.released }

// An ASIF volume is a hot-plugged disk, never an image in the share, but it is
// published, installed and cloned as any master, so it persists across hosts
// and admission evicts it like the others.
func TestAPFSDiskVolumesPublishOnlyOnceReleased(t *testing.T) {
	b, remote := newAPFS(t)
	disks := &testDisks{attached: map[string]string{}}
	b.Disks = disks
	b.Create = func(context.Context, string, int64) error {
		t.Fatal("formatted a sparse image for a disk volume")
		return nil
	}
	b.Verify = func(string) (int64, error) { t.Fatal("verified a disk volume as a sparse image"); return 0, nil }
	b.CreateDisk = func(_ context.Context, _ Slot, path string, _ int64) error {
		return os.WriteFile(path, []byte("empty ASIF"), 0600)
	}
	b.VerifyDisk = func(string) (int64, error) { return 1 << 40, nil }
	b.Grow = func(context.Context, string, int64) error {
		t.Fatal("resized a disk volume as a sparse image")
		return nil
	}
	var grown int64
	b.GrowDisk = func(_ context.Context, _ string, bytes int64) error { grown = bytes; return nil }
	slot := Slot{Identity: identity(first), PodUID: "pod"}
	slot.Format = FormatASIF
	path := apfsPath(t, b, slot)
	if err := b.Attach(context.Background(), slot, path); err != nil {
		t.Fatal(err)
	}
	if disks.attached[slot.ID] != b.image(slot) {
		t.Fatalf("attached %q, want the private image", disks.attached[slot.ID])
	}
	if _, err := os.Lstat(filepath.Join(path, SharedImageName)); !os.IsNotExist(err) {
		t.Fatal("disk volume exposed in the share")
	}
	if err := os.WriteFile(b.image(slot), []byte("job's writes"), 0600); err != nil {
		t.Fatal(err)
	}
	detached(t, path, slot.ID)
	if err := b.Seal(slot, path); !errors.Is(err, ErrUnreleased) || !errors.Is(err, ErrPoisoned) {
		t.Fatalf("sealed an unreleased disk: %v", err)
	}
	if remote.uploads != 0 {
		t.Fatal("uploaded an unreleased disk")
	}
	disks.released = true
	if err := b.Seal(slot, path); err != nil {
		t.Fatal(err)
	}
	masters, _ := filepath.Glob(filepath.Join(b.Root, "masters", "*", "*.img"))
	if remote.uploads != 1 || len(masters) != 1 {
		t.Fatal(remote.uploads, masters)
	}
	next := slot
	next.ID, next.PodUID, next.BaseGeneration = second, "next", 1
	next.ImageDigest = strings.Repeat("b", 40)
	next.ContentDigest = strings.TrimSuffix(strings.SplitN(filepath.Base(masters[0]), "-", 2)[1], ".img")
	next.VolumeBytes = 50_000_000_000
	if err := b.Attach(context.Background(), next, apfsPath(t, b, next)); err != nil {
		t.Fatal(err)
	}
	if data, _ := os.ReadFile(disks.attached[second]); string(data) != "job's writes" {
		t.Fatalf("next job got %q", data)
	}
	if grown != next.VolumeBytes {
		t.Fatal("disk copy not grown to its allocated size", grown)
	}
}

func TestAPFSDiskVolumesNeedAHostThatAttachesDisks(t *testing.T) {
	b, _ := newAPFS(t)
	slot := Slot{Identity: identity(first), PodUID: "pod"}
	slot.Format = FormatASIF
	if err := b.Attach(context.Background(), slot, apfsPath(t, b, slot)); err == nil {
		t.Fatal("attached a disk volume without a disk attacher")
	}
}
