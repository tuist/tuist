package imagebuild

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestPublishArtifactAndRejectUploadRedirect(t *testing.T) {
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, "rootfs.ext4"), []byte("disk contents"), 0o600)
	os.WriteFile(filepath.Join(dir, "metadata.json"), []byte(`{"name":"test"}`), 0o600)
	os.WriteFile(filepath.Join(dir, "not-an-artifact"), []byte("private"), 0o600)
	for _, status := range []int{200, 307, 403} {
		client := &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
			body, err := io.ReadAll(r.Body)
			if err != nil {
				t.Fatal(err)
			}
			if r.Method != "PUT" || r.ContentLength != int64(len(body)) {
				t.Fatal("invalid upload request")
			}
			gz, err := gzip.NewReader(bytes.NewReader(body))
			if err != nil {
				t.Fatal(err)
			}
			defer gz.Close()
			tr := tar.NewReader(gz)
			for _, name := range []string{"rootfs.ext4", "metadata.json"} {
				h, err := tr.Next()
				if err != nil || h.Name != name {
					t.Fatal("unexpected archive entry", h, err)
				}
				got, _ := io.ReadAll(tr)
				want, _ := os.ReadFile(filepath.Join(dir, name))
				if !bytes.Equal(got, want) {
					t.Fatal("changed archive content")
				}
			}
			if _, err := tr.Next(); err != io.EOF {
				t.Fatal("extra archive entry")
			}
			return &http.Response{StatusCode: status, Header: http.Header{"Location": {"https://evil.example/upload"}}, Body: io.NopCloser(strings.NewReader(""))}, nil
		})}
		result, err := publish(context.Background(), client, dir, "https://storage.example/object?signature=secret", &Metadata{ImageDigest: "sha256:abc"})
		if status == 200 {
			if err != nil || result.RootfsBytes != 13 || result.Bytes <= 0 || len(result.SHA256) != sha256.Size*2 {
				t.Fatal("invalid artifact", result, err)
			}
		} else if err == nil || strings.Contains(fmt.Sprint(err), "signature") || strings.Contains(fmt.Sprint(err), "secret") {
			t.Fatal("upload failed to reject or redact", err)
		}
		if _, err := os.Stat(filepath.Join(dir, ".template.tar.gz")); !os.IsNotExist(err) {
			t.Fatal("retained temporary archive")
		}
	}
}
