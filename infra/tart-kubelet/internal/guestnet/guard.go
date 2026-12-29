// Package guestnet pins each guest VM to its own MAC and IPv4 address on the
// vmnet bridge all of a host's VMs share.
//
// vmnet does not filter source addresses, so without this a guest can take its
// sibling's address and be answered by the host as that sibling. macOS's bridge
// can filter a member port, but it checks only the Ethernet source and the ARP
// sender, never the IPv4 source, so one setting is not enough:
//
//   - hostfilter <mac> and <ip> stop a guest from sending as another MAC or
//     claiming another address over ARP;
//   - static keeps the guest's MAC on its own port;
//   - -discover stops the bridge from flooding the port with frames for a MAC
//     it no longer knows, such as a sibling's that just stopped;
//   - a permanent, scoped ARP entry on the host cannot be changed by any guest, which
//     protects a pinned guest from a sibling not pinned yet.
package guestnet

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/netip"
	"os/exec"
	"regexp"
	"strings"
	"sync"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"sigs.k8s.io/controller-runtime/pkg/metrics"
)

// Gateway is the host's address on the bridge of vmnet's default network.
var Gateway = netip.MustParseAddr("192.168.64.1")

var guestSubnet = netip.MustParsePrefix("192.168.64.0/22")

const (
	interval = time.Second
	// stateAge is how old the state behind Pinned may be: a few passes, so
	// slow commands on a loaded host do not turn the cache off.
	stateAge       = 5 * time.Second
	commandTimeout = 2 * time.Second
	// releaseRetry spaces the attempts of a guard that is off.
	releaseRetry = time.Minute
	// conflictWait is how long a guest stays refused its address before Replace
	// is asked, and between two times it is asked. The guest's first poll needs
	// up to 10 seconds to fail, and a sibling about to stop frees the address.
	conflictWait = 30 * time.Second
	// leaseInterval spaces the reads of the DHCP server's lease list.
	leaseInterval = time.Minute
)

var portStates = []string{"pinned", "mac_only", "ready", "unpinned", "unattributed", "not_private", "address_changed", "address_conflict", "failed"}

var ports = prometheus.NewGaugeVec(prometheus.GaugeOpts{
	Name: "tuist_vm_network_guard_ports",
	Help: "Guest ports on the vmnet bridge by state. Enforcing, a runner VM is pinned and a sandbox mac_only once booted; observing, both are ready.",
}, []string{"state"})

var replacements = prometheus.NewCounter(prometheus.CounterOpts{
	Name: "tuist_vm_network_guard_replacements_total",
	Help: "Guests replaced because the address they were given belongs to another guest.",
})

func init() { metrics.Registry.MustRegister(ports, replacements, duplicateLeases) }

// ErrNotPinned means the host cannot tell which guest an address belongs to.
var ErrNotPinned = errors.New("address is not pinned to a guest")

// Guest is a VM on this host. IP is empty while it has none, and for a guest
// the host never identifies by address.
type Guest struct {
	Name string
	MAC  string
	IP   string
	// Started is when the VM was launched, zero when unknown.
	Started time.Time
}

// Mode is how much the guard does.
type Mode string

const (
	// Off only removes what an enforcing guard left behind.
	Off Mode = "off"
	// Observe also reports what Enforce would do.
	Observe Mode = "observe"
	Enforce Mode = "enforce"
)

