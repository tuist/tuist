package network

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net/netip"
	"strings"
	"testing"

	"github.com/tuist/tuist/infra/sandboxd/internal/egress"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

func TestSlotAddresses(t *testing.T) {
	cases := []struct {
		slot   int
		pod    string
		netns  string
		prefix string
	}{
		{0, "172.31.0.1", "172.31.0.2", "172.31.0.0/30"},
		{1, "172.31.0.5", "172.31.0.6", "172.31.0.4/30"},
		{63, "172.31.0.253", "172.31.0.254", "172.31.0.252/30"},
		{64, "172.31.1.1", "172.31.1.2", "172.31.1.0/30"},
		{MaxSlots - 1, "172.31.255.253", "172.31.255.254", "172.31.255.252/30"},
	}
	for _, c := range cases {
		got, err := SlotAddresses(c.slot)
		if err != nil {
			t.Fatalf("slot %d: %v", c.slot, err)
		}
		if got.Pod.String() != c.pod || got.Netns.String() != c.netns || got.Prefix.String() != c.prefix {
			t.Fatalf("slot %d: got %+v", c.slot, got)
		}
		if got.PodCIDR() != c.pod+"/30" {
			t.Fatalf("slot %d: pod cidr %s", c.slot, got.PodCIDR())
		}
	}
	if _, err := SlotAddresses(MaxSlots); err == nil {
		t.Fatal("expected out of range error")
	}
	if _, err := SlotAddresses(-1); err == nil {
		t.Fatal("expected out of range error")
	}
}

func TestNames(t *testing.T) {
	if got := NamespaceName("0123456789abcdef"); got != "sbx-0123456789ab" {
		t.Fatalf("got %q", got)
	}
	if got := NamespaceName("short"); got != "sbx-short" {
		t.Fatalf("got %q", got)
	}
	if got := VethHostName(7); got != "vh7" {
		t.Fatalf("got %q", got)
	}
	a := BuildNamespaceName("tmpl-default-sha-1-2x4096")
	b := BuildNamespaceName("tmpl-default-sha-1-4x8192")
	if a == b || !strings.HasPrefix(a, "sbx-tmpl-") || len(a) != len("sbx-tmpl-")+8 {
		t.Fatalf("build namespace names %q %q", a, b)
	}
}

func TestSlots(t *testing.T) {
	s := NewSlots(3)
	a, _ := s.Allocate()
	b, _ := s.Allocate()
	if a != 0 || b != 1 {
		t.Fatalf("allocated %d %d", a, b)
	}
	if err := s.Reserve(1); err == nil {
		t.Fatal("expected reserve of used slot to fail")
	}
	if err := s.Reserve(2); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Allocate(); !errors.Is(err, ErrNoFreeSlot) {
		t.Fatalf("expected no free slot, got %v", err)
	}
	s.Release(0)
	c, _ := s.Allocate()
	if c != 0 {
		t.Fatalf("expected released slot reused, got %d", c)
	}
	if s.InUse() != 3 {
		t.Fatalf("in use %d", s.InUse())
	}
}

type fakeProxy struct{ calls []string }

func (p *fakeProxy) Set(ns string, policy *protocol.Egress) error {
	p.calls = append(p.calls, fmt.Sprintf("set %s open=%v", ns, policy == nil))
	return nil
}

func (p *fakeProxy) Remove(ns string) { p.calls = append(p.calls, "remove "+ns) }

type fakeRunner struct {
	calls  []string
	fail   map[string]string // command substring -> output (returned as failure)
	exists map[string]bool
	// chains are the chains `-S` lists, by name; iptables-restore
	// declares them.
	chains map[string]string
	// restores are iptables-restore inputs; one holding failRestore fails.
	restores    []string
	failRestore string
}

