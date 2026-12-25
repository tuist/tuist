package hostinfo

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync/atomic"
)

const (
	// daemonCgroup is the leaf the daemon's own processes move into, so the
	// container's cgroup can delegate the cpu controller to its children:
	// cgroup v2 only enables a controller for children of a cgroup without
	// processes of its own. runc then joins `kubectl exec` processes to the
	// init process's cgroup, which is this leaf.
	daemonCgroup = "sandboxd"
	// vmCgroupPrefix names each VM's cgroup. It must never be the jailer's
	// default parent cgroup, "firecracker", which the jailer would move
	// itself into.
	vmCgroupPrefix = "vm-"
)

// containerCgroup is the container's own cgroup once SetupVMCgroups moved
// the daemon below it: the memory limit and usage the server places
// against are its, not the daemon's leaf's, which counts no guest.
var containerCgroup atomic.Pointer[string]

// VMCgroups gives every VM its own cgroup under the daemon container's,
// with a CPU weight proportional to its guaranteed CPU. The container's
// request, which the server raises to the sum of its sandboxes' guarantees,
// sets how much of the node's shared CPU the guests get when it is
// contended; the weights split that between the guests in proportion to
// their guarantees, and between them and the daemon in proportion to its
// floor. Memory stays limited at the container's cgroup; where the memory
// controller is available each VM's cgroup also accounts its own memory
// and protects its guest memory (memory.low) from the reclaim the
// container's limit drives, so the daemon's page cache goes first. It is
// memory.low and not memory.min: with the carve-out sized to reserved
// memory plus a little headroom, the kernel must still be able to drop a
// running guest's clean memory-file pages before it OOM-kills the
// container (memory.min made those unreclaimable and the daemons OOMed).
type VMCgroups struct {
	dir    string
	memory bool
}

// SetupVMCgroups moves the daemon's processes into a leaf of its
// container's cgroup, enables the cpu controller for the container's
// children and weighs the daemon's leaf at floorMilli. It needs cgroup v2
// with a writable hierarchy, which the privileged Pod has.
func SetupVMCgroups(floorMilli uint64) (*VMCgroups, error) {
	data, err := os.ReadFile(procSelfCgroup)
	if err != nil {
		return nil, err
	}
	return setupVMCgroups(cgroupRoot, ParseCgroupPath(string(data)), daemonCgroup, floorMilli)
}

// SetupVMMCgroups is SetupVMCgroups for the vmm container, which spawns the
// VMs for the daemon: its own process moves into a `vmm` leaf. It returns the
// container's cgroup, which the daemon adopts (AdoptVMCgroups).
func SetupVMMCgroups(floorMilli uint64) (string, error) {
	data, err := os.ReadFile(procSelfCgroup)
	if err != nil {
		return "", err
	}
	base := ParseCgroupPath(string(data))
	if _, err := setupVMCgroups(cgroupRoot, base, "vmm", floorMilli); err != nil {
		return "", err
	}
	return base, nil
}

// proxyMilli weighs the egress proxy as one core, so busy VMs do not starve
// the connections of the others.
const proxyMilli = 1000

// OpenProxyCgroup makes the egress proxy's leaf under base, the vmm
// container's cgroup, held to maxBytes: an OOM there ends the proxy alone.
func OpenProxyCgroup(base string, maxBytes uint64) (*os.File, error) {
	return openProxyCgroup(cgroupRoot, base, maxBytes)
}

func openProxyCgroup(root, base string, maxBytes uint64) (*os.File, error) {
	dir := filepath.Join(root, base, "egress-proxy")
	if err := os.Mkdir(dir, 0o755); err != nil && !errors.Is(err, os.ErrExist) {
		return nil, err
	}
	if err := writeWeight(dir, proxyMilli); err != nil {
		return nil, err
	}
	if err := os.WriteFile(filepath.Join(dir, "memory.max"), []byte(strconv.FormatUint(maxBytes, 10)), 0o644); err != nil {
		return nil, fmt.Errorf("limiting the egress proxy's memory: %w", err)
	}
	return os.Open(dir)
}

