package controllers

import (
	"context"
	"sync"

	corev1 "k8s.io/api/core/v1"
	"sigs.k8s.io/controller-runtime/pkg/client"
)

// clusterPods shares the autoscaler workers' uncached reads of every Pod in
// the cluster. Sandbox capacity counts every Pod on a fleet's hosts, whatever
// its namespace, and the manager caches only the runners namespace, so the
// read goes to the apiserver. On 2026-12-22 the cluster held 1,909 Pods: one
// read allocated about 60 MB and kept 36 MB until its reconcile ended. While a
// macOS sandbox waited for room, every darwin pool read it at once beside the
// two grant reporters, and twelve workers doing so OOM-killed the manager at
// its 1 GiB limit 44 times in a week. Each kill left every Mac's grant stale,
// so sandboxes found no host until the manager came back.
//
// Reads run one at a time. A caller joins the read that has not started yet,
// so the Pods it gets were read after it asked, as from its own List.
type clusterPods struct {
	mu      sync.Mutex
	turn    sync.Mutex
	waiting *clusterPodsRead
}

type clusterPodsRead struct {
	done chan struct{}
	pods []corev1.Pod
	err  error
}

// list returns every Pod in the cluster. Callers share the slice, so they
// must not modify it.
func (c *clusterPods) list(ctx context.Context, reader client.Reader) ([]corev1.Pod, error) {
	c.mu.Lock()
	read := c.waiting
	first := read == nil
	if first {
		read = &clusterPodsRead{done: make(chan struct{})}
		c.waiting = read
	}
	c.mu.Unlock()

	if first {
		c.turn.Lock()
		// Callers from here on asked after this read started; they wait for
		// the next one.
		c.mu.Lock()
		c.waiting = nil
		c.mu.Unlock()
		var pods corev1.PodList
		read.err = reader.List(ctx, &pods)
		read.pods = pods.Items
		c.turn.Unlock()
		close(read.done)
	}

	select {
	case <-read.done:
		return read.pods, read.err
	case <-ctx.Done():
		return nil, ctx.Err()
	}
}
