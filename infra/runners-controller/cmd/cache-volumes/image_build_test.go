package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	cachevolumes "github.com/tuist/tuist/infra/runner-cache"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/kubernetes/fake"
)

const imageBuildUse = "44444444-4444-4444-8444-444444444444"

// imageBuildAgent is an agent on node "node" whose builds namespace holds the
// build Pod "source-1" at 10.0.0.7 and whose runner namespace holds the runner
// Pod "runner" at 10.0.0.5. Its server answers /image-build with status.
func imageBuildAgent(t *testing.T, status int) (*agent, map[string]map[string]any) {
	t.Helper()
	root := t.TempDir()
	store, err := cachevolumes.Open(root, testBackend{})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { store.Close() })
	bodies := map[string]map[string]any{}
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var body map[string]any
		_ = json.NewDecoder(r.Body).Decode(&body)
		bodies[r.URL.Path] = body
		if r.URL.Path != "/image-build" {
			http.NotFound(w, r)
			return
		}
		if status != http.StatusOK {
			w.WriteHeader(status)
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"id": imageBuildUse, "account_id": 1, "scope": strings.Repeat("f", 64), "uid": 0, "can_publish": true, "volume_bytes": 30_000_000_000})
	}))
	t.Cleanup(upstream.Close)
	tokenPath := filepath.Join(root, "token")
	_ = os.WriteFile(tokenPath, []byte("agent-token"), 0600)
	build := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Name: "source-1", Namespace: "builds", UID: types.UID("build-uid"), Labels: map[string]string{"app.kubernetes.io/component": imageBuildLabel}}, Spec: corev1.PodSpec{NodeName: "node"}, Status: corev1.PodStatus{PodIP: "10.0.0.7", Phase: corev1.PodRunning}}
	runner := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Name: "runner", Namespace: "runners", UID: types.UID("uid"), Labels: map[string]string{"tuist.dev/runner": "true"}}, Spec: corev1.PodSpec{NodeName: "node"}, Status: corev1.PodStatus{PodIP: "10.0.0.5", Phase: corev1.PodRunning}}
	a := &agent{tokenPath: tokenPath, store: store, root: root, kube: fake.NewSimpleClientset(build, runner), namespace: "runners", imageBuildNamespace: "builds", node: "node", maxVolumeBytes: 100_000_000_000, authorizeURL: upstream.URL + "/authorize", http: upstream.Client()}
	return a, bodies
}

func requestImageBuild(t *testing.T, a *agent, pod, uid, ip string) (int, map[string]any) {
	t.Helper()
	body, _ := json.Marshal(map[string]any{"pod_name": pod, "pod_uid": uid})
	req := httptest.NewRequest("POST", "/image-build", bytes.NewReader(body))
	req.RemoteAddr = ip + ":1234"
	w := httptest.NewRecorder()
	a.serve(w, req)
	var response map[string]any
	_ = json.Unmarshal(w.Body.Bytes(), &response)
	return w.Code, response
}

func TestImageBuildGetsAGuestMountedVolume(t *testing.T) {
	a, bodies := imageBuildAgent(t, http.StatusOK)
	code, response := requestImageBuild(t, a, "source-1", "build-uid", "10.0.0.7")
	if code != http.StatusOK || response["id"] != imageBuildUse || response["directory"] != strings.Repeat("f", 64) {
		t.Fatalf("%d %v", code, response)
	}
	asked := bodies["/image-build"]
	if asked["uid"] != float64(0) || asked["pod_name"] != "source-1" || asked["pod_uid"] != "build-uid" || asked["node_name"] != "node" {
		t.Fatalf("server asked with %v", asked)
	}
	slots, err := a.store.Snapshot()
	if err != nil || len(slots) != 1 || slots[0].Mount != cachevolumes.MountGuest || slots[0].Kind != "" || slots[0].State != "active" {
		t.Fatalf("journal %v, %v", slots, err)
	}
}

func TestImageBuildRequestsComeFromALiveBuildPod(t *testing.T) {
	a, bodies := imageBuildAgent(t, http.StatusOK)
	for _, c := range []struct{ name, pod, uid, ip string }{
		{"another address", "source-1", "build-uid", "10.0.0.9"},
		{"another uid", "source-1", "other", "10.0.0.7"},
		{"a runner", "runner", "uid", "10.0.0.5"},
	} {
		if code, _ := requestImageBuild(t, a, c.pod, c.uid, c.ip); code != http.StatusForbidden {
			t.Fatalf("%s answered %d", c.name, code)
		}
	}
	a.imageBuildNamespace = ""
	if code, _ := requestImageBuild(t, a, "source-1", "build-uid", "10.0.0.7"); code != http.StatusForbidden {
		t.Fatalf("without a builds namespace answered %d", code)
	}
	if len(bodies) != 0 {
		t.Fatalf("forwarded %v", bodies)
	}
}

func TestImageBuildRefusedByTheServerGetsNoVolume(t *testing.T) {
	a, _ := imageBuildAgent(t, http.StatusForbidden)
	if code, _ := requestImageBuild(t, a, "source-1", "build-uid", "10.0.0.7"); code != http.StatusForbidden {
		t.Fatalf("answered %d", code)
	}
	if slots, _ := a.store.Snapshot(); len(slots) != 0 {
		t.Fatalf("journaled %v", slots)
	}
}
