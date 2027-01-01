package network

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"maps"
	"net/netip"
	"os/exec"
	"slices"
	"strconv"
	"strings"

	"github.com/tuist/tuist/infra/sandboxd/internal/egress"
	"github.com/tuist/tuist/infra/sandboxd/internal/egressproxy"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

const (
	// EgressChain decides, in a restricted sandbox's namespace, what the
	// guest's forwarded traffic may reach.
	EgressChain = "SBX-EGRESS"
	// EgressDNSChain holds the addresses the DNS filter admitted.
	EgressDNSChain = "SBX-EGRESS-DNS"
	// EgressAllowChain logs and accepts what the policy allows.
	EgressAllowChain = "SBX-EGRESS-OK"
	// EgressWebChain, in the nat table, sends the guest's web connections to
	// the proxy (internal/egressproxy), except to the policy's CIDRs. A
	// namespace without it predates the proxy and is rebuilt.
	EgressWebChain = "SBX-EGRESS-WEB"
	// EgressLogGroup is the NFLOG group the chains log new connections to,
	// each namespace's own.
	EgressLogGroup = 37
	// egressLogLimit bounds the connections a guest logs, so a flood of
	// refused packets costs the node little.
	egressLogLimit = "20/second"
)

var ErrEgressUnsupported = errors.New("this node does not enforce egress policies")

// WebProxy carries restricted guests' web connections (egressproxy.Client).
type WebProxy interface {
	// Set gives the guest in ns policy; nil lets its connections through.
	Set(ns string, policy *protocol.Egress) error
	Remove(ns string)
}

// InputRunner runs a command with input on its stdin.
type InputRunner func(ctx context.Context, input []byte, name string, args ...string) ([]byte, error)

func ExecInputRunner(ctx context.Context, input []byte, name string, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Stdin = bytes.NewReader(input)
	var out bytes.Buffer
	cmd.Stdout = &out
	cmd.Stderr = &out
	err := cmd.Run()
	return out.Bytes(), err
}

// SetEgress restricts the guest in ns to policy; nil leaves it open. The
// chains live in the namespace, so they last as long as it does, across a
// daemon restart too: called again for a namespace that has them, it
// registers it with the DNS filter again and keeps the addresses the
// filter admitted before, rebuilding chains from before the web proxy.
// ChangeEgress replaces a live namespace's policy.
//
// A new namespace admits the resolved addresses whose names policy allows by
// address (egress.ByAddress): a resumed guest connects to what it resolved
// before its pause until its own DNS cache expires, and every such connection
// was refused.
func (m *Manager) SetEgress(ctx context.Context, ns string, slot int, policy *protocol.Egress, resolved map[netip.Addr]string) error {
	if policy == nil {
		if m.WebProxy == nil {
			return nil
		}
		// It may have been lifted from connections that are still proxied.
		return m.WebProxy.Set(ns, nil)
	}
	if m.DNSFilter == nil || m.WebProxy == nil {
		return ErrEgressUnsupported
	}
	parsed, err := egress.Parse(policy)
	if err != nil {
		return err
	}
	addrs, err := SlotAddresses(slot)
	if err != nil {
		return err
	}
	admitted := map[netip.Addr]string{}
	// The jump to EgressChain is the last rule restrict adds.
	current := m.restricted(ctx, ns) && m.chainExists(ctx, ns, "nat", EgressWebChain)
	if current {
		for _, addr := range m.admitted(ctx, ns) {
			admitted[addr] = ""
		}
	} else {
		for addr, name := range resolved {
			if egress.ByAddress(name) && parsed.AllowsName(name) {
				admitted[addr] = name
			}
		}
	}
	// Before any rule sends it connections.
	if err := m.WebProxy.Set(ns, policy); err != nil {
		return err
	}
	if !current {
		if err := m.buildEgress(ctx, ns, addrs, parsed, slices.SortedFunc(maps.Keys(admitted), netip.Addr.Compare)); err != nil {
			return err
		}
		if err := m.restrict(ctx, ns, addrs); err != nil {
			return err
		}
	}
	m.DNSFilter.Register(addrs.Netns, ns, parsed, admitted)
	m.watchEgress(ns)
	return nil
}

