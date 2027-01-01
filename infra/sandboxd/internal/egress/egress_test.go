package egress

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/netip"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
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
func upstream(t *testing.T) (string, *atomic.Int32) {
	t.Helper()
	conn, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	seen := new(atomic.Int32)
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
			seen.Add(1)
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

func query(t *testing.T, name string) []byte { return queryFor(t, name, dnsmessage.TypeA) }

func queryFor(t *testing.T, name string, kind dnsmessage.Type) []byte {
	t.Helper()
	msg := dnsmessage.Message{
		Header:    dnsmessage.Header{ID: 42, RecursionDesired: true},
		Questions: []dnsmessage.Question{{Name: dnsmessage.MustNewName(name), Type: kind, Class: dnsmessage.ClassINET}},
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
	policy, err := Parse(&protocol.Egress{Domains: []string{"site.example.com", "cache.svc.cluster.local", "*.kura.svc.cluster.local"}})
	if err != nil {
		t.Fatal(err)
	}
	f.Register(sandbox, "sbx-a", policy, nil)
	ctx := context.Background()

	if got := rcode(t, f.answer(ctx, sandbox, query(t, "evil.example.com."), "udp")); got != dnsmessage.RCodeNameError {
		t.Fatalf("disallowed name answered %v", got)
	}
	if seen.Load() != 0 || len(rules.admit) != 0 {
		t.Fatalf("a disallowed name reached upstream (%d) or admitted %v", seen.Load(), rules.admit)
	}
	if got := rcode(t, f.answer(ctx, sandbox, query(t, "CACHE.svc.cluster.local."), "udp")); got != dnsmessage.RCodeSuccess {
		t.Fatalf("allowed name answered %v", got)
	}
	// Other sites may share a site's address, so only the proxy opens it.
	if got := rcode(t, f.answer(ctx, sandbox, query(t, "site.example.com."), "udp")); got != dnsmessage.RCodeSuccess || len(rules.admit) != 1 {
		t.Fatalf("a site answered %v, admitted %v", got, rules.admit)
	}
	// Its HTTPS record could carry the keys that hide its name from the proxy.
	asked := seen.Load()
	https := f.answer(ctx, sandbox, queryFor(t, "site.example.com.", typeHTTPS), "udp")
	if got := rcode(t, https); got != dnsmessage.RCodeSuccess || seen.Load() != asked {
		t.Fatalf("an HTTPS lookup answered %v after %d queries", got, seen.Load()-asked)
	}
	// The address behind the CNAME is admitted, once however often it is
	// looked up.
	_ = f.answer(ctx, sandbox, query(t, "eu.kura.svc.cluster.local."), "udp")
	if len(rules.admit) != 1 || rules.admit[0] != "sbx-a 203.0.113.7" {
		t.Fatalf("admitted %v", rules.admit)
	}
	// Another source, an open sandbox or anyone else, gets no answer.
	if got := f.answer(ctx, netip.MustParseAddr("172.31.0.26"), query(t, "cache.svc.cluster.local."), "udp"); got != nil {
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
	if got := f.answer(ctx, sandbox, query(t, "cache.svc.cluster.local."), "udp"); got != nil {
		t.Fatal("answered after unregistering")
	}
}

func TestFilterFailsALookupItCouldNotAdmit(t *testing.T) {
	server, _ := upstream(t)
	f := &Filter{Upstream: []string{server}, Rules: &fakeRules{failAll: true}, Log: slog.Default()}
	sandbox := netip.MustParseAddr("172.31.0.22")
	policy, _ := Parse(&protocol.Egress{Domains: []string{"api.svc.cluster.local"}})
	f.Register(sandbox, "sbx-a", policy, nil)
	if got := rcode(t, f.answer(context.Background(), sandbox, query(t, "api.svc.cluster.local."), "udp")); got != dnsmessage.RCodeServerFailure {
		t.Fatalf("answered %v; the guest would connect to an address it cannot reach", got)
	}
	// Nothing half-admitted lingers, so the next lookup tries again.
	if len(f.sandboxes[sandbox].admitted) != 0 {
		t.Fatalf("admitted %v", f.sandboxes[sandbox].admitted)
	}
}

func TestParseMode(t *testing.T) {
	for mode, observe := range map[string]bool{"": false, "enforce": false, "observe": true} {
		p, err := Parse(&protocol.Egress{Mode: mode})
		if err != nil || p.Observe != observe {
			t.Errorf("mode %q: observe %v, %v", mode, p != nil && p.Observe, err)
		}
	}
	if _, err := Parse(&protocol.Egress{Mode: "log"}); !errors.Is(err, ErrInvalid) {
		t.Fatalf("an unknown mode parsed: %v", err)
	}
}

// records is the drained log of ns as "kind host verdict count" lines.
func records(t *testing.T, l *Log, ns string) map[string]int64 {
	t.Helper()
	byNS, _ := l.Drain()
	got := map[string]int64{}
	for _, r := range byNS[ns] {
		got[r.Kind+" "+r.Host+r.Addr+" "+r.Verdict] += r.Count
	}
	return got
}

func TestFilterLogsLookupsAndObservesWithoutAdmitting(t *testing.T) {
	server, seen := upstream(t)
	rules := &fakeRules{}
	traffic := &Log{}
	f := &Filter{Upstream: []string{server}, Rules: rules, Log: slog.Default(), Traffic: traffic}
	ctx := context.Background()
	enforced := netip.MustParseAddr("172.31.0.22")
	observed := netip.MustParseAddr("172.31.0.26")
	enforce, _ := Parse(&protocol.Egress{Domains: []string{"api.example.com"}})
	observe, _ := Parse(&protocol.Egress{Domains: []string{"api.example.com"}, Mode: "observe"})
	f.Register(enforced, "sbx-a", enforce, nil)
	f.Register(observed, "sbx-b", observe, nil)

	for range 2 {
		_ = f.answer(ctx, enforced, query(t, "evil.example.com."), "udp")
	}
	_ = f.answer(ctx, enforced, query(t, "api.example.com."), "udp")
	if got := records(t, traffic, "sbx-a"); got["dns evil.example.com denied"] != 2 || got["dns api.example.com allowed"] != 1 || len(got) != 2 {
		t.Fatalf("enforced log %v", got)
	}
	rules.admit = nil
	before := seen.Load()

	// Observe mode answers a refused name, so the guest connects, but its
	// address is not admitted: the chains' last rule lets it through and
	// logs it as observed.
	if got := rcode(t, f.answer(ctx, observed, query(t, "evil.example.com."), "udp")); got != dnsmessage.RCodeSuccess {
		t.Fatalf("observe mode answered %v", got)
	}
	if seen.Load() != before+1 || len(rules.admit) != 0 {
		t.Fatalf("observed name: upstream saw %d, admitted %v", seen.Load()-before, rules.admit)
	}
	if got := records(t, traffic, "sbx-b"); got["dns evil.example.com observed"] != 1 || len(got) != 1 {
		t.Fatalf("observed log %v", got)
	}
	// A connection to the answer's address is attributed to the name.
	if got := f.NameOf("sbx-b", netip.MustParseAddr("203.0.113.7")); got != "evil.example.com" {
		t.Fatalf("NameOf = %q", got)
	}
}

func TestReplaceKeepsOnlyAddressesOfNamesStillAllowed(t *testing.T) {
	server, _ := upstream(t)
	f := &Filter{Upstream: []string{server}, Rules: &fakeRules{}, Log: slog.Default()}
	ctx := context.Background()
	sandbox := netip.MustParseAddr("172.31.0.22")
	adopted := netip.MustParseAddr("198.51.100.9")
	policy, _ := Parse(&protocol.Egress{Domains: []string{"api.svc.cluster.local", "other.svc.cluster.local"}})
	// As after a restart: the firewall admitted an address the filter
	// cannot name.
	f.Register(sandbox, "sbx-a", policy, map[netip.Addr]string{adopted: ""})
	_ = f.answer(ctx, sandbox, query(t, "api.svc.cluster.local."), "udp")
	addr := netip.MustParseAddr("203.0.113.7")

	still, _ := Parse(&protocol.Egress{Domains: []string{"*.svc.cluster.local"}})
	if kept := f.Replace("sbx-a", still); len(kept) != 1 || kept[0] != addr {
		t.Fatalf("kept %v, want only %v: an address of unknown origin must go", kept, addr)
	}
	narrower, _ := Parse(&protocol.Egress{Domains: []string{"other.svc.cluster.local"}})
	if kept := f.Replace("sbx-a", narrower); len(kept) != 0 {
		t.Fatalf("kept %v after api.svc.cluster.local was dropped", kept)
	}
	if got := rcode(t, f.answer(ctx, sandbox, query(t, "api.svc.cluster.local."), "udp")); got != dnsmessage.RCodeNameError {
		t.Fatalf("the replaced policy still answers api.svc.cluster.local: %v", got)
	}
}

func TestResolvedIsWhatTheGuestHoldsAndFitsAnArchiveHeader(t *testing.T) {
	server, _ := upstream(t)
	rules := &fakeRules{}
	f := &Filter{Upstream: []string{server}, Rules: rules, Log: slog.Default()}
	sandbox := netip.MustParseAddr("172.31.0.22")
	policy, _ := Parse(&protocol.Egress{Domains: []string{"*.svc.cluster.local"}})
	f.Register(sandbox, "sbx-a", policy, map[netip.Addr]string{netip.MustParseAddr("198.51.100.9"): ""})
	_ = f.answer(context.Background(), sandbox, query(t, "api.svc.cluster.local."), "udp")
	addr := netip.MustParseAddr("203.0.113.7")
	if got := f.Resolved("sbx-a"); len(got) != 1 || got[addr] != "api.svc.cluster.local" {
		t.Fatalf("resolved %v, want only the address with a name", got)
	}
	if got := f.Resolved("sbx-other"); len(got) != 0 {
		t.Fatalf("another namespace resolved %v", got)
	}

	// The guest picks names under a wildcard, control bytes included, which
	// JSON spells with six.
	many := map[netip.Addr]string{}
	for i := range 2000 {
		many[netip.AddrFrom4([4]byte{198, 18, byte(i >> 8), byte(i)})] = strings.Repeat("\x01", 60) + ".svc.cluster.local"
	}
	f.Register(sandbox, "sbx-b", policy, many)
	encoded, err := json.Marshal(f.Resolved("sbx-b"))
	if err != nil || len(encoded) > maxResolvedBytes+2 || len(encoded) < maxResolvedBytes/2 {
		t.Fatalf("resolved addresses take %d bytes (%v), want at most %d", len(encoded), err, maxResolvedBytes)
	}

	// Readmitted after a pause, they go again once the grace is over.
	f.Register(sandbox, "sbx-c", policy, map[netip.Addr]string{addr: "api.svc.cluster.local"})
	f.Expire(context.Background(), time.Now().Add(admitGrace-time.Minute))
	if len(f.Resolved("sbx-c")) != 1 {
		t.Fatal("a readmitted address went before its grace")
	}
	f.Expire(context.Background(), time.Now().Add(admitGrace+time.Minute))
	if len(f.Resolved("sbx-c")) != 0 {
		t.Fatal("a readmitted address outlived its grace")
	}
}

func TestResolverKeepsAnAnswerForItsTTL(t *testing.T) {
	server, seen := upstream(t)
	r := &Resolver{Upstream: []string{server}}
	for range 3 {
		addrs, err := r.Lookup(context.Background(), "api.example.com")
		if err != nil || !slices.Equal(addrs, []netip.Addr{netip.MustParseAddr("203.0.113.7")}) {
			t.Fatalf("resolved %v, %v", addrs, err)
		}
	}
	if seen.Load() != 1 {
		t.Fatalf("asked upstream %d times", seen.Load())
	}
	r.entries["api.example.com"].until = time.Now().Add(-time.Second)
	if _, err := r.Lookup(context.Background(), "api.example.com"); err != nil || seen.Load() != 2 {
		t.Fatalf("an expired answer: %v after %d queries", err, seen.Load())
	}
}

func TestLogKeepsEachAttemptUntilAGuestIsBusy(t *testing.T) {
	at := time.UnixMilli(1_800_000_000_000)
	l := &Log{now: func() time.Time { return at }}
	dst := netip.MustParseAddr("203.0.113.7")
	connect := func(port int) {
		l.Record("sbx-a", protocol.EgressRecord{Kind: protocol.EgressConnection, Port: port, Protocol: "tcp", Verdict: protocol.EgressDenied}, dst)
	}
	resolve := func() {
		l.Record("sbx-a", protocol.EgressRecord{Kind: protocol.EgressDNS, Host: "a.test", Verdict: protocol.EgressDenied}, netip.Addr{})
	}
	// Connections a millisecond apart are two records. The A and AAAA
	// questions of one lookup are one, and a lookup a second later another.
	connect(443)
	resolve()
	at = at.Add(time.Millisecond)
	connect(443)
	resolve()
	at = at.Add(time.Second)
	resolve()
	byNS, dropped := l.Drain()
	var counts []int64
	for _, r := range byNS["sbx-a"] {
		counts = append(counts, r.Count)
	}
	if len(dropped) != 0 || !slices.Equal(counts, []int64{1, 2, 1, 1}) {
		t.Fatalf("drained %v, dropped %v", byNS, dropped)
	}

	// A busy guest's repeats are summed, leaving room for a new destination.
	for range 5000 {
		at = at.Add(time.Millisecond)
		connect(443)
	}
	connect(80)
	byNS, dropped = l.Drain()
	total := int64(0)
	for _, r := range byNS["sbx-a"] {
		total += r.Count
	}
	records := byNS["sbx-a"]
	if len(dropped) != 0 || len(records) != MaxSandboxLogSingles+1 || total != 5001 || records[len(records)-1].Port != 80 {
		t.Fatalf("%d records of %d attempts, dropped %v", len(records), total, dropped)
	}
	if last := records[len(records)-2]; last.LastSeenMs != at.UnixMilli() {
		t.Fatalf("the summed record ends at %d, want %d", last.LastSeenMs, at.UnixMilli())
	}
}

func TestLogMergesWhatAnotherDrained(t *testing.T) {
	at := time.UnixMilli(1_800_000_000_000)
	proxy, l := &Log{now: func() time.Time { return at }}, &Log{}
	connect := func(host string) {
		proxy.Record("sbx-a", protocol.EgressRecord{Kind: protocol.EgressConnection, Host: host, Port: 443, Protocol: "tcp", Verdict: protocol.EgressAllowed}, netip.MustParseAddr("203.0.113.7"))
	}
	// A busy guest, collected every 100 connections.
	for i := range 3000 {
		at = at.Add(time.Millisecond)
		connect("a.test")
		if i%100 == 99 {
			l.Merge(proxy.Drain())
		}
	}
	connect("b.test")
	records, _ := proxy.Drain()
	l.Merge(records, map[string]int64{"sbx-a": 2, "sbx-b": 1})
	byNS, dropped := l.Drain()
	total := int64(0)
	for _, r := range byNS["sbx-a"] {
		total += r.Count
	}
	got := byNS["sbx-a"]
	if len(got) != MaxSandboxLogSingles+1 || total != 3001 || got[len(got)-1].Host != "b.test" || got[0].Addr != "203.0.113.7" {
		t.Errorf("%d records of %d connections, the last %+v", len(got), total, got[len(got)-1])
	}
	if last := got[len(got)-2].LastSeenMs; last != at.UnixMilli() {
		t.Errorf("the summed record ends at %d, want %d", last, at.UnixMilli())
	}
	if dropped["sbx-a"] != 2 || dropped["sbx-b"] != 1 {
		t.Errorf("dropped %v", dropped)
	}
}

func TestLogBoundsItsRecords(t *testing.T) {
	l := &Log{}
	lookup := func(ns string, i int) {
		l.Record(ns, protocol.EgressRecord{Kind: protocol.EgressDNS, Host: fmt.Sprintf("h%d.test", i), Verdict: protocol.EgressDenied}, netip.Addr{})
	}
	lookup("sbx-a", 0)
	if byNS, _ := l.Drain(); len(byNS["sbx-a"]) != 1 {
		t.Fatalf("drained %v", byNS)
	}
	if again, _ := l.Drain(); len(again) != 0 {
		t.Fatalf("a drain starts over, got %v", again)
	}
	// The node's bound, reached by many sandboxes under their own.
	for i := range MaxLogRecords + 5 {
		lookup(fmt.Sprintf("sbx-%d", i%(2*MaxLogRecords/MaxSandboxLogRecords)), i)
	}
	byNS, dropped := l.Drain()
	kept, lost := 0, int64(0)
	for _, records := range byNS {
		kept += len(records)
	}
	for _, n := range dropped {
		lost += n
	}
	if kept != MaxLogRecords || lost != 5 {
		t.Fatalf("kept %d, dropped %d, want %d and 5", kept, lost, MaxLogRecords)
	}
}

func TestAFloodingGuestDropsOnlyItsOwnRecords(t *testing.T) {
	traffic := &Log{}
	f := &Filter{Rules: &fakeRules{}, Log: slog.Default(), Traffic: traffic}
	ctx := context.Background()
	flooder, neighbor := netip.MustParseAddr("172.31.0.22"), netip.MustParseAddr("172.31.0.26")
	none, _ := Parse(&protocol.Egress{})
	f.Register(flooder, "sbx-flooder", none, nil)
	f.Register(neighbor, "sbx-neighbor", none, nil)
	for i := range MaxLogRecords {
		_ = f.answer(ctx, flooder, query(t, fmt.Sprintf("h%d.test.", i)), "udp")
	}
	// A name already held still counts past the bound.
	_ = f.answer(ctx, flooder, query(t, "h0.test."), "udp")
	_ = f.answer(ctx, neighbor, query(t, "evil.example.com."), "udp")
	byNS, dropped := traffic.Drain()
	if len(byNS["sbx-neighbor"]) != 1 || dropped["sbx-neighbor"] != 0 {
		t.Fatalf("neighbor kept %v, dropped %d", byNS["sbx-neighbor"], dropped["sbx-neighbor"])
	}
	if len(byNS["sbx-flooder"]) != MaxSandboxLogRecords || dropped["sbx-flooder"] != MaxLogRecords-MaxSandboxLogRecords {
		t.Fatalf("flooder kept %d, dropped %d", len(byNS["sbx-flooder"]), dropped["sbx-flooder"])
	}
}
