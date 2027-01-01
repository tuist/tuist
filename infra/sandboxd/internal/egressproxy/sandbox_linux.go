package egressproxy

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/netip"
	"os"
	"slices"
	"sync"
	"sync/atomic"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/egress"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

const (
	// sniffTimeout is how long a guest has to say which site it wants.
	sniffTimeout = 10 * time.Second
	// observeSniffTimeout is that in observe mode, which breaks nothing: a
	// protocol whose server speaks first goes on after it.
	observeSniffTimeout = time.Second
	// maxHello bounds what is read to find the site.
	maxHello = 64 << 10
)

// unrecognizedName is the fatal TLS alert for a refused site, so the guest's
// client says why.
var unrecognizedName = []byte{0x15, 0x03, 0x03, 0x00, 0x02, 0x02, 0x70}

// sandbox is the restricted guest this process serves. Nothing of it is ever
// cleaned up but its connections: the process ends with it.
type sandbox struct {
	ns        string
	inode     uint64 // Of its network namespace.
	inside    *inside
	log       *slog.Logger
	traffic   *egress.Log
	httpConns *connQueue
	// refused and ended are connections since the last report.
	refused, ended atomic.Int64
	// buffer is what a new connection's ends get, zero while the kernel sizes
	// them, and opened tells of one (guard).
	buffer atomic.Int64
	opened chan struct{}
	// full refuses new connections (guard).
	full atomic.Bool

	mu       sync.Mutex
	resolver *egress.Resolver
	policy   *egress.Policy // nil is open.
	flows    map[*flow]struct{}
	// sockets are its connections' ends, on both sides (guard).
	sockets map[*net.TCPConn]*progress
}

// flow is a guest's connection, or its request on a plain HTTP one.
type flow struct {
	// site and dst are what it reaches, unset until known.
	site string
	dst  netip.Addr
	// direct went to dst, the address the guest picked, whatever site it
	// named, so only a CIDR allows it once the policy enforces.
	direct bool
	end    func()
}

func (sb *sandbox) listen() error {
	listeners := map[uint16]*net.TCPListener{}
	for guestPort, port := range map[uint16]uint16{80: HTTPPort, 443: HTTPSPort} {
		ln, err := sb.inside.listen(netip.AddrPortFrom(netip.MustParseAddr(ListenAddr), port))
		if err != nil {
			return err
		}
		listeners[guestPort] = ln
	}
	server := newHTTPServer(sb)
	sb.httpConns = &connQueue{conns: make(chan net.Conn)}
	go func() { _ = server.Serve(sb.httpConns) }()
	for guestPort, ln := range listeners {
		go sb.accept(ln, guestPort)
	}
	go sb.guard()
	go sb.report()
	return nil
}

func (sb *sandbox) accept(ln *net.TCPListener, port uint16) {
	for {
		conn, err := ln.AcceptTCP()
		if err != nil {
			sb.log.Warn("accepting a guest's web connection failed", "error", err)
			time.Sleep(50 * time.Millisecond)
			continue
		}
		ctx, cancel := context.WithCancel(context.Background())
		// Cancelled too, so an end waits for no dial.
		f := &flow{end: func() { cancel(); _ = conn.Close() }}
		if !sb.add(f) {
			cancel()
			reset(conn)
			continue
		}
		release := sb.hold(conn)
		go func() {
			defer cancel()
			if port == 80 && !sb.observes() {
				// The server owns conn now and drops f when it closes.
				sb.httpConns.conns <- &trackedConn{TCPConn: conn, done: sync.OnceFunc(func() { release(); sb.drop(f) })}
				return
			}
			defer sb.drop(f)
			defer release()
			sb.serve(ctx, conn, port, f)
		}()
	}
}

