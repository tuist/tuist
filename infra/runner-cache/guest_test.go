package cachevolumes

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func guestSlot(id string) Slot {
	identity := identity(id)
	identity.Mount = MountGuest
	return Slot{Identity: identity, PodUID: "p"}
}

func writeVolumeReport(t *testing.T, path string, report any) {
	t.Helper()
	writeDockerReport(t, path, report)
	if err := os.Rename(filepath.Join(path, DockerReportName), filepath.Join(path, VolumeReportName)); err != nil {
		t.Fatal(err)
	}
}

func TestGuestVolumeAttachExposesTheUnmountedImage(t *testing.T) {
	b, _ := newLocal(t)
	b.Mount = func(string, string) error { t.Fatal("host mounted a guest volume"); return nil }
	var formatted []string
	run := b.Run
	b.Run = func(ctx context.Context, name string, args ...string) ([]byte, error) {
		if name == "losetup" || name == "resize2fs" {
			t.Fatalf("host ran %s on a guest volume", name)
		}
		if name == "mkfs.ext4" {
			formatted = args
		}
		return run(ctx, name, args...)
	}
	slot := guestSlot(first)
	path := attachDocker(t, b, slot)
	if !sameFile(b.image(slot), filepath.Join(path, VolumeImageName)) {
		t.Fatal("pod directory does not expose the branch image")
	}
	if info, err := os.Lstat(filepath.Join(path, VolumeRootName)); err != nil || !info.IsDir() {
		t.Fatalf("no directory for the guest to bind the volume at: %v", err)
	}
	if marker, err := os.ReadFile(filepath.Join(path, ".tuist-volume")); err != nil || string(marker) != slot.ID {
		t.Fatalf("marker %q, %v", marker, err)
	}
	// The guest's kernel would otherwise zero inode tables through virtio-fs.
	if !strings.Contains(strings.Join(formatted, " "), "lazy_itable_init=0,lazy_journal_init=0") {
		t.Fatalf("empty volume formatted with %v", formatted)
	}
	if err := b.Attach(context.Background(), slot, path); err != nil {
		t.Fatalf("retried attach: %v", err)
	}
	if _, _, err := b.Measure(slot, path); err == nil {
		t.Fatal("measured a guest volume before the guest reported its usage")
	}
	writeVolumeReport(t, path, VolumeReport{Clean: true, Changed: true, UsedBytes: 300, CapacityBytes: 1000})
	if used, capacity, err := b.Measure(slot, path); err != nil || used != 300 || capacity != 1000 {
		t.Fatalf("measured %d of %d, %v", used, capacity, err)
	}
}

func TestGuestVolumeSealPublishesACleanChangedVolumeWithItsPaths(t *testing.T) {
	b, remote := newLocal(t)
	slot := guestSlot(first)
	path := attachDocker(t, b, slot)
	writeSuperblock(t, b.image(slot), 1, 0, 0)
	writeVolumeReport(t, path, VolumeReport{Clean: true, Changed: true, UsedBytes: 300, CapacityBytes: 1000})
	sum := sha256.Sum256([]byte("~/.gradle/caches"))
	manifest := `{"version":1,"paths":{"~/.gradle/caches":"` + hex.EncodeToString(sum[:]) + `","~/.gradle/wrapper":"data"}}`
	if err := os.WriteFile(filepath.Join(path, ".tuist-paths"), []byte(manifest), 0644); err != nil {
		t.Fatal(err)
	}
	if err := b.Seal(slot, path); err != nil {
		t.Fatal(err)
	}
	if remote.uploads != 1 || len(remote.paths) != 1 || remote.paths[0] != `["~/.gradle/caches","~/.gradle/wrapper"]` {
		t.Fatalf("uploads = %d, paths = %q", remote.uploads, remote.paths)
	}
	masters, _ := filepath.Glob(filepath.Join(b.Root, "masters", slot.Scope, "*.img"))
	if len(masters) != 1 {
		t.Fatalf("masters = %v", masters)
	}
	if err := b.Keep(slot, path); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("kept branch left the pod directory behind")
	}
	if _, err := os.Stat(b.image(slot)); !os.IsNotExist(err) {
		t.Fatal("kept branch left its image behind")
	}
}

