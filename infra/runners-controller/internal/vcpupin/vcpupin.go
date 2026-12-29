// Package vcpupin pins the vCPU threads of a Kata VM that holds an exclusive
// kubelet CPU assignment one per physical core: vCPU k runs on the first
// thread of the k-th core of the assignment.
//
// An exclusive Pod gets whole cores (full-pcpus-only), so a 4-vCPU runner owns
// 4 cores and 8 threads, but its vCPU threads float over all 8, and two of
// them often share a core while another core idles. On a Ryzen 9900X staging
// host, pinning cut runnersbench's Zod type check from 33.0 to 32.3 s and,
// with AVIC and the THP guest kernel, to 31.9 s.
//
// The agent keeps no state. An unpinned vCPU thread's affinity is its Pod's
// cpuset, and the kernel resets it whenever that cpuset changes, so each pass
// reads the VM's cpuset from any vCPU thread that spans more than one CPU.
// Kata hotplugs vCPUs after boot, and QEMU starts on the shared pool before
// the kubelet moves it into the Pod's cpuset; both show up on a later pass.
// VMs on the shared pool, such as sandboxes, are never pinned.
package vcpupin

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

var vcpuComm = regexp.MustCompile(`^CPU (\d+)/KVM$`)

// Host is where a pass reads the host's processes, CPU topology and the
// kubelet's CPU manager checkpoint, and how it sets a thread's affinity.
type Host struct {
	Proc            string // the host's /proc (the DaemonSet runs with hostPID)
	Sys             string // /sys
	CPUManagerState string // /var/lib/kubelet/cpu_manager_state
	SetAffinity     func(tid, cpu int) error
	Logf            func(format string, args ...any)

	skipped map[int]string // pid -> the cpuset it was last logged as skipped with
}

type vcpu struct {
	tid, index int
	allowed    []int
}

// Pass pins every vCPU of every exclusive Kata VM that is not yet on its core.
func (h *Host) Pass() error {
	exclusive, err := h.exclusiveSets()
	if err != nil {
		return err
	}
	skipped := map[int]string{}
	defer func() { h.skipped = skipped }()
	pids, _ := filepath.Glob(filepath.Join(h.Proc, "[0-9]*"))
	for _, dir := range pids {
		comm, err := os.ReadFile(filepath.Join(dir, "comm"))
		if err != nil || !strings.HasPrefix(string(comm), "qemu") {
			continue
		}
		vcpus := h.vcpus(dir)
		cpuset := ""
		for _, v := range vcpus {
			if len(v.allowed) > 1 {
				cpuset = formatList(v.allowed)
				break
			}
		}
		if cpuset == "" {
			continue
		}
		cores, err := h.firstThreads(cpuset)
		if !exclusive[cpuset] || err != nil || len(cores) < 2 {
			pid, _ := strconv.Atoi(filepath.Base(dir))
			if h.skipped[pid] != cpuset {
				h.Logf("qemu %d cpuset=%s: not pinned (exclusive=%t cores=%d err=%v)", pid, cpuset, exclusive[cpuset], len(cores), err)
			}
			skipped[pid] = cpuset
			continue
		}
		for _, v := range vcpus {
			if v.index >= len(cores) || slices.Equal(v.allowed, []int{cores[v.index]}) {
				continue
			}
			if err := h.SetAffinity(v.tid, cores[v.index]); err != nil {
				h.Logf("qemu %s cpuset=%s: pin CPU %d/KVM (tid %d) to %d: %v", filepath.Base(dir), cpuset, v.index, v.tid, cores[v.index], err)
				continue
			}
			h.Logf("qemu %s cpuset=%s: CPU %d/KVM (tid %d) -> %d", filepath.Base(dir), cpuset, v.index, v.tid, cores[v.index])
		}
	}
	return nil
}

