package macosandbox

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
)

// A template image the store lacks is pulled from its registry's mirror and
// kept under the upstream's name, the one sandboxes clone. With Only, a
// failed mirror pull fails the preparation instead of pulling the upstream.
func TestEnsureImagePullsThroughAMirror(t *testing.T) {
	const gib = uint64(1024 * 1024 * 1024)
	size := filesystemSize
	t.Cleanup(func() { filesystemSize = size })
	filesystemSize = func(string) (uint64, uint64, error) { return 2000 * gib, 1500 * gib, nil }

	const mirrorHost = "registry.tailnet.example:5000"
	image := "ghcr.io/tuist/tuist-runner@sha256:" + strings.Repeat("1", 64)
	mirrored := mirrorHost + "/tuist/tuist-runner@sha256:" + strings.Repeat("1", 64)
	mirrors := ImageMirrors{List: []ImageMirror{
		{Upstream: "docker.io", Host: "other.example:5000", Insecure: true},
		{Upstream: "ghcr.io", Host: mirrorHost, Insecure: true},
	}}

	for _, c := range []struct {
		name        string
		only, fails bool
		wantPulls   []string
		wantCached  bool
		wantRefused bool
	}{
		{"mirror serves it", false, false, []string{"pull --insecure " + mirrored}, true, false},
		{"mirror fails, upstream allowed", false, true, []string{"pull --insecure " + mirrored, "pull " + image}, false, false},
		{"mirror fails, mirror only", true, true, []string{"pull --insecure " + mirrored}, false, true},
	} {
		t.Run(c.name, func(t *testing.T) {
			dir := t.TempDir()
			store := filepath.Join(dir, "store")
			if err := os.MkdirAll(store, 0o700); err != nil {
				t.Fatal(err)
			}
			record, _ := cachedRecord(store, mirrored)
			binary := filepath.Join(dir, "tart")
			script := "#!/bin/sh\n" +
				"[ \"$1\" = list ] && echo '[]' && exit 0\n" +
				"[ \"$1\" = pull ] || exit 1\n" +
				"echo \"$1 $2 $3\" | sed 's/ *$//' >> \"$TART_HOME/pulls\"\n" +
				"[ \"$2\" = --insecure ] || exit 0\n"
			if c.fails {
				script += "exit 1\n"
			} else {
				script += "mkdir -p '" + record + "' && exit 0\n"
			}
			if err := os.WriteFile(binary, []byte(script), 0o700); err != nil {
				t.Fatal(err)
			}
			m := mirrors
			m.Only = c.only
			err := ensureImage(context.Background(), &tart.Client{Binary: binary, HomeDir: store}, filepath.Join(dir, "ci"), m, image, "")
			if c.wantRefused != errors.Is(err, errUpstreamRefused) {
				t.Fatalf("err = %v, want refused=%t", err, c.wantRefused)
			}
			if !c.wantRefused && err != nil {
				t.Fatal(err)
			}
			data, _ := os.ReadFile(filepath.Join(store, "pulls"))
			var pulls []string
			for _, line := range strings.Split(strings.TrimSpace(string(data)), "\n") {
				// Background pulls append their concurrency.
				line, _, _ = strings.Cut(line, " --concurrency")
				pulls = append(pulls, line)
			}
			if strings.Join(pulls, "\n") != strings.Join(c.wantPulls, "\n") {
				t.Fatalf("pulls:\n%s\nwant:\n%s", strings.Join(pulls, "\n"), strings.Join(c.wantPulls, "\n"))
			}
			upstream, _ := cachedRecord(store, image)
			_, statErr := os.Stat(upstream)
			if (statErr == nil) != c.wantCached {
				t.Fatalf("upstream record present = %t, want %t", statErr == nil, c.wantCached)
			}
			if _, err := os.Stat(record); err == nil {
				t.Fatalf("record left under the mirror's name")
			}
		})
	}
}

// Only digest-pinned images go through a mirror, and Only refuses an
// unpinned image of a mirrored registry rather than pulling its upstream.
func TestImageMirrorsPulls(t *testing.T) {
	mirrors := ImageMirrors{List: []ImageMirror{{Upstream: "ghcr.io", Host: "m:5000"}}}
	if got := mirrors.pulls("ghcr.io/tuist/tuist-runner:tag"); len(got) != 1 || got[0].ref != "ghcr.io/tuist/tuist-runner:tag" {
		t.Fatalf("unpinned pulls = %+v, want the upstream only", got)
	}
	if got := mirrors.pulls("registry.example.com/x@sha256:" + strings.Repeat("a", 64)); len(got) != 1 || got[0].mirror != "" {
		t.Fatalf("unmirrored registry pulls = %+v, want the upstream only", got)
	}
	mirrors.Only = true
	if got := mirrors.pulls("ghcr.io/tuist/tuist-runner:tag"); len(got) != 0 {
		t.Fatalf("unpinned pulls under Only = %+v, want none", got)
	}
	if got := mirrors.pulls("registry.example.com/x:1"); len(got) != 1 {
		t.Fatalf("unmirrored registry under Only = %+v, want its upstream", got)
	}
}