// AdoptVMCgroups makes base, the vmm container's cgroup that
// SetupVMMCgroups prepared, where the daemon creates the VMs' cgroups and
// reads the memory limit the server resizes. It removes the leaves of VMs
// that no longer run, as SetupVMCgroups does at startup: a VM ends with the
// daemon's connection for it, so a restarted daemon finds them empty.
func AdoptVMCgroups(base string) (*VMCgroups, error) {
	return adoptVMCgroups(cgroupRoot, base)
}

// UseContainerCgroup reads memory from base without per-VM cgroups, for a
// vmm container that could not set them up: its cgroup still holds the VMs.
func UseContainerCgroup(base string) { containerCgroup.Store(&base) }

func adoptVMCgroups(root, base string) (*VMCgroups, error) {
	dir := filepath.Join(root, base)
	subtree, err := os.ReadFile(filepath.Join(dir, "cgroup.subtree_control"))
	if err != nil {
		return nil, fmt.Errorf("reading the vmm cgroup's controllers: %w", err)
	}
	// The kernel lists enabled controllers bare; tolerate the +cpu form
	// that was written.
	var enabled []string
	for _, field := range strings.Fields(string(subtree)) {
		enabled = append(enabled, strings.TrimPrefix(field, "+"))
	}
	if !slices.Contains(enabled, "cpu") {
		return nil, errors.New("the vmm cgroup does not delegate the cpu controller")
	}
	removeVMLeaves(dir)
	containerCgroup.Store(&base)
	return &VMCgroups{dir: dir, memory: slices.Contains(enabled, "memory")}, nil
}

// removeVMLeaves removes the VM leaves under dir; rmdir refuses a cgroup
// that still holds a process, so a running VM keeps its own.
func removeVMLeaves(dir string) {
	if entries, err := os.ReadDir(dir); err == nil {
		for _, entry := range entries {
			if entry.IsDir() && strings.HasPrefix(entry.Name(), vmCgroupPrefix) {
				_ = os.Remove(filepath.Join(dir, entry.Name()))
			}
		}
	}
}

func setupVMCgroups(root, base, leaf string, floorMilli uint64) (*VMCgroups, error) {
	dir := filepath.Join(root, base)
	controllers, err := os.ReadFile(filepath.Join(dir, "cgroup.controllers"))
	if err != nil {
		return nil, fmt.Errorf("reading the cgroup's controllers: %w", err)
	}
	if !slices.Contains(strings.Fields(string(controllers)), "cpu") {
		return nil, errors.New("the cpu controller is not available to the daemon's cgroup")
	}
	daemon := filepath.Join(dir, leaf)
	if err := os.Mkdir(daemon, 0o755); err != nil && !errors.Is(err, os.ErrExist) {
		return nil, err
	}
	if err := moveProcesses(dir, daemon); err != nil {
		return nil, err
	}
	// Per-VM memory is best effort: without it VMs keep their CPU weights
	// and the server meters memory from their processes alone. The kernel
	// refuses the whole write when it cannot enable one controller.
	subtree := filepath.Join(dir, "cgroup.subtree_control")
	memory := slices.Contains(strings.Fields(string(controllers)), "memory") &&
		os.WriteFile(subtree, []byte("+cpu +memory"), 0) == nil
	if !memory {
		if err := os.WriteFile(subtree, []byte("+cpu"), 0); err != nil {
			return nil, fmt.Errorf("enabling the cpu controller: %w", err)
		}
	}
	if err := writeWeight(daemon, floorMilli); err != nil {
		return nil, err
	}
	// Nothing survives a Pod restart; a leftover leaf is empty.
	removeVMLeaves(dir)
	containerCgroup.Store(&base)
	return &VMCgroups{dir: dir, memory: memory}, nil
}

// moveProcesses moves every process of from into to. A process forked
// meanwhile lands in from and is moved by the next pass.
func moveProcesses(from, to string) error {
	for range 10 {
		data, err := os.ReadFile(filepath.Join(from, "cgroup.procs"))
		if err != nil {
			return err
		}
		pids := strings.Fields(string(data))
		if len(pids) == 0 {
			return nil
		}
		for _, pid := range pids {
			// A process that exited meanwhile fails with ESRCH and needs no move.
			_ = os.WriteFile(filepath.Join(to, "cgroup.procs"), []byte(pid), 0)
		}
	}
	return errors.New("processes kept appearing in the daemon's cgroup")
}