func (m *Manager) ResolvedEgress(ns string) map[netip.Addr]string {
	if m.DNSFilter == nil {
		return nil
	}
	return m.DNSFilter.Resolved(ns)
}

// ChangeEgress gives the live guest in ns policy, nil to open it again. The
// new chains replace the old in one step a table; the guest keeps the
// addresses it resolved from names policy still allows by address, and loses
// its connections to destinations it no longer allows, the proxied ones by the
// site they reach.
func (m *Manager) ChangeEgress(ctx context.Context, ns string, slot int, policy *protocol.Egress) error {
	if m.DNSFilter == nil || m.WebProxy == nil {
		return ErrEgressUnsupported
	}
	if policy == nil {
		return m.openEgress(ctx, ns, slot)
	}
	parsed, err := egress.Parse(policy)
	if err != nil {
		return err
	}
	addrs, err := SlotAddresses(slot)
	if err != nil {
		return err
	}
	var kept []netip.Addr
	if m.restricted(ctx, ns) {
		kept = m.DNSFilter.Replace(ns, parsed)
		if err := m.WebProxy.Set(ns, policy); err != nil {
			return err
		}
		if err := m.buildEgress(ctx, ns, addrs, parsed, kept); err != nil {
			return err
		}
	} else if err := m.SetEgress(ctx, ns, slot, policy, nil); err != nil {
		return err
	}
	if parsed.Observe {
		return nil
	}
	keep := func(dst, _ netip.Addr) bool {
		return dst == addrs.Pod || parsed.AllowsAddr(dst) || slices.Contains(kept, dst)
	}
	if err := m.dropConnections(ns, keep); err != nil {
		m.Log.Warn("ending a sandbox's connections its new egress policy refuses failed", "ns", ns, "error", err)
	}
	return nil
}

// openEgress lifts ns's policy: its jump and DNS redirect go first, so the
// guest is never cut off on the way.
func (m *Manager) openEgress(ctx context.Context, ns string, slot int) error {
	addrs, err := SlotAddresses(slot)
	if err != nil {
		return err
	}
	m.DNSFilter.Unregister(ns)
	m.unwatchEgress(ns)
	gone := []string{"does a matching rule exist", "Bad rule", "No chain", "No such file or directory", "Couldn't load target", "not found"}
	run := func(args ...string) error {
		return m.runTolerant(ctx, gone, "ip", append([]string{"netns", "exec", ns, "iptables", "-w", "5"}, args...)...)
	}
	if err := run("-t", "filter", "-D", "FORWARD", "-i", TapName, "-j", EgressChain); err != nil {
		return err
	}
	if err := run("-t", "nat", "-D", "PREROUTING", "-i", TapName, "-p", "tcp", "-j", EgressWebChain); err != nil {
		return err
	}
	to := fmt.Sprintf("%s:%d", addrs.Pod, m.DNSFilterPort)
	for _, proto := range []string{"udp", "tcp"} {
		if err := run("-t", "nat", "-D", "PREROUTING", "-i", TapName, "-p", proto, "--dport", "53", "-j", "DNAT", "--to-destination", to); err != nil {
			return err
		}
	}
	for _, chain := range []string{EgressChain, EgressDNSChain, EgressAllowChain} {
		if err := run("-t", "filter", "-F", chain); err != nil {
			return err
		}
	}
	for _, chain := range []string{EgressChain, EgressDNSChain, EgressAllowChain} {
		if err := run("-t", "filter", "-X", chain); err != nil {
			return err
		}
	}
	for _, op := range []string{"-F", "-X"} {
		if err := run("-t", "nat", op, EgressWebChain); err != nil {
			return err
		}
	}
	// Lookups the kernel still tracks would go on to the filter, which answers
	// this guest no more, whenever it reuses their source port.
	if err := m.dropConnections(ns, func(_, answering netip.Addr) bool { return answering != addrs.Pod }); err != nil {
		m.Log.Warn("ending a sandbox's lookups through the DNS filter failed", "ns", ns, "error", err)
	}
	// Its proxied connections go on, now whatever they reach.
	return m.WebProxy.Set(ns, nil)
}

