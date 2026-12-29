package template

import (
	"archive/tar"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
)

const artifactQuery = "?X-Amz-Signature=s3cr3t"

// artifactServer serves blob at /a.tar.gz (only with artifactQuery) and a
// redirect to it at /moved.
func artifactServer(t *testing.T, blob []byte) (*httptest.Server, *atomic.Int32) {
	t.Helper()
	var gets atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/moved":
			http.Redirect(w, r, "/a.tar.gz"+artifactQuery, http.StatusFound)
		case r.URL.Path == "/a.tar.gz" && "?"+r.URL.RawQuery == artifactQuery:
			gets.Add(1)
			w.Write(blob)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)
	return srv, &gets
}

func sha256Of(b []byte) string {
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}

// bootTemplate is an installed default/<tag> with a kernel, initramfs and
// tools drive.
func bootTemplate(t *testing.T, in *Installer) Template {
	t.Helper()
	dir := filepath.Join(in.Store.Dir, "default", "b1")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	for _, f := range []string{KernelFile, InitrdFile, ToolsFile, RootfsFile} {
		if err := os.WriteFile(filepath.Join(dir, f), []byte("boot "+f), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return Template{Name: "default", Tag: "b1", Dir: dir}
}

func artifactInstaller(t *testing.T, srv *httptest.Server) *Installer {
	t.Helper()
	in := testInstaller(t, srv)
	in.AccountImages = true
	return in
}

func TestEnsureArtifactInstallsRootfsWithBootFiles(t *testing.T) {
	rootfs := append(make([]byte, 2*sparseBlock), []byte("image ext4")...)
	blob := layerBlob(t, []fakeEntry{
		{name: "rootfs.ext4", data: rootfs},
		{name: "metadata.json", data: []byte(`{"name":"default","runner_uid":1000,"tag":"builder's"}`)},
	})
	sum := sha256Of(blob)
	srv, gets := artifactServer(t, blob)
	in := artifactInstaller(t, srv)
	boot := bootTemplate(t, in)
	art := Artifact{URL: srv.URL + "/a.tar.gz" + artifactQuery, SHA256: sum}

	tmpl, installed, err := in.EnsureArtifact(context.Background(), "img-"+sum, sum[:12], art, boot, 1<<20)
	if err != nil || !installed {
		t.Fatalf("EnsureArtifact: installed=%v err=%v", installed, err)
	}
	data, _ := os.ReadFile(tmpl.Rootfs())
	if len(data) != 1<<20 || string(data[:len(rootfs)]) != string(rootfs) {
		t.Fatalf("rootfs: %d bytes", len(data))
	}
	// The boot files are the boot tag's own inodes, not copies.
	for _, f := range []string{KernelFile, InitrdFile, ToolsFile} {
		a, errA := os.Stat(filepath.Join(boot.Dir, f))
		b, errB := os.Stat(filepath.Join(tmpl.Dir, f))
		if errA != nil || errB != nil || a.Sys().(*syscall.Stat_t).Ino != b.Sys().(*syscall.Stat_t).Ino {
			t.Fatalf("%s is not linked from the boot tag (%v, %v)", f, errA, errB)
		}
	}
	if !tmpl.HasTools() {
		t.Fatal("installed tag has no tools drive")
	}
	var meta map[string]any
	raw, _ := os.ReadFile(filepath.Join(tmpl.Dir, MetadataFile))
	if err := json.Unmarshal(raw, &meta); err != nil || meta["tag"] != sum[:12] || meta["boot_tag"] != "b1" ||
		meta["boot_template"] != "default" || meta["artifact_sha256"] != sum || meta["runner_uid"] != float64(1000) ||
		meta["rootfs_bytes"] != float64(1<<20) {
		t.Fatalf("metadata = %s (%v)", raw, err)
	}
	if tag, _ := in.Store.CurrentTag("img-" + sum); tag != sum[:12] {
		t.Fatalf("current = %q", tag)
	}
	if entries, _ := os.ReadDir(in.StagingDir); len(entries) != 0 {
		t.Fatalf("staging left %d entries", len(entries))
	}
	if _, installed, err := in.EnsureArtifact(context.Background(), "img-"+sum, sum[:12], art, boot, 1<<20); err != nil || installed || gets.Load() != 1 {
		t.Fatalf("second EnsureArtifact: installed=%v err=%v downloads=%d", installed, err, gets.Load())
	}
}

func TestEnsureArtifactRefusesBadDownloads(t *testing.T) {
	good := []fakeEntry{{name: "rootfs.ext4", data: []byte("r")}, {name: "metadata.json", data: []byte(`{}`)}}
	cases := map[string]struct {
		entries []fakeEntry
		sum     func(blob []byte) string
		path    string
		want    string
	}{
		"digest mismatch": {entries: good, sum: func([]byte) string { return strings.Repeat("a", 64) }, want: "not aaaa"},
		"extra entry":     {entries: append(good, fakeEntry{name: "etc/passwd", data: []byte("x")}), want: `unexpected entry "etc/passwd"`},
		"symlink rootfs":  {entries: []fakeEntry{{name: "rootfs.ext4", typ: tar.TypeSymlink}, good[1]}, want: `unexpected entry "rootfs.ext4"`},
		"duplicate":       {entries: append(good, good[1]), want: "appears twice"},
		"no metadata":     {entries: good[:1], want: "carries no metadata.json"},
		"redirect":        {entries: good, path: "/moved", want: "HTTP 302"},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			blob := layerBlob(t, c.entries)
			sum := sha256Of(blob)
			if c.sum != nil {
				sum = c.sum(blob)
			}
			srv, _ := artifactServer(t, blob)
			in := artifactInstaller(t, srv)
			p := c.path
			if p == "" {
				p = "/a.tar.gz"
			}
			_, _, err := in.EnsureArtifact(context.Background(), "img-"+sum, sum[:12],
				Artifact{URL: srv.URL + p + artifactQuery, SHA256: sum}, bootTemplate(t, in), 1<<20)
			if err == nil || !strings.Contains(err.Error(), c.want) {
				t.Fatalf("err = %v, want %q", err, c.want)
			}
			if strings.Contains(err.Error(), "s3cr3t") {
				t.Fatalf("error repeats the presigned URL: %v", err)
			}
			if _, err := in.Store.Get("img-"+sum, sum[:12]); err == nil {
				t.Fatal("a failed install left the tag")
			}
			if tag, _ := in.Store.CurrentTag("img-" + sum); tag != "" {
				t.Fatalf("a failed install named current %q", tag)
			}
		})
	}
}

