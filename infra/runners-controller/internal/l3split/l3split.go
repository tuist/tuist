// Package l3split splits each L3 cache among the exclusive-CPU runner VMs on a
// Kata host with resctrl cache allocation, so a busy neighbour in the same L3
// cannot evict a runner's whole working set.
//
// Every runner VM whose CPUs sit inside one L3 domain owns WaysPerCore ways
// per physical core of that domain, which no other group fills, and shares
// every way no VM owns. Everything else on the host (the system, sandboxes
// and other shared-pool work, and VMs that span two L3 domains) stays in the
// default group, which fills only the unowned ways. Groups are keyed by CPU
// (cpus_list), which covers QEMU, its vCPU threads and virtiofsd without
// tracking processes, and rely on exclusive cores: a VM's CPUs run nothing
// else. A VM is exclusive when its CPUs are disjoint from the shared pool this
// agent runs on.
//
// The masks need non-contiguous CBMs, which AMD's resctrl allows. Reset
// removes every group and gives the default group the whole cache back.
package l3split

import (
	"errors"
	"fmt"
	"math/bits"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"

	"k8s.io/utils/cpuset"
)

// GroupPrefix names the resctrl groups this package owns.
const GroupPrefix = "tuist-"

// VM is one Kata VM: its Pod UID (or QEMU pid) and the CPUs it may run on.
type VM struct {
	Key  string
	CPUs cpuset.CPUSet
}

// Topology is the host's L3 layout.
type Topology struct {
	// Domains maps each L3 cache id, as resctrl's schemata names it, to its CPUs.
	Domains map[int]cpuset.CPUSet
	// ThreadsPerCore is the SMT width.
	ThreadsPerCore int
	// Siblings maps each CPU to its core's threads.
	Siblings map[int]cpuset.CPUSet
}

// Group is one resctrl control group the plan wants.
type Group struct {
	CPUs cpuset.CPUSet
	// L3 maps each L3 domain to the group's cache bitmask.
	L3 map[int]uint64
}

// Plan is the resctrl state for one set of VMs.
type Plan struct {
	Groups  map[string]Group
	Default map[int]uint64
}

type assignment struct {
	domain int
	mask   uint64
}

// Allocator keeps each VM's owned ways for as long as the VM runs, so a VM
// starting or stopping next to it does not move its cache.
type Allocator struct {
	Topology Topology
	// Full is the whole cache's bitmask (info/L3/cbm_mask).
	Full        uint64
	WaysPerCore int
	// MinShared is the fewest ways that stay unowned in a domain; a VM that
	// would take more stays in the default group.
	MinShared int

	owned map[string]assignment
}