func (h Host) vcpus(pidDir string) []vcpu {
	tasks, _ := filepath.Glob(filepath.Join(pidDir, "task", "[0-9]*"))
	var out []vcpu
	for _, task := range tasks {
		comm, err := os.ReadFile(filepath.Join(task, "comm"))
		if err != nil {
			continue
		}
		m := vcpuComm.FindStringSubmatch(strings.TrimSpace(string(comm)))
		if m == nil {
			continue
		}
		status, err := os.ReadFile(filepath.Join(task, "status"))
		if err != nil {
			continue
		}
		allowed, ok := statusField(string(status), "Cpus_allowed_list")
		if !ok {
			continue
		}
		cpus, err := parseList(allowed)
		if err != nil {
			continue
		}
		tid, _ := strconv.Atoi(filepath.Base(task))
		index, _ := strconv.Atoi(m[1])
		out = append(out, vcpu{tid: tid, index: index, allowed: cpus})
	}
	return out
}

// exclusiveSets returns the CPU lists the kubelet assigned to containers
// exclusively, in canonical form. The checkpoint's shape differs between
// kubelet versions, so every string under "entries" counts.
func (h Host) exclusiveSets() (map[string]bool, error) {
	raw, err := os.ReadFile(h.CPUManagerState)
	if err != nil {
		return nil, err
	}
	var state struct {
		Entries any `json:"entries"`
	}
	if err := json.Unmarshal(raw, &state); err != nil {
		return nil, fmt.Errorf("parse %s: %w", h.CPUManagerState, err)
	}
	sets := map[string]bool{}
	var walk func(any)
	walk = func(v any) {
		switch v := v.(type) {
		case map[string]any:
			for _, child := range v {
				walk(child)
			}
		case string:
			if cpus, err := parseList(v); err == nil && len(cpus) > 0 {
				sets[formatList(cpus)] = true
			}
		}
	}
	walk(state.Entries)
	return sets, nil
}

// firstThreads returns, in order, the first thread of each core whose
// threads all lie in cpuset.
func (h Host) firstThreads(cpuset string) ([]int, error) {
	cpus, err := parseList(cpuset)
	if err != nil {
		return nil, err
	}
	var firsts []int
	for _, cpu := range cpus {
		raw, err := os.ReadFile(filepath.Join(h.Sys, "devices/system/cpu", "cpu"+strconv.Itoa(cpu), "topology/thread_siblings_list"))
		if err != nil {
			return nil, err
		}
		siblings, err := parseList(strings.TrimSpace(string(raw)))
		if err != nil {
			return nil, err
		}
		if siblings[0] == cpu && !slices.ContainsFunc(siblings, func(s int) bool { return !slices.Contains(cpus, s) }) {
			firsts = append(firsts, cpu)
		}
	}
	return firsts, nil
}

func statusField(status, name string) (string, bool) {
	for _, line := range strings.Split(status, "\n") {
		if value, ok := strings.CutPrefix(line, name+":"); ok {
			return strings.TrimSpace(value), true
		}
	}
	return "", false
}

// parseList parses a kernel CPU list such as "2-5,18-21" into sorted CPUs.
func parseList(list string) ([]int, error) {
	var cpus []int
	if list == "" {
		return nil, nil
	}
	for _, part := range strings.Split(list, ",") {
		lo, hi, isRange := strings.Cut(part, "-")
		a, err := strconv.Atoi(lo)
		if err != nil {
			return nil, err
		}
		b := a
		if isRange {
			if b, err = strconv.Atoi(hi); err != nil || b < a {
				return nil, fmt.Errorf("bad CPU range %q", part)
			}
		}
		for c := a; c <= b; c++ {
			cpus = append(cpus, c)
		}
	}
	slices.Sort(cpus)
	return slices.Compact(cpus), nil
}

func formatList(cpus []int) string {
	parts := make([]string, len(cpus))
	for i, c := range cpus {
		parts[i] = strconv.Itoa(c)
	}
	return strings.Join(parts, ",")
}
