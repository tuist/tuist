package fakevm

import (
	"context"
	"fmt"
	"net/netip"
	"sync"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

// Network records netns operations instead of running ip/iptables.
type Network struct {
	mu       sync.Mutex
	Calls    []string
	Existing []string
	// FailSetup makes the next Setup fail.
	FailSetup error
	// Resolved is what ResolvedEgress answers.
	Resolved map[netip.Addr]string
}

func (n *Network) Setup(ctx context.Context, ns string, slot int) error {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.Calls = append(n.Calls, fmt.Sprintf("setup %s %d", ns, slot))
	if n.FailSetup != nil {
		err := n.FailSetup
		n.FailSetup = nil
		return err
	}
	return nil
}

func (n *Network) Teardown(ctx context.Context, ns string, slot int) error {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.Calls = append(n.Calls, fmt.Sprintf("teardown %s %d", ns, slot))
	return nil
}

func (n *Network) Adopt(ctx context.Context, ns string, pid int) error {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.Calls = append(n.Calls, fmt.Sprintf("adopt %s %d", ns, pid))
	return nil
}

func (n *Network) SetEgress(ctx context.Context, ns string, slot int, policy *protocol.Egress, resolved map[netip.Addr]string) error {
	n.mu.Lock()
	defer n.mu.Unlock()
	if policy != nil {
		call := fmt.Sprintf("egress %s %d cidrs=%v domains=%v", ns, slot, policy.CIDRs, policy.Domains)
		if len(resolved) > 0 {
			call += fmt.Sprintf(" resolved=%v", resolved)
		}
		n.Calls = append(n.Calls, call)
	}
	return nil
}

func (n *Network) ResolvedEgress(ns string) map[netip.Addr]string {
	n.mu.Lock()
	defer n.mu.Unlock()
	return n.Resolved
}

func (n *Network) ChangeEgress(ctx context.Context, ns string, slot int, policy *protocol.Egress) error {
	n.mu.Lock()
	defer n.mu.Unlock()
	if policy == nil {
		n.Calls = append(n.Calls, fmt.Sprintf("open egress %s %d", ns, slot))
	} else {
		n.Calls = append(n.Calls, fmt.Sprintf("change egress %s %d cidrs=%v domains=%v mode=%s", ns, slot, policy.CIDRs, policy.Domains, policy.Mode))
	}
	return nil
}

func (n *Network) Namespaces(ctx context.Context) ([]string, error) {
	n.mu.Lock()
	defer n.mu.Unlock()
	return append([]string(nil), n.Existing...), nil
}

func (n *Network) Snapshot() []string {
	n.mu.Lock()
	defer n.mu.Unlock()
	return append([]string(nil), n.Calls...)
}
