package cachevolumes

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestAPFSMountsAnOlderGenerationWhenItsBaseIsNotLocal(t *testing.T) {
	b, _ := newAPFS(t)
	remote := &headTransfer{heads: map[string]Identity{}, errs: map[string]error{}}
	b.Transfer = remote
	scope := strings.Repeat("a", 64)
	installMaster(t, &b.LocalImages, first, scope, 1, time.Now())
	installMaster(t, &b.LocalImages, first, scope, 4, time.Now())
	if err := os.WriteFile(b.master(installMaster(t, &b.LocalImages, first, scope, 2, time.Now())), []byte("generation 2"), 0600); err != nil {
		t.Fatal(err)
	}
	slot := Slot{Identity: identity(second), PodUID: "pod"}
	slot.BaseGeneration, slot.ImageDigest, slot.ContentDigest = head(3).BaseGeneration, head(3).ImageDigest, head(3).ContentDigest

	if err := b.Attach(context.Background(), slot, apfsPath(t, b, slot)); err != nil {
		t.Fatal(err)
	}
	if len(remote.downloads()) != 0 {
		t.Fatal("downloaded the base inside the job's budget instead of mounting an older master")
	}
	if data, _ := os.ReadFile(filepath.Join(apfsPath(t, b, slot), SharedImageName)); string(data) != "generation 2" {
		t.Fatalf("cloned %q, want the newest older generation", data)
	}
	if got := b.MountedGeneration(slot); got != 2 {
		t.Fatalf("mounted generation = %d, want 2", got)
	}
	if err := b.Delete(slot, apfsPath(t, b, slot)); err != nil {
		t.Fatal(err)
	}
	if exists(b.image(slot) + ".base") {
		t.Fatal("left the mounted generation behind")
	}
}

func TestAPFSStartsEmptyWhenOnlyAnotherLineageIsLocal(t *testing.T) {
	b, _ := newAPFS(t)
	remote := &headTransfer{heads: map[string]Identity{}, errs: map[string]error{}}
	b.Transfer = remote
	installMaster(t, &b.LocalImages, first, strings.Repeat("b", 64), 1, time.Now())
	slot := Slot{Identity: identity(second), PodUID: "pod"}
	slot.BaseGeneration, slot.ImageDigest, slot.ContentDigest = head(3).BaseGeneration, head(3).ImageDigest, head(3).ContentDigest

	if err := b.Attach(context.Background(), slot, apfsPath(t, b, slot)); err != nil {
		t.Fatal(err)
	}
	if len(remote.downloads()) != 0 || b.MountedGeneration(slot) != 0 || !b.Cold(slot) {
		t.Fatal("did not start empty", remote.downloads(), b.MountedGeneration(slot))
	}
	if got := b.ColdReason(slot); got != ColdNotOnHost {
		t.Fatalf("cold reason = %q, want %q", got, ColdNotOnHost)
	}
}

func TestStoreRecordsTheGenerationAJobActuallyMounted(t *testing.T) {
	b, _ := newAPFS(t)
	b.Transfer = &headTransfer{heads: map[string]Identity{}, errs: map[string]error{}}
	installMaster(t, &b.LocalImages, first, strings.Repeat("a", 64), 1, time.Now())
	store, err := Open(b.Root, b)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	id := identity(second)
	id.BaseGeneration, id.ImageDigest, id.ContentDigest = head(2).BaseGeneration, head(2).ImageDigest, head(2).ContentDigest
	if _, err := store.Acquire(context.Background(), id, "job", "pod"); err != nil {
		t.Fatal(err)
	}
	slots, err := store.Snapshot()
	if err != nil {
		t.Fatal(err)
	}
	if len(slots) != 1 || slots[0].MountedGeneration != 1 {
		t.Fatalf("journal = %+v", slots)
	}
}

