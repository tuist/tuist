package sandbox

import (
	"context"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/vsock"
)

// currentClocksource is the guest's sysfs file that selects its clocksource.
// The guest kernel prefers the raw TSC on our hosts' invariant TSCs, which
// keeps CLOCK_MONOTONIC monotonic only while every vCPU's TSC agrees. A
// memory restore can break that: Firecracker writes each vCPU's IA32_TSC in
// turn, with guest memory writes (the kvmclock MSRs) in between, and KVM
// aligns a vCPU with the one written before it only when they are less than
// a second apart. A warm archive restore serves that memory from object
// storage, so vCPU 0 can stall there for seconds and land in its own TSC
// generation, and every later pause and restore carries the gap along. One
// Amp Orb's vCPU 0 ran 5.6 s ahead of its other 15 (production, 2026-12-11)
// and the BEAM aborted at startup on "OS monotonic time stepped backwards".
// kvm-clock computes each vCPU's time from that vCPU's own TSC and KVM's
// host clock, so the gap cancels out; it stays in the vDSO (2.8 ns more per
// clock_gettime) while the TSCs agree, and falls back to a system call while
// they do not.
const currentClocksource = "/sys/devices/system/clocksource/clocksource0/current_clocksource"

// useKVMClock moves the guest to kvm-clock after every restore and boot, so
// sandboxes already skewed heal at their next resume. It writes the sysfs
// file with the agent's write_file, which every agent since the first
// supports, rather than exec'ing a shell: starting /bin/sh reads it and its
// libraries from a root disk that, after an archive restore, is still
// arriving from object storage, and took 5 to 13 s there (production,
// 2026-12-11). Writing the current clocksource again changes nothing. It
// never fails the caller.
func (m *Manager) useKVMClock(ctx context.Context, agent vsock.Agent, id string) {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	if err := agent.WriteFile(ctx, currentClocksource, 0o644, []byte("kvm-clock")); err != nil {
		m.log.Warn("could not move the guest to kvm-clock; its clock may step back across vCPUs", "sandbox", id, "error", err)
	}
}
