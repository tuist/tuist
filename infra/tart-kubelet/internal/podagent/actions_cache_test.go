package podagent

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/guestnet"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
)

func TestVMPodsResolvesOnlyThisHostsRunningRunnerVMs(t *testing.T) {
	scheme := runtime.NewScheme()
	if err := corev1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	pod := func(name, node, ip string, phase corev1.PodPhase, runner bool) *corev1.Pod {
		labels := map[string]string{}
		if runner {
			labels[runnerPodLabel] = "true"
		}
		return &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "tuist-runners", UID: types.UID("uid-" + name), Labels: labels},
			Spec: corev1.PodSpec{NodeName: node}, Status: corev1.PodStatus{PodIP: ip, Phase: phase}}
	}
	reader := fake.NewClientBuilder().WithScheme(scheme).WithObjects(
		pod("runner", "mini-1", "192.168.64.5", corev1.PodRunning, true),
		pod("elsewhere", "mini-2", "192.168.64.6", corev1.PodRunning, true),
		pod("pending", "mini-1", "192.168.64.7", corev1.PodPending, true),
		pod("service", "mini-1", "192.168.64.8", corev1.PodRunning, false),
	).Build()
	pods := &vmPods{reader: reader, node: "mini-1"}

	caller, err := pods.caller(context.Background(), "192.168.64.5")
	if err != nil || caller.PodName != "runner" || caller.PodUID != "uid-runner" {
		t.Fatalf("caller = %+v, %v; want the runner Pod", caller, err)
	}
	for _, ip := range []string{"192.168.64.6", "192.168.64.7", "192.168.64.8", "10.10.0.20"} {
		if caller, err := pods.caller(context.Background(), ip); err == nil {
			t.Fatalf("%s resolved to %+v; only this host's running runner VMs may use the cache", ip, caller)
		}
	}
}

func TestGuestsOnlyRefusesTheHostsSegment(t *testing.T) {
	handler := guestsOnly(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusNoContent) }))
	for addr, want := range map[string]int{
		"192.168.64.5:50000": http.StatusNoContent,
		"192.168.67.9:50000": http.StatusNoContent,
		"192.168.68.1:50000": http.StatusForbidden,
		"10.20.0.14:50000":   http.StatusForbidden,
		"[fe80::1]:50000":    http.StatusForbidden,
	} {
		request := httptest.NewRequest(http.MethodGet, "/actions-cache/healthz", nil)
		request.RemoteAddr = addr
		recorder := httptest.NewRecorder()
		handler.ServeHTTP(recorder, request)
		if recorder.Code != want {
			t.Errorf("%s: status %d, want %d", addr, recorder.Code, want)
		}
	}
}

// Where the network guard enforces, an address counts only while it is pinned
// to the VM of the Pod that reports it.
func TestVMPodsNeedsThePinnedVM(t *testing.T) {
	scheme := runtime.NewScheme()
	if err := corev1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	pod := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Name: "runner", Namespace: "tuist-runners", UID: "uid-runner", Labels: map[string]string{runnerPodLabel: "true"}},
		Spec: corev1.PodSpec{NodeName: "mini-1"}, Status: corev1.PodStatus{PodIP: "192.168.64.5", Phase: corev1.PodRunning}}
	reader := fake.NewClientBuilder().WithScheme(scheme).WithObjects(pod).Build()
	var pinned string
	var pinErr error
	pods := &vmPods{reader: reader, node: "mini-1",
		pinned: func(string) (string, error) { return pinned, pinErr },
		macs: func() (map[string]string, error) {
			return map[string]string{VMNameForPod(pod): "6:dc:e6:54:7e:f0", "sibling": "9e:c1:89:b6:a2:da"}, nil
		}}

	pinned = "06:dc:e6:54:7e:f0"
	if caller, err := pods.caller(context.Background(), "192.168.64.5"); err != nil || caller.PodName != "runner" {
		t.Fatalf("caller = %+v, %v; want the pinned runner", caller, err)
	}
	pinned = "9e:c1:89:b6:a2:da"
	if caller, err := pods.caller(context.Background(), "192.168.64.5"); err == nil {
		t.Fatalf("a sibling pinned to the address resolved to %+v", caller)
	}
	pinErr = errors.New("not pinned")
	if caller, err := pods.caller(context.Background(), "192.168.64.5"); err == nil {
		t.Fatalf("an unpinned address resolved to %+v", caller)
	}
}

// Only an enforcing guard decides who may use the cache.
func TestActionsCacheAsksAnEnforcingGuard(t *testing.T) {
	for mode, asks := range map[guestnet.Mode]bool{guestnet.Off: false, guestnet.Observe: false, guestnet.Enforce: true} {
		cache := &ActionsCache{Custom: &CustomVolumes{Node: "mini-1", Tart: &tart.Client{}}, Network: &guestnet.Guard{Mode: mode}}
		if pods := cache.callers(); (pods.pinned != nil && pods.macs != nil) != asks {
			t.Fatalf("%s: asks the guard = %v", mode, !asks)
		}
	}
}

// Sandboxes share the bridge with runner VMs, so the guard must see both
// stores, and an address only for a runner VM.
func TestNetworkGuestsListsBothStores(t *testing.T) {
	client := func(vm, mac string) *tart.Client {
		home := t.TempDir()
		if err := os.MkdirAll(filepath.Join(home, "vms", vm), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(home, "vms", vm, "config.json"), []byte(`{"version":1,"macAddress":"`+mac+`"}`), 0o600); err != nil {
			t.Fatal(err)
		}
		return &tart.Client{HomeDir: home}
	}
	store := NewStore()
	started := time.Now()
	entry := &Entry{VMName: "runner", runStartedAt: started}
	entry.setWatchedIP("192.168.64.5", time.Now())
	store.Put("tuist-runners", "runner", entry)

	guests, err := NetworkGuests(store, client("runner", "06:dc:e6:54:7e:f0"), client("sandbox", "9e:c1:89:b6:a2:da"))(context.Background())
	want := []guestnet.Guest{{Name: "runner", MAC: "06:dc:e6:54:7e:f0", IP: "192.168.64.5", Started: started}, {Name: "sandbox", MAC: "9e:c1:89:b6:a2:da"}}
	if err != nil || !slices.Equal(guests, want) {
		t.Fatalf("guests = %+v, %v; want %+v", guests, err, want)
	}
}
