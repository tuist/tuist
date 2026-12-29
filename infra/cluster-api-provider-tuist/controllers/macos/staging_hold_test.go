package macos

import (
	"context"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
)

// A push restarts tart-kubelet and cancels a staging pull, so it waits while
// the Ready Node says it is staging, for at most stagingHoldCap from the first
// push held, and a pushed host starts a fresh hold.
func TestStagingHoldWaitsOutAStagingPullUpToTheCap(t *testing.T) {
	staging := func(ready corev1.ConditionStatus) *corev1.Node {
		n := nodeWithReady("b05", ready)
		n.Labels[stagingPullLabel] = "true"
		return &n
	}
	start := time.Date(2026, 12, 11, 19, 51, 0, 0, time.UTC)
	ctx := context.Background()
	for _, tc := range []struct {
		name  string
		node  *corev1.Node
		at    time.Duration
		holds bool
	}{
		{"staging", staging(corev1.ConditionTrue), stagingHoldCap - time.Minute, true},
		{"staging past the cap", staging(corev1.ConditionTrue), stagingHoldCap, false},
		{"not staging", func() *corev1.Node { n := readyNode("b05"); return &n }(), 0, false},
		{"staging but not Ready", staging(corev1.ConditionUnknown), 0, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c := fake.NewClientBuilder().WithObjects(tc.node).Build()
			var h stagingHold
			if _, err := h.holds(ctx, c, "b05", start); err != nil {
				t.Fatal(err)
			}
			got, err := h.holds(ctx, c, "b05", start.Add(tc.at))
			if err != nil {
				t.Fatal(err)
			}
			if got != tc.holds {
				t.Fatalf("holds = %v, want %v", got, tc.holds)
			}
		})
	}

	t.Run("a pushed host starts a fresh hold", func(t *testing.T) {
		c := fake.NewClientBuilder().WithObjects(staging(corev1.ConditionTrue)).Build()
		var h stagingHold
		_, _ = h.holds(ctx, c, "b05", start)
		h.pushed("b05")
		if got, _ := h.holds(ctx, c, "b05", start.Add(stagingHoldCap)); !got {
			t.Fatal("a staging host pushed earlier was not held")
		}
	})

	t.Run("a missing Node", func(t *testing.T) {
		var h stagingHold
		if got, err := h.holds(ctx, fake.NewClientBuilder().Build(), "b05", start); got || err != nil {
			t.Fatalf("holds = %v, %v for a missing Node", got, err)
		}
	})
}
