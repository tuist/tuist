package network

import (
	"context"
	"errors"
	"fmt"
	"net/netip"
	"strconv"

	"github.com/tuist/tuist/infra/sandboxd/internal/egress"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

const (
	// EgressChain decides, in a restricted sandbox's namespace, what the
	// guest's forwarded traffic may reach.
	EgressChain = "SBX-EGRESS"
	// EgressDNSChain holds the addresses the DNS filter admitted.
	EgressDNSChain = "SBX-EGRESS-DNS"
)

var ErrEgressUnsupported = errors.New("this node does not enforce egress policies")

// SetEgress restricts the guest in ns to policy; nil leaves it open. The
// chains live in the namespace, so they last as long as it does, across a
// daemon restart too; calling it again for a namespace that has them only
// registers it with the DNS filter again. A sandbox's policy never changes.
func (m *Manager) SetEgress(ctx context.Context, ns string, slot int, policy *protocol.Egress) error {
	if policy == nil {
		return nil
	}
	if m.DNSFilter == nil {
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
	prefix := []string{"ip", "netns", "exec", ns}
	jump := []string{"-i", TapName, "-j", EgressChain}
	if _, err := m.Run(ctx, "ip", "netns", "exec", ns, "iptables", "-w", "5", "-t", "filter", "-C", "FORWARD", "-i", TapName, "-j", EgressChain); err != nil {
		if err := m.buildEgress(ctx, ns, addrs, parsed); err != nil {
			return err
		}
		// Last, so a namespace that has the jump has the whole policy.
		if err := m.ensureRule(ctx, prefix, "filter", "FORWARD", jump...); err != nil {
			return err
		}
	}
	m.DNSFilter.Register(addrs.Netns, ns, parsed)
	return nil
}

func (m *Manager) buildEgress(ctx context.Context, ns string, addrs Addresses, policy *egress.Policy) error {
	ipt := func(args ...string) error {
		return m.run(ctx, "ip", append([]string{"netns", "exec", ns, "iptables", "-w", "5", "-t", "filter"}, args...)...)
	}
	exists := []string{"Chain already exists", "File exists"}
	for _, chain := range []string{EgressChain, EgressDNSChain} {
		if err := m.runTolerant(ctx, exists, "ip", "netns", "exec", ns, "iptables", "-w", "5", "-t", "filter", "-N", chain); err != nil {
			return err
		}
	}
	if err := ipt("-F", EgressChain); err != nil {
		return err
	}
	filter := addrs.Pod.String() + "/32"
	port := strconv.Itoa(m.DNSFilterPort)
	rules := [][]string{
		{"-m", "conntrack", "--ctstate", "RELATED,ESTABLISHED", "-j", "ACCEPT"},
		{"-d", filter, "-p", "udp", "--dport", port, "-j", "ACCEPT"},
		{"-d", filter, "-p", "tcp", "--dport", port, "-j", "ACCEPT"},
	}
	for _, p := range policy.Prefixes {
		rules = append(rules, []string{"-d", p.String(), "-j", "ACCEPT"})
	}
	rules = append(rules,
		[]string{"-j", EgressDNSChain},
		[]string{"-j", "REJECT", "--reject-with", "icmp-admin-prohibited"},
	)
	for _, rule := range rules {
		if err := ipt(append([]string{"-A", EgressChain}, rule...)...); err != nil {
			return err
		}
	}
	// Whatever server the guest asks, its lookups reach the filter.
	prefix := []string{"ip", "netns", "exec", ns}
	to := fmt.Sprintf("%s:%d", addrs.Pod, m.DNSFilterPort)
	for _, proto := range []string{"udp", "tcp"} {
		if err := m.ensureRule(ctx, prefix, "nat", "PREROUTING", "-i", TapName, "-p", proto, "--dport", "53", "-j", "DNAT", "--to-destination", to); err != nil {
			return err
		}
	}
	return nil
}

// Admit lets the guest in ns reach addr (egress.Rules).
func (m *Manager) Admit(ctx context.Context, ns string, addr netip.Addr) error {
	return m.ensureRule(ctx, []string{"ip", "netns", "exec", ns}, "filter", EgressDNSChain, "-d", addr.String()+"/32", "-j", "ACCEPT")
}

// Revoke undoes Admit; a namespace or rule already gone is no error.
func (m *Manager) Revoke(ctx context.Context, ns string, addr netip.Addr) error {
	gone := []string{"does a matching rule exist", "Bad rule", "No such file", "Cannot open network namespace", "No chain"}
	return m.runTolerant(ctx, gone, "ip", "netns", "exec", ns, "iptables", "-w", "5", "-t", "filter", "-D", EgressDNSChain, "-d", addr.String()+"/32", "-j", "ACCEPT")
}