func (m *Manager) restricted(ctx context.Context, ns string) bool {
	_, err := m.Run(ctx, "ip", "netns", "exec", ns, "iptables", "-w", "5", "-t", "filter", "-C", "FORWARD", "-i", TapName, "-j", EgressChain)
	return err == nil
}

func (m *Manager) chainExists(ctx context.Context, ns, table, chain string) bool {
	_, err := m.Run(ctx, "ip", "netns", "exec", ns, "iptables", "-w", "5", "-t", table, "-S", chain)
	return err == nil
}

// admitted reads the addresses ns's firewall admits from DNS answers.
func (m *Manager) admitted(ctx context.Context, ns string) []netip.Addr {
	out, err := m.Run(ctx, "ip", "netns", "exec", ns, "iptables", "-w", "5", "-t", "filter", "-S", EgressDNSChain)
	if err != nil {
		return nil
	}
	var addrs []netip.Addr
	for _, line := range strings.Split(string(out), "\n") {
		fields := strings.Fields(line)
		for i, field := range fields {
			if field != "-d" || i+1 >= len(fields) {
				continue
			}
			if prefix, err := netip.ParsePrefix(fields[i+1]); err == nil && prefix.Bits() == 32 {
				addrs = append(addrs, prefix.Addr())
			}
		}
	}
	return addrs
}

// restrict sends the guest's forwarded traffic through the chains, its DNS to
// the filter and its web connections to the proxy. The jump to EgressChain
// comes last, so a namespace that has it has the whole policy.
func (m *Manager) restrict(ctx context.Context, ns string, addrs Addresses) error {
	prefix := []string{"ip", "netns", "exec", ns}
	// Whatever server the guest asks, its lookups reach the filter.
	to := fmt.Sprintf("%s:%d", addrs.Pod, m.DNSFilterPort)
	for _, proto := range []string{"udp", "tcp"} {
		if err := m.ensureRule(ctx, prefix, "nat", "PREROUTING", "-i", TapName, "-p", proto, "--dport", "53", "-j", "DNAT", "--to-destination", to); err != nil {
			return err
		}
	}
	if err := m.ensureRule(ctx, prefix, "nat", "PREROUTING", "-i", TapName, "-p", "tcp", "-j", EgressWebChain); err != nil {
		return err
	}
	return m.ensureRule(ctx, prefix, "filter", "FORWARD", "-i", TapName, "-j", EgressChain)
}

// buildEgress replaces ns's chains with policy's in one iptables-restore, so
// the guest never sees a partial policy. admitted are the DNS filter's
// addresses to keep. Without NFLOG on the node it builds them unlogged.
func (m *Manager) buildEgress(ctx context.Context, ns string, addrs Addresses, policy *egress.Policy, admitted []netip.Addr) error {
	logged := !m.nflogOff.Load()
	err := m.restoreEgress(ctx, ns, egressRules(addrs, m.DNSFilterPort, policy, admitted, logged))
	if err == nil || !logged {
		return err
	}
	// Only when the chains build without it was the log to blame.
	if unlogged := m.restoreEgress(ctx, ns, egressRules(addrs, m.DNSFilterPort, policy, admitted, false)); unlogged != nil {
		return err
	}
	m.Log.Warn("this node cannot log egress traffic (NFLOG); restricted sandboxes' connections go unlogged", "ns", ns, "error", err)
	m.nflogOff.Store(true)
	return nil
}

func (m *Manager) restoreEgress(ctx context.Context, ns string, rules []byte) error {
	runInput := m.RunInput
	if runInput == nil {
		runInput = ExecInputRunner
	}
	out, err := runInput(ctx, rules, "ip", "netns", "exec", ns, "iptables-restore", "-w", "5", "--noflush")
	if err != nil {
		return fmt.Errorf("iptables-restore in %s: %w: %s", ns, err, strings.TrimSpace(string(out)))
	}
	return nil
}