// Guard keeps every guest's port pinned. Whether an address is pinned is only
// ever read from the kernel, so a restart or a port reused by another VM cannot
// leave a stale answer here.
type Guard struct {
	Mode Mode
	// Guests lists the VMs this host has, running or not.
	Guests func(ctx context.Context) ([]Guest, error)
	// Replace is asked, while enforcing, to replace a guest that was given an
	// address another guest holds, which leaves it without a network. macOS's
	// DHCP server does that when its lease list has an address twice. It is
	// asked until it agrees, and then not again while the same guest holds the
	// address: the next guest may be given it too.
	Replace func(ctx context.Context, guest Guest) bool
	Log     *slog.Logger

	// run executes a command, as root when asked; bridge names the interface.
	// Tests replace both.
	run    func(ctx context.Context, root bool, name string, args ...string) (string, error)
	bridge func() (string, error)

	// Only Start's loop uses these. last is each port's state, for logging
	// changes. seen is when each port was first read. owner is the first port
	// each MAC was on: a running VM keeps its port, and a runner VM started
	// again gets a new MAC (RegenerateMAC), so a runner's MAC on any other port
	// is an impostor's. A resumed sandbox keeps its MAC but never gets an address.
	last  map[string]string
	seen  map[string]time.Time
	owner map[string]portInstance
	// conflicts is when each refused MAC was first seen, or Replace last asked.
	// replaced holds the conflicts a guest was already replaced for, and refused
	// the address of each guest being replaced, by MAC. Both stay small: a MAC
	// is one VM's, and a conflict is rare.
	conflicts map[string]time.Time
	replaced  map[conflict]bool
	refused   map[string]string
	leasesAt  time.Time

	mu     sync.Mutex
	latest *state
	readAt time.Time
}

// NeedLeaderElection is false: every host guards its own guests.
func (g *Guard) NeedLeaderElection() bool { return false }

func (g *Guard) Start(ctx context.Context) error {
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	released := g.Mode == Enforce
	for {
		if g.Mode != Off && time.Since(g.leasesAt) >= leaseInterval {
			g.leasesAt = time.Now()
			g.reportLeases(leaseFile)
		}
		var err error
		if !released {
			err = g.release(ctx)
			released = err == nil
		}
		if g.Mode != Off {
			err = errors.Join(err, g.reconcile(ctx))
		} else if released {
			return nil
		}
		if err != nil && ctx.Err() == nil {
			g.Log.Warn("VM network guard failed", "error", err.Error())
			if g.Mode == Off {
				ticker.Reset(releaseRetry)
			}
		}
		select {
		case <-ctx.Done():
			return nil
		case <-ticker.C:
		}
	}
}

// Pinned returns the MAC of the one guest that can hold a connection from ip.
// It answers from what the loop last read, so a request never waits for a
// command; without a recent read nothing is pinned.
//
// A guest that just stopped may still count as pinned until the next read. Its
// permanent ARP entry outlives it until sweep, which runs only after a state
// without the guest is published, so the host's replies go to its MAC, which no
// filtered port can use. A port not filtered yet could, if its guest already
// knew that MAC; -discover on every port keeps it from learning it.
func (g *Guard) Pinned(ip string) (string, error) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.latest == nil || time.Since(g.readAt) > stateAge {
		return "", ErrNotPinned
	}
	var found *port
	for _, p := range g.latest.ports {
		if p.filterIP == ip {
			if found != nil {
				return "", ErrNotPinned
			}
			found = p
		}
	}
	if found == nil || !g.latest.pinned(found) {
		return "", ErrNotPinned
	}
	return found.filterMAC, nil
}

