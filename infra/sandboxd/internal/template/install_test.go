package template

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/tuist/tuist/infra/sandboxd/internal/registry"
)

type fakeEntry struct {
	name string
	data []byte
	typ  byte
}

func layerBlob(t *testing.T, entries []fakeEntry) []byte {
	t.Helper()
	var buf bytes.Buffer
	gz := gzip.NewWriter(&buf)
	tw := tar.NewWriter(gz)
	for _, e := range entries {
		typ := e.typ
		if typ == 0 {
			typ = tar.TypeReg
		}
		hdr := &tar.Header{Name: e.name, Mode: 0o644, Size: int64(len(e.data)), Typeflag: typ}
		if typ != tar.TypeReg {
			hdr.Size = 0
			hdr.Linkname = "/etc/passwd"
		}
		if err := tw.WriteHeader(hdr); err != nil {
			t.Fatal(err)
		}
		if typ == tar.TypeReg {
			tw.Write(e.data)
		}
	}
	tw.Close()
	gz.Close()
	return buf.Bytes()
}

func digestOf(b []byte) string {
	sum := sha256.Sum256(b)
	return "sha256:" + hex.EncodeToString(sum[:])
}

// fakeRegistry serves one image under repo "tuist/tmpl" behind a bearer
// challenge, as ghcr.io does for public images.
func fakeRegistry(t *testing.T, layers [][]byte, corrupt bool) (*httptest.Server, *atomic.Int32) {
	t.Helper()
	blobs := map[string][]byte{}
	var descs []map[string]any
	for _, l := range layers {
		d := digestOf(l)
		blobs[d] = l
		descs = append(descs, map[string]any{"mediaType": "application/vnd.oci.image.layer.v1.tar+gzip", "digest": d, "size": len(l)})
	}
	manifest, _ := json.Marshal(map[string]any{"schemaVersion": 2, "mediaType": "application/vnd.oci.image.manifest.v1+json", "layers": descs})
	md := digestOf(manifest)
	index, _ := json.Marshal(map[string]any{"schemaVersion": 2, "mediaType": "application/vnd.oci.image.index.v1+json", "manifests": []map[string]any{
		{"digest": "sha256:" + strings.Repeat("0", 64), "platform": map[string]string{"os": "unknown", "architecture": "unknown"}},
		{"digest": md, "platform": map[string]string{"os": "linux", "architecture": "amd64"}},
	}})
	var blobGets atomic.Int32
	var srv *httptest.Server
	srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/token" {
			if r.URL.Query().Get("scope") != "repository:tuist/tmpl:pull" {
				http.Error(w, "scope", http.StatusForbidden)
				return
			}
			fmt.Fprint(w, `{"token":"t0k"}`)
			return
		}
		if r.Header.Get("Authorization") != "Bearer t0k" {
			w.Header().Set("WWW-Authenticate", fmt.Sprintf(`Bearer realm="%s/token",service="fake"`, srv.URL))
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		switch {
		case r.URL.Path == "/v2/tuist/tmpl/manifests/t1":
			w.Header().Set("Content-Type", "application/vnd.oci.image.index.v1+json")
			w.Write(index)
		case r.URL.Path == "/v2/tuist/tmpl/manifests/"+md:
			w.Header().Set("Content-Type", "application/vnd.oci.image.manifest.v1+json")
			w.Write(manifest)
		case strings.HasPrefix(r.URL.Path, "/v2/tuist/tmpl/blobs/"):
			blobGets.Add(1)
			b, ok := blobs[strings.TrimPrefix(r.URL.Path, "/v2/tuist/tmpl/blobs/")]
			if !ok {
				http.NotFound(w, r)
				return
			}
			if corrupt {
				b = append([]byte{}, b...)
				b[len(b)-1] ^= 0xff
			}
			w.Write(b)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)
	return srv, &blobGets
}

