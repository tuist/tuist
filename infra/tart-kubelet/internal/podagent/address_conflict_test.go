package podagent

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/guestnet"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
)

// Stopping a VM that has a job would kill the job, so anything short of proof
// that it has none keeps it.
func TestReplaceConflictedStopsOnlyARunnerThatNeverConnected(t *testing.T) {
	stuck := map[string]string{
		"runner-heartbeat":  "polling",
		"prewarm-timing":    "http=000 dns=0.000 connect=0.000",
		"first-poll-timing": "http=000 dns=0.000 connect=0.000",
	}
	for name, test := range map[string]struct {
		files map[string]string
		pod   func(*corev1.Pod)
		stops bool
	}{
		"never connected":              {stops: true},
		"no prewarm report":            {files: map[string]string{"prewarm-timing": "-"}, stops: true},
		"guest took a job":             {files: map[string]string{"runner-heartbeat": "claimed"}},
		"no heartbeat":                 {files: map[string]string{"runner-heartbeat": "-"}},
		"first poll was answered":      {files: map[string]string{"first-poll-timing": "http=204 dns=0.004"}},
		"first poll timed out waiting": {files: map[string]string{"first-poll-timing": "http=000 dns=0.004 connect=0.031 tls=0.060 ttfb=0.000 total=10.001"}},
		"first poll still running":     {files: map[string]string{"first-poll-timing": "-"}},
		"first poll without status":    {files: map[string]string{"first-poll-timing": "dns=0.004"}},
		"prewarm was answered":         {files: map[string]string{"prewarm-timing": "http=200 dns=0.004"}},
		"server gave it an owner":      {pod: func(p *corev1.Pod) { p.Labels[runnerPoolOwnerLabel] = "7" }},
		"server gave it an account":    {pod: func(p *corev1.Pod) { p.Labels[runnerAccountLabel] = "7" }},
		"already going": {pod: func(p *corev1.Pod) {
			p.DeletionTimestamp, p.Finalizers = &metav1.Time{Time: time.Now()}, []string{PodFinalizer}
		}},
		"not a runner": {pod: func(p *corev1.Pod) { delete(p.Labels, runnerPodLabel) }},
	} {
		t.Run(name, func(t *testing.T) {
			dir := t.TempDir()
			calls, bin, status := filepath.Join(dir, "calls"), filepath.Join(dir, "faketart"), filepath.Join(dir, "status")
			if err := os.WriteFile(bin, []byte("#!/bin/sh\necho \"$@\" >>"+calls+"\n"), 0o755); err != nil {
				t.Fatal(err)
			}
			if err := os.Mkdir(status, 0o755); err != nil {
				t.Fatal(err)
			}
			for file, content := range stuck {
				if changed, ok := test.files[file]; ok {
					content = changed
				}
				if content == "-" {
					continue
				}
				if err := os.WriteFile(filepath.Join(status, file), []byte(content+"\n"), 0o644); err != nil {
					t.Fatal(err)
				}
			}
			pod := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Namespace: "tuist-runners", Name: "stuck", Labels: map[string]string{runnerPodLabel: "true"}}}
			if test.pod != nil {
				test.pod(pod)
			}
			store := NewStore()
			store.Put("tuist-runners", "neighbour", &Entry{VMName: "vm-neighbour", StatusDir: status})
			store.Put(pod.Namespace, pod.Name, &Entry{VMName: "vm-stuck", StatusDir: status})
			r := &Reconciler{CachedClient: newPodTestClient(t, pod), Tart: &tart.Client{Binary: bin}, Store: store}

			if got := r.ReplaceConflicted(context.Background(), guestnet.Guest{Name: "vm-stuck", IP: "192.168.64.3"}); got != test.stops {
				t.Fatalf("replaced = %v; want %v", got, test.stops)
			}
			var ran []byte
			for deadline := time.Now().Add(5 * time.Second); test.stops && len(ran) == 0 && time.Now().Before(deadline); time.Sleep(10 * time.Millisecond) {
				ran, _ = os.ReadFile(calls)
			}
			if !test.stops {
				time.Sleep(50 * time.Millisecond)
				ran, _ = os.ReadFile(calls)
			}
			want := ""
			if test.stops {
				want = "stop vm-stuck --timeout 1\n"
			}
			if string(ran) != want {
				t.Fatalf("tart ran %q; want %q", ran, want)
			}
		})
	}
}