func TestReplaceKeepsAStaleMasterUntilItsSuccessorIsLocal(t *testing.T) {
	b, remote := newRefreshing(t)
	b.RefreshWithin = 0
	scope := strings.Repeat("a", 64)
	stale := installMaster(t, b, first, scope, 1, time.Now())
	remote.heads[scope] = head(2)
	var asked []Identity
	queued := true
	b.Replace = func(next Identity) bool {
		asked = append(asked, next)
		return queued
	}

	if err := b.Maintain(); err != nil {
		t.Fatal(err)
	}
	if !exists(b.master(stale)) || len(asked) != 1 || asked[0].BaseGeneration != 2 || asked[0].ID != first || asked[0].ContentDigest != head(2).ContentDigest {
		t.Fatal("stale master was not kept while its successor downloads", asked)
	}
	if len(remote.downloads()) != 0 {
		t.Fatal("maintenance downloaded in the foreground")
	}

	installMaster(t, b, first, scope, 2, time.Now())
	if err := b.Maintain(); err != nil {
		t.Fatal(err)
	}
	if exists(b.master(stale)) {
		t.Fatal("stale master outlived its local successor")
	}

	// A full queue leaves the master as the lineage's older copy and asks again
	// on the next pass.
	other := installMaster(t, b, second, strings.Repeat("b", 64), 1, time.Now())
	remote.heads[other.Scope] = head(2)
	queued = false
	asked = nil
	for range 2 {
		if err := b.Maintain(); err != nil {
			t.Fatal(err)
		}
	}
	if !exists(b.master(other)) || len(asked) != 2 {
		t.Fatal("dropped a stale master whose successor could not be queued, or did not ask again", asked)
	}

	// A master no job used in the last day stays for a job to mount, without
	// fetching its successor, until it expires.
	idle := installMaster(t, b, third, strings.Repeat("c", 64), 1, time.Now().Add(-25*time.Hour))
	remote.heads[idle.Scope] = head(2)
	queued = true
	asked = nil
	if err := b.Maintain(); err != nil {
		t.Fatal(err)
	}
	if !exists(b.master(idle)) || len(asked) != 1 || asked[0].ID != second {
		t.Fatal("removed an idle stale master, or fetched its successor", asked)
	}
	slot := idle
	slot.ID, slot.PodUID = "job", "pod"
	slot.BaseGeneration, slot.ImageDigest, slot.ContentDigest = head(2).BaseGeneration, head(2).ImageDigest, head(2).ContentDigest
	if older, generation := b.olderMaster(slot); older != b.master(idle) || generation != 1 {
		t.Fatal("a job of the lineage would not mount the kept copy", older, generation)
	}

	expired := installMaster(t, b, fourth, strings.Repeat("d", 64), 1, time.Now().Add(-8*24*time.Hour))
	remote.heads[expired.Scope] = head(2)
	if err := b.Maintain(); err != nil {
		t.Fatal(err)
	}
	if exists(b.master(expired)) {
		t.Fatal("kept a stale master past expiry")
	}
}

// macOS replaces superseded masters through its prefetch queue. A successor
// that queue installs must not be followed again until a job clones it, or
// every host that used a lineage once downloads each generation it publishes.
func TestReplaceFollowsALineageOnceUntilAJobClonesIt(t *testing.T) {
	b, remote := newRefreshing(t)
	b.RefreshWithin = 0
	b.Replace = func(next Identity) bool {
		go func() { _ = b.PrefetchSpare(context.Background(), Slot{Identity: next}) }()
		return true
	}
	scope := strings.Repeat("a", 64)
	usedAt := time.Now().Add(-10 * time.Minute).Truncate(time.Second)
	stale := installMaster(t, b, first, scope, 1, usedAt)
	at := func(generation int64) Slot {
		slot := stale
		slot.BaseGeneration, slot.ImageDigest, slot.ContentDigest = generation, head(generation).ImageDigest, head(generation).ContentDigest
		return slot
	}

	remote.heads[scope] = head(2)
	if err := b.Maintain(); err != nil {
		t.Fatal(err)
	}
	eventually(t, func() bool { return exists(b.master(at(2))) })
	if info, err := os.Stat(b.master(at(2))); err != nil || !info.ModTime().Equal(usedAt) {
		t.Fatal("successor does not carry the stale master's last use", info.ModTime(), err)
	}
	if err := b.Maintain(); err != nil {
		t.Fatal(err)
	}
	if exists(b.master(stale)) {
		t.Fatal("stale master outlived its local successor")
	}

	before := len(remote.downloads())
	remote.heads[scope] = head(3)
	if err := b.Maintain(); err != nil {
		t.Fatal(err)
	}
	time.Sleep(50 * time.Millisecond)
	if len(remote.downloads()) != before || !exists(b.master(at(2))) {
		t.Fatal("followed a master no job cloned, or removed it", remote.downloads())
	}

	markUsed(b.master(at(2)))
	if err := b.Maintain(); err != nil {
		t.Fatal(err)
	}
	eventually(t, func() bool { return exists(b.master(at(3))) })
	if len(remote.downloads()) != before+1 {
		t.Fatal("downloads", remote.downloads())
	}
}