// serve carries one connection whose site its first message names.
func (sb *sandbox) serve(ctx context.Context, conn *net.TCPConn, port uint16, f *flow) {
	defer conn.Close()
	observe := sb.observes()
	timeout := sniffTimeout
	if observe {
		timeout = observeSniffTimeout
	}
	_ = conn.SetReadDeadline(time.Now().Add(timeout))
	sniff := sniffTLS
	if port == 80 {
		sniff = sniffHTTP
	}
	site, first, err := sniff(&recorder{Conn: conn})
	if len(first) == 0 && err != nil && !errors.Is(err, os.ErrDeadlineExceeded) {
		return // It hung up without a word.
	}
	_ = conn.SetReadDeadline(time.Time{})
	guestDst := originalDst(conn)
	allowed := sb.decide(f, site, guestDst.Addr())
	sb.record(site, guestDst.Addr(), port, allowed, observe)
	if !allowed && !observe {
		if port == 443 && site != "" {
			_, _ = conn.Write(unrecognizedName)
			return
		}
		reset(conn)
		return
	}
	ctx, cancel := context.WithTimeout(ctx, dialTimeout)
	defer cancel()
	var upstream *net.TCPConn
	direct := observe || !sb.allowsSite(site)
	if direct {
		// Whatever it is, it goes where the guest sent it: the policy
		// observes, or a CIDR that just came to cover that address allows it.
		upstream, err = sb.dialAddr(ctx, guestDst)
	} else {
		upstream, err = sb.dialSite(ctx, site, port, guestDst.Addr())
	}
	if err != nil {
		sb.log.Debug("connecting to a guest's site failed", "site", site, "error", err)
		reset(conn)
		return
	}
	defer upstream.Close()
	if !sb.join(f, direct, func() { _ = conn.Close(); _ = upstream.Close() }) {
		return
	}
	defer sb.hold(upstream)()
	if _, err := upstream.Write(first); err != nil {
		reset(conn)
		return
	}
	relay(conn, upstream)
}

// spliceStep bounds what a direction holds in its pipe, which fills when its
// reader stalls.
const spliceStep = 128 << 10

// relay copies both ways until both ends are done. Both are *net.TCPConn, so
// io.CopyN splices in the kernel.
func relay(a, b *net.TCPConn) {
	var wg sync.WaitGroup
	pipe := func(dst, src *net.TCPConn) {
		for {
			_, err := io.CopyN(dst, src, spliceStep)
			if errors.Is(err, io.EOF) {
				_ = dst.CloseWrite()
				return
			}
			if err != nil {
				reset(dst)
				reset(src)
				return
			}
		}
	}
	wg.Go(func() { pipe(a, b) })
	pipe(b, a)
	wg.Wait()
}

// reset closes conn with a RST, so its peer fails at once.
func reset(conn *net.TCPConn) {
	_ = conn.SetLinger(0)
	_ = conn.Close()
}

// sniffTLS reads a ClientHello and returns the server name in it with every
// byte read.
func sniffTLS(rec *recorder) (site string, first []byte, err error) {
	stop := errors.New("read the client hello")
	err = tls.Server(rec, &tls.Config{ //nolint:gosec // It never handshakes.
		GetConfigForClient: func(hello *tls.ClientHelloInfo) (*tls.Config, error) {
			site = siteName(hello.ServerName)
			return nil, stop
		},
	}).Handshake()
	if errors.Is(err, stop) {
		err = nil
	}
	return site, rec.read, err
}

// recorder keeps what is read and writes nothing.
type recorder struct {
	net.Conn
	read []byte
}

func (r *recorder) Read(p []byte) (int, error) {
	if len(r.read) >= maxHello {
		return 0, errors.New("no end to the first message")
	}
	n, err := r.Conn.Read(p)
	r.read = append(r.read, p[:n]...)
	return n, err
}

func (r *recorder) Write(p []byte) (int, error) { return len(p), nil }
func (r *recorder) Close() error                { return nil }

func (sb *sandbox) observes() bool {
	sb.mu.Lock()
	defer sb.mu.Unlock()
	return sb.policy == nil || sb.policy.Observe
}

// decide notes what f reaches and says whether the policy allows it. From
// here a change of policy ends f when it no longer does.
func (sb *sandbox) decide(f *flow, site string, dst netip.Addr) bool {
	sb.mu.Lock()
	defer sb.mu.Unlock()
	f.site, f.dst = site, dst
	return sb.allows(f)
}

func (sb *sandbox) allows(f *flow) bool {
	return sb.policy == nil || !f.direct && f.site != "" && sb.policy.AllowsName(f.site) || sb.policy.AllowsAddr(f.dst)
}

