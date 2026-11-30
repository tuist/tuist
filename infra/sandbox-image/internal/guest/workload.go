package guest

import (
	"bufio"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

// WorkloadCgroup is the cgroup v2 child every exec starts in.
const WorkloadCgroup = "workload"

// WorkloadLimit is the memory.max of the workload cgroup in a guest with
// memTotal bytes: everything but a reserve for the kernel, sbx-init and
// sbx-agent, a sixteenth of the guest between 256 MiB and 1 GiB. A guest too
// small to spare it gets no cap (0).
//
// The guest has no swap, and a guest whose processes fill its memory does not
// reach the OOM killer quickly: it evicts and rereads executable pages,
// writeback stalls on allocations, and the agent and the pre-pause sync stop
// answering. A memory image taken then resumes into the same state, and
// sandboxd cold boots it, losing what had not been written back (production,
// 2026-11-25 to 2026-11-30). Under the cap the workload is OOM-killed inside
// its cgroup and the rest of the guest keeps free memory.
func WorkloadLimit(memTotal uint64) uint64 {
	reserve := min(max(memTotal/16, 256<<20), 1<<30)
	if reserve > memTotal/4 {
		return 0
	}
	return memTotal - reserve
}

// SetupWorkloadCgroup enables the memory controller under the cgroup v2 root
// (/sys/fs/cgroup), creates the workload cgroup and sets its memory.max from
// /proc/meminfo. It is idempotent, so a restarted agent runs it again. It
// returns the cgroup's directory and limit; an error leaves execs uncapped.
func SetupWorkloadCgroup(root string) (string, uint64, error) {
	total, err := memTotal("/proc/meminfo")
	if err != nil {
		return "", 0, err
	}
	limit := WorkloadLimit(total)
	if limit == 0 {
		return "", 0, fmt.Errorf("a guest of %d bytes is too small to cap its workload", total)
	}
	// The root cgroup is exempt from the no-internal-processes rule, so it can
	// delegate the controller while sbx-init and sbx-agent stay in it.
	if err := os.WriteFile(filepath.Join(root, "cgroup.subtree_control"), []byte("+memory"), 0); err != nil {
		return "", 0, fmt.Errorf("enabling the memory controller: %w", err)
	}
	dir := filepath.Join(root, WorkloadCgroup)
	if err := os.Mkdir(dir, 0o755); err != nil && !errors.Is(err, os.ErrExist) {
		return "", 0, err
	}
	if err := os.WriteFile(filepath.Join(dir, "memory.max"), []byte(strconv.FormatUint(limit, 10)), 0); err != nil {
		return "", 0, fmt.Errorf("capping the workload: %w", err)
	}
	return dir, limit, nil
}

func memTotal(path string) (uint64, error) {
	f, err := os.Open(path)
	if err != nil {
		return 0, err
	}
	defer f.Close()
	scanner := bufio.NewScanner(f)
	for scanner.Scan() {
		rest, ok := strings.CutPrefix(scanner.Text(), "MemTotal:")
		if !ok {
			continue
		}
		kb, err := strconv.ParseUint(strings.TrimSuffix(strings.TrimSpace(rest), " kB"), 10, 64)
		if err != nil {
			return 0, err
		}
		return kb << 10, nil
	}
	if err := scanner.Err(); err != nil {
		return 0, err
	}
	return 0, errors.New("no MemTotal in " + path)
}