func (f *fakeRunner) runInput(ctx context.Context, input []byte, name string, args ...string) ([]byte, error) {
	f.calls = append(f.calls, name+" "+strings.Join(args, " "))
	if f.failRestore != "" && strings.Contains(string(input), f.failRestore) {
		return []byte("iptables-restore: line 9 failed"), errors.New("exit status 1")
	}
	f.restores = append(f.restores, string(input))
	if f.chains == nil {
		f.chains = map[string]string{}
	}
	for _, line := range strings.Split(string(input), "\n") {
		if chain, ok := strings.CutPrefix(line, ":"); ok {
			name, _, _ := strings.Cut(chain, " ")
			f.chains[name] = "-N " + name + "\n"
		}
	}
	return nil, nil
}

func (f *fakeRunner) run(ctx context.Context, name string, args ...string) ([]byte, error) {
	line := name + " " + strings.Join(args, " ")
	f.calls = append(f.calls, line)
	if i := strings.Index(line, " -S "); i >= 0 {
		if listing, ok := f.chains[line[i+len(" -S "):]]; ok {
			return []byte(listing), nil
		}
		return []byte("iptables: No chain/target/match by that name."), errors.New("exit status 1")
	}
	for needle, out := range f.fail {
		if strings.Contains(line, needle) {
			return []byte(out), errors.New("exit status 1")
		}
	}
	// iptables -C fails until the matching -A was seen.
	if strings.Contains(line, "iptables") && strings.Contains(line, " -C ") {
		key := strings.Replace(line, " -C ", " -A ", 1)
		if !f.exists[key] {
			return []byte("iptables: Bad rule (does a matching rule exist in that chain?)."), errors.New("exit status 1")
		}
	}
	if strings.Contains(line, " -A ") || strings.Contains(line, " -I ") {
		key := line
		if i := strings.Index(line, " -I "); i >= 0 {
			// "-I CHAIN 1 rule" is remembered as "-A CHAIN rule" so -C finds it.
			rest := line[i+len(" -I "):]
			chain, rule, _ := strings.Cut(rest, " ")
			rule = strings.TrimPrefix(rule, "1 ")
			key = line[:i] + " -A " + chain + " " + rule
		}
		if f.exists == nil {
			f.exists = map[string]bool{}
		}
		f.exists[key] = true
	}
	if line == "ip -o route show default" {
		return []byte("default via 10.0.1.1 dev eth0 \n"), nil
	}
	return nil, nil
}

func TestSetupIsIdempotentAndUsesSlotAddresses(t *testing.T) {
	f := &fakeRunner{fail: map[string]string{"ip netns add sbx-abc": "Cannot create namespace file \"/var/run/netns/sbx-abc\": File exists"}}
	m := &Manager{Run: f.run, Log: slog.Default(), UIDBase: 10000}
	if err := m.Setup(context.Background(), "sbx-abc", 5); err != nil {
		t.Fatal(err)
	}
	joined := strings.Join(f.calls, "\n")
	for _, want := range []string{
		// The slot's jailed Firecracker (uid 10005) must own the tap.
		"ip -n sbx-abc tuntap add name tap0 mode tap user 10005\n",
		"ip -n sbx-abc addr replace 10.0.0.1/30 dev tap0",
		"ip link add name vh5 type veth peer name veth0 netns sbx-abc",
		"ip addr replace 172.31.0.21/30 dev vh5",
		"ip -n sbx-abc addr replace 172.31.0.22/30 dev veth0",
		"ip -n sbx-abc route replace default via 172.31.0.21",
		"ip netns exec sbx-abc sysctl -w net.ipv4.ip_forward=1",
		"ip netns exec sbx-abc iptables -w 5 -t nat -A POSTROUTING -s 10.0.0.0/30 -o veth0 -j MASQUERADE",
		"ip netns exec sbx-abc iptables -w 5 -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu",
	} {
		if !strings.Contains(joined, want) {
			t.Fatalf("missing %q in:\n%s", want, joined)
		}
	}
	before := len(f.calls)
	if err := m.Setup(context.Background(), "sbx-abc", 5); err != nil {
		t.Fatal(err)
	}
	second := strings.Join(f.calls[before:], "\n")
	if strings.Contains(second, "-A POSTROUTING") {
		t.Fatalf("second setup re-added nat rule:\n%s", second)
	}
}