func (sb *sandbox) allowsSite(site string) bool {
	sb.mu.Lock()
	defer sb.mu.Unlock()
	return sb.policy != nil && site != "" && sb.policy.AllowsName(site)
}

// hold counts conn among the sandbox's sockets until release.
func (sb *sandbox) hold(conn *net.TCPConn) (release func()) {
	select {
	case sb.opened <- struct{}{}:
	default:
	}
	p := &progress{buffer: sb.buffer.Load()}
	if raw, err := conn.SyscallConn(); err == nil && p.buffer != 0 {
		_ = raw.Control(func(fd uintptr) { resize(fd, p.buffer, p.buffer) })
	}
	sb.mu.Lock()
	defer sb.mu.Unlock()
	sb.sockets[conn] = p
	return func() {
		sb.mu.Lock()
		defer sb.mu.Unlock()
		delete(sb.sockets, conn)
	}
}

func (sb *sandbox) add(f *flow) bool {
	sb.mu.Lock()
	defer sb.mu.Unlock()
	if len(sb.flows) >= MaxConnections || sb.full.Load() {
		sb.refused.Add(1)
		return false
	}
	sb.flows[f] = struct{}{}
	return true
}

// join notes how f reached its site and ends now that it has both sides,
// false if the policy changed to refuse it.
func (sb *sandbox) join(f *flow, direct bool, end func()) bool {
	sb.mu.Lock()
	defer sb.mu.Unlock()
	f.direct, f.end = direct, end
	return sb.policy == nil || sb.policy.Observe || sb.allows(f)
}

func (sb *sandbox) drop(f *flow) {
	sb.mu.Lock()
	defer sb.mu.Unlock()
	delete(sb.flows, f)
}

func (sb *sandbox) setPolicy(policy *egress.Policy) {
	sb.mu.Lock()
	defer sb.mu.Unlock()
	sb.policy = policy
	if policy == nil || policy.Observe {
		return
	}
	for f := range sb.flows {
		// One without a site is still being read and is decided after.
		if (f.site != "" || f.dst.IsValid()) && !sb.allows(f) {
			f.end()
		}
	}
}

func (sb *sandbox) setResolver(upstream []string) {
	sb.mu.Lock()
	defer sb.mu.Unlock()
	sb.resolver = &egress.Resolver{Upstream: upstream}
}

// dialSite connects to site at the address the guest picked if site has it,
// so a client that chose one keeps it, else at another of site's.
func (sb *sandbox) dialSite(ctx context.Context, site string, port uint16, prefer netip.Addr) (*net.TCPConn, error) {
	sb.mu.Lock()
	resolver := sb.resolver
	sb.mu.Unlock()
	addrs, err := resolver.Lookup(ctx, site)
	if err != nil {
		return nil, err
	}
	addrs = slices.Clone(addrs)
	if i := slices.Index(addrs, prefer); i > 0 {
		addrs[0], addrs[i] = addrs[i], addrs[0]
	}
	var errs []error
	for i, addr := range addrs {
		attempt, cancel := ctx, context.CancelFunc(func() {})
		if left := len(addrs) - i; left > 1 {
			attempt, cancel = context.WithTimeout(ctx, 5*time.Second)
		}
		conn, err := sb.dialAddr(attempt, netip.AddrPortFrom(addr, port))
		cancel()
		if err == nil {
			return conn, nil
		}
		errs = append(errs, err)
		if ctx.Err() != nil {
			break
		}
	}
	return nil, errors.Join(errs...)
}

func (sb *sandbox) dialAddr(ctx context.Context, addr netip.AddrPort) (*net.TCPConn, error) {
	if !dialable(addr.Addr()) {
		return nil, fmt.Errorf("%s is no address of a site", addr)
	}
	return sb.inside.dial(ctx, addr)
}

func (sb *sandbox) record(site string, addr netip.Addr, port uint16, allowed, observe bool) {
	verdict := protocol.EgressAllowed
	switch {
	case allowed:
	case observe:
		verdict = protocol.EgressObserved
	default:
		verdict = protocol.EgressDenied
	}
	sb.traffic.Record(sb.ns, protocol.EgressRecord{
		Kind: protocol.EgressConnection, Host: site, Port: int(port), Protocol: "tcp", Verdict: verdict,
	}, addr)
}