// Open creates (or reuses) the VM's cgroup, weighs it at guaranteeMilli,
// protects lowBytes of its memory and returns the directory for the VM's
// process to be spawned into (SysProcAttr.CgroupFD). The caller closes it
// once the process started.
func (c *VMCgroups) Open(id string, guaranteeMilli, lowBytes uint64) (*os.File, error) {
	dir := filepath.Join(c.dir, vmCgroupPrefix+id)
	if err := os.Mkdir(dir, 0o755); err != nil && !errors.Is(err, os.ErrExist) {
		return nil, err
	}
	if err := writeWeight(dir, guaranteeMilli); err != nil {
		return nil, err
	}
	if c.memory {
		if err := os.WriteFile(filepath.Join(dir, "memory.low"), []byte(strconv.FormatUint(lowBytes, 10)), 0o644); err != nil {
			return nil, fmt.Errorf("protecting the memory of %s: %w", filepath.Base(dir), err)
		}
		// A reused cgroup must not keep a previous run's burst caps.
		if err := errors.Join(c.SetMemoryHigh(id, 0), c.SetMemoryMax(id, 0)); err != nil {
			return nil, err
		}
	}
	return os.Open(dir)
}

// OpenCapped creates (or reuses) a cgroup for a VM that holds nobody's
// sandbox, a template build, and limits it to maxBytes (memory.max). The
// kubelet sets memory.oom.group on the container's cgroup, so an OOM the
// container's limit drives kills every VM in it; one this cgroup's own
// limit drives kills only its processes. The caller keeps maxBytes below
// what the container has left (MemoryRoom). It fails without the memory
// controller, since the VM could not be held to its cap.
func (c *VMCgroups) OpenCapped(id string, maxBytes uint64) (*os.File, error) {
	if !c.memory {
		return nil, errors.New("per-VM memory limits need the memory controller")
	}
	dir := filepath.Join(c.dir, vmCgroupPrefix+id)
	if err := os.Mkdir(dir, 0o755); err != nil && !errors.Is(err, os.ErrExist) {
		return nil, err
	}
	if err := os.WriteFile(filepath.Join(dir, "memory.max"), []byte(strconv.FormatUint(maxBytes, 10)), 0o644); err != nil {
		return nil, fmt.Errorf("limiting the memory of %s: %w", filepath.Base(dir), err)
	}
	return os.Open(dir)
}

// MemoryRoom is what the container's cgroup can still charge before its
// limit: memory.max less memory.current, with the inactive page cache
// (memory.stat inactive_file) counted as free, since reclaim drops it
// before anything OOMs. False when the container has no limit or it cannot
// be read.
func (c *VMCgroups) MemoryRoom() (uint64, bool) {
	if c == nil {
		return 0, false
	}
	return memoryRoom(c.dir)
}

func memoryRoom(dir string) (uint64, bool) {
	limit, ok := ReadCgroupValue(dir, "", "memory.max", false)
	if !ok {
		return 0, false
	}
	used, ok := ReadCgroupValue(dir, "", "memory.current", false)
	if !ok {
		return 0, false
	}
	if data, err := os.ReadFile(filepath.Join(dir, "memory.stat")); err == nil {
		for _, line := range strings.Split(string(data), "\n") {
			if value, found := strings.CutPrefix(line, "inactive_file "); found {
				if inactive, err := strconv.ParseUint(strings.TrimSpace(value), 10, 64); err == nil {
					used -= min(inactive, used)
				}
				break
			}
		}
	}
	if used >= limit {
		return 0, true
	}
	return limit - used, true
}

// SetMemoryHigh caps the VM's cgroup at bytes (memory.high), zero for no
// cap. Above it the kernel reclaims the VM's page cache and throttles its
// faults instead of letting it fill the container, whose limit OOM-kills.
// A no-op without per-VM memory accounting.
func (c *VMCgroups) SetMemoryHigh(id string, bytes uint64) error {
	return c.setMemoryLimit(id, "memory.high", bytes)
}