func TestEnsureArtifactRefusesBadArgs(t *testing.T) {
	srv, gets := artifactServer(t, nil)
	in := artifactInstaller(t, srv)
	boot := bootTemplate(t, in)
	sum := strings.Repeat("ab", 32)
	art := Artifact{URL: srv.URL + "/a.tar.gz" + artifactQuery, SHA256: sum}
	for name, call := range map[string]func() error{
		"name without prefix": func() error {
			_, _, err := in.EnsureArtifact(context.Background(), "ci", sum[:12], art, boot, 0)
			return err
		},
		"another artifact's name": func() error {
			_, _, err := in.EnsureArtifact(context.Background(), "img-"+strings.Repeat("cd", 32), sum[:12], art, boot, 0)
			return err
		},
		"bare prefix": func() error {
			_, _, err := in.EnsureArtifact(context.Background(), "img-", sum[:12], art, boot, 0)
			return err
		},
		"tag not the digest": func() error {
			_, _, err := in.EnsureArtifact(context.Background(), "img-"+sum, "ababababab00", art, boot, 0)
			return err
		},
		"uppercase digest": func() error {
			_, _, err := in.EnsureArtifact(context.Background(), "img-"+sum, strings.ToUpper(sum[:12]), Artifact{URL: art.URL, SHA256: strings.ToUpper(sum)}, boot, 0)
			return err
		},
		"other scheme": func() error {
			_, _, err := in.EnsureArtifact(context.Background(), "img-"+sum, sum[:12], Artifact{URL: "file:///etc/passwd", SHA256: sum}, boot, 0)
			return err
		},
		"boot without kernel": func() error {
			_, _, err := in.EnsureArtifact(context.Background(), "img-"+sum, sum[:12], art, Template{Name: "default", Tag: "x", Dir: t.TempDir()}, 0)
			return err
		},
	} {
		if err := call(); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
	in.AccountImages = false
	if _, _, err := in.EnsureArtifact(context.Background(), "img-"+sum, sum[:12], art, boot, 0); err == nil {
		t.Error("installed without AccountImages")
	}
	if gets.Load() != 0 {
		t.Fatalf("refused installs downloaded %d times", gets.Load())
	}
}

func TestAccountImagePrunerRemovesUnusedImages(t *testing.T) {
	install := func(in *Installer, srv *httptest.Server, sum string, boot Template) Template {
		t.Helper()
		tmpl, _, err := in.EnsureArtifact(context.Background(), "img-"+sum, sum[:12],
			Artifact{URL: srv.URL + "/a.tar.gz" + artifactQuery, SHA256: sum}, boot, 1<<20)
		if err != nil {
			t.Fatal(err)
		}
		return tmpl
	}
	blob := layerBlob(t, []fakeEntry{{name: "rootfs.ext4", data: []byte("a")}, {name: "metadata.json", data: []byte(`{}`)}})
	sum := sha256Of(blob)
	srv, _ := artifactServer(t, blob)
	in := artifactInstaller(t, srv)
	boot := bootTemplate(t, in)
	unused := install(in, srv, sum, boot)
	// A second image, still used by a sandbox, at another digest.
	used := Template{Name: "img-" + strings.Repeat("ab", 32), Tag: strings.Repeat("ab", 6)}
	used.Dir = filepath.Join(in.Store.Dir, used.Name, used.Tag)
	if err := os.MkdirAll(used.Dir, 0o755); err != nil {
		t.Fatal(err)
	}
	for _, f := range []string{KernelFile, RootfsFile} {
		os.WriteFile(filepath.Join(used.Dir, f), []byte(f), 0o644)
	}

	p := &AccountImagePruner{Store: in.Store, Grace: time.Hour}
	inUse := func(name, _ string) bool { return name == used.Name }
	start := time.Now()
	for _, at := range []time.Duration{0, 59 * time.Minute} {
		if removed, err := p.Prune(start.Add(at), inUse); err != nil || len(removed) != 0 {
			t.Fatalf("at %v within the grace: removed %v (%v)", at, removed, err)
		}
	}
	removed, err := p.Prune(start.Add(time.Hour), inUse)
	if err != nil || len(removed) != 1 || removed[0] != unused.Name {
		t.Fatalf("after the grace: removed %v (%v)", removed, err)
	}
	if _, err := os.Stat(filepath.Join(in.Store.Dir, unused.Name)); !os.IsNotExist(err) {
		t.Fatalf("unused image's directory is still there (%v)", err)
	}
	if _, err := in.Store.Get(used.Name, used.Tag); err != nil {
		t.Fatalf("image in use was removed: %v", err)
	}
	if _, err := in.Store.Get(boot.Name, boot.Tag); err != nil {
		t.Fatalf("the default template was removed: %v", err)
	}
	// Once its sandbox goes, the used image gets the same grace from its last use.
	later := start.Add(90 * time.Minute)
	if removed, _ := p.Prune(later, func(string, string) bool { return false }); len(removed) != 0 {
		t.Fatalf("image removed %v after its last use", removed)
	}
	if removed, _ := p.Prune(later.Add(time.Hour), func(string, string) bool { return false }); len(removed) != 1 || removed[0] != used.Name {
		t.Fatalf("formerly used image: removed %v", removed)
	}
	// An image installed again starts a fresh grace.
	install(in, srv, sum, boot)
	if removed, _ := p.Prune(later.Add(2*time.Hour), func(string, string) bool { return false }); len(removed) != 0 {
		t.Fatalf("reinstalled image removed at once: %v", removed)
	}
}
