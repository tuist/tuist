package network

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net/netip"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"

	"github.com/tuist/tuist/infra/sandboxd/internal/egress"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

// Interface is what the sandbox manager and template builder need. The
// real implementation supports iproute2 and native netlink configuration,
// with shared namespace ownership, firewall rules and teardown.
type Interface interface {
	// Setup creates (or repairs) the netns for a slot. It is idempotent.
	Setup(ctx context.Context, ns string, slot int) error
	// Teardown deletes the netns and the pod-side veth. Absence is not an
	// error.
	Teardown(ctx context.Context, ns string, slot int) error
	// Adopt names the network namespace process pid runs in ns again: a
	// restarted daemon container starts with an empty /var/run/netns while
	// the VMs it attaches still run in theirs (step 2b).
	Adopt(ctx context.Context, ns string, pid int) error
	// Namespaces lists the sandbox netns names present in the pod.
	Namespaces(ctx context.Context) ([]string, error)
	// SetEgress restricts what the guest in ns reaches (see egress.go).
	// Called after Setup and after Adopt; nil leaves the guest open.
	// resolved are the addresses a resuming guest still holds
	// (ResolvedEgress), nil for one that starts afresh.
	SetEgress(ctx context.Context, ns string, slot int, policy *protocol.Egress, resolved map[netip.Addr]string) error
	// ResolvedEgress are the addresses the guest in ns may reach because it
	// resolved them, by name. Teardown forgets them.
	ResolvedEgress(ns string) map[netip.Addr]string
	// ChangeEgress replaces the policy of the live guest in ns; nil opens
	// it.
	ChangeEgress(ctx context.Context, ns string, slot int, policy *protocol.Egress) error
}

// Runner executes a command and returns its combined output.
type Runner func(ctx context.Context, name string, args ...string) ([]byte, error)

func ExecRunner(ctx context.Context, name string, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, name, args...)
	var out bytes.Buffer
	cmd.Stdout = &out
	cmd.Stderr = &out
	err := cmd.Run()
	return out.Bytes(), err
}

// Manager owns network namespaces and their links, routes and firewall rules.
type Manager struct {
	Run Runner
	Log *slog.Logger
	// PodInterface is the pod's egress device (default eth0), resolved from
	// the default route when empty.
	PodInterface string
	// DaemonOnlyTCPPorts are TCP ports the daemon reaches through the pod's
	// egress and the guests may not, on any address: forwarded guest
	// traffic to them is dropped.
	DaemonOnlyTCPPorts []int
	// DaemonOnlyEndpoints are TCP addresses (a Service's cluster IP and
	// port) only the daemon may reach; guest traffic to them is dropped.
	// A Service's port differs from its Pods' target port, and the pod
	// network sees guest traffic before the Service is translated, so both
	// the target port and the Service address need a rule.
	DaemonOnlyEndpoints []netip.AddrPort
	// DNSFilter, when set, answers restricted sandboxes' DNS on
	// DNSFilterPort of their slot's pod address; without it SetEgress
	// refuses policies.
	DNSFilter     *egress.Filter
	DNSFilterPort int
	// WebProxy carries restricted sandboxes' web connections; without it
	// SetEgress refuses policies.
	WebProxy WebProxy
	// Traffic receives restricted guests' new connections, which their
	// chains log to EgressLogGroup; nil logs none.
	Traffic *egress.Log
	// RunInput runs iptables-restore; nil is ExecInputRunner.
	RunInput InputRunner
	// UIDBase is the jail uid base: slot n's tap0 is owned by UIDBase+n, the
	// uid its jailed Firecracker runs as. Kernels with CVE-2026-99281's fix
	// refuse an unprivileged attach to a tap that has no owner.
	UIDBase        int
	configureLinks func(context.Context, string, Addresses) error
	// nflogOff is set once the node failed to build logged chains.
	nflogOff atomic.Bool
	watchMu  sync.Mutex
	watchers map[string]context.CancelFunc

	natOnce sync.Once
	natErr  error
}

func NewManager(log *slog.Logger) *Manager {
	return &Manager{Run: ExecRunner, Log: log}
}

func (m *Manager) run(ctx context.Context, name string, args ...string) error {
	out, err := m.Run(ctx, name, args...)
	if err != nil {
		return fmt.Errorf("%s %s: %w: %s", name, strings.Join(args, " "), err, strings.TrimSpace(string(out)))
	}
	return nil
}

// runTolerant ignores failures whose output matches one of the substrings
// (used for "already exists" / "does not exist" idempotency).
func (m *Manager) runTolerant(ctx context.Context, tolerate []string, name string, args ...string) error {
	out, err := m.Run(ctx, name, args...)
	if err == nil {
		return nil
	}
	text := string(out)
	for _, needle := range tolerate {
		if strings.Contains(text, needle) {
			return nil
		}
	}
	return fmt.Errorf("%s %s: %w: %s", name, strings.Join(args, " "), err, strings.TrimSpace(text))
}

