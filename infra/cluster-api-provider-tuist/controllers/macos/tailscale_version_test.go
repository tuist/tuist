package macos

import (
	"testing"

	infrav1 "github.com/tuist/tuist/infra/cluster-api-provider-tuist/api/v1alpha1"
	"github.com/tuist/tuist/infra/macos-host-bootstrap"
)

var testTailscaleReleases = map[string][]byte{
	"1.96.5":  []byte("tailscale 1.96.5 tarball"),
	"1.106.4": []byte("tailscale 1.106.4 tarball"),
}

func tailscaleFleet() bootstrap.Config {
	cfg := tartFleet()
	cfg.TailscaleBinaries = testTailscaleReleases["1.96.5"]
	return cfg
}

func nextTailscaleFleet() bootstrap.Config {
	cfg := tartFleet()
	cfg.TailscaleBinaries = testTailscaleReleases["1.106.4"]
	return cfg
}

func pinTailscale(version string) func(*infrav1.RackAppleSiliconMachine) {
	return func(m *infrav1.RackAppleSiliconMachine) {
		m.Annotations = map[string]string{TailscaleVersionAnnotation: version}
	}
}

func TestHostTailscale_PinnedMachineGetsThePinnedRelease(t *testing.T) {
	host := rackHost("mini-01")
	for _, tc := range []struct {
		name    string
		fleet   bootstrap.Config
		machine *infrav1.RackAppleSiliconMachine
		want    []byte
	}{
		{"unpinned", tailscaleFleet(), rackMachine("m"), testTailscaleReleases["1.96.5"]},
		{"pinned", tailscaleFleet(), rackMachine("m", pinTailscale("1.106.4")), testTailscaleReleases["1.106.4"]},
		{"pinned to a release the image lacks", tailscaleFleet(), rackMachine("m", pinTailscale("1.106.9")), testTailscaleReleases["1.96.5"]},
		// The pin is the rollback that needs no deploy, so it has to win over
		// a fleet that macosFleet.tailscale.version already moved.
		{"pinned back under a fleet on the next release", nextTailscaleFleet(), rackMachine("m", pinTailscale("1.96.5")), testTailscaleReleases["1.96.5"]},
		// The chart leaves the tailnet out of a fleet by passing no default
		// tarball; a pin must not install Tailscale there.
		{"pinned on a fleet without Tailscale", tartFleet(), rackMachine("m", pinTailscale("1.106.4")), nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r := &RackAppleSiliconMachineReconciler{FleetConfig: tc.fleet, TartReleases: testTartReleases, TailscaleReleases: testTailscaleReleases, DefaultGuestCapacity: 1}
			pushed := r.hostConfig(tc.machine, host, bootstrap.PerHost{NodeName: "m"})
			if string(pushed.TailscaleBinaries) != string(tc.want) {
				t.Fatalf("pushed Tailscale %q, want %q", pushed.TailscaleBinaries, tc.want)
			}
			if want, have := r.desiredHostConfigHash(tc.machine, host), bootstrap.HostConfigHash(pushed); want != have {
				t.Fatalf("stamped hash %s != hash of what was pushed %s", want, have)
			}
		})
	}
}

// A pin is how a new Tailscale reaches one host before the rest, so it has to
// drift that host and only that host, and an unpinned host's fingerprint must
// not move when the image starts carrying more releases.
func TestHostTailscale_PinDriftsOnlyThePinnedMachine(t *testing.T) {
	before := &ScalewayAppleSiliconMachineReconciler{FleetConfig: tailscaleFleet(), TartReleases: testTartReleases, DefaultGuestCapacity: 1}
	r := &ScalewayAppleSiliconMachineReconciler{FleetConfig: tailscaleFleet(), TartReleases: testTartReleases, TailscaleReleases: testTailscaleReleases, DefaultGuestCapacity: 1}
	unpinned := &infrav1.ScalewayAppleSiliconMachine{}
	pinned := &infrav1.ScalewayAppleSiliconMachine{}
	pinned.Annotations = map[string]string{TailscaleVersionAnnotation: "1.106.4"}
	pinnedToFleet := &infrav1.ScalewayAppleSiliconMachine{}
	pinnedToFleet.Annotations = map[string]string{TailscaleVersionAnnotation: "1.96.5"}

	if before.desiredHostConfigHash(unpinned) != r.desiredHostConfigHash(unpinned) {
		t.Fatal("carrying another Tailscale release drifted an unpinned machine")
	}
	if r.desiredHostConfigHash(unpinned) == r.desiredHostConfigHash(pinned) {
		t.Fatal("pinning a machine to another Tailscale does not move its fingerprint, so the pin never reaches the host")
	}
	if r.desiredHostConfigHash(unpinned) != r.desiredHostConfigHash(pinnedToFleet) {
		t.Fatal("pinning a machine to the fleet's own Tailscale drifted it")
	}
}