func TestSetupSurfacesRealFailures(t *testing.T) {
	f := &fakeRunner{fail: map[string]string{"ip link add name vh0": "RTNETLINK answers: Operation not permitted"}}
	m := &Manager{Run: f.run, Log: slog.Default()}
	err := m.Setup(context.Background(), "sbx-x", 0)
	if err == nil || !strings.Contains(err.Error(), "Operation not permitted") {
		t.Fatalf("expected failure, got %v", err)
	}
}

func TestTeardownToleratesAbsence(t *testing.T) {
	f := &fakeRunner{fail: map[string]string{
		"ip netns del sbx-x": "Cannot remove namespace file \"/var/run/netns/sbx-x\": No such file or directory",
		"ip link del vh3":    "Cannot find device \"vh3\"",
	}}
	m := &Manager{Run: f.run, Log: slog.Default()}
	if err := m.Teardown(context.Background(), "sbx-x", 3); err != nil {
		t.Fatal(err)
	}
}

func TestEnsurePodNATRunsOnce(t *testing.T) {
	f := &fakeRunner{}
	m := &Manager{Run: f.run, Log: slog.Default()}
	if err := m.EnsurePodNAT(context.Background()); err != nil {
		t.Fatal(err)
	}
	if err := m.EnsurePodNAT(context.Background()); err != nil {
		t.Fatal(err)
	}
	joined := strings.Join(f.calls, "\n")
	if strings.Count(joined, "-A POSTROUTING -s 172.31.0.0/16 -o eth0 -j MASQUERADE") != 1 {
		t.Fatalf("expected one masquerade install:\n%s", joined)
	}
	if !strings.Contains(joined, "sysctl -w net.ipv4.ip_forward=1") {
		t.Fatalf("missing ip_forward:\n%s", joined)
	}
}

func TestEnsurePodNATFencesGuestsOffTheDaemon(t *testing.T) {
	f := &fakeRunner{}
	m := &Manager{Run: f.run, Log: slog.Default()}
	if err := m.EnsurePodNAT(context.Background()); err != nil {
		t.Fatal(err)
	}
	if err := m.EnsurePodNAT(context.Background()); err != nil {
		t.Fatal(err)
	}
	joined := strings.Join(f.calls, "\n")
	for _, want := range []string{
		"iptables -w 5 -t filter -I INPUT 1 -s 172.31.0.0/16 -j DROP",
		"iptables -w 5 -t filter -I FORWARD 1 -s 172.31.0.0/16 -d 172.31.0.0/16 -j DROP",
	} {
		if strings.Count(joined, want) != 1 {
			t.Fatalf("expected exactly one %q:\n%s", want, joined)
		}
	}
	drop := strings.Index(joined, "-I FORWARD 1 -s 172.31.0.0/16 -d 172.31.0.0/16 -j DROP")
	accept := strings.Index(joined, "-A FORWARD -s 172.31.0.0/16 -j ACCEPT")
	if drop < 0 || accept < 0 || drop > accept {
		t.Fatalf("the slot-to-slot drop must be installed before the forwarding accept:\n%s", joined)
	}
}

