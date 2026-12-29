package checkout

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	cachevolumes "github.com/tuist/tuist/infra/runner-cache"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

func TestClientSpeaksTheAgentsEndpoints(t *testing.T) {
	var cold bool
	agent := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		reader := bufio.NewReader(r.Body)
		line, _ := reader.ReadBytes('\n')
		var request struct {
			PodName string                 `json:"pod_name"`
			Grant   protocol.CheckoutGrant `json:"grant"`
		}
		if err := json.Unmarshal(line, &request); err != nil || request.PodName != "sandboxd-x" || request.Grant != testGrant {
			t.Errorf("%s: request %q %v", r.URL.Path, line, err)
		}
		switch r.URL.Path {
		case "/sandbox-checkout/seed":
			if cold {
				w.WriteHeader(http.StatusNotFound)
				io.WriteString(w, `{"error":"cold"}`)
				return
			}
			io.WriteString(w, "tree")
		case "/sandbox-checkout/export":
			if rest, _ := io.ReadAll(reader); string(rest) != "archive" {
				t.Errorf("export body %q", rest)
			}
			w.WriteHeader(http.StatusAccepted)
		default:
			w.WriteHeader(http.StatusForbidden)
			io.WriteString(w, `{"error":"forbidden"}`)
		}
	}))
	defer agent.Close()
	client := &Client{URL: agent.URL + "/", PodName: "sandboxd-x", HTTP: agent.Client()}
	tree, err := client.Seed(context.Background(), testGrant)
	if err != nil {
		t.Fatal(err)
	}
	if data, _ := io.ReadAll(tree); string(data) != "tree" {
		t.Fatalf("seed %q", data)
	}
	tree.Close()
	cold = true
	if _, err := client.Seed(context.Background(), testGrant); !errors.Is(err, ErrCold) {
		t.Fatalf("cold seed: %v", err)
	}
	if err := client.Export(context.Background(), testGrant, strings.NewReader("archive")); err != nil {
		t.Fatal(err)
	}
	client.URL = agent.URL + "/elsewhere"
	if err := client.Export(context.Background(), testGrant, strings.NewReader("archive")); err == nil || !strings.Contains(err.Error(), "forbidden") {
		t.Fatalf("refused export: %v", err)
	}
}

// The client asks for an uncompressed copy, and still takes the zstd one an
// agent that does not know the field sends.
func TestCacheImageTakesEitherFormat(t *testing.T) {
	master := filepath.Join(t.TempDir(), "master.img")
	want := make([]byte, 1<<20)
	copy(want[300<<10:], "ext4 cache contents")
	if err := os.WriteFile(master, want, 0o600); err != nil {
		t.Fatal(err)
	}
	for name, knows := range map[string]bool{"current agent": true, "older agent": false} {
		t.Run(name, func(t *testing.T) {
			agent := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				var request struct {
					Uncompressed bool `json:"uncompressed"`
				}
				if err := json.NewDecoder(r.Body).Decode(&request); err != nil || !request.Uncompressed {
					t.Errorf("the client did not ask for an uncompressed copy: %v", err)
				}
				image, err := os.Open(master)
				if err != nil {
					t.Error(err)
					return
				}
				defer image.Close()
				write := cachevolumes.WriteImage
				if knows {
					write = cachevolumes.WriteUncompressedImage
				}
				if err := write(w, image); err != nil {
					t.Error(err)
				}
			}))
			defer agent.Close()
			client := &Client{URL: agent.URL, PodName: "sandboxd-x", HTTP: agent.Client()}
			dst := filepath.Join(t.TempDir(), "copy.img")
			generation, copied, err := client.CacheImage(context.Background(), protocol.CacheGrant{BaseGeneration: 4}, nil, dst, 1<<20)
			if err != nil || !copied || generation != 4 {
				t.Fatalf("generation %d, copied %t: %v", generation, copied, err)
			}
			if got, _ := os.ReadFile(dst); !bytes.Equal(got, want) {
				t.Fatal("the copy differs from the master")
			}
		})
	}
}