// SetMemoryMax limits the VM's cgroup to bytes (memory.max), zero for no
// limit. Past it the kernel OOM-kills the VM's own process, not the
// container's. A no-op without per-VM memory accounting.
func (c *VMCgroups) SetMemoryMax(id string, bytes uint64) error {
	return c.setMemoryLimit(id, "memory.max", bytes)
}

func (c *VMCgroups) setMemoryLimit(id, file string, bytes uint64) error {
	if c == nil || !c.memory {
		return nil
	}
	value := "max"
	if bytes > 0 {
		value = strconv.FormatUint(bytes, 10)
	}
	if err := os.WriteFile(filepath.Join(c.dir, vmCgroupPrefix+id, file), []byte(value), 0o644); err != nil {
		return fmt.Errorf("setting %s of %s: %w", file, vmCgroupPrefix+id, err)
	}
	return nil
}

// MemoryHeadroom is how much more the container's cgroup can hold before
// its limit OOM-kills: the limit less what it holds, counting its page
// cache that no process maps as free, since the kernel drops that first.
// Mapped file pages, such as a restored guest's memory file, are not: the
// kernel cannot drop them while the guest uses them, and counting them
// (1.2 GiB on staging) let a burst OOM-kill the vmm container. False
// without a container cgroup or a limit.
func MemoryHeadroom() (uint64, bool) {
	path, ok := ownCgroup()
	if !ok {
		return 0, false
	}
	return memoryHeadroom(cgroupRoot, path)
}

func memoryHeadroom(root, path string) (uint64, bool) {
	limit, ok := ReadCgroupValue(root, path, "memory.max", true)
	if !ok {
		return 0, false
	}
	held, ok := heldBytes(filepath.Join(root, path))
	if !ok {
		return 0, false
	}
	if held >= limit {
		return 0, true
	}
	return limit - held, true
}

// heldBytes is what the cgroup at dir holds that reclaim cannot drop: its
// memory.current less the page cache no process maps (memory.stat).
func heldBytes(dir string) (uint64, bool) {
	current, ok := ReadCgroupValue(dir, "", "memory.current", false)
	if !ok {
		return 0, false
	}
	var cache, mapped uint64
	if data, err := os.ReadFile(filepath.Join(dir, "memory.stat")); err == nil {
		for _, line := range strings.Split(string(data), "\n") {
			key, value, _ := strings.Cut(line, " ")
			n, _ := strconv.ParseUint(strings.TrimSpace(value), 10, 64)
			switch key {
			case "inactive_file", "active_file":
				cache += n
			case "file_mapped":
				mapped += n
			}
		}
	}
	cache -= min(mapped, cache)
	return current - min(cache, current), true
}

// MemoryHeld is what the VM's cgroup holds that reclaim cannot drop, as
// MemoryHeadroom counts the container's: memory.current less the page cache
// its disk I/O filled and no process maps. False without per-VM memory
// accounting or a readable cgroup.
func (c *VMCgroups) MemoryHeld(id string) (uint64, bool) {
	if c == nil || !c.memory {
		return 0, false
	}
	return heldBytes(filepath.Join(c.dir, vmCgroupPrefix+id))
}

// OOMKills is how many of the VM cgroup's processes an OOM killer killed
// (memory.events oom_kill), whichever limit drove it. False without per-VM
// memory accounting or a readable cgroup.
func (c *VMCgroups) OOMKills(id string) (uint64, bool) {
	if c == nil || !c.memory {
		return 0, false
	}
	data, err := os.ReadFile(filepath.Join(c.dir, vmCgroupPrefix+id, "memory.events"))
	if err != nil {
		return 0, false
	}
	for _, line := range strings.Split(string(data), "\n") {
		if value, found := strings.CutPrefix(line, "oom_kill "); found {
			kills, err := strconv.ParseUint(strings.TrimSpace(value), 10, 64)
			return kills, err == nil
		}
	}
	return 0, false
}