func TestEnsurePodNATKeepsGuestsOffTheDaemonOnlyPorts(t *testing.T) {
	f := &fakeRunner{}
	m := &Manager{
		Run: f.run, Log: slog.Default(),
		DaemonOnlyTCPPorts:  []int{3900, 8080},
		DaemonOnlyEndpoints: []netip.AddrPort{netip.MustParseAddrPort("10.96.12.34:80")},
	}
	if err := m.EnsurePodNAT(context.Background()); err != nil {
		t.Fatal(err)
	}
	joined := strings.Join(f.calls, "\n")
	accept := strings.Index(joined, "-A FORWARD -s 172.31.0.0/16 -j ACCEPT")
	for _, rule := range []string{
		"iptables -w 5 -t filter -I FORWARD 1 -s 172.31.0.0/16 -p tcp --dport 3900 -j DROP",
		"iptables -w 5 -t filter -I FORWARD 1 -s 172.31.0.0/16 -p tcp --dport 8080 -j DROP",
		"iptables -w 5 -t filter -I FORWARD 1 -s 172.31.0.0/16 -d 10.96.12.34 -p tcp --dport 80 -j DROP",
	} {
		drop := strings.Index(joined, rule)
		if drop < 0 || accept < 0 || drop > accept {
			t.Fatalf("%q must be installed before the forwarding accept:\n%s", rule, joined)
		}
	}

	f = &fakeRunner{}
	m = &Manager{Run: f.run, Log: slog.Default()}
	if err := m.EnsurePodNAT(context.Background()); err != nil {
		t.Fatal(err)
	}
	if joined := strings.Join(f.calls, "\n"); strings.Contains(joined, "--dport") {
		t.Fatalf("no port is dropped without one configured:\n%s", joined)
	}
}

func TestParseNamespaceList(t *testing.T) {
	got := ParseNamespaceList("sbx-abc123 (id: 0)\ncni-1234\nsbx-tmpl-deadbeef (id: 2)\n\n")
	if len(got) != 2 || got[0] != "sbx-abc123" || got[1] != "sbx-tmpl-deadbeef" {
		t.Fatalf("got %v", got)
	}
}

func TestSetEgressRestrictsTheGuestAndSendsItsDNSToTheFilter(t *testing.T) {
	f := &fakeRunner{}
	filter := &egress.Filter{Log: slog.Default()}
	m := &Manager{Run: f.run, RunInput: f.runInput, Log: slog.Default(), DNSFilter: filter, WebProxy: &fakeProxy{}, DNSFilterPort: 10053}
	policy := &protocol.Egress{CIDRs: []string{"203.0.113.0/24"}, Domains: []string{"api.example.com"}}
	if err := m.SetEgress(context.Background(), "sbx-abc", 5, policy, nil); err != nil {
		t.Fatal(err)
	}
	nflog := "-m limit --limit 20/second --limit-burst 100 -j NFLOG --nflog-group 37 --nflog-prefix "
	want := strings.Join([]string{
		"*nat",
		":SBX-EGRESS-WEB - [0:0]",
		"-F SBX-EGRESS-WEB",
		"-A SBX-EGRESS-WEB -d 203.0.113.0/24 -j RETURN",
		"-A SBX-EGRESS-WEB -p tcp --dport 443 -j REDIRECT --to-ports 10443",
		"-A SBX-EGRESS-WEB -p tcp --dport 80 -j REDIRECT --to-ports 10080",
		"COMMIT",
		"*filter",
		":SBX-EGRESS - [0:0]",
		":SBX-EGRESS-DNS - [0:0]",
		":SBX-EGRESS-OK - [0:0]",
		"-F SBX-EGRESS",
		"-F SBX-EGRESS-DNS",
		"-F SBX-EGRESS-OK",
		"-A SBX-EGRESS -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT",
		"-A SBX-EGRESS -d 172.31.0.21/32 -p udp --dport 10053 -j ACCEPT",
		"-A SBX-EGRESS -d 172.31.0.21/32 -p tcp --dport 10053 -j ACCEPT",
		"-A SBX-EGRESS -d 203.0.113.0/24 -j SBX-EGRESS-OK",
		"-A SBX-EGRESS -j SBX-EGRESS-DNS",
		"-A SBX-EGRESS " + nflog + "denied --nflog-range 64",
		"-A SBX-EGRESS -j REJECT --reject-with icmp-admin-prohibited",
		"-A SBX-EGRESS-OK " + nflog + "allowed --nflog-range 64",
		"-A SBX-EGRESS-OK -j ACCEPT",
		"COMMIT",
		"",
	}, "\n")
	if len(f.restores) != 1 || f.restores[0] != want {
		t.Fatalf("restored:\n%s\nwant:\n%s", strings.Join(f.restores, "\n---\n"), want)
	}
	in := "ip netns exec sbx-abc iptables -w 5 -t "
	wantAppends := []string{
		in + "nat -A PREROUTING -i tap0 -p udp --dport 53 -j DNAT --to-destination 172.31.0.21:10053",
		in + "nat -A PREROUTING -i tap0 -p tcp --dport 53 -j DNAT --to-destination 172.31.0.21:10053",
		in + "nat -A PREROUTING -i tap0 -p tcp -j SBX-EGRESS-WEB",
		in + "filter -A FORWARD -i tap0 -j SBX-EGRESS",
	}
	var appends []string
	for _, call := range f.calls {
		if strings.Contains(call, " -A ") {
			appends = append(appends, call)
		}
	}
	if strings.Join(appends, "\n") != strings.Join(wantAppends, "\n") {
		t.Fatalf("rules, in order:\n%s\nwant:\n%s", strings.Join(appends, "\n"), strings.Join(wantAppends, "\n"))
	}

	// Again, as after a daemon restart: the namespace kept its chains, so
	// only the filter learns of the sandbox again, with what they admit.
	f.chains[EgressDNSChain] = "-N SBX-EGRESS-DNS\n-A SBX-EGRESS-DNS -d 198.51.100.4/32 -j SBX-EGRESS-OK\n"
	f.restores = nil
	m.DNSFilter = &egress.Filter{Log: slog.Default()}
	if err := m.SetEgress(context.Background(), "sbx-abc", 5, policy, nil); err != nil {
		t.Fatal(err)
	}
	if len(f.restores) != 0 {
		t.Fatalf("rebuilt a namespace that had its policy: %v", f.restores)
	}
	parsed, _ := egress.Parse(policy)
	if kept := m.DNSFilter.Replace("sbx-abc", parsed); len(kept) != 0 {
		t.Fatalf("kept %v: an address adopted without its name is dropped on a change", kept)
	}

	if err := m.Admit(context.Background(), "sbx-abc", netip.MustParseAddr("198.51.100.4")); err != nil {
		t.Fatal(err)
	}
	if last := f.calls[len(f.calls)-1]; last != in+"filter -A SBX-EGRESS-DNS -d 198.51.100.4/32 -j SBX-EGRESS-OK" {
		t.Fatalf("admit ran %q", last)
	}
}