// refresh reads the kernel's state and publishes it. Nothing modifies a state
// once read.
func (g *Guard) refresh(ctx context.Context) (*state, error) {
	at := time.Now()
	s, err := g.read(ctx)
	if err != nil {
		return nil, err
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	g.latest, g.readAt = s, at
	return s, nil
}

func (g *Guard) reconcile(ctx context.Context) error {
	s, err := g.refresh(ctx)
	if err != nil {
		return err
	}
	guests, err := g.Guests(ctx)
	if err != nil {
		return fmt.Errorf("list guests: %w", err)
	}
	byMAC := map[string]Guest{}
	for _, guest := range guests {
		mac := NormalizeMAC(guest.MAC)
		if _, taken := byMAC[mac]; taken {
			// A disk snapshot or an image keeps the MAC of the VM it came
			// from. The port is still held to the MAC, but the address
			// proves none of them.
			guest = Guest{MAC: mac}
		}
		byMAC[mac] = guest
	}

	var errs []error
	failed := map[string]bool{}
	if g.Mode == Enforce {
		g.track(s)
		owners := s.attribute(byMAC)
		for name, p := range s.ports {
			// First, whoever the port belongs to: flooding would show its
			// guest the MAC of a sibling that just stopped. The bridge still
			// learns the guest from its first frame.
			if p.discover {
				if err := g.ifconfig(ctx, s, "-discover", name); err != nil {
					failed[name] = true
					errs = append(errs, fmt.Errorf("%s: %w", name, err))
					continue
				}
			}
			mac := owners[name]
			if mac == "" {
				continue
			}
			guest := byMAC[mac]
			if err := g.pin(ctx, s, p, mac, guest, g.own(name, mac, guest) && g.explained(s, owners, guest) && g.refused[mac] == ""); err != nil {
				failed[name] = true
				errs = append(errs, fmt.Errorf("%s: %w", name, err))
			}
		}
		errs = append(errs, g.sweep(ctx, s))
		// Report what the kernel took, not what the commands claimed.
		if s, err = g.refresh(ctx); err != nil {
			return errors.Join(append(errs, err)...)
		}
		g.resolve(ctx, s, byMAC)
	}
	g.report(s, byMAC, failed)
	return errors.Join(errs...)
}

// conflict is an address and the MAC of the guest that holds it.
type conflict struct{ ip, holder string }

// resolve has a guest replaced once its address has been another's for
// conflictWait. From then on the guest never gets a network, even if the other
// one stops first, so it cannot take a job while it is being stopped: pin gives
// it no address, and sweep keeps the entry that sends its replies elsewhere.
func (g *Guard) resolve(ctx context.Context, s *state, byMAC map[string]Guest) {
	waiting := map[string]time.Time{}
	for name, mac := range s.attribute(byMAC) {
		guest, p := byMAC[mac], s.ports[name]
		if guest.IP == "" || p.filterIP != "" || g.refused[mac] != "" {
			continue
		}
		// Only while both ports have every setting: without them the guest may
		// have a network, or get one once the other guest stops.
		holder := s.holder(guest.IP, p)
		if holder == nil || !s.pinned(holder) || !s.held(p) || g.replaced[conflict{guest.IP, holder.filterMAC}] {
			continue
		}
		since, known := g.conflicts[mac]
		if !known {
			since = time.Now()
		}
		if g.Replace != nil && time.Since(since) >= conflictWait {
			if g.Replace(ctx, guest) {
				if g.replaced == nil {
					g.replaced, g.refused = map[conflict]bool{}, map[string]string{}
				}
				g.replaced[conflict{guest.IP, holder.filterMAC}] = true
				g.refused[mac] = guest.IP
				replacements.Inc()
				continue
			}
			since = time.Now()
		}
		waiting[mac] = since
	}
	g.conflicts = waiting
}

// portInstance tells a port from a later one with its name.
type portInstance struct {
	name string
	seen time.Time
}

// track records when each port appeared. A port missing from one read keeps its
// time, so a read that came back empty does not make every port look new.
func (g *Guard) track(s *state) {
	if g.seen == nil {
		g.seen = map[string]time.Time{}
	}
	now := time.Now()
	for name, p := range s.ports {
		// The guard turned flooding off on every port it saw, so one that
		// still floods is new, whatever its name.
		if _, known := g.seen[name]; !known || p.discover {
			g.seen[name] = now
		}
	}
}

// own reports whether the port is the one guest booted on: the first its MAC
// was seen on, and not there before the VM. A runner VM started again has a new
// MAC, so its port never has to take over from an older one.
func (g *Guard) own(name, mac string, guest Guest) bool {
	if g.owner == nil {
		g.owner = map[string]portInstance{}
	}
	port := portInstance{name, g.seen[name]}
	if _, known := g.owner[mac]; !known {
		g.owner[mac] = port
	}
	return g.owner[mac] == port && !port.seen.Before(guest.Started)
}

// explained reports whether no unattributed port can be guest's own, which
// would make the port that claims to be guest an impostor's. A port that was
// there before the VM started is not its own, so one silent VM cannot keep
// every later one from its address.
func (g *Guard) explained(s *state, owners map[string]string, guest Guest) bool {
	for name := range s.ports {
		if owners[name] == "" && (guest.Started.IsZero() || !g.seen[name].Before(guest.Started)) {
			return false
		}
	}
	return true
}

// pin applies what p still lacks. The MAC filter comes first, before anything
// trusts the port. address allows pinning one the port does not have yet.
func (g *Guard) pin(ctx context.Context, s *state, p *port, mac string, guest Guest, address bool) error {
	if p.filterMAC == "" {
		if err := g.ifconfig(ctx, s, "hostfilter", p.name, mac); err != nil {
			return err
		}
	}
	if !p.macs[mac] {
		if err := g.ifconfig(ctx, s, "static", p.name, mac); err != nil {
			return err
		}
	}
	// The pinned address stands, whatever the guest reports later: one that
	// could move it could move it onto a sibling's.
	ip := p.filterIP
	if ip == "" {
		if !address || !p.private || guest.IP == "" || s.holder(guest.IP, p) != nil {
			return nil
		}
		ip = guest.IP
		if addr, err := netip.ParseAddr(ip); err != nil || !guestSubnet.Contains(addr) || addr == Gateway {
			return fmt.Errorf("guest %s has address %q outside the guest network", guest.Name, ip)
		}
		if err := g.ifconfig(ctx, s, "hostfilter", p.name, ip); err != nil {
			return err
		}
	}
	if s.arp[ip] != mac || s.changeable[ip] {
		// Scoped, like the entries the host learns: it looks those up first,
		// so an unscoped one would sit beside an entry any guest can change.
		if _, err := g.command(ctx, true, "/usr/sbin/arp", "-s", ip, mac, "ifscope", s.bridge); err != nil {
			return err
		}
	}
	return nil
}

func (g *Guard) report(s *state, byMAC map[string]Guest, failed map[string]bool) {
	owners := s.attribute(byMAC)
	counts := map[string]int{}
	current := map[string]string{}
	for name, p := range s.ports {
		result := "failed"
		if !failed[name] {
			result = g.classify(s, p, owners[name], byMAC[owners[name]])
		}
		counts[result]++
		current[name] = result
		if g.last[name] != result {
			g.Log.Info("guest port", "bridge", s.bridge, "port", name, "state", result, "mode", string(g.Mode))
		}
	}
	g.last = current
	for _, name := range portStates {
		ports.WithLabelValues(name).Set(float64(counts[name]))
	}
}

func (g *Guard) classify(s *state, p *port, mac string, guest Guest) string {
	switch {
	case mac == "":
		return "unattributed"
	case !p.private:
		return "not_private"
	case p.filterIP != "" && guest.IP != "" && p.filterIP != guest.IP:
		return "address_changed"
	case s.pinned(p):
		return "pinned"
	case guest.IP != "" && s.holder(guest.IP, p) != nil:
		return "address_conflict"
	case g.Mode != Enforce:
		return "ready"
	case guest.IP == "" && p.filterIP == "" && s.held(p):
		return "mac_only"
	}
	return "unpinned"
}

// sweep deletes the permanent ARP entries of guests that are gone, which would
// cut off the next VM vmnet gives the address to. It leaves the one a refused
// guest was given until that guest is gone too.
func (g *Guard) sweep(ctx context.Context, s *state) error {
	held := map[string]bool{}
	for _, p := range s.ports {
		held[p.filterIP] = true
		held[g.refused[p.filterMAC]] = true
	}
	var errs []error
	for ip := range s.arp {
		if !held[ip] {
			errs = append(errs, g.forget(ctx, s, ip))
		}
	}
	return errors.Join(errs...)
}

// release deletes every permanent ARP entry an enforcing guard left, since
// nothing sweeps them any more. What it set on the ports still fits the VMs
// running there and goes with them.
func (g *Guard) release(ctx context.Context) error {
	s, err := g.read(ctx)
	if err != nil {
		return err
	}
	var errs []error
	for ip := range s.arp {
		errs = append(errs, g.forget(ctx, s, ip))
	}
	return errors.Join(errs...)
}

func (g *Guard) forget(ctx context.Context, s *state, ip string) error {
	_, err := g.command(ctx, true, "/usr/sbin/arp", "-d", ip, "ifscope", s.bridge)
	return err
}

func (g *Guard) ifconfig(ctx context.Context, s *state, args ...string) error {
	_, err := g.command(ctx, true, "/sbin/ifconfig", append([]string{s.bridge}, args...)...)
	return err
}

func (g *Guard) command(ctx context.Context, root bool, name string, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, commandTimeout)
	defer cancel()
	if g.run != nil {
		return g.run(ctx, root, name, args...)
	}
	if root {
		name, args = "/usr/bin/sudo", append([]string{"-n", name}, args...)
	}
	cmd := exec.CommandContext(ctx, name, args...)
	// Killing sudo leaves its child holding the output open.
	cmd.WaitDelay = time.Second
	out, err := cmd.CombinedOutput()
	if err != nil {
		return "", fmt.Errorf("%s %s: %w: %s", name, strings.Join(args, " "), err, strings.TrimSpace(string(out)))
	}
	return string(out), nil
}