// MemoryCurrent is everything charged to the VM's cgroup (memory.current):
// the guest memory its process touched plus the page cache its disk I/O
// filled. False without per-VM memory accounting or a readable cgroup.
func (c *VMCgroups) MemoryCurrent(id string) (uint64, bool) {
	if c == nil || !c.memory {
		return 0, false
	}
	data, err := os.ReadFile(filepath.Join(c.dir, vmCgroupPrefix+id, "memory.current"))
	if err != nil {
		return 0, false
	}
	bytes, err := strconv.ParseUint(strings.TrimSpace(string(data)), 10, 64)
	return bytes, err == nil
}

// stallStatKeys are the memory.stat fields that tell whether a cgroup's
// writers are held back by dirty-page throttling: how much file memory is
// dirty or under writeback against what it holds.
var stallStatKeys = map[string]bool{"anon": true, "file": true, "file_mapped": true, "file_dirty": true, "file_writeback": true}

// StallReport describes the memory and I/O state of the VM's cgroup and of
// the container's, as key-value pairs for a log line, for a VM whose guest
// stopped answering: dirty and writeback memory, limits, memory.events and
// pressure. Files that cannot be read are left out.
func (c *VMCgroups) StallReport(id string) []any {
	var attrs []any
	if c != nil {
		attrs = append(attrs, cgroupStall("vm_cgroup", filepath.Join(c.dir, vmCgroupPrefix+id))...)
	}
	if path, ok := ownCgroup(); ok {
		attrs = append(attrs, cgroupStall("container_cgroup", filepath.Join(cgroupRoot, path))...)
	}
	return attrs
}

func cgroupStall(prefix, dir string) []any {
	var attrs []any
	read := func(file string) (string, bool) {
		data, err := os.ReadFile(filepath.Join(dir, file))
		return strings.TrimSpace(string(data)), err == nil
	}
	var parts []string
	for _, file := range []string{"memory.current", "memory.high", "memory.max"} {
		if value, ok := read(file); ok {
			parts = append(parts, strings.TrimPrefix(file, "memory.")+"="+value)
		}
	}
	if stat, ok := read("memory.stat"); ok {
		for _, line := range strings.Split(stat, "\n") {
			if key, value, ok := strings.Cut(line, " "); ok && stallStatKeys[key] {
				parts = append(parts, key+"="+value)
			}
		}
	}
	if len(parts) > 0 {
		attrs = append(attrs, prefix+"_memory", strings.Join(parts, " "))
	}
	if events, ok := read("memory.events"); ok {
		attrs = append(attrs, prefix+"_memory_events", strings.Join(strings.Fields(events), " "))
	}
	for _, file := range []string{"memory.pressure", "io.pressure"} {
		if value, ok := read(file); ok {
			attrs = append(attrs, prefix+"_"+strings.ReplaceAll(file, ".", "_"), strings.ReplaceAll(value, "\n", "; "))
		}
	}
	return attrs
}

// Reweigh sets a running VM's cpu.weight to guaranteeMilli.
func (c *VMCgroups) Reweigh(id string, guaranteeMilli uint64) error {
	return writeWeight(filepath.Join(c.dir, vmCgroupPrefix+id), guaranteeMilli)
}

// Remove deletes the VM's cgroup once its process has exited (a pause, a
// death or a delete); the kernel moves the memory still charged to it to
// the container's cgroup. A cgroup left behind is reused by the VM's next
// start and removed at startup.
func (c *VMCgroups) Remove(id string) error {
	err := os.Remove(filepath.Join(c.dir, vmCgroupPrefix+id))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return err
}

// CPUWeight maps millicores to a cgroup v2 cpu.weight, which only counts
// relative to its siblings': a tenth of the millicores, so the default
// weight of 100 is one core, within the kernel's 1 to 10000.
func CPUWeight(milli uint64) uint64 {
	return min(max(milli/10, 1), 10000)
}

func writeWeight(dir string, milli uint64) error {
	if err := os.WriteFile(filepath.Join(dir, "cpu.weight"), []byte(strconv.FormatUint(CPUWeight(milli), 10)), 0o644); err != nil {
		return fmt.Errorf("setting the cpu weight of %s: %w", filepath.Base(dir), err)
	}
	return nil
}
