package vcpupin

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

func write(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

func thread(t *testing.T, proc string, pid, tid int, comm, allowed string) {
	t.Helper()
	dir := filepath.Join(proc, fmt.Sprint(pid), "task", fmt.Sprint(tid))
	write(t, filepath.Join(dir, "comm"), comm+"\n")
	write(t, filepath.Join(dir, "status"), "Name:\t"+comm+"\nCpus_allowed:\tffff\nCpus_allowed_list:\t"+allowed+"\n")
}

// A host whose two threads per core are adjacent (cpu 2k and 2k+1), so the
// first thread of each core is not the next CPU in the list.
func fakeHost(t *testing.T) (*Host, map[int]int) {
	root := t.TempDir()
	proc, sys := filepath.Join(root, "proc"), filepath.Join(root, "sys")
	for cpu := 0; cpu < 16; cpu++ {
		first := cpu &^ 1
		write(t, filepath.Join(sys, "devices/system/cpu", fmt.Sprintf("cpu%d", cpu), "topology/thread_siblings_list"), fmt.Sprintf("%d-%d\n", first, first+1))
	}
	state := filepath.Join(root, "cpu_manager_state")
	write(t, state, `{"policyName":"static","defaultCpuSet":"0-3,12-15","entries":{"pod-a":{"runner":"4-11"}},"checksum":1}`)

	// An exclusive runner VM: vCPU 0 already on its core, vCPU 4 has no core
	// of its own, and QEMU's other threads are not vCPUs.
	write(t, filepath.Join(proc, "100", "comm"), "qemu-system-x86\n")
	thread(t, proc, 100, 100, "qemu-system-x86", "0-15")
	thread(t, proc, 100, 201, "CPU 1/KVM", "4-11")
	thread(t, proc, 100, 202, "CPU 0/KVM", "4")
	thread(t, proc, 100, 203, "CPU 2/KVM", "4-11")
	thread(t, proc, 100, 204, "CPU 3/KVM", "4-11")
	thread(t, proc, 100, 205, "CPU 4/KVM", "4-11")
	// A sandbox VM on the shared pool.
	write(t, filepath.Join(proc, "300", "comm"), "qemu-system-x86\n")
	thread(t, proc, 300, 301, "CPU 0/KVM", "0-3,12-15")
	thread(t, proc, 300, 302, "CPU 1/KVM", "0-3,12-15")
	// Something else with vCPU-like thread names.
	write(t, filepath.Join(proc, "400", "comm"), "firecracker\n")
	thread(t, proc, 400, 401, "CPU 0/KVM", "4-11")

	pinned := map[int]int{}
	return &Host{
		Proc: proc, Sys: sys, CPUManagerState: state,
		SetAffinity: func(tid, cpu int) error { pinned[tid] = cpu; return nil },
		Logf:        t.Logf,
	}, pinned
}

func TestPassPinsExclusiveVCPUsOnePerCore(t *testing.T) {
	host, pinned := fakeHost(t)
	if err := host.Pass(); err != nil {
		t.Fatal(err)
	}
	want := map[int]int{201: 6, 203: 8, 204: 10}
	if fmt.Sprint(pinned) != fmt.Sprint(want) {
		t.Fatalf("pinned %v, want %v", pinned, want)
	}
}

func TestPassLeavesAFullyPinnedVMAlone(t *testing.T) {
	host, pinned := fakeHost(t)
	proc := host.Proc
	thread(t, proc, 100, 201, "CPU 1/KVM", "6")
	thread(t, proc, 100, 203, "CPU 2/KVM", "8")
	thread(t, proc, 100, 204, "CPU 3/KVM", "10")
	thread(t, proc, 100, 205, "CPU 4/KVM", "4")
	if err := host.Pass(); err != nil {
		t.Fatal(err)
	}
	if len(pinned) != 0 {
		t.Fatalf("pinned %v, want nothing", pinned)
	}
}

func TestPassRepinsAfterTheCpusetMoves(t *testing.T) {
	host, pinned := fakeHost(t)
	// The kubelet gave the Pod new cores; the kernel reset every vCPU's
	// affinity to the new cpuset, including the one pinned before.
	write(t, host.CPUManagerState, `{"entries":{"pod-a":{"runner":"0-1,12-15"}}}`)
	for tid, comm := range map[int]string{201: "CPU 1/KVM", 202: "CPU 0/KVM", 203: "CPU 2/KVM", 204: "CPU 3/KVM", 205: "CPU 4/KVM"} {
		thread(t, host.Proc, 100, tid, comm, "0-1,12-15")
	}
	if err := host.Pass(); err != nil {
		t.Fatal(err)
	}
	want := map[int]int{201: 12, 202: 0, 203: 14}
	if fmt.Sprint(pinned) != fmt.Sprint(want) {
		t.Fatalf("pinned %v, want %v", pinned, want)
	}
}