// ensureRule appends an iptables rule unless it is already present.
func (m *Manager) ensureRule(ctx context.Context, prefix []string, table, chain string, rule ...string) error {
	check := append(append([]string{}, prefix...), "iptables", "-w", "5", "-t", table, "-C", chain)
	check = append(check, rule...)
	if _, err := m.Run(ctx, check[0], check[1:]...); err == nil {
		return nil
	}
	add := append(append([]string{}, prefix...), "iptables", "-w", "5", "-t", table, "-A", chain)
	add = append(add, rule...)
	return m.run(ctx, add[0], add[1:]...)
}

// ensureRuleFirst inserts an iptables rule at the head of a chain unless it
// is already present, for rules that must win over the chain's accepts.
func (m *Manager) ensureRuleFirst(ctx context.Context, table, chain string, rule ...string) error {
	check := append([]string{"-w", "5", "-t", table, "-C", chain}, rule...)
	if _, err := m.Run(ctx, "iptables", check...); err == nil {
		return nil
	}
	insert := append([]string{"-w", "5", "-t", table, "-I", chain, "1"}, rule...)
	return m.run(ctx, "iptables", insert...)
}

// EnsurePodNAT installs the pod-level forwarding and MASQUERADE for the
// slot range once per process, and fences the guests off the daemon: the
// only thing a guest may reach through the pod is the world beyond it.
func (m *Manager) EnsurePodNAT(ctx context.Context) error {
	m.natOnce.Do(func() { m.natErr = m.ensurePodNAT(ctx) })
	return m.natErr
}

func (m *Manager) ensurePodNAT(ctx context.Context) error {
	dev := m.PodInterface
	if dev == "" {
		dev = m.defaultInterface(ctx)
	}
	if err := m.run(ctx, "sysctl", "-w", "net.ipv4.ip_forward=1"); err != nil {
		return err
	}
	// Guest traffic arrives here masqueraded from the slot network. Nothing
	// legitimate flows from it to the pod's own listeners (the control
	// channel is vsock), so anything addressed to the daemon, including the
	// admin API and metrics on the pod IP or a veth address, is dropped
	// before the forwarding accepts below, as is sandbox-to-sandbox traffic.
	if err := m.ensureRuleFirst(ctx, "filter", "INPUT", "-s", SlotNetwork, "-j", "DROP"); err != nil {
		return err
	}
	// Restricted guests' DNS is the one thing they reach on the pod, and
	// only the filter answers there. Inserted after the drop, so before it.
	if m.DNSFilter != nil {
		for _, proto := range []string{"udp", "tcp"} {
			if err := m.ensureRuleFirst(ctx, "filter", "INPUT", "-s", SlotNetwork, "-p", proto, "--dport", strconv.Itoa(m.DNSFilterPort), "-j", "ACCEPT"); err != nil {
				return err
			}
		}
	}
	if err := m.ensureRuleFirst(ctx, "filter", "FORWARD", "-s", SlotNetwork, "-d", SlotNetwork, "-j", "DROP"); err != nil {
		return err
	}
	for _, port := range m.DaemonOnlyTCPPorts {
		if err := m.ensureRuleFirst(ctx, "filter", "FORWARD", "-s", SlotNetwork, "-p", "tcp", "--dport", strconv.Itoa(port), "-j", "DROP"); err != nil {
			return err
		}
	}
	for _, endpoint := range m.DaemonOnlyEndpoints {
		if err := m.ensureRuleFirst(ctx, "filter", "FORWARD", "-s", SlotNetwork, "-d", endpoint.Addr().String(), "-p", "tcp", "--dport", strconv.Itoa(int(endpoint.Port())), "-j", "DROP"); err != nil {
			return err
		}
	}
	if err := m.ensureRule(ctx, nil, "nat", "POSTROUTING", "-s", SlotNetwork, "-o", dev, "-j", "MASQUERADE"); err != nil {
		return err
	}
	if err := m.ensureRule(ctx, nil, "filter", "FORWARD", "-s", SlotNetwork, "-j", "ACCEPT"); err != nil {
		return err
	}
	if err := m.ensureRule(ctx, nil, "filter", "FORWARD", "-d", SlotNetwork, "-m", "conntrack", "--ctstate", "RELATED,ESTABLISHED", "-j", "ACCEPT"); err != nil {
		return err
	}
	m.Log.Info("pod NAT ready", "interface", dev, "range", SlotNetwork)
	return nil
}

func (m *Manager) defaultInterface(ctx context.Context) string {
	out, err := m.Run(ctx, "ip", "-o", "route", "show", "default")
	if err == nil {
		fields := strings.Fields(string(out))
		for i, f := range fields {
			if f == "dev" && i+1 < len(fields) {
				return fields[i+1]
			}
		}
	}
	return "eth0"
}