func TestSetEgressReadmitsWhatAResumedGuestResolvedFromNamesStillAllowed(t *testing.T) {
	f := &fakeRunner{}
	m := &Manager{Run: f.run, RunInput: f.runInput, Log: slog.Default(), DNSFilter: &egress.Filter{Log: slog.Default()}, WebProxy: &fakeProxy{}, DNSFilterPort: 10053}
	still, dropped, site := netip.MustParseAddr("198.51.100.4"), netip.MustParseAddr("198.51.100.5"), netip.MustParseAddr("198.51.100.6")
	resolved := map[netip.Addr]string{still: "cache.svc.cluster.local", dropped: "old.svc.cluster.local", site: "site.example.com"}
	if err := m.SetEgress(context.Background(), "sbx-abc", 5, &protocol.Egress{Domains: []string{"cache.svc.cluster.local", "site.example.com"}}, resolved); err != nil {
		t.Fatal(err)
	}
	if len(f.restores) != 1 || !strings.Contains(f.restores[0], "-A SBX-EGRESS-DNS -d 198.51.100.4/32 -j SBX-EGRESS-OK\n") {
		t.Fatalf("the guest cannot reach what it resolved before its pause:\n%v", f.restores)
	}
	if strings.Contains(f.restores[0], "198.51.100.6") {
		t.Fatalf("opened a site's address, which other sites may share:\n%v", f.restores)
	}
	if strings.Contains(f.restores[0], "198.51.100.5") {
		t.Fatalf("readmitted a name the policy dropped while the guest was paused:\n%v", f.restores)
	}
	// The next pause finds it again.
	if got := m.ResolvedEgress("sbx-abc"); len(got) != 1 || got[still] != "cache.svc.cluster.local" {
		t.Fatalf("resolved %v", got)
	}
}