func testInstaller(t *testing.T, srv *httptest.Server) *Installer {
	t.Helper()
	dir := t.TempDir()
	host := strings.TrimPrefix(srv.URL, "http://")
	return &Installer{
		Store: &Store{Dir: filepath.Join(dir, "templates")}, StagingDir: filepath.Join(dir, "staging"),
		HTTP: srv.Client(), Repository: host + "/tuist/tmpl", scheme: "http", Names: map[string]bool{"ci": true},
		Grow: func(_ context.Context, p string, size int64) error { return os.Truncate(p, max(size, fileSize(p))) },
	}
}

func TestInstallerInstallsLayersInOrder(t *testing.T) {
	rootfs := append(bytes.Repeat([]byte{0}, 3*sparseBlock), []byte("ext4 data")...)
	srv, blobGets := fakeRegistry(t, [][]byte{
		layerBlob(t, []fakeEntry{
			{name: "bin/sh", data: []byte("not ours")},
			{name: "template/vmlinux", data: []byte("old kernel")},
			{name: "template/tools.ext4", data: []byte("tools")},
		}),
		layerBlob(t, []fakeEntry{
			{name: "template/vmlinux", data: []byte("kernel")},
			{name: "template/.wh.tools.ext4"},
			{name: "template/rootfs.ext4", data: rootfs},
			{name: "template/metadata.json", data: []byte(`{"name":"ci","kernel":"vmlinux","runner_uid":1000}` + "\n")},
			{name: "template/initrd", typ: tar.TypeSymlink},
		}),
	}, false)
	in := testInstaller(t, srv)
	image := in.Repository + ":t1"

	tmpl, installed, err := in.Ensure(context.Background(), "ci", "t1", image, 1<<20)
	if err != nil || !installed {
		t.Fatalf("Ensure: installed=%v err=%v", installed, err)
	}
	if got, _ := os.ReadFile(tmpl.Kernel()); string(got) != "kernel" {
		t.Fatalf("kernel = %q, want the upper layer's", got)
	}
	if _, err := os.Lstat(tmpl.Tools()); !os.IsNotExist(err) {
		t.Fatalf("whited-out tools.ext4 exists: %v", err)
	}
	if _, err := os.Lstat(tmpl.Initrd()); !os.IsNotExist(err) {
		t.Fatalf("symlink initrd installed: %v", err)
	}
	if _, err := os.Lstat(filepath.Join(tmpl.Dir, "sh")); !os.IsNotExist(err) {
		t.Fatal("a file outside /template was installed")
	}
	data, _ := os.ReadFile(tmpl.Rootfs())
	if !bytes.Equal(data[:len(rootfs)], rootfs) || len(data) != 1<<20 {
		t.Fatalf("rootfs: %d bytes, prefix match %v", len(data), bytes.Equal(data[:min(len(data), len(rootfs))], rootfs))
	}
	var meta map[string]any
	raw, _ := os.ReadFile(filepath.Join(tmpl.Dir, MetadataFile))
	if err := json.Unmarshal(raw, &meta); err != nil || meta["tag"] != "t1" || meta["rootfs_bytes"] != float64(1<<20) || meta["runner_uid"] != float64(1000) {
		t.Fatalf("metadata = %s (%v)", raw, err)
	}
	if tag, _ := in.Store.CurrentTag("ci"); tag != "t1" {
		t.Fatalf("current = %q", tag)
	}
	if entries, _ := os.ReadDir(in.StagingDir); len(entries) != 0 {
		t.Fatalf("staging left %d entries", len(entries))
	}

	gets := blobGets.Load()
	if _, installed, err := in.Ensure(context.Background(), "ci", "t1", image, 1<<20); err != nil || installed || blobGets.Load() != gets {
		t.Fatalf("second Ensure: installed=%v err=%v downloads=%d", installed, err, blobGets.Load()-gets)
	}
}