// read returns the bridge as the kernel has it, empty while no VM runs.
func (g *Guard) read(ctx context.Context) (*state, error) {
	find := g.bridge
	if find == nil {
		find = gatewayInterface
	}
	name, err := find()
	if err != nil || name == "" {
		return &state{}, err
	}
	members, err := g.command(ctx, false, "/sbin/ifconfig", "-v", name)
	if err != nil {
		return nil, err
	}
	addresses, err := g.command(ctx, false, "/sbin/ifconfig", name, "addr")
	if err != nil {
		return nil, err
	}
	arp, err := g.command(ctx, false, "/usr/sbin/arp", "-an")
	if err != nil {
		return nil, err
	}
	s := &state{bridge: name, ports: parseMembers(members)}
	parseAddresses(addresses, s.ports)
	parseARP(arp, s)
	return s, nil
}

// gatewayInterface finds the bridge by the host's address on it: its number
// depends on what else created one first.
func gatewayInterface() (string, error) {
	interfaces, err := net.Interfaces()
	if err != nil {
		return "", err
	}
	var unread error
	for _, i := range interfaces {
		if !strings.HasPrefix(i.Name, "bridge") {
			continue
		}
		addrs, err := i.Addrs()
		if err != nil {
			unread = fmt.Errorf("addresses of %s: %w", i.Name, err)
			continue
		}
		for _, a := range addrs {
			if prefix, err := netip.ParsePrefix(a.String()); err == nil && prefix.Addr() == Gateway {
				return i.Name, nil
			}
		}
	}
	// It may have been the one, so this is not "no VM runs".
	return "", unread
}