func TestLocalMountsAnOlderGenerationWhenItsBaseIsNotLocal(t *testing.T) {
	b, _ := newLocal(t)
	unmountEmpties(b)
	remote := &headTransfer{heads: map[string]Identity{}, errs: map[string]error{}}
	b.Transfer = remote
	scope := strings.Repeat("a", 64)
	installMaster(t, b, first, scope, 1, time.Now())
	installMaster(t, b, first, scope, 4, time.Now())
	if err := os.WriteFile(b.master(installMaster(t, b, first, scope, 2, time.Now())), []byte("generation 2"), 0600); err != nil {
		t.Fatal(err)
	}
	slot := Slot{Identity: identity(second), PodUID: "pod"}
	slot.BaseGeneration, slot.ImageDigest, slot.ContentDigest = head(3).BaseGeneration, head(3).ImageDigest, head(3).ContentDigest
	path := t.TempDir()

	if err := b.Attach(context.Background(), slot, path); err != nil {
		t.Fatal(err)
	}
	if len(remote.downloads()) != 0 {
		t.Fatal("downloaded the base inside the job's budget instead of mounting an older master")
	}
	if data, _ := os.ReadFile(b.image(slot)); string(data) != "generation 2" {
		t.Fatalf("cloned %q, want the newest older generation", data)
	}
	if b.MountedGeneration(slot) != 2 || b.Cold(slot) {
		t.Fatalf("mounted generation = %d, want 2", b.MountedGeneration(slot))
	}
	if err := b.Delete(slot, path); err != nil {
		t.Fatal(err)
	}
	if exists(b.image(slot) + ".base") {
		t.Fatal("left the mounted generation behind")
	}
}

func TestLocalPublishesChangesOnTopOfAnOlderGeneration(t *testing.T) {
	b, remote := newLocal(t)
	remote.generation = 3
	installMaster(t, b, first, strings.Repeat("a", 64), 1, time.Now())
	slot := warmSlot(second, "pod")
	slot.BaseGeneration, slot.ImageDigest, slot.ContentDigest = head(2).BaseGeneration, head(2).ImageDigest, head(2).ContentDigest
	path := t.TempDir()
	if err := b.Attach(context.Background(), slot, path); err != nil {
		t.Fatal(err)
	}
	jobWrote(t, path)

	if err := b.Seal(slot, path); err != nil {
		t.Fatal(err)
	}
	if remote.uploads != 1 {
		t.Fatalf("uploads = %d, want 1", remote.uploads)
	}
}

func TestLocalNeverKeepsAnUnchangedOlderGenerationAsItsBaseMaster(t *testing.T) {
	b, remote := newLocal(t)
	installMaster(t, b, first, strings.Repeat("a", 64), 1, time.Now())
	slot := warmSlot(second, "pod")
	slot.BaseGeneration, slot.ImageDigest, slot.ContentDigest = head(2).BaseGeneration, head(2).ImageDigest, head(2).ContentDigest
	path := t.TempDir()
	if err := b.Attach(context.Background(), slot, path); err != nil {
		t.Fatal(err)
	}

	if err := b.Seal(slot, path); !errors.Is(err, ErrUnchanged) {
		t.Fatal(err)
	}
	if remote.uploads != 0 || b.HasMaster(slot.Identity) {
		t.Fatal("generation 1's content became generation 2's master")
	}
}

func TestLinuxStoreRecordsTheGenerationAJobActuallyMounted(t *testing.T) {
	b, remote := newLocal(t)
	installMaster(t, b, first, strings.Repeat("a", 64), 1, time.Now())
	store, err := Open(b.Root, b)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	id := identity(second)
	id.BaseGeneration, id.ImageDigest, id.ContentDigest = head(2).BaseGeneration, head(2).ImageDigest, head(2).ContentDigest
	warm, err := store.Acquire(context.Background(), id, "job", "pod")
	if err != nil {
		t.Fatal(err)
	}
	slots, err := store.Snapshot()
	if err != nil {
		t.Fatal(err)
	}
	if !warm || remote.downloads != 0 || len(slots) != 1 || slots[0].MountedGeneration != 1 {
		t.Fatalf("warm = %v, journal = %+v", warm, slots)
	}
}
