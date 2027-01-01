package hostinfo

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

const (
	// proxiesCgroup holds the egress proxies, one leaf each, beside the VMs'.
	proxiesCgroup = "egress-proxies"
	// proxiesMilli weighs the proxies together as one core, so busy VMs do not
	// starve the connections of the others.
	proxiesMilli = 1000
	// relievePercent of their limit is where Relieve ends a proxy.
	relievePercent = 90
	// sharedPercent of it is what the proxies' own limits add up to. The rest
	// is for what ended ones leave behind until the kernel freed it.
	sharedPercent = 85
	// minProxyBytes is a proxy's least limit, so past some twenty of them the
	// limits add up to more, and Relieve matters.
	minProxyBytes = 16 << 20
	// sparedBytes is what a proxy may hold without Relieve ever ending it.
	sparedBytes = 8 << 20
	// settling is how long a proxy has to get down to a share that shrank
	// under what it holds.
	settling = 3 * time.Second
)

// ProxyCgroups gives every egress proxy its own cgroup, so what a guest makes
// its proxy hold, sockets' buffers included, ends that proxy alone. Together
// they stay under a limit of their own, so they never take the VMs', and each
// gets an equal share of that, so they never take each other's: past a limit
// several share, the kernel may end any of them. A nil one limits nothing.
type ProxyCgroups struct {
	dir string
	// total limits all, and most each, zero without the memory controller.
	total, most uint64

	mu sync.Mutex // Held while leaves come, go and get their share.
	// settle is until when each proxy above its share may stay there.
	settle map[string]time.Time
}

// Proxies makes the egress proxies' cgroup and removes the leaves of those
// that ended. One that still runs keeps its own.
func (c *VMCgroups) Proxies(total, most uint64) (*ProxyCgroups, error) {
	if c == nil {
		return nil, errors.New("there are no per-VM cgroups")
	}
	p := &ProxyCgroups{dir: filepath.Join(c.dir, proxiesCgroup)}
	if err := os.Mkdir(p.dir, 0o755); err != nil && !errors.Is(err, os.ErrExist) {
		return nil, err
	}
	if err := writeWeight(p.dir, proxiesMilli); err != nil {
		return nil, err
	}
	if !c.memory {
		return p, errors.New("the memory controller is not available")
	}
	p.total, p.most = total, most
	if err := writeBytes(filepath.Join(p.dir, "memory.max"), total); err != nil {
		return nil, err
	}
	if err := os.WriteFile(filepath.Join(p.dir, "cgroup.subtree_control"), []byte("+cpu +memory"), 0); err != nil {
		return nil, fmt.Errorf("enabling the memory controller for each proxy: %w", err)
	}
	for _, name := range p.leaves() {
		_ = os.Remove(filepath.Join(p.dir, name))
	}
	return p, p.share()
}

func writeBytes(path string, n uint64) error {
	return os.WriteFile(path, []byte(strconv.FormatUint(n, 10)), 0o644)
}

func (p *ProxyCgroups) leaves() (names []string) {
	entries, _ := os.ReadDir(p.dir)
	for _, entry := range entries {
		if entry.IsDir() {
			names = append(names, entry.Name())
		}
	}
	return names
}

// share gives every proxy its part of the limit. One that holds more keeps
// what it holds and half as much again while it settles, where it shrinks its
// connections' buffers: under a limit below that, the kernel would end it.
func (p *ProxyCgroups) share() error {
	if p.total == 0 {
		return nil
	}
	leaves := p.leaves()
	limit := min(max(p.total/100*sharedPercent/uint64(max(len(leaves), 1)), minProxyBytes), p.most)
	now, before := time.Now(), p.settle
	p.settle = map[string]time.Time{}
	var errs []error
	for _, name := range leaves {
		limit, dir := limit, filepath.Join(p.dir, name)
		if had, ok := ReadCgroupValue(dir, "", "memory.max", false); ok && had > limit {
			held, _ := ReadCgroupValue(dir, "", "memory.current", false)
			until, known := before[name]
			if !known {
				until = now.Add(settling)
			}
			if keep := min(held+held/2, had); keep > limit && now.Before(until) {
				limit, p.settle[name] = keep, until
			}
		}
		if err := writeBytes(filepath.Join(dir, "memory.max"), limit); err != nil && !errors.Is(err, os.ErrNotExist) {
			errs = append(errs, fmt.Errorf("limiting the memory of %s: %w", name, err))
		}
	}
	return errors.Join(errs...)
}

