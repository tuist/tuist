package egress

import (
	"context"
	"errors"
	"log/slog"
	"net"
	"net/netip"
	"sync"
	"testing"
	"time"

	"golang.org/x/net/dns/dnsmessage"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

func TestParse(t *testing.T) {
	p, err := Parse(&protocol.Egress{
		CIDRs:   []string{"10.1.2.3", "192.168.7.9/16"},
		Domains: []string{"API.Example.com.", "*.cache.tuist.dev"},
	})
	if err != nil {
		t.Fatal(err)
	}
	if got := []string{p.Prefixes[0].String(), p.Prefixes[1].String()}; got[0] != "10.1.2.3/32" || got[1] != "192.168.0.0/16" {
		t.Fatalf("prefixes %v", got)
	}
	for name, want := range map[string]bool{
		"api.example.com":          true,
		"api.example.com.":         true,
		"API.EXAMPLE.COM":          true,
		"x.api.example.com":        false,
		"example.com":              false,
		"eu.cache.tuist.dev.":      true,
		"a.b.cache.tuist.dev":      true,
		"cache.tuist.dev":          true,
		"evilcache.tuist.dev":      false,
		"eu.cache.tuist.dev.evil.": false,
	} {
		if got := p.AllowsName(name); got != want {
			t.Errorf("AllowsName(%q) = %v, want %v", name, got, want)
		}
	}
	if off, err := Parse(&protocol.Egress{}); err != nil || off.AllowsName("example.com") || len(off.Prefixes) != 0 {
		t.Fatalf("an empty policy allows nothing: %+v %v", off, err)
	}
	if none, err := Parse(nil); err != nil || none != nil {
		t.Fatalf("nil is no policy: %+v %v", none, err)
	}
	for _, bad := range []protocol.Egress{
		{CIDRs: []string{"example.com"}},
		{CIDRs: []string{"2001:db8::/32"}},
		{Domains: []string{"*"}},
		{Domains: []string{"exa mple.com"}},
		{Domains: []string{"a..b"}},
		{Domains: []string{"-a.com"}},
		{Domains: make([]string, MaxEntries+1)},
	} {
		if _, err := Parse(&bad); !errors.Is(err, ErrInvalid) {
			t.Errorf("Parse(%+v) = %v, want ErrInvalid", bad, err)
		}
	}
}

type fakeRules struct {
	mu      sync.Mutex
	admit   []string
	revoke  []string
	failAll bool
}

func (r *fakeRules) Admit(ctx context.Context, ns string, addr netip.Addr) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.failAll {
		return errors.New("iptables failed")
	}
	r.admit = append(r.admit, ns+" "+addr.String())
	return nil
}

func (r *fakeRules) Revoke(ctx context.Context, ns string, addr netip.Addr) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.revoke = append(r.revoke, ns+" "+addr.String())
	return nil
}

// upstream answers every A query with a CNAME to edge.cdn.test and its
// address 203.0.113.7, and counts the queries it saw.
func upstream(t *testing.T) (string, *int) {
	t.Helper()
	conn, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	var mu sync.Mutex
	seen := new(int)
	go func() {
		buf := make([]byte, 65535)
		for {
			n, peer, err := conn.ReadFrom(buf)
			if err != nil {
				return
			}
			var q dnsmessage.Message
			if err := q.Unpack(buf[:n]); err != nil {
				continue
			}
			mu.Lock()
			*seen++
			mu.Unlock()
			edge := dnsmessage.MustNewName("edge.cdn.test.")
			resp := dnsmessage.Message{
				Header:    dnsmessage.Header{ID: q.ID, Response: true},
				Questions: q.Questions,
				Answers: []dnsmessage.Resource{
					{Header: dnsmessage.ResourceHeader{Name: q.Questions[0].Name, Type: dnsmessage.TypeCNAME, Class: dnsmessage.ClassINET, TTL: 30}, Body: &dnsmessage.CNAMEResource{CNAME: edge}},
					{Header: dnsmessage.ResourceHeader{Name: edge, Type: dnsmessage.TypeA, Class: dnsmessage.ClassINET, TTL: 60}, Body: &dnsmessage.AResource{A: [4]byte{203, 0, 113, 7}}},
				},
			}
			out, _ := resp.Pack()
			_, _ = conn.WriteTo(out, peer)
		}
	}()
	return conn.LocalAddr().String(), seen
}

