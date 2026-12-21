package sandbox

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/tuist/tuist/infra/sandboxd/internal/firecracker"
	"github.com/tuist/tuist/infra/sandboxd/internal/template"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

func artifactBlob(t *testing.T) []byte {
	t.Helper()
	var buf bytes.Buffer
	gz := gzip.NewWriter(&buf)
	tw := tar.NewWriter(gz)
	for name, data := range map[string]string{template.RootfsFile: "account rootfs", template.MetadataFile: `{"name":"default"}`} {
		if err := tw.WriteHeader(&tar.Header{Name: name, Mode: 0o644, Size: int64(len(data)), Typeflag: tar.TypeReg}); err != nil {
			t.Fatal(err)
		}
		tw.Write([]byte(data))
	}
	tw.Close()
	gz.Close()
	return buf.Bytes()
}

func TestInstallTemplateFromArtifactBootsWithTheDefaultKernel(t *testing.T) {
	h := newHarness(t)
	blob := artifactBlob(t)
	sum := sha256.Sum256(blob)
	digest := hex.EncodeToString(sum[:])
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.Write(blob) }))
	t.Cleanup(srv.Close)
	h.m.installer = &template.Installer{
		Store: h.m.store, StagingDir: filepath.Join(h.dataDir, "template-staging"), HTTP: srv.Client(),
		Names: map[string]bool{}, AccountImages: true,
		Grow: func(_ context.Context, p string, size int64) error { return os.Truncate(p, size) },
	}

	for name, args := range map[string]protocol.InstallTemplateArgs{
		"neither image nor artifact": {Name: "img-" + digest, Tag: digest[:12]},
		"both": {Name: "img-" + digest, Tag: digest[:12], Image: "ghcr.io/x/y:t",
			Artifact: &protocol.TemplateArtifact{URL: srv.URL + "/a", SHA256: digest}},
	} {
		if _, err := h.m.InstallTemplate(context.Background(), args); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}

	res, err := h.m.InstallTemplate(context.Background(), protocol.InstallTemplateArgs{
		Name: "img-" + digest, Tag: digest[:12], RootfsBytes: 1 << 20,
		Artifact: &protocol.TemplateArtifact{URL: srv.URL + "/a?X-Amz-Signature=x", SHA256: digest},
	})
	if err != nil || !res.Installed || res.RootfsBytes != 1<<20 {
		t.Fatalf("InstallTemplate = %+v, %v", res, err)
	}
	if _, err := h.m.Create(context.Background(), protocol.CreateArgs{SandboxID: testID, Template: "img-" + digest, VCPUs: 2, MemoryMB: 4096, WorkspaceGB: 10}); err != nil {
		t.Fatalf("create from the installed account image: %v", err)
	}
	kernel, err := os.ReadFile(filepath.Join(h.jailBase, "firecracker", testID, "root", strings.TrimPrefix(firecracker.KernelPath, "/")))
	if err != nil || string(kernel) != "kernel" {
		t.Fatalf("jail kernel = %q, %v; want the default template's", kernel, err)
	}
}