func TestGuestVolumeSealWithholdsWhatTheHostCannotTrust(t *testing.T) {
	clean := func(t *testing.T, b *LocalImages, slot Slot, _ string) { writeSuperblock(t, b.image(slot), 1, 0, 0) }
	changed := VolumeReport{Clean: true, Changed: true, UsedBytes: 300, CapacityBytes: 1000}
	for name, test := range map[string]struct {
		report  any
		prepare func(t *testing.T, b *LocalImages, slot Slot, path string)
		want    error
	}{
		"no teardown report": {prepare: clean, want: ErrWithheld},
		"unclean teardown":   {report: VolumeReport{Changed: true, UsedBytes: 300, CapacityBytes: 1000}, prepare: clean, want: ErrWithheld},
		"invalid usage":      {report: VolumeReport{Clean: true, Changed: true, UsedBytes: 2000, CapacityBytes: 1000}, prepare: clean, want: ErrWithheld},
		"unchanged":          {report: VolumeReport{Clean: true, UsedBytes: 300, CapacityBytes: 1000}, prepare: clean, want: ErrUnchanged},
		"full":               {report: VolumeReport{Clean: true, Changed: true, UsedBytes: 990, CapacityBytes: 1000}, prepare: clean, want: ErrFull},
		"journal needs recovery": {
			report:  changed,
			prepare: func(t *testing.T, b *LocalImages, slot Slot, _ string) { writeSuperblock(t, b.image(slot), 1, 0x4, 0) },
			want:    ErrPoisoned,
		},
		"filesystem errors": {
			report:  changed,
			prepare: func(t *testing.T, b *LocalImages, slot Slot, _ string) { writeSuperblock(t, b.image(slot), 1, 0, 3) },
			want:    ErrPoisoned,
		},
		"image replaced in the pod directory": {
			report: changed,
			prepare: func(t *testing.T, b *LocalImages, slot Slot, path string) {
				writeSuperblock(t, b.image(slot), 1, 0, 0)
				link := filepath.Join(path, VolumeImageName)
				if err := os.Rename(link, link+".aside"); err != nil {
					t.Fatal(err)
				}
				writeSuperblock(t, link, 1, 0, 0)
			},
			want: ErrPoisoned,
		},
	} {
		t.Run(name, func(t *testing.T) {
			b, remote := newLocal(t)
			slot := guestSlot(first)
			path := attachDocker(t, b, slot)
			if test.report != nil {
				writeVolumeReport(t, path, test.report)
			}
			test.prepare(t, b, slot, path)
			if err := b.Seal(slot, path); !errors.Is(err, test.want) {
				t.Fatalf("seal = %v, want %v", err, test.want)
			}
			if remote.uploads != 0 {
				t.Fatal("published a withheld volume")
			}
		})
	}
}

func TestGuestVolumeDeleteRemovesTheBranchAndItsDirectory(t *testing.T) {
	b, _ := newLocal(t)
	slot := guestSlot(first)
	path := attachDocker(t, b, slot)
	writeVolumeReport(t, path, VolumeReport{Clean: true, CapacityBytes: 1})
	if err := b.Delete(slot, path); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("pod directory survived deletion")
	}
	if _, err := os.Stat(b.image(slot)); !os.IsNotExist(err) {
		t.Fatal("branch image survived deletion")
	}
}

func TestOnlyCustomVolumesMountInTheGuest(t *testing.T) {
	for name, identity := range map[string]Identity{
		"checkout": {Kind: KindCheckout, Mount: MountGuest},
		"docker":   {Kind: KindDocker, Mount: MountGuest},
		"asif":     {Format: FormatASIF, Mount: MountGuest},
		"unknown":  {Mount: "host"},
	} {
		if validKind(identity) {
			t.Errorf("%s accepted a guest mount", name)
		}
	}
	if !validKind(Identity{Mount: MountGuest}) {
		t.Error("custom volume refused a guest mount")
	}
}

// A guest writes its pod's directory over virtio-fs, so it can plant a link
// where the host is about to expose a volume. Any link there must refuse the
// attach: following one put the branch's hard link and the marker into the
// cache root, where teardown (which removes only the link) left them holding
// disk.
func TestExposedVolumeRefusesALinkAtItsDirectory(t *testing.T) {
	for _, target := range []string{"../../masters", ".", "elsewhere"} {
		for name, slot := range map[string]Slot{"guest": guestSlot(first), "docker": dockerSlot(first)} {
			t.Run(name+" to "+target, func(t *testing.T) {
				b, _ := newLocal(t)
				store, err := Open(b.Root, b)
				if err != nil {
					t.Fatal(err)
				}
				defer store.Close()
				pod := filepath.Join(b.Root, "pods", "p")
				if err := os.MkdirAll(filepath.Join(pod, "elsewhere"), 0755); err != nil {
					t.Fatal(err)
				}
				if err := os.Symlink(target, filepath.Join(pod, slot.Scope)); err != nil {
					t.Fatal(err)
				}
				if _, err := store.Acquire(context.Background(), slot.Identity, "job", "p"); err == nil {
					t.Fatal("attached through a link at the volume's directory")
				}
				for _, dir := range []string{filepath.Join(b.Root, "masters"), pod, filepath.Join(pod, "elsewhere")} {
					entries, err := os.ReadDir(dir)
					if err != nil {
						t.Fatal(err)
					}
					for _, entry := range entries {
						if entry.Name() != "elsewhere" && entry.Name() != slot.Scope {
							t.Errorf("host wrote %s into %s", entry.Name(), dir)
						}
					}
				}
			})
		}
	}
}

func TestDockerMergeOfferRefusesALinkAtItsDirectory(t *testing.T) {
	head := savedDockerHead(3)
	b, _ := newLocal(t)
	slot := dockerSlot(first)
	path := attachDocker(t, b, slot)
	writeDockerHeadMaster(t, b, slot, head)
	if err := os.RemoveAll(path); err != nil {
		t.Fatal(err)
	}
	outside := t.TempDir()
	if err := os.Symlink(outside, path); err != nil {
		t.Fatal(err)
	}
	if err := b.ExposeDockerHead(context.Background(), slot, path, head); err == nil {
		t.Fatal("offered the head through a link at the volume's directory")
	}
	if entries, _ := os.ReadDir(outside); len(entries) > 0 {
		t.Fatalf("host wrote %v through the link", entries)
	}
}