// Settle takes the limits of proxies that held more than their share further
// down. Call it every so often.
func (p *ProxyCgroups) Settle() error {
	if p == nil {
		return nil
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if len(p.settle) == 0 {
		return nil
	}
	return p.share()
}

// Open makes name's cgroup for its proxy to be spawned into. The caller closes
// it once the process started.
func (p *ProxyCgroups) Open(name string) (*os.File, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	dir := filepath.Join(p.dir, name)
	if err := os.Mkdir(dir, 0o755); err != nil && !errors.Is(err, os.ErrExist) {
		return nil, err
	}
	if err := p.share(); err != nil {
		return nil, err
	}
	return os.Open(dir)
}

// End kills name's proxy and removes its cgroup, and returns once both are
// gone.
func (p *ProxyCgroups) End(name string) error {
	if p == nil {
		return nil
	}
	dir := filepath.Join(p.dir, name)
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(time.Millisecond) {
		p.kill(name)
		// The kernel refuses it while a process is left.
		err := p.remove(dir)
		if err == nil || errors.Is(err, os.ErrNotExist) {
			return nil
		}
		if time.Now().After(deadline) {
			return err
		}
	}
}

func (p *ProxyCgroups) remove(dir string) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	if err := os.Remove(dir); err != nil {
		return err
	}
	return p.share()
}

func (p *ProxyCgroups) kill(name string) {
	data, _ := os.ReadFile(filepath.Join(p.dir, name, "cgroup.procs"))
	for _, field := range strings.Fields(string(data)) {
		// Zero is a process of a pid namespace this one cannot see.
		if pid, err := strconv.Atoi(field); err == nil && pid > 0 {
			_ = syscall.Kill(pid, syscall.SIGKILL)
		}
	}
}

// OOMKills is how often name's proxy reached its limit and was killed.
func (p *ProxyCgroups) OOMKills(name string) uint64 {
	if p == nil {
		return 0
	}
	n, _ := oomKills(filepath.Join(p.dir, name))
	return n
}

// FilePages is the file pages the cgroup at dir is charged for, which the
// kernel drops before it ends anything. The first proxy to run is charged for
// those of its own binary, mapped ones too, a third of the least limit.
func FilePages(dir string) (bytes uint64) {
	data, _ := os.ReadFile(filepath.Join(dir, "memory.stat"))
	for line := range strings.Lines(string(data)) {
		if key, value, _ := strings.Cut(strings.TrimSpace(line), " "); key == "active_file" || key == "inactive_file" {
			n, _ := strconv.ParseUint(value, 10, 64)
			bytes += n
		}
	}
	return bytes
}

// Relieve kills the proxy that holds the most when all of them together come
// near their limit, where the kernel would pick one by other means: it does
// not count sockets' buffers towards a process. It returns which, or none.
func (p *ProxyCgroups) Relieve() (name string, held uint64) {
	if p == nil || p.total == 0 {
		return "", 0
	}
	used, _ := ReadCgroupValue(p.dir, "", "memory.current", false)
	if used < p.total/100*relievePercent {
		return "", 0
	}
	held = sparedBytes
	for _, leaf := range p.leaves() {
		if n, ok := ReadCgroupValue(filepath.Join(p.dir, leaf), "", "memory.current", false); ok {
			if n -= min(FilePages(filepath.Join(p.dir, leaf)), n); n > held {
				name, held = leaf, n
			}
		}
	}
	if name != "" {
		p.kill(name)
	}
	return name, held
}