// Plan returns the groups and default masks for vms, keeping the ways of
// VMs that still run with the same domain and size.
func (a *Allocator) Plan(vms []VM) Plan {
	if a.owned == nil {
		a.owned = map[string]assignment{}
	}
	type want struct {
		domain, ways int
		cpus         cpuset.CPUSet
	}
	wants := map[string]want{}
	for _, vm := range vms {
		domain, ok := a.domainOf(vm.CPUs)
		if !ok {
			continue
		}
		threads := max(a.Topology.ThreadsPerCore, 1)
		cores := (vm.CPUs.Size() + threads - 1) / threads
		wants[vm.Key] = want{domain: domain, ways: cores * a.WaysPerCore, cpus: vm.CPUs}
	}
	for key, owned := range a.owned {
		w, ok := wants[key]
		if !ok || w.domain != owned.domain || bits.OnesCount64(owned.mask) != w.ways {
			delete(a.owned, key)
		}
	}
	used := map[int]uint64{}
	for _, owned := range a.owned {
		used[owned.domain] |= owned.mask
	}
	keys := make([]string, 0, len(wants))
	for key := range wants {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	for _, key := range keys {
		if _, ok := a.owned[key]; ok {
			continue
		}
		w := wants[key]
		free := a.Full &^ used[w.domain]
		if bits.OnesCount64(free)-w.ways < a.MinShared {
			continue
		}
		mask := highestBits(free, w.ways)
		a.owned[key] = assignment{domain: w.domain, mask: mask}
		used[w.domain] |= mask
	}

	plan := Plan{Groups: map[string]Group{}, Default: map[int]uint64{}}
	for domain := range a.Topology.Domains {
		plan.Default[domain] = a.Full &^ used[domain]
	}
	for key, owned := range a.owned {
		l3 := map[int]uint64{}
		for domain, unowned := range plan.Default {
			l3[domain] = unowned
		}
		l3[owned.domain] |= owned.mask
		plan.Groups[GroupPrefix+key] = Group{CPUs: wants[key].cpus, L3: l3}
	}
	return plan
}

func (a *Allocator) domainOf(cpus cpuset.CPUSet) (int, bool) {
	if cpus.IsEmpty() {
		return 0, false
	}
	for domain, domainCPUs := range a.Topology.Domains {
		if cpus.IsSubsetOf(domainCPUs) {
			return domain, true
		}
	}
	return 0, false
}

func highestBits(mask uint64, n int) uint64 {
	var out uint64
	for bit := 63; bit >= 0 && n > 0; bit-- {
		if mask&(1<<bit) != 0 {
			out |= 1 << bit
			n--
		}
	}
	return out
}

// Cache is what resctrl reports about L3 allocation.
type Cache struct {
	Full    uint64
	MinBits int
}

// ReadCache reads info/L3 under a mounted resctrl root.
func ReadCache(resctrl string) (Cache, error) {
	mask, err := readTrimmed(filepath.Join(resctrl, "info", "L3", "cbm_mask"))
	if err != nil {
		return Cache{}, fmt.Errorf("resctrl L3 allocation unavailable (is resctrl mounted without cdp?): %w", err)
	}
	full, err := strconv.ParseUint(mask, 16, 64)
	if err != nil {
		return Cache{}, fmt.Errorf("parse cbm_mask %q: %w", mask, err)
	}
	minBits := 1
	if value, err := readTrimmed(filepath.Join(resctrl, "info", "L3", "min_cbm_bits")); err == nil {
		if parsed, err := strconv.Atoi(value); err == nil {
			minBits = parsed
		}
	}
	return Cache{Full: full, MinBits: minBits}, nil
}

// ReadTopology reads each online CPU's L3 id and the SMT width from sysfs.
func ReadTopology(sys string) (Topology, error) {
	cpuDir := filepath.Join(sys, "devices", "system", "cpu")
	onlineList, err := readTrimmed(filepath.Join(cpuDir, "online"))
	if err != nil {
		return Topology{}, err
	}
	online, err := cpuset.Parse(onlineList)
	if err != nil {
		return Topology{}, err
	}
	domains := map[int][]int{}
	threads := 1
	siblingsOf := map[int]cpuset.CPUSet{}
	for _, cpu := range online.List() {
		dir := filepath.Join(cpuDir, fmt.Sprintf("cpu%d", cpu))
		id, err := l3ID(dir)
		if err != nil {
			return Topology{}, fmt.Errorf("cpu%d: %w", cpu, err)
		}
		domains[id] = append(domains[id], cpu)
		if siblings, err := readTrimmed(filepath.Join(dir, "topology", "thread_siblings_list")); err == nil {
			if set, err := cpuset.Parse(siblings); err == nil {
				threads = max(threads, set.Size())
				siblingsOf[cpu] = set
			}
		}
	}
	topology := Topology{Domains: map[int]cpuset.CPUSet{}, ThreadsPerCore: threads, Siblings: siblingsOf}
	for id, cpus := range domains {
		topology.Domains[id] = cpuset.New(cpus...)
	}
	return topology, nil
}

func l3ID(cpuDir string) (int, error) {
	indexes, err := filepath.Glob(filepath.Join(cpuDir, "cache", "index*"))
	if err != nil {
		return 0, err
	}
	for _, index := range indexes {
		if level, _ := readTrimmed(filepath.Join(index, "level")); level != "3" {
			continue
		}
		id, err := readTrimmed(filepath.Join(index, "id"))
		if err != nil {
			return 0, err
		}
		return strconv.Atoi(id)
	}
	return 0, errors.New("no L3 cache")
}

var podUIDPattern = regexp.MustCompile(`pod([0-9a-f]{8}[-_][0-9a-f]{4}[-_][0-9a-f]{4}[-_][0-9a-f]{4}[-_][0-9a-f]{12})`)

type qemuProcess struct {
	pid  string
	cpus cpuset.CPUSet
}

// exclusiveQEMUs returns the QEMU processes under proc whose CPUs are
// disjoint from this process's, which runs on the shared pool.
func exclusiveQEMUs(proc string) ([]qemuProcess, error) {
	shared, err := allowedCPUs(filepath.Join(proc, "self"))
	if err != nil {
		return nil, err
	}
	entries, err := os.ReadDir(proc)
	if err != nil {
		return nil, err
	}
	var qemus []qemuProcess
	for _, entry := range entries {
		if _, err := strconv.Atoi(entry.Name()); err != nil {
			continue
		}
		dir := filepath.Join(proc, entry.Name())
		comm, err := readTrimmed(filepath.Join(dir, "comm"))
		if err != nil || !strings.HasPrefix(comm, "qemu") {
			continue
		}
		cpus, err := allowedCPUs(dir)
		if err != nil || cpus.IsEmpty() || !cpus.Intersection(shared).IsEmpty() {
			continue
		}
		qemus = append(qemus, qemuProcess{pid: entry.Name(), cpus: cpus})
	}
	return qemus, nil
}

// ScanVMs returns the QEMU processes under proc whose CPUs are disjoint from
// this process's, which runs on the shared pool: the exclusive-CPU VMs.
func ScanVMs(proc string) ([]VM, error) {
	qemus, err := exclusiveQEMUs(proc)
	if err != nil {
		return nil, err
	}
	byKey := map[string]cpuset.CPUSet{}
	for _, q := range qemus {
		key := "pid" + q.pid
		if cgroup, err := os.ReadFile(filepath.Join(proc, q.pid, "cgroup")); err == nil {
			if match := podUIDPattern.FindStringSubmatch(string(cgroup)); match != nil {
				key = strings.ReplaceAll(match[1], "_", "-")
			}
		}
		byKey[key] = byKey[key].Union(q.cpus)
	}
	vms := make([]VM, 0, len(byKey))
	for key, cpus := range byKey {
		vms = append(vms, VM{Key: key, CPUs: cpus})
	}
	sort.Slice(vms, func(i, j int) bool { return vms[i].Key < vms[j].Key })
	return vms, nil
}

func allowedCPUs(procDir string) (cpuset.CPUSet, error) {
	status, err := os.ReadFile(filepath.Join(procDir, "status"))
	if err != nil {
		return cpuset.New(), err
	}
	for _, line := range strings.Split(string(status), "\n") {
		if value, ok := strings.CutPrefix(line, "Cpus_allowed_list:"); ok {
			return cpuset.Parse(strings.TrimSpace(value))
		}
	}
	return cpuset.New(), fmt.Errorf("%s: no Cpus_allowed_list", procDir)
}

// Apply makes resctrl match plan: it removes this package's groups the plan
// no longer has, then writes each group's CPUs and masks and the default
// group's masks where they differ. When a group fails, its VM's CPUs stay in
// the default group, so the default group gets the whole cache (full) instead
// of the plan's shared ways. It returns the groups it changed.
func Apply(resctrl string, plan Plan, full uint64) ([]string, error) {
	var changed []string
	var errs []error
	entries, err := os.ReadDir(resctrl)
	if err != nil {
		return nil, err
	}
	for _, entry := range entries {
		name := entry.Name()
		if _, wanted := plan.Groups[name]; entry.IsDir() && strings.HasPrefix(name, GroupPrefix) && !wanted {
			if err := os.Remove(filepath.Join(resctrl, name)); err != nil {
				errs = append(errs, err)
				continue
			}
			changed = append(changed, "-"+name)
		}
	}
	names := make([]string, 0, len(plan.Groups))
	for name := range plan.Groups {
		names = append(names, name)
	}
	sort.Strings(names)
	for _, name := range names {
		group := plan.Groups[name]
		dir := filepath.Join(resctrl, name)
		if err := os.Mkdir(dir, 0o755); err != nil && !errors.Is(err, os.ErrExist) {
			errs = append(errs, fmt.Errorf("mkdir %s: %w%s", name, err, lastStatus(resctrl)))
			continue
		}
		cpusChanged, err := writeIfChanged(filepath.Join(dir, "cpus_list"), group.CPUs.String(), func(current string) bool {
			set, err := cpuset.Parse(current)
			return err == nil && set.Equals(group.CPUs)
		})
		if err != nil {
			errs = append(errs, fmt.Errorf("%s cpus_list: %w%s", name, err, lastStatus(resctrl)))
		}
		l3Changed, err := writeL3(dir, group.L3)
		if err != nil {
			errs = append(errs, fmt.Errorf("%s schemata: %w%s", name, err, lastStatus(resctrl)))
		}
		if cpusChanged || l3Changed {
			changed = append(changed, name)
		}
	}
	defaultL3 := plan.Default
	if len(errs) > 0 {
		defaultL3 = map[int]uint64{}
		for domain := range plan.Default {
			defaultL3[domain] = full
		}
	}
	if defaultChanged, err := writeL3(resctrl, defaultL3); err != nil {
		errs = append(errs, fmt.Errorf("default schemata: %w%s", err, lastStatus(resctrl)))
	} else if defaultChanged {
		changed = append(changed, "default")
	}
	return changed, errors.Join(errs...)
}

// Reset removes this package's groups and gives the default group full.
func Reset(resctrl string, full uint64, domains map[int]cpuset.CPUSet) error {
	plan := Plan{Groups: map[string]Group{}, Default: map[int]uint64{}}
	for domain := range domains {
		plan.Default[domain] = full
	}
	_, err := Apply(resctrl, plan, full)
	return err
}

// FormatL3 renders masks as a schemata line, such as "L3:0=ff;1=ffff".
func FormatL3(masks map[int]uint64) string {
	domains := make([]int, 0, len(masks))
	for domain := range masks {
		domains = append(domains, domain)
	}
	sort.Ints(domains)
	parts := make([]string, len(domains))
	for i, domain := range domains {
		parts[i] = fmt.Sprintf("%d=%x", domain, masks[domain])
	}
	return "L3:" + strings.Join(parts, ";")
}

// ReadL3 returns a group's current L3 masks, such as "L3:0=ffff;1=ffff".
func ReadL3(dir string) (string, error) {
	schemata, err := os.ReadFile(filepath.Join(dir, "schemata"))
	if err != nil {
		return "", err
	}
	return FormatL3(parseL3(string(schemata))), nil
}

func parseL3(schemata string) map[int]uint64 { return parseLine(schemata, "L3:", 16) }

func parseLine(schemata, prefix string, base int) map[int]uint64 {
	masks := map[int]uint64{}
	for _, line := range strings.Split(schemata, "\n") {
		value, ok := strings.CutPrefix(strings.TrimSpace(line), prefix)
		if !ok {
			continue
		}
		for _, part := range strings.Split(value, ";") {
			id, mask, ok := strings.Cut(strings.TrimSpace(part), "=")
			if !ok {
				continue
			}
			domain, err1 := strconv.Atoi(id)
			parsed, err2 := strconv.ParseUint(strings.TrimSpace(mask), base, 64)
			if err1 == nil && err2 == nil {
				masks[domain] = parsed
			}
		}
	}
	return masks
}

func writeL3(dir string, masks map[int]uint64) (bool, error) {
	return writeIfChanged(filepath.Join(dir, "schemata"), FormatL3(masks), func(current string) bool {
		existing := parseL3(current)
		for domain, mask := range masks {
			if existing[domain] != mask {
				return false
			}
		}
		return true
	})
}

// ReadMB returns a group's memory-bandwidth limit per MB domain, in
// resctrl's units (on AMD, eighths of a GB/s).
func ReadMB(dir string) (map[int]uint64, error) {
	schemata, err := os.ReadFile(filepath.Join(dir, "schemata"))
	if err != nil {
		return nil, err
	}
	limits := parseLine(string(schemata), "MB:", 10)
	if len(limits) == 0 {
		return nil, errors.New("no MB line in schemata: memory bandwidth allocation unavailable")
	}
	return limits, nil
}

// FormatMB renders limits as a schemata line, such as "MB:0=64;1=64".
func FormatMB(limits map[int]uint64) string {
	domains := make([]int, 0, len(limits))
	for domain := range limits {
		domains = append(domains, domain)
	}
	sort.Ints(domains)
	parts := make([]string, len(domains))
	for i, domain := range domains {
		parts[i] = fmt.Sprintf("%d=%d", domain, limits[domain])
	}
	return "MB:" + strings.Join(parts, ";")
}

// ApplyMB sets the default group's memory-bandwidth limit to shared and every
// group this package owns to runner, in every MB domain of uncapped, where
// they differ. It returns the groups it changed.
func ApplyMB(resctrl string, uncapped map[int]uint64, shared, runner uint64) ([]string, error) {
	limit := func(value uint64) map[int]uint64 {
		out := map[int]uint64{}
		for domain := range uncapped {
			out[domain] = value
		}
		return out
	}
	dirs := map[string]map[int]uint64{"default": limit(shared)}
	groups, _ := filepath.Glob(filepath.Join(resctrl, GroupPrefix+"*"))
	for _, group := range groups {
		dirs[filepath.Base(group)] = limit(runner)
	}
	names := make([]string, 0, len(dirs))
	for name := range dirs {
		names = append(names, name)
	}
	sort.Strings(names)
	var changed []string
	var errs []error
	for _, name := range names {
		dir := filepath.Join(resctrl, name)
		if name == "default" {
			dir = resctrl
		}
		want := dirs[name]
		ok, err := writeIfChanged(filepath.Join(dir, "schemata"), FormatMB(want), func(current string) bool {
			existing := parseLine(current, "MB:", 10)
			for domain, value := range want {
				if existing[domain] != value {
					return false
				}
			}
			return true
		})
		if err != nil {
			errs = append(errs, fmt.Errorf("%s MB: %w%s", name, err, lastStatus(resctrl)))
		} else if ok {
			changed = append(changed, name)
		}
	}
	return changed, errors.Join(errs...)
}

func writeIfChanged(path, value string, same func(current string) bool) (bool, error) {
	if current, err := os.ReadFile(path); err == nil && same(strings.TrimSpace(string(current))) {
		return false, nil
	}
	if err := os.WriteFile(path, []byte(value+"\n"), 0o644); err != nil {
		return false, err
	}
	return true, nil
}

func lastStatus(resctrl string) string {
	status, err := readTrimmed(filepath.Join(resctrl, "info", "last_cmd_status"))
	if err != nil || status == "" || status == "ok" {
		return ""
	}
	return " (" + status + ")"
}

// Monitor reports each group's L3 occupancy in MiB and total memory traffic
// in MiB per L3 domain, from resctrl's monitoring files, as one line per
// group ("default" for the root group).
func Monitor(resctrl string) []string {
	dirs := []string{resctrl}
	groups, _ := filepath.Glob(filepath.Join(resctrl, GroupPrefix+"*"))
	sort.Strings(groups)
	dirs = append(dirs, groups...)
	var lines []string
	for _, dir := range dirs {
		domains, _ := filepath.Glob(filepath.Join(dir, "mon_data", "mon_L3_*"))
		if len(domains) == 0 {
			continue
		}
		name := filepath.Base(dir)
		if dir == resctrl {
			name = "default"
		}
		parts := []string{name}
		for _, domain := range domains {
			occupancy, _ := readTrimmed(filepath.Join(domain, "llc_occupancy"))
			traffic, _ := readTrimmed(filepath.Join(domain, "mbm_total_bytes"))
			parts = append(parts, fmt.Sprintf("%s occupancy=%sMiB traffic=%sMiB",
				strings.TrimPrefix(filepath.Base(domain), "mon_L3_"), mebibytes(occupancy), mebibytes(traffic)))
		}
		lines = append(lines, strings.Join(parts, " "))
	}
	return lines
}

func mebibytes(value string) string {
	n, err := strconv.ParseUint(value, 10, 64)
	if err != nil {
		return "?"
	}
	return strconv.FormatUint(n>>20, 10)
}

func readTrimmed(path string) (string, error) {
	data, err := os.ReadFile(path)
	return strings.TrimSpace(string(data)), err
}