// egressRules is the iptables-restore input for the chains: established
// traffic and the DNS filter pass, the policy's CIDRs and the admitted
// addresses go to EgressAllowChain, and the rest is refused, or accepted in
// observe mode. With logged, the first packet of each new connection is
// logged to EgressLogGroup with its verdict as the prefix. The web
// connections EgressWebChain redirects never reach them.
func egressRules(addrs Addresses, dnsPort int, policy *egress.Policy, admitted []netip.Addr, logged bool) []byte {
	var b strings.Builder
	line := func(args ...string) { b.WriteString(strings.Join(args, " ") + "\n") }
	nflog := func(chain, verdict string) {
		if logged {
			line("-A", chain, "-m", "limit", "--limit", egressLogLimit, "--limit-burst", "100",
				"-j", "NFLOG", "--nflog-group", strconv.Itoa(EgressLogGroup), "--nflog-prefix", verdict, "--nflog-range", "64")
		}
	}
	// First, so the filter chains never refuse what the proxy should take.
	line("*nat")
	line(":" + EgressWebChain + " - [0:0]")
	line("-F", EgressWebChain)
	if policy.HasNames() {
		for _, p := range policy.Prefixes {
			line("-A", EgressWebChain, "-d", p.String(), "-j", "RETURN")
		}
		line("-A", EgressWebChain, "-p", "tcp", "--dport", "443", "-j", "REDIRECT", "--to-ports", strconv.Itoa(egressproxy.HTTPSPort))
		line("-A", EgressWebChain, "-p", "tcp", "--dport", "80", "-j", "REDIRECT", "--to-ports", strconv.Itoa(egressproxy.HTTPPort))
	}
	line("COMMIT")
	line("*filter")
	for _, chain := range []string{EgressChain, EgressDNSChain, EgressAllowChain} {
		line(":" + chain + " - [0:0]")
	}
	for _, chain := range []string{EgressChain, EgressDNSChain, EgressAllowChain} {
		line("-F", chain)
	}
	filter := addrs.Pod.String() + "/32"
	port := strconv.Itoa(dnsPort)
	line("-A", EgressChain, "-m", "conntrack", "--ctstate", "RELATED,ESTABLISHED", "-j", "ACCEPT")
	line("-A", EgressChain, "-d", filter, "-p", "udp", "--dport", port, "-j", "ACCEPT")
	line("-A", EgressChain, "-d", filter, "-p", "tcp", "--dport", port, "-j", "ACCEPT")
	for _, p := range policy.Prefixes {
		line("-A", EgressChain, "-d", p.String(), "-j", EgressAllowChain)
	}
	line("-A", EgressChain, "-j", EgressDNSChain)
	if policy.Observe {
		nflog(EgressChain, protocol.EgressObserved)
		line("-A", EgressChain, "-j", "ACCEPT")
	} else {
		nflog(EgressChain, protocol.EgressDenied)
		line("-A", EgressChain, "-j", "REJECT", "--reject-with", "icmp-admin-prohibited")
	}
	for _, addr := range admitted {
		line("-A", EgressDNSChain, "-d", addr.String()+"/32", "-j", EgressAllowChain)
	}
	nflog(EgressAllowChain, protocol.EgressAllowed)
	line("-A", EgressAllowChain, "-j", "ACCEPT")
	line("COMMIT")
	return []byte(b.String())
}

// Admit lets the guest in ns reach addr (egress.Rules).
func (m *Manager) Admit(ctx context.Context, ns string, addr netip.Addr) error {
	return m.ensureRule(ctx, []string{"ip", "netns", "exec", ns}, "filter", EgressDNSChain, "-d", addr.String()+"/32", "-j", EgressAllowChain)
}

// Revoke undoes Admit; a namespace or rule already gone is no error.
func (m *Manager) Revoke(ctx context.Context, ns string, addr netip.Addr) error {
	gone := []string{"does a matching rule exist", "Bad rule", "No such file", "Cannot open network namespace", "No chain"}
	return m.runTolerant(ctx, gone, "ip", "netns", "exec", ns, "iptables", "-w", "5", "-t", "filter", "-D", EgressDNSChain, "-d", addr.String()+"/32", "-j", EgressAllowChain)
}
