package main

import (
	"reflect"
	"testing"

	cachevolumes "github.com/tuist/tuist/infra/runner-cache"
	corev1 "k8s.io/api/core/v1"
)

func TestNodeLabelsAdvertiseResidentMastersAndRetireEvictedOnes(t *testing.T) {
	resident := cachevolumes.MasterNodeLabelPrefix + "aaa"
	evicted := cachevolumes.MasterNodeLabelPrefix + "bbb"
	current := map[string]string{
		"kubernetes.io/hostname": "node",
		readinessLabel:           readinessValue,
		resident:                 "true",
		evicted:                  "true",
	}

	got := nodeLabels(current, map[string]string{resident: "true"})

	want := map[string]any{readinessLabel: readinessValue, resident: "true", evicted: nil}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("labels patch = %v, want %v", got, want)
	}
}

func TestDiskGuardTaintsHoldBelowTheGuardAndLiftFivePointsAbove(t *testing.T) {
	tier := corev1.Taint{Key: "tuist.dev/runner-tier", Value: "bare-metal", Effect: corev1.TaintEffectNoSchedule}
	guard := corev1.Taint{Key: diskGuardTaintKey, Value: "true", Effect: corev1.TaintEffectNoSchedule}
	free := []corev1.Taint{tier}
	held := []corev1.Taint{tier, guard}

	cases := []struct {
		name    string
		taints  []corev1.Taint
		free    float64
		guard   int
		want    []corev1.Taint
		changed bool
	}{
		{"just below the guard holds", free, 19.9, 20, held, true},
		{"at the guard stays free", free, 20, 20, free, false},
		{"held inside the band stays held", held, 24.9, 20, held, false},
		{"five points above lifts it", held, 25, 20, free, true},
		{"a disabled guard lifts it", held, 1, 0, free, true},
		{"a disabled guard never holds", free, 1, 0, free, false},
	}
	for _, c := range cases {
		got, changed := diskGuardTaints(c.taints, c.free, c.guard)
		if changed != c.changed || !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s: got %v changed=%v, want %v changed=%v", c.name, got, changed, c.want, c.changed)
		}
	}
}
