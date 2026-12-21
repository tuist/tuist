package imagebuild

import (
	"archive/tar"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
)

// Artifact describes a completed conversion, not a boot-qualified image.
type Artifact struct {
	SHA256      string `json:"sha256"`
	Bytes       int64  `json:"bytes"`
	RootfsBytes int64  `json:"rootfs_bytes"`
	ImageDigest string `json:"image_digest"`
}

// Publish puts only the rootfs and its metadata at one presigned URL. It never
// prints that URL, follows upload redirects, or obtains storage credentials.
func Publish(ctx context.Context, dir, destination string, meta *Metadata) (*Artifact, error) {
	client := PublicHTTPClient()
	defer client.CloseIdleConnections()
	return publish(ctx, client, dir, destination, meta)
}

func publish(ctx context.Context, client *http.Client, dir, destination string, meta *Metadata) (*Artifact, error) {
	u, err := url.Parse(destination)
	if err != nil || u.Scheme != "https" || u.User != nil || (u.Port() != "" && u.Port() != "443") {
		return nil, fmt.Errorf("upload requires HTTPS")
	}
	archive := filepath.Join(dir, ".template.tar.gz")
	defer os.Remove(archive)
	f, err := os.Create(archive)
	if err != nil {
		return nil, err
	}
	h := sha256.New()
	limited := &archiveWriter{writer: io.MultiWriter(f, h), remaining: 4 << 30}
	gz := gzip.NewWriter(limited)
	tw := tar.NewWriter(gz)
	result := &Artifact{ImageDigest: meta.ImageDigest}
	for _, name := range []string{"rootfs.ext4", "metadata.json"} {
		input, openErr := os.Open(filepath.Join(dir, name))
		if openErr != nil {
			f.Close()
			return nil, openErr
		}
		info, statErr := input.Stat()
		if statErr != nil {
			input.Close()
			f.Close()
			return nil, statErr
		}
		if name == "rootfs.ext4" {
			result.RootfsBytes = info.Size()
		}
		err = tw.WriteHeader(&tar.Header{Name: name, Mode: 0o644, Size: info.Size(), Typeflag: tar.TypeReg})
		if err == nil {
			_, err = io.Copy(tw, &contextReader{ctx, input})
		}
		input.Close()
		if err != nil {
			f.Close()
			return nil, err
		}
	}
	if err = tw.Close(); err != nil {
		f.Close()
		return nil, err
	}
	if err = gz.Close(); err != nil {
		f.Close()
		return nil, err
	}
	if err = f.Close(); err != nil {
		return nil, err
	}
	result.Bytes = (4 << 30) - limited.remaining
	result.SHA256 = hex.EncodeToString(h.Sum(nil))
	f, err = os.Open(archive)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	req, err := http.NewRequestWithContext(ctx, http.MethodPut, destination, f)
	if err != nil {
		return nil, fmt.Errorf("invalid upload request")
	}
	req.ContentLength = result.Bytes
	client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	response, err := client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("artifact upload failed")
	}
	defer response.Body.Close()
	if response.StatusCode < 200 || response.StatusCode >= 300 {
		return nil, fmt.Errorf("artifact upload returned HTTP %d", response.StatusCode)
	}
	return result, nil
}

type archiveWriter struct {
	writer    io.Writer
	remaining int64
}

func (w *archiveWriter) Write(p []byte) (int, error) {
	if int64(len(p)) > w.remaining {
		return 0, fmt.Errorf("converted archive exceeds 4 GiB")
	}
	n, err := w.writer.Write(p)
	w.remaining -= int64(n)
	return n, err
}

type contextReader struct {
	ctx context.Context
	io.Reader
}

func (r *contextReader) Read(p []byte) (int, error) {
	if err := r.ctx.Err(); err != nil {
		return 0, err
	}
	return r.Reader.Read(p)
}
