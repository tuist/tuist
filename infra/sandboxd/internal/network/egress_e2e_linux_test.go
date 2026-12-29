package network

import (
	"bufio"
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/vishvananda/netns"
	"golang.org/x/net/dns/dnsmessage"
	"golang.org/x/sys/unix"

	"github.com/tuist/tuist/infra/sandboxd/internal/egress"
	"github.com/tuist/tuist/infra/sandboxd/internal/egressproxy"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

// The world's hosts. Every site shares one address, as sites behind one CDN
// do, so only its name tells what a guest reaches.
const (
	sharedAddr     = "198.51.100.10"
	daemonOnlyAddr = "198.51.100.11"
	cacheAddr      = "198.51.100.12"
	silentAddr     = "198.51.100.99" // Nothing answers there.
	worldDNS       = "198.51.100.53"
)

var worldNames = map[string]string{
	"allowed.example": sharedAddr, "other.example": sharedAddr, "cache.svc.cluster.local": cacheAddr,
	"daemon.example": daemonOnlyAddr, "gateway.example": egressproxy.ListenAddr, "loopback.example": "127.0.0.1",
	"silent.example": silentAddr,
}

// egressWorld is a restricted sandbox's network as on a node, with a veth
// for the guest's tap: guest, sandbox namespace, pod (this process) and
// world.
type egressWorld struct {
	m      *Manager
	ns     string
	guest  netns.NsHandle
	socket string
	proxy  *net.UnixListener
}

// The test rewires the network namespace it runs in, so run it in its own:
//
//	go test -c ./internal/network && sudo unshare -n env EGRESS_E2E=1 ./network.test -test.run EndToEnd
func newEgressWorld(t testing.TB) *egressWorld {
	t.Helper()
	if os.Getenv("EGRESS_E2E") != "1" {
		t.Skip("needs root and a network namespace of its own (EGRESS_E2E=1)")
	}
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	id := fmt.Sprint(os.Getpid())
	world, guest, ns := "egw-"+id, "egg-"+id, "sbx-e2e-"+id
	sh := func(line string) {
		t.Helper()
		args := strings.Fields(line)
		if out, err := exec.Command(args[0], args[1:]...).CombinedOutput(); err != nil {
			t.Fatalf("%s: %v: %s", line, err, out)
		}
	}
	for _, name := range []string{world, guest} {
		sh("ip netns add " + name)
		t.Cleanup(func() { _ = exec.Command("ip", "netns", "del", name).Run() })
	}
	sh("ip link set lo up")
	sh("ip link add eth0 type veth peer name eth0 netns " + world)
	sh("ip addr add 198.51.100.1/24 dev eth0")
	sh("ip link set eth0 up")
	for _, addr := range []string{sharedAddr, daemonOnlyAddr, cacheAddr, worldDNS} {
		sh("ip -n " + world + " addr add " + addr + "/24 dev eth0")
	}
	sh("ip -n " + world + " link set eth0 up")
	t.Cleanup(func() { _ = exec.Command("ip", "link", "del", "eth0").Run() })

	e := &egressWorld{ns: ns, socket: filepath.Join(t.TempDir(), "egress.sock")}
	var err error
	if e.guest, err = netns.GetFromName(guest); err != nil {
		t.Fatal(err)
	}
	worldHandle, err := netns.GetFromName(world)
	if err != nil {
		t.Fatal(err)
	}
	inNetns(worldHandle, func() { serveWorld(t) })

	log := slog.New(slog.NewTextHandler(os.Stderr, &slog.HandlerOptions{Level: slog.LevelWarn}))
	traffic := &egress.Log{}
	run := func(ctx context.Context, name string, args ...string) ([]byte, error) {
		// A veth to the guest's namespace stands in for its VM's tap.
		if slices.Contains(args, "tuntap") {
			args = strings.Fields("-n " + ns + " link add " + TapName + " type veth peer name eth0 netns " + guest)
		}
		// Every link here has one MTU, and some test kernels cannot clamp.
		if slices.Contains(args, "TCPMSS") {
			return nil, nil
		}
		return ExecRunner(ctx, name, args...)
	}
	e.m = &Manager{Run: run, Log: log, PodInterface: "eth0", Traffic: traffic, DNSFilterPort: egress.DefaultPort}
	e.m.DNSFilter = &egress.Filter{Upstream: []string{worldDNS}, Rules: e.m, Log: log, Traffic: traffic}
	e.m.DaemonOnlyEndpoints = []netip.AddrPort{netip.MustParseAddrPort(daemonOnlyAddr + ":443")}
	go func() { _ = e.m.DNSFilter.Serve(ctx, fmt.Sprintf("0.0.0.0:%d", egress.DefaultPort)) }()
	e.startProxy(t, log)
	client := &egressproxy.Client{Socket: e.socket, Upstream: []string{worldDNS}, Log: log}
	e.m.WebProxy, traffic.Proxy = client, client.Drain
	go client.Watch(ctx)

	if err := e.m.EnsurePodNAT(ctx); err != nil {
		t.Fatal(err)
	}
	if err := e.m.Setup(ctx, ns, 5); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = e.m.Teardown(context.Background(), ns, 5) })
	sh("ip -n " + guest + " addr add " + GuestAddr + "/30 dev eth0")
	sh("ip -n " + guest + " link set eth0 up")
	sh("ip -n " + guest + " route add default via 10.0.0.1")
	return e
}

