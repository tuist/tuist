package controllers

import (
	"context"
	"sync"
	"time"

	corev1 "k8s.io/api/core/v1"
)

// reconcileTimings accumulates how long one reconcile waited on each kind of
// external call, so the completion line shows where a slow pass went. A pass
// can sample the same pods several times, so calls are summed and counted.
type reconcileTimings struct {
	start time.Time

	mu     sync.Mutex
	totals map[string]time.Duration
	counts map[string]int
}

type reconcileTimingsKey struct{}

// Timed call kinds, logged as <kind>Ms and <kind>s. Polls and the stable
// probe overlap other work, so the pass's own wait on them is timed apart
// from the calls: totalMs minus the waits, Route53 reads and status writes
// is API server work.
const (
	statusPollTiming      = "statusPoll"
	statusPollWaitTiming  = "statusPollWait"
	stableProbeTiming     = "stableProbe"
	stableProbeWaitTiming = "stableProbeWait"
	route53ReadTiming     = "route53Read"
	statusWriteTiming     = "statusWrite"
)

var timedCalls = []string{statusPollTiming, statusPollWaitTiming, stableProbeTiming, stableProbeWaitTiming, route53ReadTiming, statusWriteTiming}

func withReconcileTimings(ctx context.Context) (context.Context, *reconcileTimings) {
	timings := &reconcileTimings{start: time.Now(), totals: map[string]time.Duration{}, counts: map[string]int{}}
	return context.WithValue(ctx, reconcileTimingsKey{}, timings), timings
}

// timeCall records a call that started at start under kind. Reconciles that
// did not set up timings, such as other controllers' calls, record nothing.
func timeCall(ctx context.Context, kind string, start time.Time) {
	timings, _ := ctx.Value(reconcileTimingsKey{}).(*reconcileTimings)
	if timings == nil {
		return
	}
	elapsed := time.Since(start)
	timings.mu.Lock()
	defer timings.mu.Unlock()
	timings.totals[kind] += elapsed
	timings.counts[kind]++
}

func (t *reconcileTimings) logValues() []any {
	t.mu.Lock()
	defer t.mu.Unlock()
	values := []any{"totalMs", time.Since(t.start).Milliseconds()}
	for _, kind := range timedCalls {
		values = append(values, kind+"Ms", t.totals[kind].Milliseconds(), kind+"s", t.counts[kind])
	}
	return values
}

type timedRuntimeStatusClient struct{ RuntimeStatusClient }

func (c timedRuntimeStatusClient) Status(ctx context.Context, pod corev1.Pod) (runtimeStatus, error) {
	defer timeCall(ctx, statusPollTiming, time.Now())
	return c.RuntimeStatusClient.Status(ctx, pod)
}
