package macos

import (
	"context"
	"sync"
	"time"

	corev1 "k8s.io/api/core/v1"
	"sigs.k8s.io/controller-runtime/pkg/client"
)

// stagingPullLabel is the label tart-kubelet keeps on its Node while it pulls
// a runner image or base ahead of a release (podagent.StagingPullLabel).
const stagingPullLabel = "tuist.dev/staging-pull"

// stagingHoldCap bounds how long one host's config push waits for its
// staging pulls. A whole bundle image took rack hosts up to 67 minutes on
// release 0.86.5.
const stagingHoldCap = 90 * time.Minute

// stagingHold decides when a host config push waits for the host's staging
// pull. The push restarts tart-kubelet, which cancels the pull, and the host
// starts it over: on release 0.86.5 a deploy's restarts cancelled every rack
// host's pull of the release's new base, and the hosts staged the release an
// hour later than the four that finished it. A host waits while its Node is
// Ready and labelled, for at most stagingHoldCap from the first push it held,
// so back-to-back pulls or a label a wedged agent left behind cannot keep a
// fix off it. A credential repush never waits: it is for a Node that is not
// Ready.
//
// The first hold per host is kept in memory: an operator restart gives a host
// at most one more stagingHoldCap.
type stagingHold struct {
	mu    sync.Mutex
	since map[string]time.Time
}

// holds reports whether a host config push to node waits now. A missing Node
// (one not registered yet, or lent to another cluster) does not.
func (h *stagingHold) holds(ctx context.Context, r client.Reader, node string, now time.Time) (bool, error) {
	n := &corev1.Node{}
	if err := r.Get(ctx, client.ObjectKey{Name: node}, n); err != nil {
		return false, client.IgnoreNotFound(err)
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if n.Labels[stagingPullLabel] != "true" || !isNodeReady(*n) {
		delete(h.since, node)
		return false, nil
	}
	if h.since == nil {
		h.since = map[string]time.Time{}
	}
	first, ok := h.since[node]
	if !ok {
		h.since[node] = now
		return true, nil
	}
	return now.Sub(first) < stagingHoldCap, nil
}

// pushed forgets node's hold once its config is pushed.
func (h *stagingHold) pushed(node string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	delete(h.since, node)
}
