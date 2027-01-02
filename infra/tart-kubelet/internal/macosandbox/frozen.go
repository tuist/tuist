package macosandbox

import (
	"context"
	"log/slog"
	"os"
	"os/exec"
	"path/filepath"
	"time"
)

// frozenAfterProbes is how many load probes in a row fail before a guest
// counts as frozen, and frozenSamples how many earlier samples are kept to log
// with it: two minutes at cpuSampleInterval.
const frozenAfterProbes, frozenSamples = 2, 12

// probeFailed reports a guest that stopped answering, once per freeze. Two
// guests froze within four days (larch-b09 on 2026-12-29, larch-b08 on
// 2027-01-01) and the host kept nothing that told why: no guest memory, no
// kernel messages and no stack of the VM process.
func (m *Manager) probeFailed(ctx context.Context, r *Record, err error) {
	m.cpuMu.Lock()
	// A guest without a sample was never seen answering, such as one that
	// was already frozen when tart-kubelet restarted.
	reading, ok := m.cpu[r.SandboxID]
	if ok {
		reading.failures++
		m.cpu[r.SandboxID] = reading
	}
	m.cpuMu.Unlock()
	if !ok || reading.failures != frozenAfterProbes || !m.stillRunning(r.SandboxID) {
		return
	}
	captureCtx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	path, captureErr := m.Runtime.CaptureFrozen(captureCtx, r)
	slog.Warn("macOS sandbox guest stopped answering", "sandbox_id", r.SandboxID, "vm", r.VMName(), "memory_mb", r.MemoryMB, "last_answer", reading.at.UTC(), "samples", reading.samples, "error", err, "capture", path, "capture_error", captureErr)
}

// stillRunning tells a frozen guest from one paused or deleted during a probe.
func (m *Manager) stillRunning(id string) bool {
	m.Gate.Lock()
	defer m.Gate.Unlock()
	r := m.records[id]
	return r != nil && r.State == "running" && r.Operation == ""
}

// captureFrozen prints the host's memory, when each of the VM's files was last
// written, its processes, the last five minutes of the kernel's and the VM's
// messages, and the VM process's stacks, which show whether it waits on disk.
// A step that fails prints why and the rest still run. $1 is the VM's
// directory.
const captureFrozen = `exec 2>&1
/bin/date -u
echo "== host memory"; /usr/sbin/sysctl kern.memorystatus_vm_pressure_level kern.memorystatus_level vm.swapusage vm.loadavg; /usr/bin/vm_stat
echo "== VM files"; /bin/ls -lT "$1"
echo "== VM processes"
for pid in $(/usr/sbin/lsof -t +D "$1" | /usr/bin/sort -u); do
	/bin/ps -o pid,%cpu,rss,state,etime,time,comm -p "$pid"
	case $(/bin/ps -o comm= -p "$pid") in *com.apple.Virtualization.VirtualMachine) vm=$pid ;; esac
done
echo "== unified log"
/usr/bin/log show --last 5m --style compact --predicate '(process == "kernel" AND NOT subsystem BEGINSWITH "com.apple.xnu.net") OR process BEGINSWITH "com.apple.Virtualization" OR process == "diskimagesiod"' | /usr/bin/tail -c 4000000
echo "== VM process stacks"
stacks=$(/usr/bin/mktemp -d)/stacks
/usr/bin/sudo -n /usr/sbin/spindump "${vm:?no VM process}" 3 -o "$stacks" >/dev/null
/usr/bin/sudo -n /usr/bin/head -c 2000000 "$stacks"
/usr/bin/sudo -n /bin/rm -rf "${stacks%/stacks}"
`

// frozenLogDir is where CI VMs log, not the sandboxes' own log directory: that
// one is in the encrypted store, which diag SSH cannot read.
const frozenLogDir = "/var/log/tart-vms"

// CaptureFrozen writes captureFrozen's output to frozenLogDir. It outlives the
// sandbox, whose delete is how a frozen guest is usually cleared.
func (t *TartRuntime) CaptureFrozen(ctx context.Context, r *Record) (string, error) {
	path := filepath.Join(frozenLogDir, r.VMName()+"-frozen-"+time.Now().UTC().Format("20060102T150405Z")+".txt")
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o644)
	if err != nil {
		return "", err
	}
	defer f.Close()
	cmd := exec.CommandContext(ctx, "/bin/sh", "-c", captureFrozen, "sh", t.directory(r))
	cmd.Stdout = f
	cmd.WaitDelay = time.Second
	return path, cmd.Run()
}
