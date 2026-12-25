// Package egress limits what a sandbox's guest reaches over the network
// (protocol.CreateArgs.Egress): its addresses through a firewall chain in the
// sandbox's network namespace, and its names through a DNS filter that
// answers only for allowed names and admits the addresses it answers with.
// See infra/sandboxd/AGENTS.md, "Egress".
package egress

import (
	"errors"
	"fmt"
	"net/netip"
	"strings"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

// MaxEntries bounds a policy's CIDRs and domains together, so a create
// cannot make the daemon install an unbounded number of rules.
const MaxEntries = 512

var ErrInvalid = errors.New("invalid egress policy")

// Policy is a parsed protocol.Egress.
type Policy struct {
	Prefixes []netip.Prefix
	// Observe lets everything through and only logs what the policy would
	// refuse (protocol.EgressObserve).
	Observe bool
	exact   map[string]bool
	// suffixes are wildcard domains without their "*", such as
	// ".example.com"; the domain itself is in exact.
	suffixes []string
}

// Parse validates an egress policy. nil is no policy.
func Parse(egress *protocol.Egress) (*Policy, error) {
	if egress == nil {
		return nil, nil
	}
	if len(egress.CIDRs)+len(egress.Domains) > MaxEntries {
		return nil, fmt.Errorf("%w: more than %d entries", ErrInvalid, MaxEntries)
	}
	p := &Policy{exact: map[string]bool{}}
	switch egress.Mode {
	case "", protocol.EgressEnforce:
	case protocol.EgressObserve:
		p.Observe = true
	default:
		return nil, fmt.Errorf("%w: mode %q is not %q or %q", ErrInvalid, egress.Mode, protocol.EgressEnforce, protocol.EgressObserve)
	}
	for _, cidr := range egress.CIDRs {
		prefix, err := netip.ParsePrefix(cidr)
		if err != nil {
			if addr, addrErr := netip.ParseAddr(cidr); addrErr == nil {
				prefix = netip.PrefixFrom(addr, addr.BitLen())
			} else {
				return nil, fmt.Errorf("%w: %q is not a CIDR", ErrInvalid, cidr)
			}
		}
		// Guests have only an IPv4 address.
		if !prefix.Addr().Is4() {
			return nil, fmt.Errorf("%w: %q is not IPv4", ErrInvalid, cidr)
		}
		p.Prefixes = append(p.Prefixes, prefix.Masked())
	}
	for _, domain := range egress.Domains {
		name, wildcard, err := NormalizeDomain(domain)
		if err != nil {
			return nil, err
		}
		p.exact[name] = true
		if wildcard {
			p.suffixes = append(p.suffixes, "."+name)
		}
	}
	return p, nil
}

// NormalizeDomain lowercases a domain and drops a trailing dot. A leading
// "*." makes it a wildcard: the rest and its subdomains.
func NormalizeDomain(domain string) (name string, wildcard bool, err error) {
	name = strings.TrimSuffix(strings.ToLower(strings.TrimSpace(domain)), ".")
	if rest, ok := strings.CutPrefix(name, "*."); ok {
		name, wildcard = rest, true
	}
	if !validName(name) {
		return "", false, fmt.Errorf("%w: %q is not a domain", ErrInvalid, domain)
	}
	return name, wildcard, nil
}

func validName(name string) bool {
	if name == "" || len(name) > 253 {
		return false
	}
	for _, label := range strings.Split(name, ".") {
		if label == "" || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' {
			return false
		}
		for _, c := range label {
			if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' || c == '_') {
				return false
			}
		}
	}
	return true
}

// AllowsAddr says whether one of the policy's CIDRs holds addr.
func (p *Policy) AllowsAddr(addr netip.Addr) bool {
	for _, prefix := range p.Prefixes {
		if prefix.Contains(addr) {
			return true
		}
	}
	return false
}

// HasNames says whether the policy names any domain.
func (p *Policy) HasNames() bool { return len(p.exact) > 0 }

// clusterDomain ends the names of the cluster's own Services, such as the
// account's cache.
const clusterDomain = ".svc.cluster.local"

// ByAddress says whether the firewall opens the addresses name resolves to,
// on any port. Only a cluster Service's are its own. Any other name may share
// its addresses with other sites, as every site behind a CDN does, so it is
// open on the web's ports alone, through the proxy (internal/egressproxy).
func ByAddress(name string) bool { return strings.HasSuffix(CanonicalName(name), clusterDomain) }

// CanonicalName is name in lower case without its trailing dot.
func CanonicalName(name string) string { return strings.TrimSuffix(strings.ToLower(name), ".") }

// AllowsName says whether the guest may resolve name and reach it.
func (p *Policy) AllowsName(name string) bool {
	name = CanonicalName(name)
	if p.exact[name] {
		return true
	}
	for _, suffix := range p.suffixes {
		if strings.HasSuffix(name, suffix) {
			return true
		}
	}
	return false
}
