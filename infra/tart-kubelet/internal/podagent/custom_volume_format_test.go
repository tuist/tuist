package podagent

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	cachevolumes "github.com/tuist/tuist/infra/runner-cache"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
)

// A guest's volume and the server's lineage must agree on the format: an ASIF
// disk never takes a share image's lineage, nor the reverse, and a host that
// attaches no USB disks never asks the server for one.
func TestCustomMailboxKeepsBlockAndShareVolumesApart(t *testing.T) {
	const id = "11111111-1111-4111-8111-111111111111"
	for _, tc := range []struct {
		name        string
		request     string
		disks       bool
		serverGives string
		wantFormat  any
		wantEnded   bool
	}{
		{name: "block volume on a host without USB disks", request: `{"key":"deps","uid":501,"block":true}`},
		{name: "block volume given a share lineage", request: `{"key":"deps","uid":501,"block":true}`, disks: true, serverGives: "", wantFormat: cachevolumes.FormatASIF, wantEnded: true},
		{name: "share volume given an ASIF lineage", request: `{"key":"deps","uid":501}`, disks: true, serverGives: cachevolumes.FormatASIF, wantEnded: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			root := t.TempDir()
			pod := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Name: "job", Namespace: "runners", UID: "job-uid"}}
			share := filepath.Join(root, "pods", string(pod.UID))
			if err := os.MkdirAll(share, 0755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(share, "cache.request"), []byte(tc.request), 0600); err != nil {
				t.Fatal(err)
			}
			var operations []string
			var authorized map[string]any
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				var body map[string]any
				_ = json.NewDecoder(r.Body).Decode(&body)
				operations = append(operations, strings.TrimPrefix(r.URL.Path, "/"))
				if r.URL.Path == "/authorize" {
					authorized = body
					_ = json.NewEncoder(w).Encode(cachevolumes.Identity{ID: id, Account: 1, Scope: strings.Repeat("a", 64), VolumeBytes: 50_000_000_000, Format: tc.serverGives})
					return
				}
				if body["id"] != id || body["state"] != "deleted" {
					t.Errorf("reported %v", body)
				}
				_, _ = w.Write([]byte("{}"))
			}))
			t.Cleanup(server.Close)
			c := &CustomVolumes{Root: root, URL: server.URL, HTTP: server.Client(), Node: "host", Namespace: "runners", MaxVolumeBytes: 100_000_000_000,
				tokenValue: "token", tokenUntil: time.Now().Add(time.Hour)}
			if tc.disks {
				c.Disks = &USBDisks{Root: filepath.Join(root, "block"), Shares: root}
			}

			if err := c.requests(context.Background(), pod); err != nil {
				t.Fatal(err)
			}

			response := readCustomResponse(t, filepath.Join(share, "cache.request.response"))
			if response["id"] != nil || response["reason"] != "denied" {
				t.Fatal("mismatched volume handed to the guest:", response)
			}
			if !tc.disks {
				if len(operations) != 0 {
					t.Fatal("asked the server for a disk this host cannot attach:", operations)
				}
				return
			}
			if authorized["format"] != tc.wantFormat {
				t.Fatalf("authorized format %v, want %v", authorized["format"], tc.wantFormat)
			}
			if ended := strings.Join(operations, ",") == "authorize,report"; ended != tc.wantEnded {
				t.Fatal("server operations:", operations)
			}
		})
	}
}