type state struct {
	bridge string
	ports  map[string]*port
	// arp holds the host's permanent, scoped entries for guest addresses, and
	// changeable the addresses that also, or only, have another kind.
	arp        map[string]string
	changeable map[string]bool
}

type port struct {
	name      string
	private   bool
	discover  bool
	filterMAC string
	filterIP  string
	// macs are the addresses the bridge has on this port, true when static.
	macs map[string]bool
}

// attribute returns the MAC each port belongs to, leaving out a port it cannot
// tell. A guest may send from any number of MACs before its port is filtered;
// only one of this host's VMs counts.
func (s *state) attribute(byMAC map[string]Guest) map[string]string {
	filtered := map[string]int{}
	for _, p := range s.ports {
		filtered[p.filterMAC]++
	}
	owners := map[string]string{}
	for name, p := range s.ports {
		if p.filterMAC != "" {
			if _, known := byMAC[p.filterMAC]; known && filtered[p.filterMAC] == 1 {
				owners[name] = p.filterMAC
			}
			continue
		}
		var candidates []string
		for mac := range p.macs {
			if _, known := byMAC[mac]; known && filtered[mac] == 0 {
				candidates = append(candidates, mac)
			}
		}
		if len(candidates) == 1 {
			owners[name] = candidates[0]
		}
	}
	return owners
}

