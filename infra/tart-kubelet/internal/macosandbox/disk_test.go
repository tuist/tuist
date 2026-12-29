package macosandbox

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
	"k8s.io/apimachinery/pkg/types"
)

func TestDiskAdmissionIncludesEvictedDisksAndCheckpointReplacement(t *testing.T) {
	const gib = uint64(1024 * 1024 * 1024)
	vms := []tart.VM{{Name: "sbx-a", Disk: 100, Memory: 24576}, {Name: "sbx-b", Disk: 100, Memory: 24576}}
	if err := diskRoom(vms, 0, 1024*gib, 100*gib, 24576, 0); err != nil {
		t.Fatal(err)
	}
	if diskRoom(vms, 0, 512*gib, 100*gib, 24576, 0) == nil {
		t.Fatal("writable roots exceeded half-disk ceiling")
	}
	if diskRoom(vms, 0, 1024*gib, 67*gib, 24576, 0) == nil {
		t.Fatal("checkpoint replacement spent CI disk reserve")
	}
	// A VM not cloned yet counts against the same half-disk budget.
	if diskRoom(vms, 0, 1024*gib, 100*gib, 24576, 400*gib) == nil {
		t.Fatal("a clone past the half-disk ceiling admitted")
	}
	// So do the disk snapshots the host holds.
	if diskRoom(vms, 400*gib, 1024*gib, 100*gib, 24576, 0) == nil {
		t.Fatal("snapshots past the half-disk ceiling admitted")
	}
	vms[0].Disk = 0
	if diskRoom(vms, 0, 1024*gib, 100*gib, 24576, 0) == nil {
		t.Fatal("unknown logical disk admitted")
	}
}

