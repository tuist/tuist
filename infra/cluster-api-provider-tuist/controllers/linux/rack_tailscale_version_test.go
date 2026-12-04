package linux

import (
	"testing"

	"k8s.io/client-go/tools/record"

	infrav1 "github.com/tuist/tuist/infra/cluster-api-provider-tuist/api/v1alpha1"
)

// The annotation is the rollback that needs no deploy, so it has to win over
// a fleet release rackLinuxFleet.tailscale.version already moved, in either
// direction, and a malformed one must leave the node on the fleet's.
func TestTailscaleVersion_AnnotationWinsOverTheFleet(t *testing.T) {
	for _, tc := range []struct {
		name, fleet, pinned, want string
	}{
		{"unpinned follows the fleet", "1.106.4", "", "1.106.4"},
		{"pinned back under a fleet on the next release", "1.106.4", "1.104.2", "1.104.2"},
		{"pinned forward on an unpinned fleet", "", "1.106.4", "1.106.4"},
		{"a pin that is not a version is ignored", "1.106.4", "1.104", "1.106.4"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r := &RackLinuxMachineReconciler{TailscaleVersion: tc.fleet, Recorder: record.NewFakeRecorder(1)}
			machine := &infrav1.RackLinuxMachine{}
			if tc.pinned != "" {
				machine.Annotations = map[string]string{TailscaleVersionAnnotation: tc.pinned}
			}
			if got := r.tailscaleVersion(machine); got != tc.want {
				t.Fatalf("node runs %q, want %q", got, tc.want)
			}
		})
	}
}