func query(t *testing.T, name string) []byte {
	t.Helper()
	msg := dnsmessage.Message{
		Header:    dnsmessage.Header{ID: 42, RecursionDesired: true},
		Questions: []dnsmessage.Question{{Name: dnsmessage.MustNewName(name), Type: dnsmessage.TypeA, Class: dnsmessage.ClassINET}},
	}
	out, err := msg.Pack()
	if err != nil {
		t.Fatal(err)
	}
	return out
}

func rcode(t *testing.T, answer []byte) dnsmessage.RCode {
	t.Helper()
	var msg dnsmessage.Message
	if err := msg.Unpack(answer); err != nil {
		t.Fatal(err)
	}
	if msg.ID != 42 || !msg.Response {
		t.Fatalf("not a response to the query: %+v", msg.Header)
	}
	return msg.RCode
}

func TestFilterAnswersOnlyAllowedNamesAndAdmitsTheirAddresses(t *testing.T) {
	server, seen := upstream(t)
	rules := &fakeRules{}
	f := &Filter{Upstream: []string{server}, Rules: rules, Log: slog.Default()}
	sandbox := netip.MustParseAddr("172.31.0.22")
	policy, err := Parse(&protocol.Egress{Domains: []string{"api.example.com", "*.tuist.dev"}})
	if err != nil {
		t.Fatal(err)
	}
	f.Register(sandbox, "sbx-a", policy)
	ctx := context.Background()

	if got := rcode(t, f.answer(ctx, sandbox, query(t, "evil.example.com."), "udp")); got != dnsmessage.RCodeNameError {
		t.Fatalf("disallowed name answered %v", got)
	}
	if *seen != 0 || len(rules.admit) != 0 {
		t.Fatalf("a disallowed name reached upstream (%d) or admitted %v", *seen, rules.admit)
	}
	if got := rcode(t, f.answer(ctx, sandbox, query(t, "API.example.com."), "udp")); got != dnsmessage.RCodeSuccess {
		t.Fatalf("allowed name answered %v", got)
	}
	// The address behind the CNAME is admitted, once however often it is
	// looked up.
	_ = f.answer(ctx, sandbox, query(t, "eu.cache.tuist.dev."), "udp")
	if len(rules.admit) != 1 || rules.admit[0] != "sbx-a 203.0.113.7" {
		t.Fatalf("admitted %v", rules.admit)
	}
	// Another source, an open sandbox or anyone else, gets no answer.
	if got := f.answer(ctx, netip.MustParseAddr("172.31.0.26"), query(t, "api.example.com."), "udp"); got != nil {
		t.Fatal("answered an unregistered source")
	}

	f.Expire(ctx, time.Now().Add(admitGrace))
	if len(rules.revoke) != 0 {
		t.Fatalf("revoked before the TTL and grace passed: %v", rules.revoke)
	}
	f.Expire(ctx, time.Now().Add(admitGrace+61*time.Second))
	if len(rules.revoke) != 1 || rules.revoke[0] != "sbx-a 203.0.113.7" {
		t.Fatalf("revoked %v", rules.revoke)
	}

	f.Unregister("sbx-a")
	if got := f.answer(ctx, sandbox, query(t, "api.example.com."), "udp"); got != nil {
		t.Fatal("answered after unregistering")
	}
}

func TestFilterFailsALookupItCouldNotAdmit(t *testing.T) {
	server, _ := upstream(t)
	f := &Filter{Upstream: []string{server}, Rules: &fakeRules{failAll: true}, Log: slog.Default()}
	sandbox := netip.MustParseAddr("172.31.0.22")
	policy, _ := Parse(&protocol.Egress{Domains: []string{"api.example.com"}})
	f.Register(sandbox, "sbx-a", policy)
	if got := rcode(t, f.answer(context.Background(), sandbox, query(t, "api.example.com."), "udp")); got != dnsmessage.RCodeServerFailure {
		t.Fatalf("answered %v; the guest would connect to an address it cannot reach", got)
	}
	// Nothing half-admitted lingers, so the next lookup tries again.
	if len(f.sandboxes[sandbox].admitted) != 0 {
		t.Fatalf("admitted %v", f.sandboxes[sandbox].admitted)
	}
}
