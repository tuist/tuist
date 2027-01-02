package controllers

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	tuistv1 "github.com/tuist/tuist/infra/runners-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/runners-controller/internal/scaling"
	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	clientgoscheme "k8s.io/client-go/kubernetes/scheme"
	"k8s.io/utils/ptr"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
	"sigs.k8s.io/controller-runtime/pkg/client/interceptor"
	"sigs.k8s.io/controller-runtime/pkg/controller"
	"sigs.k8s.io/controller-runtime/pkg/event"
	"sigs.k8s.io/controller-runtime/pkg/handler"
	"sigs.k8s.io/controller-runtime/pkg/reconcile"
	"sigs.k8s.io/controller-runtime/pkg/source"
)

// From 2026-12-29 08:00 to 12-31 10:00 UTC the autoscaler's reconciles took
// 2.0 s instead of 1.3 s on average. Its twelve workers were busy all the
// time, the Linux grant reporter ran every 12 to 13 s, and grants that expire
// after 15 s reached 17 to 47 s old on every Linux host at once. This runs
// that load 20 times faster through the controller-runtime priority queue and
// workers the manager runs: the 5 s poll is 250 ms, and every Kubernetes call
// is slowed until reconciles average about 2 s. Published from the reporter's
// reconcile, grants reached 13 s here. They must stay within 10 s, and a grant
// must count a runner that started before it was observed.
func TestSandboxGrantsStayFreshWhileTheAutoscalerQueueIsSaturated(t *testing.T) {
	const (
		scale = 20
		poll  = 5 * time.Second / scale
		limit = 10 * time.Second / scale
	)
	// Production ran 50 pools and 34 Linux sandbox hosts on 2026-12-30. The
	// Macs' grants are published beside the Linux ones.
	var objs []client.Object
	pools := 0
	for i := range 30 {
		objs = append(objs, linuxFleetPool(fmt.Sprintf("pool-%02d", i), 1, 8192, 0, 10))
		pools++
	}
	for i := range 20 {
		objs = append(objs, macosFleetPool(fmt.Sprintf("mac-pool-%02d", i), "rack", 1, 0, 10))
		pools++
	}
	for i := range 34 {
		node := fmt.Sprintf("node-%02d", i)
		objs = append(objs, linuxNodeWithResources(node, "runners-linux", 64, 256*1024), sandboxDaemonPod("daemon-"+node, node, 8, 8, false))
	}
	for i := range 10 {
		mac := macosNode(fmt.Sprintf("mac-%02d", i), "rack")
		objs = append(objs, mac, &corev1.Pod{
			ObjectMeta: metav1.ObjectMeta{Name: mac.Name + "-control", Namespace: "tuist-sandboxes", Labels: map[string]string{macosSandboxRole: "control"}},
			Spec:       corev1.PodSpec{NodeName: mac.Name},
		})
	}
	scheme := runtime.NewScheme()
	_ = clientgoscheme.AddToScheme(scheme)
	_ = tuistv1.AddToScheme(scheme)
	// A slow apiserver: every call waits, every 50th ten times as long.
	var calls atomic.Int64
	slow := func() {
		delay := 7 * time.Millisecond
		if calls.Add(1)%50 == 0 {
			delay *= 10
		}
		time.Sleep(delay)
	}
	c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(objs...).
		WithStatusSubresource(&tuistv1.RunnerPool{}).
		WithInterceptorFuncs(interceptor.Funcs{
			Get: func(ctx context.Context, c client.WithWatch, key client.ObjectKey, obj client.Object, opts ...client.GetOption) error {
				slow()
				return c.Get(ctx, key, obj, opts...)
			},
			List: func(ctx context.Context, c client.WithWatch, list client.ObjectList, opts ...client.ListOption) error {
				slow()
				return c.List(ctx, list, opts...)
			},
			Patch: func(ctx context.Context, c client.WithWatch, obj client.Object, patch client.Patch, opts ...client.PatchOption) error {
				slow()
				return c.Patch(ctx, obj, patch, opts...)
			},
		}).Build()

	type grant struct {
		received time.Time
		scaling.SandboxAllocation
	}
	var mu sync.Mutex
	var grants []grant
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.URL.Path != "/api/internal/sandboxes/allocation" {
			// Every pool has work queued, so none is left idle.
			_ = json.NewEncoder(w).Encode(scaling.Signals{Queued: 1, Claimed: 1, Occupied: 1})
			return
		}
		var g grant
		if err := json.NewDecoder(req.Body).Decode(&g.SandboxAllocation); err != nil {
			t.Error(err)
		}
		g.received = time.Now()
		mu.Lock()
		grants = append(grants, g)
		mu.Unlock()
		w.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()
	tokenPath := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(tokenPath, []byte("test-token"), 0o600); err != nil {
		t.Fatal(err)
	}
	signals := scaling.NewClient(server.URL)
	signals.TokenPath = tokenPath
	signals.CacheTTL = 4 * time.Second / scale
	r := &AutoscalerReconciler{Client: c, Scheme: scheme, SignalsClient: signals, PollInterval: poll, SandboxesNamespace: "tuist-sandboxes"}

	var reconciles, busy atomic.Int64
	workers, err := controller.NewTypedUnmanaged("autoscaler", controller.TypedOptions[reconcile.Request]{
		MaxConcurrentReconciles: autoscalerWorkers,
		UsePriorityQueue:        ptr.To(true),
		SkipNameValidation:      ptr.To(true),
		Reconciler: reconcile.Func(func(ctx context.Context, req reconcile.Request) (reconcile.Result, error) {
			start := time.Now()
			defer func() { reconciles.Add(1); busy.Add(int64(time.Since(start))) }()
			return r.Reconcile(ctx, req)
		}),
	})
	if err != nil {
		t.Fatal(err)
	}
	events := make(chan event.GenericEvent, pools)
	if err := workers.Watch(source.Channel(events, &handler.EnqueueRequestForObject{})); err != nil {
		t.Fatal(err)
	}
	for _, obj := range objs {
		if pool, ok := obj.(*tuistv1.RunnerPool); ok {
			events <- event.GenericEvent{Object: pool}
		}
	}
	ctx, cancel := context.WithCancel(context.Background())
	var running sync.WaitGroup
	running.Go(func() { _ = workers.Start(ctx) })
	running.Go(func() { _ = r.renewSandboxGrants(ctx) })

	// A runner lands on a host midway. A grant observed after it must not
	// offer its memory; one the server had before it did.
	time.Sleep(20 * poll)
	runner := busyLinuxRunner("arrived", "pool-00", "node-00", 64)
	creating := time.Now()
	if err := c.Create(context.Background(), runner); err != nil {
		t.Fatal(err)
	}
	arrived := time.Now()
	time.Sleep(20 * poll)
	end := time.Now()
	cancel()
	running.Wait()

	mean := time.Duration(busy.Load() / max(reconciles.Load(), 1))
	t.Logf("%d reconciles, mean %v (%v unscaled); %d grants", reconciles.Load(), mean, mean*scale, len(grants))
	// The load is Dec 30's: the workers cannot keep every pool on its poll.
	if demand := time.Duration(pools) * mean / autoscalerWorkers; demand < poll {
		t.Fatalf("queue not saturated: %d pools at %v each need %v of twelve workers per %v poll", pools, mean, demand, poll)
	}
	if len(grants) == 0 {
		t.Fatal("no grants published")
	}
	// How old each host's grant got before the next one replaced it.
	var oldest time.Duration
	held := map[string]time.Time{}
	for _, g := range grants {
		if observed, ok := held[g.Node]; ok {
			oldest = max(oldest, g.received.Sub(observed))
		}
		held[g.Node] = g.ObservedAt
	}
	for _, observed := range held {
		oldest = max(oldest, end.Sub(observed))
	}
	var before, after *grant
	for i := range grants {
		if grants[i].Node != "node-00" {
			continue
		}
		if grants[i].received.Before(creating) {
			before = &grants[i]
		} else if !grants[i].ObservedAt.Before(arrived) && after == nil {
			after = &grants[i]
		}
	}
	t.Logf("oldest grant the server held: %v (%v unscaled)", oldest, oldest*scale)
	if oldest > limit {
		t.Fatalf("a grant reached %v (%v unscaled) before its renewal, want at most %v (%v unscaled)", oldest, oldest*scale, limit, limit*scale)
	}
	if before == nil || after == nil {
		t.Fatal("no grants on both sides of the runner's arrival")
	}
	runnerBytes := resource.MustParse("64Gi")
	if after.FreeBytes > before.FreeBytes-runnerBytes.Value() {
		t.Fatalf("free bytes %d after a 64 GiB runner started, %d before", after.FreeBytes, before.FreeBytes)
	}
}