func (e *egressWorld) startProxy(t testing.TB, log *slog.Logger) {
	_ = os.Remove(e.socket)
	ln, err := net.ListenUnix("unix", &net.UnixAddr{Name: e.socket, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	e.proxy = ln
	go func() { _ = (&egressproxy.Server{Log: log}).Serve(ln) }()
	t.Cleanup(func() { _ = ln.Close() })
}

// inNetns runs f in handle, on a thread that ends with it.
func inNetns(handle netns.NsHandle, f func()) {
	done := make(chan struct{})
	go func() {
		defer close(done)
		runtime.LockOSThread()
		if err := netns.Set(handle); err != nil {
			panic(err)
		}
		f()
	}()
	<-done
}

// dial connects from the guest. The address goes in as it is, so nothing
// here resolves on another thread.
func (e *egressWorld) dial(network, addr string) (net.Conn, error) {
	var conn net.Conn
	var err error
	inNetns(e.guest, func() { conn, err = net.DialTimeout(network, addr, 2*time.Second) })
	return conn, err
}

// resolve asks for name from the guest, like its resolver would.
func (e *egressWorld) resolve(name string) (addrs []string) {
	conn, err := e.dial("udp", "1.1.1.1:53")
	if err != nil {
		return nil
	}
	defer conn.Close()
	query, _ := (&dnsmessage.Message{
		Header:    dnsmessage.Header{ID: 7, RecursionDesired: true},
		Questions: []dnsmessage.Question{{Name: dnsmessage.MustNewName(name + "."), Type: dnsmessage.TypeA, Class: dnsmessage.ClassINET}},
	}).Pack()
	_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
	_, _ = conn.Write(query)
	buf := make([]byte, 1500)
	n, err := conn.Read(buf)
	if err != nil {
		return nil
	}
	var answer dnsmessage.Message
	if answer.Unpack(buf[:n]) != nil {
		return nil
	}
	for _, r := range answer.Answers {
		if a, ok := r.Body.(*dnsmessage.AResource); ok {
			addrs = append(addrs, netip.AddrFrom4(a.A).String())
		}
	}
	return addrs
}

// https asks for site at addr, whatever site resolves to, and returns the
// host the world says it served.
func (e *egressWorld) https(site, addr string) (string, error) {
	conn, err := e.dial("tcp", addr+":443")
	if err != nil {
		return "", err
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(3 * time.Second))
	secure := tls.Client(conn, &tls.Config{ServerName: site, InsecureSkipVerify: true}) //nolint:gosec // The world's certificate is its own.
	return get(secure, site)
}

func get(conn net.Conn, host string) (string, error) {
	if _, err := fmt.Fprintf(conn, "GET / HTTP/1.1\r\nHost: %s\r\n\r\n", host); err != nil {
		return "", err
	}
	res, err := http.ReadResponse(bufio.NewReader(conn), nil)
	if err != nil {
		return "", err
	}
	defer res.Body.Close()
	body, err := io.ReadAll(res.Body)
	if res.StatusCode != http.StatusOK {
		return "", fmt.Errorf("status %d", res.StatusCode)
	}
	return string(body), err
}

func (e *egressWorld) http(hosts ...string) (served []string, err error) {
	conn, err := e.dial("tcp", sharedAddr+":80")
	if err != nil {
		return nil, err
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(3 * time.Second))
	for _, host := range hosts {
		got, err := get(conn, host)
		if err != nil {
			return served, err
		}
		served = append(served, got)
	}
	return served, nil
}

// banner is what the world's raw services greet with.
func (e *egressWorld) banner(addr string) error {
	conn, err := e.dial("tcp", addr)
	if err != nil {
		return err
	}
	defer conn.Close()
	return expectEcho(conn, "hello")
}

func expectEcho(conn net.Conn, text string) error {
	_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
	if _, err := io.WriteString(conn, text); err != nil {
		return err
	}
	buf := make([]byte, len(text))
	if _, err := io.ReadFull(conn, buf); err != nil {
		return err
	}
	if string(buf) != text {
		return fmt.Errorf("echoed %q", buf)
	}
	return nil
}

// serveWorld runs in the world's namespace, where its sockets stay.
func serveWorld(t testing.TB) {
	listen := func(addr string) net.Listener {
		ln, err := net.Listen("tcp", addr)
		if err != nil {
			panic(err)
		}
		t.Cleanup(func() { _ = ln.Close() })
		return ln
	}
	site := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { _, _ = io.WriteString(w, r.Host) })
	for _, addr := range []string{sharedAddr, daemonOnlyAddr} {
		secure := &httptest.Server{
			Listener: listen(addr + ":443"),
			Config:   &http.Server{Handler: site, ErrorLog: slog.NewLogLogger(slog.DiscardHandler, 0)}, //nolint:gosec // A test's.
		}
		secure.StartTLS()
		plain := listen(addr + ":80")
		go func() { _ = http.Serve(plain, site) }()
	}
	for _, addr := range []string{sharedAddr, cacheAddr} {
		ln := listen(addr + ":4000")
		go func() {
			for {
				conn, err := ln.Accept()
				if err != nil {
					return
				}
				go func() { _, _ = io.Copy(conn, conn); _ = conn.Close() }()
			}
		}()
	}
	quic, err := net.ListenPacket("udp", sharedAddr+":443")
	if err != nil {
		panic(err)
	}
	dns, err := net.ListenPacket("udp", worldDNS+":53")
	if err != nil {
		panic(err)
	}
	t.Cleanup(func() { _ = quic.Close(); _ = dns.Close() })
	go answerPackets(quic, func(p []byte) []byte { return p })
	go answerPackets(dns, func(p []byte) []byte {
		var msg dnsmessage.Message
		if msg.Unpack(p) != nil {
			return nil
		}
		msg.Response = true
		q := msg.Questions[0]
		if addr, ok := worldNames[strings.TrimSuffix(q.Name.String(), ".")]; ok && q.Type == dnsmessage.TypeA {
			msg.Answers = []dnsmessage.Resource{{
				Header: dnsmessage.ResourceHeader{Name: q.Name, Type: q.Type, Class: q.Class, TTL: 60},
				Body:   &dnsmessage.AResource{A: netip.MustParseAddr(addr).As4()},
			}}
		}
		out, _ := msg.Pack()
		return out
	})
}

func answerPackets(conn net.PacketConn, answer func([]byte) []byte) {
	buf := make([]byte, 4096)
	for {
		n, from, err := conn.ReadFrom(buf)
		if err != nil {
			return
		}
		_, _ = conn.WriteTo(answer(buf[:n]), from)
	}
}

func TestEgressEndToEnd(t *testing.T) {
	e := newEgressWorld(t)
	ctx := context.Background()
	refused := func(what string, err error) {
		t.Helper()
		if err == nil {
			t.Errorf("%s went through", what)
		}
	}
	reached := func(what string, err error) {
		t.Helper()
		if err != nil {
			t.Errorf("%s: %v", what, err)
		}
	}

	policy := &protocol.Egress{Domains: []string{
		"allowed.example", "cache.svc.cluster.local", "daemon.example", "gateway.example", "loopback.example",
	}}
	if err := e.m.SetEgress(ctx, e.ns, 5, policy, nil); err != nil {
		t.Fatal(err)
	}
	if got := e.resolve("allowed.example"); !slices.Equal(got, []string{sharedAddr}) {
		t.Fatalf("resolved %v", got)
	}
	if got := e.resolve("other.example"); got != nil {
		t.Errorf("resolved a refused name to %v", got)
	}

	got, err := e.https("allowed.example", sharedAddr)
	if err != nil || got != "allowed.example" {
		t.Fatalf("allowed site: %q, %v", got, err)
	}
	_, err = e.https("other.example", sharedAddr)
	refused("another site at an allowed site's address", err)
	if err == nil || !strings.Contains(err.Error(), "unrecognized name") {
		t.Errorf("the guest is told %v", err)
	}
	// The proxy picks the address, so the guest reaches the site it named
	// wherever it aims.
	got, err = e.https("allowed.example", "203.0.113.9")
	if err != nil || got != "allowed.example" {
		t.Errorf("allowed site at another address: %q, %v", got, err)
	}
	for _, site := range []string{"daemon.example", "gateway.example", "loopback.example"} {
		_, err = e.https(site, sharedAddr)
		refused("an allowed name for an address inside the node, "+site, err)
	}

	served, err := e.http("allowed.example", "allowed.example")
	if err != nil || len(served) != 2 {
		t.Errorf("plain HTTP: %v, %v", served, err)
	}
	served, err = e.http("allowed.example", "other.example")
	refused("a second request for another site", err)
	if len(served) != 1 {
		t.Errorf("served %v before the refusal", served)
	}

	refused("an allowed site's address on another port", e.banner(sharedAddr+":4000"))
	refused("the cache before its name is resolved", e.banner(cacheAddr+":4000"))
	e.resolve("cache.svc.cluster.local")
	reached("the cache", e.banner(cacheAddr+":4000"))
	if quic, err := e.dial("udp", sharedAddr+":443"); err == nil {
		refused("HTTP/3", expectEcho(quic, "hello"))
		_ = quic.Close()
	}

	// The log names the sites.
	records, _ := e.m.Traffic.Drain()
	var verdicts []string
	for _, r := range records[e.ns] {
		if r.Kind == protocol.EgressConnection && r.Port == 443 {
			verdicts = append(verdicts, r.Host+" "+r.Verdict)
		}
	}
	for _, want := range []string{"allowed.example allowed", "other.example denied"} {
		if !slices.Contains(verdicts, want) {
			t.Errorf("no %q in the log: %v", want, verdicts)
		}
	}

	// A change ends what it no longer allows and keeps the rest.
	hold := func(site string) *tls.Conn {
		conn, err := e.dial("tcp", sharedAddr+":443")
		if err != nil {
			t.Fatal(err)
		}
		secure := tls.Client(conn, &tls.Config{ServerName: site, InsecureSkipVerify: true}) //nolint:gosec // As above.
		if _, err := get(secure, site); err != nil {
			t.Fatal(err)
		}
		return secure
	}
	kept := hold("allowed.example")
	if err := e.m.ChangeEgress(ctx, e.ns, 5, &protocol.Egress{Domains: []string{"*.example"}}); err != nil {
		t.Fatal(err)
	}
	ended := hold("other.example")
	if err := e.m.ChangeEgress(ctx, e.ns, 5, &protocol.Egress{Domains: []string{"allowed.example"}, CIDRs: []string{"192.0.2.0/24"}}); err != nil {
		t.Fatal(err)
	}
	_, err = get(kept, "allowed.example")
	reached("a connection the new policy allows", err)
	_ = ended.SetDeadline(time.Now().Add(2 * time.Second))
	_, err = get(ended, "other.example")
	refused("a connection the new policy refuses", err)
	refused("the cache after a change that drops it", e.banner(cacheAddr+":4000"))

	// A CIDR opens its addresses for whatever they serve.
	if err := e.m.ChangeEgress(ctx, e.ns, 5, &protocol.Egress{Domains: []string{"allowed.example"}, CIDRs: []string{sharedAddr}}); err != nil {
		t.Fatal(err)
	}
	_, err = e.https("other.example", sharedAddr)
	reached("another site at an address the policy opens", err)

	// The daemon restarts: it finds the namespace as it left it.
	if err := e.m.SetEgress(ctx, e.ns, 5, &protocol.Egress{Domains: []string{"allowed.example"}, CIDRs: []string{sharedAddr}}, nil); err != nil {
		t.Fatal(err)
	}
	_, err = get(kept, "allowed.example")
	reached("a connection from before the daemon restarted", err)

	// Observing refuses nothing and says what would be.
	if err := e.m.ChangeEgress(ctx, e.ns, 5, &protocol.Egress{Domains: []string{"allowed.example"}, Mode: protocol.EgressObserve}); err != nil {
		t.Fatal(err)
	}
	e.m.Traffic.Drain()
	_, err = e.https("other.example", sharedAddr)
	reached("another site while observing", err)
	served, err = e.http("other.example", "other.example")
	reached("plain HTTP to another site while observing", err)
	records, _ = e.m.Traffic.Drain()
	if !slices.ContainsFunc(records[e.ns], func(r protocol.EgressRecord) bool {
		return r.Host == "other.example" && r.Port == 443 && r.Verdict == protocol.EgressObserved
	}) {
		t.Errorf("observed %v (served %v)", records[e.ns], served)
	}

	// What it let through to an address of the guest's choosing ends once the
	// policy enforces, whatever site it named.
	observed := hold("allowed.example")
	if err := e.m.ChangeEgress(ctx, e.ns, 5, &protocol.Egress{Domains: []string{"allowed.example"}}); err != nil {
		t.Fatal(err)
	}
	_ = observed.SetDeadline(time.Now().Add(2 * time.Second))
	_, err = get(observed, "allowed.example")
	refused("a connection from observe mode", err)
	_, err = e.https("allowed.example", sharedAddr)
	reached("a new connection to its site", err)

	// No list at all refuses everything, open refuses nothing.
	if err := e.m.ChangeEgress(ctx, e.ns, 5, &protocol.Egress{}); err != nil {
		t.Fatal(err)
	}
	_, err = e.https("allowed.example", sharedAddr)
	refused("an offline sandbox's connection", err)
	if err := e.m.ChangeEgress(ctx, e.ns, 5, nil); err != nil {
		t.Fatal(err)
	}
	held, err := e.dial("tcp", sharedAddr+":4000")
	if err != nil {
		t.Fatal(err)
	}
	reached("an open sandbox", expectEcho(held, "hello"))
	if err := e.m.ChangeEgress(ctx, e.ns, 5, &protocol.Egress{}); err != nil {
		t.Fatal(err)
	}
	if errors.Is(e.m.dropConnections(e.ns, func(_, _ netip.Addr) bool { return true }), unix.EPROTONOSUPPORT) {
		t.Skip("this kernel cannot end tracked connections (NF_CT_NETLINK)")
	}
	refused("a connection from before the sandbox went offline", expectEcho(held, "hello"))
}

// A daemon that restarts finds the proxy as it left it, with the guests'
// connections on it.
func TestEgressEndToEndDaemonRestart(t *testing.T) {
	e := newEgressWorld(t)
	policy := &protocol.Egress{Domains: []string{"allowed.example", "silent.example"}}
	if err := e.m.SetEgress(context.Background(), e.ns, 5, policy, nil); err != nil {
		t.Fatal(err)
	}
	conn, err := e.dial("tcp", sharedAddr+":443")
	if err != nil {
		t.Fatal(err)
	}
	held := tls.Client(conn, &tls.Config{ServerName: "allowed.example", InsecureSkipVerify: true}) //nolint:gosec // The world's certificate is its own.
	if _, err := get(held, "allowed.example"); err != nil {
		t.Fatal(err)
	}
	next, err := egressproxy.Connect(t.Context(), e.socket, []string{worldDNS}, slog.New(slog.DiscardHandler))
	if err != nil {
		t.Fatal(err)
	}
	e.m.WebProxy = next
	if err := e.m.SetEgress(context.Background(), e.ns, 5, policy, nil); err != nil {
		t.Fatal(err)
	}
	if _, err := get(held, "allowed.example"); err != nil {
		t.Errorf("the restart ended a connection: %v", err)
	}
	if _, err := e.https("allowed.example", sharedAddr); err != nil {
		t.Errorf("a new connection after it: %v", err)
	}
	if _, err := e.https("other.example", sharedAddr); err == nil {
		t.Error("reached another site after it")
	}
	// Tearing the sandbox down ends them, one still connecting too.
	connecting := make(chan struct{})
	go func() {
		defer close(connecting)
		_, _ = e.https("silent.example", sharedAddr)
	}()
	time.Sleep(300 * time.Millisecond)
	begin := time.Now()
	e.m.WebProxy.Remove(e.ns)
	if took := time.Since(begin); took > time.Second {
		t.Errorf("the teardown waited %s for a connection", took)
	}
	<-connecting
	if _, err := get(held, "allowed.example"); err == nil {
		t.Error("a connection outlived its sandbox")
	}
}