// An archive restore whose image the mirror lacks pulls it from the next
// source on the following restore, instead of failing every restore the same
// way, and a running pull through the mirror is seen as running. On
// 2027-01-01 the rack cache answered MANIFEST_UNKNOWN for an archive's image
// that ghcr.io still served, and every restore of it failed.
func TestPrepareRestoreFallsBackWhenTheMirrorLacksTheArchivedImage(t *testing.T) {
	const gib = uint64(1024 * 1024 * 1024)
	size := filesystemSize
	t.Cleanup(func() { filesystemSize = size })
	filesystemSize = func(string) (uint64, uint64, error) { return 2000 * gib, 1000 * gib, nil }

	const mirrorHost = "cache.rack.example:5000"
	dir := t.TempDir()
	store := filepath.Join(dir, "store")
	if err := os.MkdirAll(store, 0o700); err != nil {
		t.Fatal(err)
	}
	repo := "ghcr.io/tuist/tuist-runner@sha256:"
	current, archived := repo+strings.Repeat("1", 64), repo+strings.Repeat("2", 64)
	// A mirror pull waits for "release", then fails as a missing manifest
	// does; an upstream pull caches the image.
	binary := filepath.Join(dir, "tart")
	script := fmt.Sprintf(`#!/bin/sh
case "$1" in
list) if [ -f "$TART_HOME/pulled" ]; then echo '[{"Name":%q,"Source":"OCI"}]'; else echo '[]'; fi; exit 0;;
pull) echo "$2" >> "$TART_HOME/pulls"
  if [ "$2" = --insecure ]; then
    while [ ! -f "$TART_HOME/release" ]; do sleep 0.05; done
    echo "MANIFEST_UNKNOWN"; exit 1
  fi
  touch "$TART_HOME/pulled"; exit 0;;
esac
exit 1
`, archived)
	if err := os.WriteFile(binary, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	r := &TartRuntime{
		Client:       &tart.Client{Binary: binary, HomeDir: store},
		CIStore:      filepath.Join(dir, "ci"),
		Templates:    NewTemplates(map[string]string{"macos-bundle-27-xcode-27-2": current}),
		ArchivePulls: filepath.Join(dir, "archive-pulls"),
		Mirrors:      ImageMirrors{List: []ImageMirror{{Upstream: "ghcr.io", Host: mirrorHost, Insecure: true}}},
	}
	t.Cleanup(func() { writeFile(t, filepath.Join(store, "release"), "") })
	prepare := func() error { return r.PrepareRestore(context.Background(), "macos-bundle-27-xcode-27-2", archived) }
	pulls := func() []string {
		data, _ := os.ReadFile(filepath.Join(store, "pulls"))
		return strings.Fields(string(data))
	}
	waitDone := func() {
		for deadline := time.Now().Add(10 * time.Second); time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
			r.archivePullsMu.Lock()
			pull := r.readArchivePull(archived)
			r.archivePullsMu.Unlock()
			if pull != nil && !pull.running {
				return
			}
		}
		t.Fatal("the background pull did not finish")
	}

	if err := prepare(); !errors.Is(err, ErrArchivedImagePulling) {
		t.Fatalf("error = %v, want downloading", err)
	}
	for deadline := time.Now().Add(10 * time.Second); len(pulls()) < 1; time.Sleep(20 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("the mirror pull did not start")
		}
	}
	if err := prepare(); !errors.Is(err, ErrArchivedImagePulling) {
		t.Fatalf("error while the mirror pulls = %v, want downloading", err)
	}
	// A pull seen as lost would start again and log a second line.
	for deadline := time.Now().Add(500 * time.Millisecond); time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
		if got := pulls(); len(got) != 1 {
			t.Fatalf("pulls while the mirror pulls = %v, want the one mirror pull: a running mirror pull was seen as lost", got)
		}
	}
	writeFile(t, filepath.Join(store, "release"), "")
	waitDone()
	if err := prepare(); !errors.Is(err, ErrArchivedImagePulling) {
		t.Fatalf("error after the mirror lacked the image = %v, want downloading from the upstream", err)
	}
	waitDone()
	if err := prepare(); err != nil {
		t.Fatalf("error once pulled from the upstream = %v", err)
	}
	if got := strings.Join(pulls(), " "); got != "--insecure "+archived {
		t.Fatalf("pulls = %q, want the mirror's, then the upstream's", got)
	}
}
