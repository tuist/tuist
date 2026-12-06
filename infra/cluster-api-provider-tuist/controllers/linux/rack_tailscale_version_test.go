package linux

import (
	"testing"

	"k8s.io/client-go/tools/record"

	infrav1 "github.com/tuist/tuist/infra/cluster-api-provider-tuist/api/v1alpha1"
)

// The annotation is the rollback that needs no deploy, so it has to win over
// a fleet release rackLinuxFleet.tailscale.version already moved, in either
// direction, and a malformed one must leave the node on the fleet's. The write
// tier can set it, so a release outside the fleet's allowlist is ignored too.
func TestTailscaleVersion_AnnotationWinsOverTheFleet(t *testing.T) {
	for _, tc := range []struct {
		name, fleet, pinned, want string
		allowed                   []string
	}{
		{"unpinned follows the fleet", "1.106.4", "", "1.106.4", nil},
		{"pinned back under a fleet on the next release", "1.106.4", "1.104.2", "1.104.2", []string{"1.104.2"}},
		{"pinned forward on an unpinned fleet", "", "1.106.4", "1.106.4", []string{"1.106.4"}},
		{"a pin that is not a version is ignored", "1.106.4", "1.104", "1.106.4", []string{"1.104"}},
		{"a pin outside the allowlist is ignored", "1.106.4", "1.32.0", "1.106.4", []string{"1.104.2"}},
		{"with no allowlist only the fleet's release pins", "1.106.4", "1.104.2", "1.106.4", nil},
		{"pinning the fleet's own release needs no allowlist", "1.106.4", "1.106.4", "1.106.4", nil},
		{"an unpinned fleet allows no pin outside the list", "", "1.32.0", "", nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r := &RackLinuxMachineReconciler{TailscaleVersion: tc.fleet, AllowedTailscaleVersions: tc.allowed, Recorder: record.NewFakeRecorder(1)}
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
