package imagebuild

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestAnonymousPullVerifiesContentAndPlatform(t *testing.T) {
	original := layout(t, nil, baseLayer())
	var idx index
	raw, _ := os.ReadFile(filepath.Join(original, "index.json"))
	if err := json.Unmarshal(raw, &idx); err != nil {
		t.Fatal(err)
	}
	source := "docker.io/library/guest@" + idx.Manifests[0].Digest
	for _, scenario := range []string{"valid", "corrupted", "too-large", "unauthorized"} {
		t.Run(scenario, func(t *testing.T) {
			client := &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
				body, status := `{"token":"anonymous-token"}`, 200
				if r.URL.Host == "auth.docker.io" {
					if r.Header.Get("Authorization") != "" {
						t.Fatal("token endpoint received credentials")
					}
				} else {
					if r.URL.Host != "registry-1.docker.io" || r.Header.Get("Authorization") != "Bearer anonymous-token" {
						t.Fatal("unexpected registry request")
					}
					digest := filepath.Base(r.URL.Path)
					data, err := os.ReadFile(filepath.Join(original, "blobs", "sha256", strings.TrimPrefix(digest, "sha256:")))
					if err != nil {
						t.Fatal(err)
					}
					body = string(data)
					if scenario == "corrupted" {
						body += "corrupted"
					}
				}
				if scenario == "unauthorized" {
					status = 401
				}
				return &http.Response{StatusCode: status, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(body))}, nil
			})}
			destination := filepath.Join(t.TempDir(), "layout")
			limit := int64(1 << 20)
			if scenario == "too-large" {
				limit = 10
			}
			err := pull(context.Background(), client, source, destination, limit, nil)
			if scenario == "valid" {
				if err != nil {
					t.Fatal(err)
				}
				img, err := openLayout(destination)
				if err != nil {
					t.Fatal(err)
				}
				if img.digest != idx.Manifests[0].Digest {
					t.Fatal("lost source identity")
				}
			} else {
				if err == nil {
					t.Fatal("accepted invalid download")
				}
				if _, err := os.Stat(destination); !os.IsNotExist(err) {
					t.Fatal("failed pull retained partial layout")
				}
			}
		})
	}
}

func TestPublicTransportRejectsLocalEndpointsAndRedirects(t *testing.T) {
	for _, address := range []string{"127.0.0.1", "10.0.0.1", "169.254.169.254", "100.64.0.1", "::1", "::ffff:10.0.0.1", "2002:a00:1::1", "64:ff9b::a00:1"} {
		if publicIP(netip.MustParseAddr(address)) {
			t.Errorf("accepted %s", address)
		}
	}
	for _, address := range []string{"1.1.1.1", "2606:4700:4700::1111"} {
		if !publicIP(netip.MustParseAddr(address)) {
			t.Errorf("rejected %s", address)
		}
	}
	client := PublicHTTPClient()
	defer client.CloseIdleConnections()
	for _, endpoint := range []string{"https://127.0.0.1/x", "http://127.0.0.1/x", "https://[::1]/x"} {
		if _, err := client.Get(endpoint); err == nil {
			t.Errorf("accepted %s", endpoint)
		}
	}
	first, _ := http.NewRequest("GET", "https://ghcr.io/blob", nil)
	next, _ := http.NewRequest("GET", "https://objects.example.com/blob", nil)
	next.Header.Set("Authorization", "Bearer private")
	if err := client.CheckRedirect(next, []*http.Request{first}); err != nil {
		t.Fatal(err)
	}
	if next.Header.Get("Authorization") != "" {
		t.Fatal("leaked token across hosts")
	}
	next.URL.Scheme = "http"
	if err := client.CheckRedirect(next, []*http.Request{first}); err == nil {
		t.Fatal("allowed HTTPS downgrade")
	}
}

func TestExpandedBudgetCountsDiscardedContent(t *testing.T) {
	opts := options(t, layout(t, nil, append(baseLayer(), reg("discarded", strings.Repeat("x", 8192))), []file{reg(".wh.discarded", "")}))
	opts.Limits.ExpandedBytes = 4096
	if _, _, err := prepare(opts); err == nil || !strings.Contains(fmt.Sprint(err), "expanded-layer limit") {
		t.Fatalf("discarded content bypassed limit: %v", err)
	}
	reader := &expandedReader{Reader: strings.NewReader("xx"), image: &image{maxExpanded: 1, remainingExpanded: 1}}
	for i := 0; i < 3; i++ {
		if _, err := reader.Read(make([]byte, 10)); err == nil {
			t.Fatal("exhausted reader did not fail")
		}
	}
}

func TestPrivatePullUsesOnlyTheGivenToken(t *testing.T) {
	original := layout(t, nil, baseLayer())
	var idx index
	raw, _ := os.ReadFile(filepath.Join(original, "index.json"))
	if err := json.Unmarshal(raw, &idx); err != nil {
		t.Fatal(err)
	}
	private := &Private{Host: "images.example.com", Token: "pull-token"}
	repo := "accounts/7/0190a8a4-7c1e-7b2a-9f00-1a2b3c4d5e6f"
	client := &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if r.URL.Host != "images.example.com" || r.Header.Get("Authorization") != "Bearer pull-token" ||
			!strings.HasPrefix(r.URL.Path, "/v2/"+repo+"/") {
			t.Fatalf("unexpected request to %s", r.URL)
		}
		data, err := os.ReadFile(filepath.Join(original, "blobs", "sha256", strings.TrimPrefix(filepath.Base(r.URL.Path), "sha256:")))
		if err != nil {
			t.Fatal(err)
		}
		return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(string(data)))}, nil
	})}
	destination := filepath.Join(t.TempDir(), "layout")
	if err := pull(context.Background(), client, "images.example.com/"+repo+"@"+idx.Manifests[0].Digest, destination, 1<<20, private); err != nil {
		t.Fatal(err)
	}
	// Only account repositories, and never the token for a public source or
	// without the private registry configured.
	for _, c := range []struct {
		source  string
		private *Private
	}{
		{"images.example.com/library/alpine@" + idx.Manifests[0].Digest, private},
		{"images.example.com/" + repo + "@" + idx.Manifests[0].Digest, nil},
		{"images.example.com/" + repo + "@" + idx.Manifests[0].Digest, &Private{Host: "images.example.com"}},
	} {
		if err := pull(context.Background(), client, c.source, filepath.Join(t.TempDir(), "layout"), 1<<20, c.private); err == nil {
			t.Fatalf("accepted %s", c.source)
		}
	}
}
