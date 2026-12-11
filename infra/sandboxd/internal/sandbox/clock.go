package sandbox

import (
	"context"
	"fmt"
	"strings"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/vsock"
)

// kvmClockScript moves the guest's clocksource to kvm-clock. The guest
// kernel prefers the raw TSC on our hosts' invariant TSCs, which keeps
// CLOCK_MONOTONIC monotonic only while every vCPU's TSC agrees. A memory
// restore can break that: Firecracker writes each vCPU's IA32_TSC in turn,
// with guest memory writes (the kvmclock MSRs) in between, and KVM aligns a
// vCPU with the one written before it only when they are less than a second
// apart. A warm archive restore serves that memory from object storage, so
// vCPU 0 can stall there for seconds and land in its own TSC generation, and
// every later pause and restore carries the gap along. One Amp Orb's vCPU 0
// ran 5.6 s ahead of its other 15 (production, 2026-12-11) and the BEAM
// aborted at startup on "OS monotonic time stepped backwards". kvm-clock
// computes each vCPU's time from that vCPU's own TSC and KVM's host clock,
// so the gap cancels out; it stays in the vDSO (2.8 ns more per
// clock_gettime) while the TSCs agree, and falls back to a system call while
// they do not.
const kvmClockScript = `f=/sys/devices/system/clocksource/clocksource0/current_clocksource
[ "$(cat $f)" = kvm-clock ] || echo kvm-clock > $f`

// useKVMClock runs kvmClockScript in the guest after every restore and boot,
// so sandboxes already skewed heal at their next resume whatever agent their
// rootfs carries. It never fails the caller.
func (m *Manager) useKVMClock(ctx context.Context, agent vsock.Agent, id string) {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	var out strings.Builder
	code, err := vsock.RunProcess(ctx, agent, vsock.ExecRequest{Cmd: []string{"/bin/sh", "-c", kvmClockScript}, Cwd: "/", TimeoutMs: 10_000}, func(_ string, data []byte) {
		if out.Len() < 4096 {
			out.Write(data)
		}
	})
	if err == nil && code != 0 {
		err = fmt.Errorf("exited with %d: %s", code, strings.TrimSpace(out.String()))
	}
	if err != nil {
		m.log.Warn("could not move the guest to kvm-clock; its clock may step back across vCPUs", "sandbox", id, "error", err)
	}
}
