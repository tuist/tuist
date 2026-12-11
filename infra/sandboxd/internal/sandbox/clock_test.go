package sandbox

import (
	"context"
	"fmt"
	"testing"

	"github.com/tuist/tuist/infra/sandboxd/internal/fakevm"
)

func isKVMClockSwitch(req map[string]any) bool {
	cmd, _ := req["cmd"].([]any)
	return len(cmd) == 3 && fmt.Sprint(cmd[2]) == kvmClockScript
}

// guestExecs is the exec requests inst's agent got, without the clocksource
// switch every restore and boot runs first.
func guestExecs(inst *fakevm.Instance) []map[string]any {
	var execs []map[string]any
	for _, req := range inst.Agent.RequestsOf("exec") {
		if !isKVMClockSwitch(req) {
			execs = append(execs, req)
		}
	}
	return execs
}

func kvmClockSwitches(inst *fakevm.Instance) int {
	return len(inst.Agent.RequestsOf("exec")) - len(guestExecs(inst))
}

func TestRestoresMoveTheGuestToKVMClockWithoutDependingOnIt(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	h.create(t, testID, 10)
	if n := kvmClockSwitches(h.launcher.Last()); n != 1 {
		t.Fatalf("a create switched the clocksource %d times, want 1", n)
	}

	// A guest that refuses the switch still resumes.
	h.launcher.ExecHook = func(req map[string]any, out func(string, []byte)) (int, bool) {
		if isKVMClockSwitch(req) {
			out("stderr", []byte("sh: write error: Permission denied\n"))
			return 1, true
		}
		return 0, false
	}
	if _, err := h.m.Pause(ctx, testID); err != nil {
		t.Fatalf("pause: %v", err)
	}
	if _, err := h.m.Resume(ctx, testID); err != nil {
		t.Fatalf("a refused clocksource switch failed the resume: %v", err)
	}
	if n := kvmClockSwitches(h.launcher.Last()); n != 1 {
		t.Fatalf("a resume switched the clocksource %d times, want 1", n)
	}
}