// A stacked image the CI store cached through a rack mirror is seeded under
// the upstream name with exactly the disk files its manifest names, and a CI
// store missing one of them leaves no record behind.
func TestSeedImageClonesTheCIStoresCachedStackedImage(t *testing.T) {
	clone := cloneFile
	t.Cleanup(func() { cloneFile = clone })
	cloneFile = func(src, dst string) error {
		info, err := os.Stat(src)
		if err != nil {
			return err
		}
		if info.IsDir() {
			return os.CopyFS(dst, os.DirFS(src))
		}
		data, err := os.ReadFile(src)
		if err != nil {
			return err
		}
		return os.WriteFile(dst, data, 0600)
	}

	write := func(path, data string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
	}
	base, overlay, unrelated := strings.Repeat("b", 64), strings.Repeat("c", 64), strings.Repeat("d", 64)
	digest := "sha256:" + strings.Repeat("a", 64)
	image := "ghcr.io/tuist/tuist-runner@" + digest
	manifest := `{"layers":[{"mediaType":"application/vnd.cirruslabs.tart.config.v1"},` +
		`{"annotations":{"` + tartContentDigestAnnotation + `":"sha256:` + base + `"}},{},` +
		`{"annotations":{"` + tartContentDigestAnnotation + `":"sha256:` + overlay + `"}}]}`

	ci := t.TempDir()
	record := filepath.Join(ci, "cache", "OCIs", "10.0.0.5%3A5000", "tuist", "tuist-runner", digest)
	write(filepath.Join(record, "config.json"), "config")
	write(filepath.Join(record, "nvram.bin"), "nvram")
	write(filepath.Join(record, "manifest.json"), manifest)
	content := filepath.Join(ci, "cache", "content")
	write(filepath.Join(content, ".gc.lock"), "")
	write(filepath.Join(content, "sha256", base), "base disk")
	write(filepath.Join(content, "sha256", unrelated), "another image")

	store := t.TempDir()
	if err := seedImage(context.Background(), ci, store, image); err == nil {
		t.Fatal("seeded an image whose overlay the CI store lacks")
	}
	seeded := filepath.Join(store, "cache", "OCIs", "ghcr.io", "tuist", "tuist-runner", digest)
	if _, err := os.Stat(seeded); !os.IsNotExist(err) {
		t.Fatalf("record published without its disk files: %v", err)
	}

	write(filepath.Join(content, "sha256", overlay), "overlay")
	t.Run("cancellation while CI holds the content lock", func(t *testing.T) {
		lock, err := os.OpenFile(filepath.Join(content, ".gc.lock"), os.O_RDWR, 0)
		if err != nil {
			t.Fatal(err)
		}
		defer lock.Close()
		if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX); err != nil {
			t.Fatal(err)
		}
		blockedStore := t.TempDir()
		binary := filepath.Join(blockedStore, "tart")
		write(binary, "#!/bin/sh\necho '[]'\n")
		if err := os.Chmod(binary, 0700); err != nil {
			t.Fatal(err)
		}
		ctx, cancel := context.WithTimeout(context.Background(), 200*time.Millisecond)
		defer cancel()
		done := make(chan error, 1)
		go func() {
			done <- ensureImage(ctx, &tart.Client{Binary: binary, HomeDir: blockedStore}, ci, ImageMirrors{}, image, "")
		}()
		select {
		case err := <-done:
			if !errors.Is(err, context.DeadlineExceeded) {
				t.Fatalf("preparation did not preserve cancellation: %v", err)
			}
		case <-time.After(2 * time.Second):
			_ = syscall.Flock(int(lock.Fd()), syscall.LOCK_UN)
			<-done
			t.Fatal("cancelled preparation waited for CI to release its content lock")
		}
		if _, err := os.Stat(filepath.Join(blockedStore, "cache")); !os.IsNotExist(err) {
			t.Fatalf("cancelled preparation installed image files: %v", err)
		}
	})
	t.Run("cancellation before publishing a clone", func(t *testing.T) {
		ctx, cancel := context.WithCancel(context.Background())
		defer cancel()
		copy := cloneFile
		cloneFile = func(src, dst string) error {
			err := copy(src, dst)
			cancel()
			return err
		}
		defer func() { cloneFile = copy }()
		cancelledStore := t.TempDir()
		if err := seedImage(ctx, ci, cancelledStore, image); !errors.Is(err, context.Canceled) {
			t.Fatalf("cancelled seeding published an image: %v", err)
		}
		entries, err := os.ReadDir(filepath.Join(cancelledStore, "cache", "content", "sha256"))
		if err != nil || len(entries) != 0 {
			t.Fatalf("cancelled clone left content or staging files: %v, %v", entries, err)
		}
		if _, err := os.Stat(filepath.Join(cancelledStore, "cache", "OCIs")); !os.IsNotExist(err) {
			t.Fatalf("cancelled clone published an image record: %v", err)
		}
	})
	if err := seedImage(context.Background(), ci, store, image); err != nil {
		t.Fatal(err)
	}
	for path, want := range map[string]string{
		filepath.Join(seeded, "config.json"):                        "config",
		filepath.Join(seeded, "nvram.bin"):                          "nvram",
		filepath.Join(seeded, "manifest.json"):                      manifest,
		filepath.Join(store, "cache", "content", "sha256", base):    "base disk",
		filepath.Join(store, "cache", "content", "sha256", overlay): "overlay",
	} {
		if got, err := os.ReadFile(path); err != nil || string(got) != want {
			t.Errorf("%s = %q, %v; want %q", path, got, err, want)
		}
	}
	if _, err := os.Stat(filepath.Join(store, "cache", "content", "sha256", unrelated)); !os.IsNotExist(err) {
		t.Errorf("seeded content the image does not name: %v", err)
	}
	if err := seedImage(context.Background(), ci, store, "ghcr.io/tuist/tuist-runner:26.6"); err == nil {
		t.Error("seeded an image not pinned by digest")
	}
}