func TestInstallerRefusesCorruptBlobAndOtherRepositories(t *testing.T) {
	srv, _ := fakeRegistry(t, [][]byte{layerBlob(t, []fakeEntry{
		{name: "template/vmlinux", data: []byte("k")},
		{name: "template/rootfs.ext4", data: []byte("r")},
		{name: "template/metadata.json", data: []byte(`{}`)},
	})}, true)
	in := testInstaller(t, srv)
	if _, _, err := in.Ensure(context.Background(), "ci", "t1", in.Repository+":t1", 0); err == nil || !strings.Contains(err.Error(), "layer sha256:") {
		t.Fatalf("a corrupt layer: %v", err)
	}
	if _, err := in.Store.Get("ci", "t1"); err == nil {
		t.Fatal("a failed install left the tag")
	}
	if tag, _ := in.Store.CurrentTag("ci"); tag != "" {
		t.Fatalf("a failed install named current %q", tag)
	}
	if _, _, err := in.Ensure(context.Background(), "ci", "t1", in.Repository+"-other:t1", 0); err == nil || !strings.Contains(err.Error(), "installs from") {
		t.Fatalf("another repository: %v", err)
	}
	if _, _, err := in.Ensure(context.Background(), "default", "t1", in.Repository+":t1", 0); err == nil || !strings.Contains(err.Error(), "on demand") {
		t.Fatalf("a template not listed: %v", err)
	}
	if _, _, err := in.Ensure(context.Background(), "ci", "../t1", in.Repository+":t1", 0); err == nil {
		t.Fatal("a tag with a path separator was accepted")
	}
}

func TestInstallerRefusesImageWithoutRootfs(t *testing.T) {
	srv, _ := fakeRegistry(t, [][]byte{layerBlob(t, []fakeEntry{{name: "template/vmlinux", data: []byte("k")}})}, false)
	in := testInstaller(t, srv)
	if _, _, err := in.Ensure(context.Background(), "ci", "t1", in.Repository+":t1", 0); err == nil || !strings.Contains(err.Error(), "rootfs.ext4") {
		t.Fatalf("Ensure: %v", err)
	}
}

func TestParseInstallables(t *testing.T) {
	got, err := ParseInstallables(" ci:-ci:16 ,")
	if err != nil || len(got) != 1 || got[0] != (Installable{Name: "ci", TagSuffix: "-ci", RootfsBytes: 16 << 30}) {
		t.Fatalf("ParseInstallables = %+v, %v", got, err)
	}
	for _, bad := range []string{"ci:-ci", "ci:-ci:0", "ci:-ci:1.5", "../x:-x:1"} {
		if _, err := ParseInstallables(bad); err == nil {
			t.Errorf("ParseInstallables(%q) accepted", bad)
		}
	}
}

func TestImageDigestsPin(t *testing.T) {
	const repository = "ghcr.io/tuist/tuist-sandbox-template"
	path := filepath.Join(t.TempDir(), "template-digests")
	state := filepath.Join(t.TempDir(), "template-staging", "template-digests")
	digests := &ImageDigests{Path: path, StatePath: state}
	if got := digests.Pin(repository, "sha-1-ci"); got != repository+":sha-1-ci" {
		t.Fatalf("without a file: %s", got)
	}
	first, second := "sha256:"+strings.Repeat("1", 64), "sha256:"+strings.Repeat("2", 64)
	write := func(content string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write("sha-1-ci " + first + "\nsha-1-android " + second + "\n")
	if got := digests.Pin(repository, "sha-1-ci"); got != repository+":sha-1-ci@"+first {
		t.Fatalf("pinned: %s", got)
	}
	// The next deploy names only its own tag while the node still serves
	// the previous one.
	write("sha-2-ci " + second + "\n")
	for tag, want := range map[string]string{"sha-1-ci": first, "sha-2-ci": second} {
		got := digests.Pin(repository, tag)
		if got != repository+":"+tag+"@"+want {
			t.Fatalf("%s after a refresh: %s", tag, got)
		}
		ref, err := registry.ParseRef(got)
		if err != nil || ref.Reference != want || ref.Host+"/"+ref.Repository != repository {
			t.Fatalf("an install of %s would pull %+v, %v", got, ref, err)
		}
	}
	// A daemon restarted now still knows the previous tag.
	digests = &ImageDigests{Path: path, StatePath: state}
	if got := digests.Pin(repository, "sha-1-ci"); got != repository+":sha-1-ci@"+first {
		t.Fatalf("previous tag after a restart: %s", got)
	}
	if got := digests.Pin(repository, "sha-3-ci"); got != repository+":sha-3-ci" {
		t.Fatalf("unnamed tag: %s", got)
	}
}
