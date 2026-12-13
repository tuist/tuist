package l3split

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"

	"golang.org/x/sys/unix"
	"k8s.io/utils/cpuset"
)

var vcpuComm = regexp.MustCompile(`^CPU (\d+)/KVM$`)

// PinPlan returns the CPUs each thread of one exclusive VM should run on.
// cpus is the VM's whole cores; siblings maps each host CPU to its core's
// threads; threads maps each thread id to its comm. vCPU n ("CPU n/KVM"),
// for n below the number of cores, gets the first thread of the nth core, so
// two busy vCPUs never share a core. Every other thread (QEMU's I/O, vhost,
// io_uring workers, and the vCPUs the guest keeps offline) gets the cores'
// other threads.
func PinPlan(cpus cpuset.CPUSet, siblings map[int]cpuset.CPUSet, threads map[int]string) map[int]cpuset.CPUSet {
	var firsts []int
	for _, cpu := range cpus.List() {
		core := siblings[cpu].Intersection(cpus)
		if core.IsEmpty() {
			core = cpuset.New(cpu)
		}
		if first := core.List()[0]; first == cpu {
			firsts = append(firsts, cpu)
		}
	}
	rest := cpus.Difference(cpuset.New(firsts...))
	if rest.IsEmpty() {
		rest = cpus
	}
	plan := map[int]cpuset.CPUSet{}
	for tid, comm := range threads {
		plan[tid] = rest
		if match := vcpuComm.FindStringSubmatch(comm); match != nil {
			if n, _ := strconv.Atoi(match[1]); n < len(firsts) {
				plan[tid] = cpuset.New(firsts[n])
			}
		}
	}
	return plan
}

// PinVCPUs applies PinPlan to every exclusive-CPU QEMU under proc, leaving
// each QEMU main thread on the VM's whole cores so ScanVMs keeps seeing
// them. It returns the threads it moved, as "pid/tid comm cpus".
func PinVCPUs(proc string, topology Topology) ([]string, error) {
	qemus, err := exclusiveQEMUs(proc)
	if err != nil {
		return nil, err
	}
	var moved []string
	for _, q := range qemus {
		tasks, err := os.ReadDir(filepath.Join(proc, q.pid, "task"))
		if err != nil {
			continue
		}
		threads := map[int]string{}
		for _, task := range tasks {
			tid, err := strconv.Atoi(task.Name())
			if err != nil || task.Name() == q.pid {
				continue
			}
			if comm, err := readTrimmed(filepath.Join(proc, q.pid, "task", task.Name(), "comm")); err == nil {
				threads[tid] = comm
			}
		}
		plan := PinPlan(q.cpus, topology.Siblings, threads)
		tids := make([]int, 0, len(plan))
		for tid := range plan {
			tids = append(tids, tid)
		}
		sort.Ints(tids)
		for _, tid := range tids {
			want := plan[tid]
			current, err := allowedCPUs(filepath.Join(proc, q.pid, "task", strconv.Itoa(tid)))
			if err != nil || current.Equals(want) {
				continue
			}
			var set unix.CPUSet
			for _, cpu := range want.List() {
				set.Set(cpu)
			}
			if err := unix.SchedSetaffinity(tid, &set); err != nil {
				continue // the thread exited
			}
			moved = append(moved, fmt.Sprintf("%s/%d %s %s", q.pid, tid, threads[tid], want))
		}
	}
	return moved, nil
}