// A save copies a stopped VM's disk files, for a stacked VM its manifest and
// private overlay, and leaves its checkpoint and control files behind, so a
// VM cloned from it cold boots. The snapshot reserves the overlay's allocated
// bytes, and a save repeated after a lost answer returns the same snapshot.
func TestSaveDisksCopiesDisksWithoutCheckpoint(t *testing.T) {
	clone, size := cloneFile, filesystemSize
	t.Cleanup(func() { cloneFile, filesystemSize = clone, size })
	cloneFile = func(src, dst string) error {
		data, err := os.ReadFile(src)
		if err != nil {
			return err
		}
		return os.WriteFile(dst, data, 0o600)
	}
	const gib = uint64(1024 * 1024 * 1024)
	filesystemSize = func(string) (uint64, uint64, error) { return 1024 * gib, 500 * gib, nil }
	dir := t.TempDir()
	binary := filepath.Join(dir, "tart")
	if err := os.WriteFile(binary, []byte("#!/bin/sh\n[ \"$1\" = list ] && echo '[]'\nexit 0\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	runtime := &TartRuntime{Client: &tart.Client{Binary: binary, HomeDir: filepath.Join(dir, "home")}}
	r := &Record{CreateArgs: protocol.CreateArgs{SandboxID: uuid.NewString(), Template: "macos", TemplateTag: "image@sha256:a", WorkspaceGB: 10}, WorkspaceVolumeGB: 10}
	source := runtime.directory(r)
	if err := os.MkdirAll(source, 0o700); err != nil {
		t.Fatal(err)
	}
	overlay := strings.Repeat("x", 64*1024)
	for name, content := range map[string]string{"config.json": "{}", "nvram.bin": "n", "manifest.json": "m", "overlay.asif": overlay, "state.vzvmsave": "s", "checkpoint-instance": "i", "sandbox-request.json": "{}"} {
		if err := os.WriteFile(filepath.Join(source, name), []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	id := uuid.NewString()
	info, err := runtime.SaveDisks(t.Context(), r, id)
	if err != nil {
		t.Fatal(err)
	}
	entries, err := os.ReadDir(runtime.snapshotDirectory(id))
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	if got := strings.Join(names, ","); got != "config.json,disk-snapshot.json,manifest.json,nvram.bin,overlay.asif" {
		t.Fatalf("snapshot holds %s", got)
	}
	if info.Bytes < int64(len(overlay)) || info.TemplateTag != "image@sha256:a" || info.WorkspaceGB != 10 {
		t.Fatalf("snapshot info %+v", info)
	}
	if err := os.WriteFile(filepath.Join(source, "overlay.asif"), []byte("changed"), 0o600); err != nil {
		t.Fatal(err)
	}
	again, err := runtime.SaveDisks(t.Context(), r, id)
	if err != nil || again.Bytes != info.Bytes {
		t.Fatalf("repeated save: %+v %v", again, err)
	}
	listed, err := runtime.DiskSnapshots()
	if err != nil || len(listed) != 1 || listed[0].ID != id {
		t.Fatalf("listed %+v %v", listed, err)
	}
	if err := runtime.DeleteDisks(t.Context(), id); err != nil {
		t.Fatal(err)
	}
	if listed, _ := runtime.DiskSnapshots(); len(listed) != 0 {
		t.Fatalf("deleted snapshot still listed: %+v", listed)
	}
	// A standalone image's disk is the whole image: no snapshot is saved.
	if err := os.WriteFile(filepath.Join(source, "disk.img"), []byte("whole image"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := runtime.SaveDisks(t.Context(), r, uuid.NewString()); !errors.Is(err, ErrNotArchivable) {
		t.Fatalf("saved a standalone image: %v", err)
	}
	if listed, _ := runtime.DiskSnapshots(); len(listed) != 0 {
		t.Fatalf("a refused save left %+v", listed)
	}
}

// A copy is a restore that stays stopped: the host clones the image the
// snapshot was saved from, even once its template moved on, and puts the
// archived files over the clone's. A host serving another repository's image
// refuses it and keeps nothing.
func TestArchivedDiskSnapshotCopiesOntoTheImageItWasSavedFrom(t *testing.T) {
	size := filesystemSize
	t.Cleanup(func() { filesystemSize = size })
	const gib = uint64(1024 * 1024 * 1024)
	filesystemSize = func(string) (uint64, uint64, error) { return 1024 * gib, 500 * gib, nil }
	const repo = "ghcr.io/tuist/runner"
	saved := repo + "@sha256:" + strings.Repeat("a", 64)
	moved := repo + "@sha256:" + strings.Repeat("b", 64)
	dir := t.TempDir()
	// A fake Tart: the saved image is cached, and a clone records its source
	// and leaves a fresh stacked VM.
	binary := filepath.Join(dir, "tart")
	script := fmt.Sprintf(`#!/bin/sh
case "$1" in
list) printf '[{"Name":"%s","Source":"OCI"}]' ;;
get) echo '{}' ;;
clone) mkdir -p "$TART_HOME/vms/$3" && cd "$TART_HOME/vms/$3" && echo fresh > config.json && echo fresh > nvram.bin && echo '{}' > manifest.json && : > overlay.asif && echo "$2" > source ;;
esac
`, saved)
	if err := os.WriteFile(binary, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	host := func(name, image string) *TartRuntime {
		r := &TartRuntime{Client: &tart.Client{Binary: binary, HomeDir: filepath.Join(dir, name)}, Templates: NewTemplates(map[string]string{"macos": image})}
		r.rootfs.Store(int64(64 * gib))
		return r
	}
	overlay := strings.Repeat("o", 3<<20)
	source, id := host("source", saved), uuid.NewString()
	snapshot := source.snapshotDirectory(id)
	if err := os.MkdirAll(snapshot, 0o700); err != nil {
		t.Fatal(err)
	}
	for name, content := range map[string]string{"config.json": "saved", "nvram.bin": "n", "manifest.json": "{}", "overlay.asif": overlay,
		snapshotMetadata: fmt.Sprintf(`{"id":%q,"template":"macos","template_tag":%q,"workspace_gb":10}`, id, saved)} {
		if err := os.WriteFile(filepath.Join(snapshot, name), []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
	}

	var mu sync.Mutex
	parts := map[int][]byte{}
	store := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		if r.Method == http.MethodPut {
			n, _ := strconv.Atoi(strings.TrimPrefix(r.URL.Path, "/part/"))
			var body bytes.Buffer
			_, _ = body.ReadFrom(r.Body)
			parts[n] = body.Bytes()
			w.Header().Set("ETag", fmt.Sprintf(`"%d"`, n))
			return
		}
		numbers := []int{}
		for n := range parts {
			numbers = append(numbers, n)
		}
		sort.Ints(numbers)
		var object []byte
		for _, n := range numbers {
			object = append(object, parts[n]...)
		}
		w.Header().Set("Content-Length", strconv.Itoa(len(object)))
		_, _ = w.Write(object)
	}))
	defer store.Close()

	res, err := source.ArchiveDisks(t.Context(), protocol.ArchiveDisksArgs{SnapshotID: id, PartSize: 5 << 20, PartURLs: []string{store.URL + "/part/1", store.URL + "/part/2"}})
	if err != nil {
		t.Fatal(err)
	}
	args := protocol.CopyDisksArgs{SnapshotID: id, Template: "macos", TemplateTag: saved, WorkspaceGB: 10, Bytes: int64(len(overlay)),
		FromArchive: &protocol.ArchiveSource{URL: store.URL + "/object", Bytes: res.Bytes, SHA256: res.SHA256}}

	other := host("other-repository", "ghcr.io/evil/runner@sha256:"+strings.Repeat("c", 64))
	if _, err := other.CopyDisks(t.Context(), args); !errors.Is(err, ErrArchiveMismatch) {
		t.Fatalf("copied onto a host serving another repository: %v", err)
	}
	if _, err := os.Stat(other.snapshotDirectory(id)); !os.IsNotExist(err) {
		t.Fatalf("a refused copy left its VM: %v", err)
	}

	newer := host("newer-image", moved)
	info, err := newer.CopyDisks(t.Context(), args)
	if err != nil {
		t.Fatal(err)
	}
	if info.TemplateTag != saved || info.WorkspaceGB != 10 || info.Bytes < int64(len(overlay)) {
		t.Fatalf("copied snapshot %+v", info)
	}
	copied := newer.snapshotDirectory(id)
	if cloned, _ := os.ReadFile(filepath.Join(copied, "source")); strings.TrimSpace(string(cloned)) != saved {
		t.Fatalf("copy cloned %q, not the image the snapshot was saved from", cloned)
	}
	for name, want := range map[string]string{"overlay.asif": overlay, "config.json": "saved"} {
		if got, err := os.ReadFile(filepath.Join(copied, name)); err != nil || string(got) != want {
			t.Fatalf("copied %s differs: %v", name, err)
		}
	}
	if listed, _ := newer.DiskSnapshots(); len(listed) != 1 || listed[0].ID != id {
		t.Fatalf("copy not listed: %+v", listed)
	}
}

// writeFile writes data at path, creating its directory.
func writeFile(t *testing.T, path, data string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(data), 0o600); err != nil {
		t.Fatal(err)
	}
}

// A restore of an earlier release pulls with the overlay floor (15% plus
// 8 GiB) only when the store holds a stacked sibling with all its disk files.
// Any other pull keeps the cold floor of 30% plus 100 GiB, which a rack host
// at 16% free never has.
func TestEnsureImagePullsAnOverlayOverAStackedSiblingAboveTheOverlayFloor(t *testing.T) {
	const gib = uint64(1024 * 1024 * 1024)
	size := filesystemSize
	t.Cleanup(func() { filesystemSize = size })
	var free uint64
	filesystemSize = func(string) (uint64, uint64, error) { return 2000 * gib, free, nil }

	dir := t.TempDir()
	binary := filepath.Join(dir, "tart")
	// Nothing is cached; a pull is recorded.
	script := "#!/bin/sh\n[ \"$1\" = list ] && echo '[]' && exit 0\n[ \"$1\" = pull ] && echo \"$2\" >> \"$TART_HOME/pulls\" && exit 0\nexit 1\n"
	if err := os.WriteFile(binary, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	store := filepath.Join(dir, "store")
	c := &tart.Client{Binary: binary, HomeDir: store}

	repo := "ghcr.io/tuist/tuist-runner@sha256:"
	image, stacked, standalone, absent := repo+strings.Repeat("1", 64), repo+strings.Repeat("2", 64), repo+strings.Repeat("3", 64), repo+strings.Repeat("4", 64)
	base := strings.Repeat("b", 64)
	record := func(image string) string {
		path, _ := cachedRecord(store, image)
		writeFile(t, filepath.Join(path, "config.json"), "config")
		writeFile(t, filepath.Join(path, "nvram.bin"), "nvram")
		return path
	}
	writeFile(t, filepath.Join(record(stacked), "manifest.json"), `{"layers":[{"annotations":{"`+tartContentDigestAnnotation+`":"sha256:`+base+`"}}]}`)
	writeFile(t, filepath.Join(record(standalone), "disk.img"), "disk")

	pulled := func() bool {
		data, _ := os.ReadFile(filepath.Join(store, "pulls"))
		os.Remove(filepath.Join(store, "pulls"))
		return strings.TrimSpace(string(data)) == image
	}
	for _, c2 := range []struct {
		name    string
		sibling string
		freeGiB uint64
		pulls   bool
	}{
		// The sibling's base is not in the content store yet.
		{"stacked sibling missing its base", stacked, 320, false},
		{"no sibling", "", 320, false},
		{"standalone sibling", standalone, 320, false},
		{"uncached sibling", absent, 320, false},
		{"the image itself", image, 320, false},
		{"stacked sibling", stacked, 310, true},
		{"stacked sibling below the overlay floor", stacked, 306, false},
		{"no sibling above the cold floor", "", 701, true},
	} {
		t.Run(c2.name, func(t *testing.T) {
			if c2.name == "stacked sibling" {
				writeFile(t, filepath.Join(store, "cache", "content", "sha256", base), "base disk")
			}
			free = c2.freeGiB * gib
			err := ensureImage(context.Background(), c, filepath.Join(dir, "ci"), ImageMirrors{}, image, c2.sibling)
			if got := pulled(); got != c2.pulls {
				t.Fatalf("pulled = %t, want %t (error %v)", got, c2.pulls, err)
			}
			if !c2.pulls && !errors.Is(err, ErrCapacity) {
				t.Fatalf("error = %v, want the template disk floor", err)
			}
		})
	}
}

// A host without the disk room to pull an archive's earlier image refuses
// the restore for room, in the words the server matches to pass it to the
// next host and to say why when every host refuses
// (`@archived_image_refusal` in Tuist.Sandboxes).
func TestPrepareRestoreRefusesForRoomWhenTheArchivedImageDoesNotFit(t *testing.T) {
	const gib = uint64(1024 * 1024 * 1024)
	size := filesystemSize
	t.Cleanup(func() { filesystemSize = size })
	filesystemSize = func(string) (uint64, uint64, error) { return 2000 * gib, 320 * gib, nil }

	dir := t.TempDir()
	binary := filepath.Join(dir, "tart")
	if err := os.WriteFile(binary, []byte("#!/bin/sh\n[ \"$1\" = list ] && echo '[]' && exit 0\nexit 1\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	repo := "ghcr.io/tuist/tuist-runner@sha256:"
	current, archived := repo+strings.Repeat("1", 64), repo+strings.Repeat("2", 64)
	r := &TartRuntime{Client: &tart.Client{Binary: binary, HomeDir: filepath.Join(dir, "store")}, CIStore: filepath.Join(dir, "ci"), Templates: NewTemplates(map[string]string{"macos-bundle-26-xcode-26-1-1": current})}

	err := r.PrepareRestore(context.Background(), "macos-bundle-26-xcode-26-1-1", archived)
	if want := "macOS sandbox capacity unavailable: no room to pull the archived image " + archived; err == nil || err.Error() != want {
		t.Fatalf("error = %v, want %q", err, want)
	}
}

// A restore whose archived image the host lacks starts its pull in the
// background and is refused as downloading until it is done, without a
// second pull. A failed pull answers its error once, and the next restore
// pulls again. The pulled image restores at once and is held from the
// collector. On 2026-12-07 pulls tied to a create ran past its 30 minutes.
func TestPrepareRestorePullsTheArchivedImageInTheBackground(t *testing.T) {
	const gib = uint64(1024 * 1024 * 1024)
	size := filesystemSize
	t.Cleanup(func() { filesystemSize = size })
	filesystemSize = func(string) (uint64, uint64, error) { return 2000 * gib, 1000 * gib, nil }

	dir := t.TempDir()
	store := filepath.Join(dir, "store")
	if err := os.MkdirAll(store, 0o700); err != nil {
		t.Fatal(err)
	}
	repo := "ghcr.io/tuist/tuist-runner@sha256:"
	current, archived := repo+strings.Repeat("1", 64), repo+strings.Repeat("2", 64)
	binary := filepath.Join(dir, "tart")
	script := fmt.Sprintf(`#!/bin/sh
case "$1" in
list) if [ -f "$TART_HOME/pulled" ]; then echo '[{"Name":%q,"Source":"OCI"}]'; else echo '[]'; fi; exit 0;;
pull) echo pull >> "$TART_HOME/pulls"; while [ ! -f "$TART_HOME/release" ]; do sleep 0.05; done
  [ -f "$TART_HOME/fail" ] && exit 1; touch "$TART_HOME/pulled"; exit 0;;
esac
exit 1
`, archived)
	if err := os.WriteFile(binary, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	r := &TartRuntime{Client: &tart.Client{Binary: binary, HomeDir: store}, CIStore: filepath.Join(dir, "ci"), Templates: NewTemplates(map[string]string{"macos-bundle-26-xcode-26-1-1": current}), ArchivePulls: filepath.Join(dir, "archive-pulls")}
	t.Cleanup(func() { writeFile(t, filepath.Join(store, "release"), "") })
	prepare := func() error { return r.PrepareRestore(context.Background(), "macos-bundle-26-xcode-26-1-1", archived) }
	pulls := func() int {
		data, _ := os.ReadFile(filepath.Join(store, "pulls"))
		return strings.Count(string(data), "pull")
	}
	touch := func(name string) { writeFile(t, filepath.Join(store, name), "") }
	waitPulled := func() {
		for deadline := time.Now().Add(10 * time.Second); time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
			r.archivePullsMu.Lock()
			pull := r.readArchivePull(archived)
			r.archivePullsMu.Unlock()
			done := pull != nil && !pull.running
			if done {
				return
			}
		}
		t.Fatal("the background pull did not finish")
	}

	touch("fail")
	touch("release")
	if err := prepare(); !errors.Is(err, ErrArchivedImagePulling) {
		t.Fatalf("error = %v, want downloading", err)
	}
	waitPulled()
	os.Remove(filepath.Join(store, "fail"))
	os.Remove(filepath.Join(store, "release"))
	if err := prepare(); err == nil || errors.Is(err, ErrArchivedImagePulling) || !strings.HasPrefix(err.Error(), "preparing archived image "+archived) {
		t.Fatalf("error after a failed pull = %v, want the pull's error", err)
	}

	for range 2 {
		if err := prepare(); !errors.Is(err, ErrArchivedImagePulling) {
			t.Fatalf("error = %v, want downloading", err)
		}
	}
	if len(r.heldArchiveImages()) != 0 {
		t.Fatal("held an image still being pulled")
	}
	touch("release")
	waitPulled()
	if err := prepare(); err != nil {
		t.Fatalf("error once pulled = %v", err)
	}
	if got := pulls(); got != 2 {
		t.Fatalf("pulled %d times, want 2: the failed pull and one more", got)
	}
	if held := r.heldArchiveImages(); len(held) != 1 || held[0] != archived {
		t.Fatalf("held %v, want %s", held, archived)
	}

	// tart-kubelet restarts with every release. The pull outlives it, and the
	// new process waits on it instead of pulling again; on 2026-12-21 a
	// restart 39 minutes into a pull made the next resume start it over. A
	// pull killed without an exit status, as a reboot kills it, is pulled
	// again at once.
	restart := func() {
		r = &TartRuntime{Client: r.Client, CIStore: r.CIStore, Templates: r.Templates, ArchivePulls: r.ArchivePulls}
	}
	waitPulls := func(n int) {
		for deadline := time.Now().Add(10 * time.Second); pulls() < n; time.Sleep(20 * time.Millisecond) {
			if time.Now().After(deadline) {
				t.Fatalf("pulled %d times, want %d", pulls(), n)
			}
		}
	}
	os.Remove(filepath.Join(store, "pulled"))
	os.Remove(filepath.Join(store, "release"))
	if err := prepare(); !errors.Is(err, ErrArchivedImagePulling) {
		t.Fatalf("error = %v, want downloading", err)
	}
	waitPulls(3)
	restart()
	if err := prepare(); !errors.Is(err, ErrArchivedImagePulling) {
		t.Fatalf("error after a restart = %v, want downloading", err)
	}
	if !r.archivePullRunning() {
		t.Fatal("after a restart, the pull is not seen running, so the collector would delete images under it")
	}
	if got := pulls(); got != 3 {
		t.Fatalf("pulled %d times after a restart, want 3: the running pull only", got)
	}
	pid, err := os.ReadFile(filepath.Join(r.archivePullDir(archived), "pid"))
	if err != nil {
		t.Fatal(err)
	}
	group, _ := strconv.Atoi(string(pid))
	if err := syscall.Kill(-group, syscall.SIGKILL); err != nil {
		t.Fatal(err)
	}
	for deadline := time.Now().Add(10 * time.Second); r.archivePullRunning(); time.Sleep(20 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("the killed pull still runs")
		}
	}
	if err := prepare(); !errors.Is(err, ErrArchivedImagePulling) {
		t.Fatalf("error after a killed pull = %v, want downloading again", err)
	}
	waitPulls(4)
	restart()
	touch("release")
	waitPulled()
	if err := prepare(); err != nil {
		t.Fatalf("error once pulled after a restart = %v", err)
	}
	if got := pulls(); got != 4 {
		t.Fatalf("pulled %d times, want 4", got)
	}
	if held := r.heldArchiveImages(); len(held) != 1 || held[0] != archived {
		t.Fatalf("held %v after a restart, want %s", held, archived)
	}
}

// The collector deletes only cached images nothing on the host clones: it
// keeps configured and prepared templates and the images of sandboxes, warm
// VMs and disk snapshots, never deletes a local VM, marks what it keeps as
// pulled so Tart's collection spares it, and skips a pass while a clone holds
// the images.
func TestCollectImagesDeletesOnlyImagesNothingUses(t *testing.T) {
	dir := t.TempDir()
	store := filepath.Join(dir, "store")
	repo := "ghcr.io/tuist/tuist-runner@sha256:"
	img := func(c string) string { return repo + strings.Repeat(c, 64) }
	configured, prepared, sandbox, warm, snapshot, unused := img("1"), img("2"), img("3"), img("4"), img("5"), img("6")
	list := "["
	for i, name := range []string{configured, prepared, sandbox, warm, snapshot, unused} {
		if i > 0 {
			list += ","
		}
		list += fmt.Sprintf(`{"Name":%q,"Source":"OCI"}`, name)
	}
	list += `,{"Name":"sbx-orphan","Source":"local"}]`
	binary := filepath.Join(dir, "tart")
	script := fmt.Sprintf("#!/bin/sh\n[ \"$1\" = list ] && echo '%s' && exit 0\n[ \"$1\" = delete ] && echo \"$2\" >> \"$TART_HOME/deleted\" && exit 0\nexit 1\n", list)
	if err := os.WriteFile(binary, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	for _, image := range []string{configured, sandbox} {
		path, _ := cachedRecord(store, image)
		writeFile(t, filepath.Join(path, "config.json"), "config")
	}
	id := uuid.NewString()
	data := fmt.Sprintf(`{"id":%q,"template":"macos","template_tag":%q,"workspace_gb":10}`, id, snapshot)
	writeFile(t, filepath.Join(store, "vms", snapshotVMName(id), snapshotMetadata), data)

	runtime := &TartRuntime{Client: &tart.Client{Binary: binary, HomeDir: store}, Templates: NewTemplates(map[string]string{"macos": prepared})}
	m := &Manager{Templates: runtime.Templates, Runtime: runtime,
		records: map[string]*Record{"a": {CreateArgs: protocol.CreateArgs{TemplateTag: sandbox}}},
		warm:    map[types.UID]*warmVM{"pod": {rec: &Record{CreateArgs: protocol.CreateArgs{TemplateTag: warm}}}}}
	deleted := func() string {
		data, _ := os.ReadFile(filepath.Join(store, "deleted"))
		return strings.TrimSpace(string(data))
	}

	keep, err := m.usedImages(store, []string{configured})
	if err != nil {
		t.Fatal(err)
	}
	runtime.images.RLock()
	if err := runtime.collectImages(context.Background(), keep); err != nil || deleted() != "" {
		t.Fatalf("collected %q, %v while a clone held the images", deleted(), err)
	}
	runtime.images.RUnlock()

	if err := runtime.collectImages(context.Background(), keep); err != nil {
		t.Fatal(err)
	}
	if got := deleted(); got != unused {
		t.Fatalf("deleted %q, want only %q", got, unused)
	}
	for _, image := range []string{configured, sandbox} {
		path, _ := cachedRecord(store, image)
		if _, err := os.Stat(filepath.Join(path, ".explicitly-pulled")); err != nil {
			t.Errorf("kept %s unmarked: %v", image, err)
		}
	}
	if runtime.collectImages(context.Background(), map[string]bool{}) == nil {
		t.Error("collected with nothing to keep")
	}
}

// The images the server names for its archives stay in the collector's keep
// set, after a restart too, until the server names others, but only while
// their base is one an image the host keeps anyway holds: an archive's image
// on an earlier base would keep that whole base. A reference that is not
// digest-pinned is never kept.
func TestKeepImagesKeepsArchivedImagesOnAHeldBase(t *testing.T) {
	store := t.TempDir()
	file := filepath.Join(t.TempDir(), archiveImagesFile)
	repo := "ghcr.io/tuist/tuist-runner@sha256:"
	current, sameBase, otherBase := repo+strings.Repeat("c", 64), repo+strings.Repeat("a", 64), repo+strings.Repeat("b", 64)
	hex := func(c string) string { return strings.Repeat(c, 64) }
	cache := func(image string, disks map[string]int) {
		var layers []string
		for digest, size := range disks {
			writeFile(t, filepath.Join(store, "cache", "content", "sha256", digest), strings.Repeat("x", size))
			layers = append(layers, `{"annotations":{"`+tartContentDigestAnnotation+`":"sha256:`+digest+`"}}`)
		}
		record, _ := cachedRecord(store, image)
		writeFile(t, filepath.Join(record, "config.json"), "{}")
		writeFile(t, filepath.Join(record, "nvram.bin"), "n")
		writeFile(t, filepath.Join(record, "manifest.json"), `{"layers":[`+strings.Join(layers, ",")+`]}`)
	}
	// The earlier-base image's overlay is the current base, so only a base
	// chosen by size tells the two archived images apart.
	cache(current, map[string]int{hex("1"): 100, hex("2"): 10})
	cache(sameBase, map[string]int{hex("1"): 100, hex("3"): 10})
	cache(otherBase, map[string]int{hex("4"): 200, hex("1"): 100})
	templates := NewTemplates(map[string]string{"macos": current})
	runtime := &TartRuntime{Client: &tart.Client{HomeDir: store}, Templates: templates}

	m := &Manager{Templates: templates, Runtime: runtime, ArchiveImagesFile: file}
	if err := m.KeepImages([]string{sameBase, otherBase, repo + strings.Repeat("d", 64), "ghcr.io/tuist/tuist-runner:0.70.0", repo + "short"}); err != nil {
		t.Fatal(err)
	}
	restarted := &Manager{Templates: templates, Runtime: runtime, ArchiveImagesFile: file}
	keep, err := restarted.usedImages(store, []string{current})
	if err != nil {
		t.Fatal(err)
	}
	if len(keep) != 2 || !keep[current] || !keep[sameBase] {
		t.Fatalf("kept %v after a restart, want the current image and the archived one on its base", keep)
	}

	if err := restarted.KeepImages(nil); err != nil {
		t.Fatal(err)
	}
	if keep, _ = restarted.usedImages(store, []string{current}); keep[sameBase] {
		t.Fatalf("kept %v, want no archived image once the server names none", keep)
	}
}