func (m *Manager) Setup(ctx context.Context, ns string, slot int) error {
	addrs, err := SlotAddresses(slot)
	if err != nil {
		return err
	}
	exists := []string{"File exists", "already exists"}
	if err := m.runTolerant(ctx, exists, "ip", "netns", "add", ns); err != nil {
		return err
	}
	configure := m.setupIPLinks
	if m.configureLinks != nil {
		configure = m.configureLinks
	}
	if err := configure(ctx, ns, addrs); err != nil {
		return err
	}
	if err := m.run(ctx, "ip", "netns", "exec", ns, "sysctl", "-w", "net.ipv4.ip_forward=1"); err != nil {
		return err
	}
	prefix := []string{"ip", "netns", "exec", ns}
	if err := m.ensureRule(ctx, prefix, "nat", "POSTROUTING", "-s", GuestNet, "-o", VethNetnsName, "-j", "MASQUERADE"); err != nil {
		return err
	}
	// Keep the same MSS clamp and firewall path for both link backends.
	return m.ensureRule(ctx, prefix, "mangle", "FORWARD", "-p", "tcp", "--tcp-flags", "SYN,RST", "SYN", "-j", "TCPMSS", "--clamp-mss-to-pmtu")
}

// tapOwner is the uid the slot's jailed Firecracker runs as.
func (m *Manager) tapOwner(addrs Addresses) string {
	return strconv.Itoa(m.UIDBase + addrs.Slot)
}

func (m *Manager) setupIPLinks(ctx context.Context, ns string, addrs Addresses) error {
	host := VethHostName(addrs.Slot)
	exists := []string{"File exists", "already exists"}
	in := []string{"ip", "-n", ns}
	steps := [][]string{
		append(in, "link", "set", "lo", "up"),
	}
	for _, step := range steps {
		if err := m.run(ctx, step[0], step[1:]...); err != nil {
			return err
		}
	}
	if err := m.runTolerant(ctx, exists, "ip", "-n", ns, "tuntap", "add", "name", TapName, "mode", "tap", "user", m.tapOwner(addrs)); err != nil {
		return err
	}
	// The veth pair is recreated from scratch so its peer is guaranteed to
	// sit in this netns even after a partial teardown.
	_ = m.runTolerant(ctx, []string{"Cannot find device", "does not exist"}, "ip", "link", "del", host)
	if err := m.run(ctx, "ip", "link", "add", "name", host, "type", "veth", "peer", "name", VethNetnsName, "netns", ns); err != nil {
		return err
	}
	steps = [][]string{
		append(in, "addr", "replace", TapAddr, "dev", TapName),
		append(in, "link", "set", TapName, "up"),
		{"ip", "addr", "replace", addrs.PodCIDR(), "dev", host},
		{"ip", "link", "set", host, "up"},
		append(in, "addr", "replace", addrs.NetnsCIDR(), "dev", VethNetnsName),
		append(in, "link", "set", VethNetnsName, "up"),
		append(in, "route", "replace", "default", "via", addrs.Pod.String()),
	}
	for _, step := range steps {
		if err := m.run(ctx, step[0], step[1:]...); err != nil {
			return err
		}
	}
	return nil
}

func (m *Manager) Teardown(ctx context.Context, ns string, slot int) error {
	if m.DNSFilter != nil {
		m.DNSFilter.Unregister(ns)
	}
	// Its sockets hold the namespace, which would outlive its name.
	if m.WebProxy != nil {
		m.WebProxy.Remove(ns)
	}
	m.unwatchEgress(ns)
	var errs []error
	absent := []string{"No such file", "Cannot find device", "does not exist", "Cannot remove namespace"}
	if err := m.runTolerant(ctx, absent, "ip", "netns", "del", ns); err != nil {
		errs = append(errs, err)
	}
	if slot >= 0 {
		if err := m.runTolerant(ctx, absent, "ip", "link", "del", VethHostName(slot)); err != nil {
			errs = append(errs, err)
		}
	}
	return errors.Join(errs...)
}

// Adopt drops whatever the name pointed at (removing the name never ends a
// namespace a process still runs in) and points it at pid's.
func (m *Manager) Adopt(ctx context.Context, ns string, pid int) error {
	absent := []string{"No such file", "does not exist", "Cannot remove namespace"}
	if err := m.runTolerant(ctx, absent, "ip", "netns", "del", ns); err != nil {
		return err
	}
	return m.run(ctx, "ip", "netns", "attach", ns, strconv.Itoa(pid))
}

func (m *Manager) Namespaces(ctx context.Context) ([]string, error) {
	out, err := m.Run(ctx, "ip", "netns", "list")
	if err != nil {
		return nil, fmt.Errorf("ip netns list: %w: %s", err, strings.TrimSpace(string(out)))
	}
	return ParseNamespaceList(string(out)), nil
}

// ParseNamespaceList extracts sandbox netns names from `ip netns list`
// output ("name (id: N)" per line).
func ParseNamespaceList(out string) []string {
	var names []string
	for _, line := range strings.Split(out, "\n") {
		fields := strings.Fields(line)
		if len(fields) == 0 {
			continue
		}
		if strings.HasPrefix(fields[0], "sbx-") {
			names = append(names, fields[0])
		}
	}
	return names
}