func TestSetEgressRebuildsChainsFromBeforeTheWebProxy(t *testing.T) {
	f := &fakeRunner{
		exists: map[string]bool{"ip netns exec sbx-abc iptables -w 5 -t filter -A FORWARD -i tap0 -j SBX-EGRESS": true},
		chains: map[string]string{
			EgressChain:      "-N SBX-EGRESS\n",
			EgressDNSChain:   "-N SBX-EGRESS-DNS\n-A SBX-EGRESS-DNS -d 198.51.100.4/32 -j SBX-EGRESS-OK\n",
			EgressAllowChain: "-N SBX-EGRESS-OK\n",
		},
	}
	proxy := &fakeProxy{}
	m := &Manager{Run: f.run, RunInput: f.runInput, Log: slog.Default(), DNSFilter: &egress.Filter{Log: slog.Default()}, WebProxy: proxy, DNSFilterPort: 10053}
	if err := m.SetEgress(context.Background(), "sbx-abc", 5, &protocol.Egress{Domains: []string{"api.example.com"}}, nil); err != nil {
		t.Fatal(err)
	}
	// Those chains opened a site's addresses to every site on them.
	if len(f.restores) != 1 || strings.Contains(f.restores[0], "198.51.100.4") {
		t.Fatalf("restored %v; a site's address must go", f.restores)
	}
	joined := strings.Join(f.calls, "\n")
	if !strings.Contains(joined, "nat -A PREROUTING -i tap0 -p tcp -j SBX-EGRESS-WEB") || strings.Contains(joined, "-A FORWARD") {
		t.Fatalf("want the web's jump added and the other left:\n%s", joined)
	}
	if len(proxy.calls) != 1 {
		t.Fatalf("the proxy heard %v", proxy.calls)
	}
}

func TestSetEgressBuildsUnloggedChainsOnANodeWithoutNFLOG(t *testing.T) {
	f := &fakeRunner{failRestore: "NFLOG"}
	m := &Manager{Run: f.run, RunInput: f.runInput, Log: slog.Default(), DNSFilter: &egress.Filter{Log: slog.Default()}, WebProxy: &fakeProxy{}, DNSFilterPort: 10053, Traffic: &egress.Log{}}
	if err := m.SetEgress(context.Background(), "sbx-abc", 5, &protocol.Egress{}, nil); err != nil {
		t.Fatal(err)
	}
	if len(f.restores) != 1 || strings.Contains(f.restores[0], "NFLOG") || !m.nflogOff.Load() {
		t.Fatalf("restored %v, nflog off %v", f.restores, m.nflogOff.Load())
	}
	// A failure the log did not cause is the policy's, and leaves logging
	// on for the next sandbox.
	f = &fakeRunner{failRestore: "COMMIT"}
	m = &Manager{Run: f.run, RunInput: f.runInput, Log: slog.Default(), DNSFilter: &egress.Filter{Log: slog.Default()}, WebProxy: &fakeProxy{}, DNSFilterPort: 10053}
	if err := m.SetEgress(context.Background(), "sbx-abc", 5, &protocol.Egress{}, nil); err == nil || m.nflogOff.Load() {
		t.Fatalf("err %v, nflog off %v", err, m.nflogOff.Load())
	}
	for _, call := range f.calls {
		if strings.Contains(call, "-A FORWARD") {
			t.Fatalf("restricted a guest whose chains failed: %s", call)
		}
	}
}

