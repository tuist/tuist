package sandbox

import (
	"context"
	"encoding/base64"
	"testing"

	"github.com/tuist/tuist/infra/sandboxd/internal/fakevm"
)

// kvmClockSwitches counts inst's writes of kvm-clock to the guest's
// clocksource, and fails t on any exec, which a restore must not start.
func kvmClockSwitches(t *testing.T, inst *fakevm.Instance) int {
	t.Helper()
	if execs := inst.Agent.RequestsOf("exec"); len(execs) != 0 {
		t.Fatalf("the restore exec'd %v in the guest; a shell reads a root disk still arriving from the archive", execs)
	}
	n := 0
	for _, req := range inst.Agent.RequestsOf("write_file") {
		data, _ := base64.StdEncoding.DecodeString(req["data_b64"].(string))
		if req["path"] == currentClocksource && string(data) == "kvm-clock" {
			n++
		}
	}
	return n
}

func TestRestoresMoveTheGuestToKVMClockWithoutDependingOnIt(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	h.create(t, testID, 10)
	if n := kvmClockSwitches(t, h.launcher.Last()); n != 1 {
		t.Fatalf("a create switched the clocksource %d times, want 1", n)
	}

	// A guest that refuses the switch still resumes.
	h.launcher.WriteFileError = "write_file: write " + currentClocksource + ": invalid argument"
	if _, err := h.m.Pause(ctx, testID); err != nil {
		t.Fatalf("pause: %v", err)
	}
	if _, err := h.m.Resume(ctx, testID); err != nil {
		t.Fatalf("a refused clocksource switch failed the resume: %v", err)
	}
	if n := kvmClockSwitches(t, h.launcher.Last()); n != 1 {
		t.Fatalf("a resume switched the clocksource %d times, want 1", n)
	}
}