// holder returns the port other than p that has ip, nil when none does.
func (s *state) holder(ip string, p *port) *port {
	for _, other := range s.ports {
		if other != p && other.filterIP == ip {
			return other
		}
	}
	return nil
}

// held reports whether p can only send as its own MAC and gets no other's
// frames.
func (s *state) held(p *port) bool {
	return p.private && !p.discover && p.filterMAC != "" && p.macs[p.filterMAC]
}

func (s *state) pinned(p *port) bool {
	return s.held(p) && p.filterIP != "" && s.arp[p.filterIP] == p.filterMAC && !s.changeable[p.filterIP]
}

var (
	memberLine  = regexp.MustCompile(`^\s*member: (\S+) flags=[0-9a-f]+<([^>]*)>`)
	filterLine  = regexp.MustCompile(`^\s*hostfilter ([01]) hw: (\S+) ip: (\S+)`)
	addressLine = regexp.MustCompile(`^\s*([0-9a-fA-F:]+) Vlan\d+ (\S+) \d+ flags=[0-9a-f]+<([^>]*)>`)
	arpLine     = regexp.MustCompile(`\((\S+)\) at ([0-9a-fA-F:]+) on (\S+)(.*)$`)
)

func parseMembers(out string) map[string]*port {
	found := map[string]*port{}
	var p *port
	for line := range strings.Lines(out) {
		if m := memberLine.FindStringSubmatch(line); m != nil {
			p = &port{name: m[1], private: hasFlag(m[2], "PRIVATE"), discover: hasFlag(m[2], "DISCOVER"), macs: map[string]bool{}}
			// Only VM ports: the bridge can also hold a physical one.
			if strings.HasPrefix(p.name, "vmenet") {
				found[p.name] = p
			}
			continue
		}
		if m := filterLine.FindStringSubmatch(line); m != nil && p != nil && m[1] == "1" {
			if mac := NormalizeMAC(m[2]); mac != "00:00:00:00:00:00" {
				p.filterMAC = mac
			}
			if m[3] != "0.0.0.0" {
				p.filterIP = m[3]
			}
		}
	}
	return found
}

func parseAddresses(out string, found map[string]*port) {
	for line := range strings.Lines(out) {
		if m := addressLine.FindStringSubmatch(line); m != nil && found[m[2]] != nil {
			found[m[2]].macs[NormalizeMAC(m[1])] = hasFlag(m[3], "STATIC")
		}
	}
}

// parseARP reads the bridge's entries for guest addresses into s.
func parseARP(out string, s *state) {
	s.arp, s.changeable = map[string]string{}, map[string]bool{}
	for line := range strings.Lines(out) {
		m := arpLine.FindStringSubmatch(strings.TrimSpace(line))
		if m == nil || m[3] != s.bridge {
			continue
		}
		ip, err := netip.ParseAddr(m[1])
		mac := NormalizeMAC(m[2])
		// The host's own address and broadcast are permanent too.
		if err != nil || !guestSubnet.Contains(ip) || ip == Gateway || mac == "ff:ff:ff:ff:ff:ff" {
			continue
		}
		if strings.Contains(m[4], " permanent") && strings.Contains(m[4], " ifscope") {
			s.arp[m[1]] = mac
		} else {
			s.changeable[m[1]] = true
		}
	}
}

func hasFlag(flags, want string) bool {
	for flag := range strings.SplitSeq(flags, ",") {
		if flag == want {
			return true
		}
	}
	return false
}

// NormalizeMAC writes a MAC the way Go does. macOS's tools drop each octet's
// leading zero.
func NormalizeMAC(mac string) string {
	octets := strings.Split(strings.ToLower(mac), ":")
	for i, octet := range octets {
		if len(octet) == 1 {
			octets[i] = "0" + octet
		}
	}
	return strings.Join(octets, ":")
}