func TestChangeEgressSwapsTheChainsOrOpensTheGuest(t *testing.T) {
	f := &fakeRunner{}
	m := &Manager{Run: f.run, RunInput: f.runInput, Log: slog.Default(), DNSFilter: &egress.Filter{Log: slog.Default()}, WebProxy: &fakeProxy{}, DNSFilterPort: 10053}
	ctx := context.Background()
	if err := m.SetEgress(ctx, "sbx-abc", 5, &protocol.Egress{Domains: []string{"api.example.com"}}, nil); err != nil {
		t.Fatal(err)
	}
	f.restores, f.calls = nil, nil
	if err := m.ChangeEgress(ctx, "sbx-abc", 5, &protocol.Egress{CIDRs: []string{"198.51.100.0/24"}, Mode: "observe"}); err != nil {
		t.Fatal(err)
	}
	if len(f.restores) != 1 || !strings.Contains(f.restores[0], "--nflog-prefix observed --nflog-range 64\n-A SBX-EGRESS -j ACCEPT\n") ||
		!strings.Contains(f.restores[0], "-A SBX-EGRESS -d 198.51.100.0/24 -j SBX-EGRESS-OK\n") || strings.Contains(f.restores[0], "REJECT") {
		t.Fatalf("observe mode restored %v", f.restores)
	}
	for _, call := range f.calls {
		if strings.Contains(call, " -A ") || strings.Contains(call, " -D ") {
			t.Fatalf("a change touched more than the chains: %s", call)
		}
	}

	f.calls = nil
	if err := m.ChangeEgress(ctx, "sbx-abc", 5, nil); err != nil {
		t.Fatal(err)
	}
	in := "ip netns exec sbx-abc iptables -w 5 -t "
	want := []string{
		in + "filter -D FORWARD -i tap0 -j SBX-EGRESS",
		in + "nat -D PREROUTING -i tap0 -p tcp -j SBX-EGRESS-WEB",
		in + "nat -D PREROUTING -i tap0 -p udp --dport 53 -j DNAT --to-destination 172.31.0.21:10053",
		in + "nat -D PREROUTING -i tap0 -p tcp --dport 53 -j DNAT --to-destination 172.31.0.21:10053",
	}
	for i, call := range want {
		if i >= len(f.calls) || f.calls[i] != call {
			t.Fatalf("opening ran, first:\n%s\nwant first:\n%s", strings.Join(f.calls, "\n"), strings.Join(want, "\n"))
		}
	}
	if !strings.Contains(strings.Join(f.calls, "\n"), in+"filter -X SBX-EGRESS-OK") {
		t.Fatalf("left the chains behind:\n%s", strings.Join(f.calls, "\n"))
	}
	if got := m.DNSFilter.NameOf("sbx-abc", netip.MustParseAddr("198.51.100.1")); got != "" {
		t.Fatal("an opened sandbox is still registered")
	}
}

func TestSetEgressWithoutAPolicyOrAFilter(t *testing.T) {
	f := &fakeRunner{}
	m := &Manager{Run: f.run, Log: slog.Default()}
	if err := m.SetEgress(context.Background(), "sbx-abc", 5, nil, nil); err != nil || len(f.calls) != 0 {
		t.Fatalf("an open sandbox ran %v (%v)", f.calls, err)
	}
	if err := m.SetEgress(context.Background(), "sbx-abc", 5, &protocol.Egress{}, nil); !errors.Is(err, ErrEgressUnsupported) {
		t.Fatalf("a node without the filter accepted a policy: %v", err)
	}
}

func TestEnsurePodNATLetsGuestsReachOnlyTheDNSFilter(t *testing.T) {
	f := &fakeRunner{}
	m := &Manager{Run: f.run, Log: slog.Default(), DNSFilter: &egress.Filter{}, DNSFilterPort: 10053}
	if err := m.EnsurePodNAT(context.Background()); err != nil {
		t.Fatal(err)
	}
	joined := strings.Join(f.calls, "\n")
	drop := strings.Index(joined, "-I INPUT 1 -s 172.31.0.0/16 -j DROP")
	accept := strings.Index(joined, "-I INPUT 1 -s 172.31.0.0/16 -p udp --dport 10053 -j ACCEPT")
	if drop < 0 || accept < drop {
		t.Fatalf("the filter's accept must be inserted after, so ahead of, the drop:\n%s", joined)
	}
}
