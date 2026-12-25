package egress

import (
	"context"
	"fmt"
	"math/rand/v2"
	"net/netip"
	"slices"
	"sync"
	"time"

	"golang.org/x/net/dns/dnsmessage"
)

const (
	// maxResolverEntries bounds the cache: a guest picks the names under a
	// wildcard.
	maxResolverEntries = 10000
	minResolverTTL     = time.Second
	maxResolverTTL     = 5 * time.Minute
)

// Resolver looks up names' IPv4 addresses through Upstream for the web
// proxy and keeps them for their TTL, so a connection rarely waits for DNS.
type Resolver struct {
	Upstream []string

	mu      sync.Mutex
	entries map[string]*lookup
}

type lookup struct {
	done  chan struct{}
	addrs []netip.Addr
	until time.Time
	err   error
}

// Lookup returns name's addresses. Callers asking for one name together
// share a query.
func (r *Resolver) Lookup(ctx context.Context, name string) ([]netip.Addr, error) {
	r.mu.Lock()
	l := r.entries[name]
	if l != nil {
		select {
		case <-l.done:
			if l.err != nil || time.Now().After(l.until) {
				l = nil
			}
		default:
		}
	}
	if l == nil {
		l = &lookup{done: make(chan struct{})}
		if r.entries == nil || len(r.entries) >= maxResolverEntries {
			r.entries = map[string]*lookup{}
		}
		r.entries[name] = l
		// Not the caller's context: others may wait for the answer too.
		go func() {
			defer close(l.done)
			ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 10*time.Second)
			defer cancel()
			var ttl time.Duration
			l.addrs, ttl, l.err = r.query(ctx, name)
			l.until = time.Now().Add(min(max(ttl, minResolverTTL), maxResolverTTL))
		}()
	}
	r.mu.Unlock()
	select {
	case <-l.done:
		return l.addrs, l.err
	case <-ctx.Done():
		return nil, ctx.Err()
	}
}

func (r *Resolver) query(ctx context.Context, name string) ([]netip.Addr, time.Duration, error) {
	qname, err := dnsmessage.NewName(name + ".")
	if err != nil {
		return nil, 0, err
	}
	msg := dnsmessage.Message{
		Header:    dnsmessage.Header{ID: uint16(rand.Uint32()), RecursionDesired: true}, //nolint:gosec // The exchange has its own connected socket.
		Questions: []dnsmessage.Question{{Name: qname, Type: dnsmessage.TypeA, Class: dnsmessage.ClassINET}},
	}
	query, err := msg.Pack()
	if err != nil {
		return nil, 0, err
	}
	var header dnsmessage.Header
	var answer []byte
	for _, network := range []string{"udp", "tcp"} {
		if answer, err = forward(ctx, r.Upstream, query, network); err != nil {
			return nil, 0, err
		}
		var parser dnsmessage.Parser
		if header, err = parser.Start(answer); err != nil {
			return nil, 0, err
		}
		if !header.Truncated {
			break
		}
	}
	found, err := addresses(answer)
	if err != nil {
		return nil, 0, err
	}
	if len(found) == 0 {
		return nil, 0, fmt.Errorf("%s has no IPv4 address (%s)", name, header.RCode)
	}
	var addrs []netip.Addr
	ttl := maxResolverTTL
	for _, f := range found {
		if !slices.Contains(addrs, f.addr) {
			addrs = append(addrs, f.addr)
		}
		ttl = min(ttl, time.Until(f.until)-admitGrace)
	}
	return addrs, ttl, nil
}
