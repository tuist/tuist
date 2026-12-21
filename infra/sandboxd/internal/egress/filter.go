package egress

import (
	"context"
	"encoding/binary"
	"errors"
	"io"
	"log/slog"
	"net"
	"net/netip"
	"sync"
	"time"

	"golang.org/x/net/dns/dnsmessage"
)

// DefaultPort is where the filter listens in the daemon Pod. Each restricted
// sandbox's network namespace sends the guest's DNS here, whatever server
// the guest asks.
const DefaultPort = 10053

// MaxAdmitted bounds the addresses one sandbox's lookups admit at a time.
const MaxAdmitted = 4096

// admitGrace keeps an answer's addresses admitted past its TTL, so a guest
// that caches the answer for its full TTL still connects.
const admitGrace = 5 * time.Minute

// Rules admits addresses into a sandbox's firewall and revokes them again.
type Rules interface {
	Admit(ctx context.Context, ns string, addr netip.Addr) error
	Revoke(ctx context.Context, ns string, addr netip.Addr) error
}

// Filter is the DNS server restricted sandboxes reach. It tells them apart by
// the address their network namespace sends from, answers names their
// policy allows through Upstream, admits the IPv4 addresses in those answers,
// and answers every other name NXDOMAIN, so a disallowed name never leaves
// the node.
type Filter struct {
	// Upstream are resolvers, as addresses with or without a port.
	Upstream []string
	Rules    Rules
	Log      *slog.Logger

	mu        sync.Mutex
	sandboxes map[netip.Addr]*registration
}

type registration struct {
	ns       string
	policy   *Policy
	admitted map[netip.Addr]time.Time
}

// Register routes DNS from source, a sandbox namespace's address, through
// policy. Registering again replaces the policy and keeps what was admitted.
func (f *Filter) Register(source netip.Addr, ns string, policy *Policy) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.sandboxes == nil {
		f.sandboxes = map[netip.Addr]*registration{}
	}
	if reg, ok := f.sandboxes[source]; ok && reg.ns == ns {
		reg.policy = policy
		return
	}
	f.sandboxes[source] = &registration{ns: ns, policy: policy, admitted: map[netip.Addr]time.Time{}}
}

// Unregister forgets ns. Its admitted addresses go with its namespace.
func (f *Filter) Unregister(ns string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	for source, reg := range f.sandboxes {
		if reg.ns == ns {
			delete(f.sandboxes, source)
		}
	}
}

// Serve answers on addr over UDP and TCP until ctx ends.
func (f *Filter) Serve(ctx context.Context, addr string) error {
	udp, err := net.ListenPacket("udp4", addr)
	if err != nil {
		return err
	}
	tcp, err := net.Listen("tcp4", addr)
	if err != nil {
		_ = udp.Close()
		return err
	}
	go func() {
		<-ctx.Done()
		_ = udp.Close()
		_ = tcp.Close()
	}()
	go f.expire(ctx)
	go f.serveTCP(ctx, tcp)
	buf := make([]byte, 65535)
	for {
		n, peer, err := udp.ReadFrom(buf)
		if err != nil {
			if ctx.Err() != nil {
				return nil
			}
			return err
		}
		query := append([]byte(nil), buf[:n]...)
		go func() {
			if answer := f.answer(ctx, addrOf(peer), query, "udp"); answer != nil {
				_, _ = udp.WriteTo(answer, peer)
			}
		}()
	}
}

func (f *Filter) serveTCP(ctx context.Context, l net.Listener) {
	for {
		conn, err := l.Accept()
		if err != nil {
			return
		}
		go func() {
			defer conn.Close()
			_ = conn.SetDeadline(time.Now().Add(30 * time.Second))
			for {
				var size uint16
				if err := binary.Read(conn, binary.BigEndian, &size); err != nil {
					return
				}
				query := make([]byte, size)
				if _, err := io.ReadFull(conn, query); err != nil {
					return
				}
				answer := f.answer(ctx, addrOf(conn.RemoteAddr()), query, "tcp")
				if answer == nil {
					return
				}
				framed := binary.BigEndian.AppendUint16(nil, uint16(len(answer))) //nolint:gosec // DNS messages fit 16 bits.
				if _, err := conn.Write(append(framed, answer...)); err != nil {
					return
				}
			}
		}()
	}
}

func addrOf(a net.Addr) netip.Addr {
	if ap, err := netip.ParseAddrPort(a.String()); err == nil {
		return ap.Addr().Unmap()
	}
	return netip.Addr{}
}

// answer returns the reply to query from source, nil to stay silent.
func (f *Filter) answer(ctx context.Context, source netip.Addr, query []byte, network string) []byte {
	f.mu.Lock()
	reg, ok := f.sandboxes[source]
	var policy *Policy
	if ok {
		policy = reg.policy
	}
	f.mu.Unlock()
	if !ok {
		return nil
	}
	var parser dnsmessage.Parser
	header, err := parser.Start(query)
	if err != nil {
		return nil
	}
	question, err := parser.Question()
	if err != nil {
		return reply(header, nil, dnsmessage.RCodeFormatError)
	}
	if !policy.AllowsName(question.Name.String()) {
		return reply(header, &question, dnsmessage.RCodeNameError)
	}
	upstream, err := f.forward(ctx, query, network)
	if err != nil {
		f.Log.Warn("egress DNS upstream failed", "name", question.Name.String(), "error", err)
		return reply(header, &question, dnsmessage.RCodeServerFailure)
	}
	if err := f.admit(ctx, source, upstream); err != nil {
		f.Log.Warn("admitting a sandbox's resolved addresses failed", "ns", reg.ns, "name", question.Name.String(), "error", err)
		return reply(header, &question, dnsmessage.RCodeServerFailure)
	}
	return upstream
}

func reply(header dnsmessage.Header, question *dnsmessage.Question, rcode dnsmessage.RCode) []byte {
	header.Response = true
	header.RecursionAvailable = true
	header.RCode = rcode
	msg := dnsmessage.Message{Header: header}
	if question != nil {
		msg.Questions = []dnsmessage.Question{*question}
	}
	out, err := msg.Pack()
	if err != nil {
		return nil
	}
	return out
}

func (f *Filter) forward(ctx context.Context, query []byte, network string) ([]byte, error) {
	var errs []error
	for _, server := range f.Upstream {
		if _, err := netip.ParseAddrPort(server); err != nil {
			server = net.JoinHostPort(server, "53")
		}
		answer, err := exchange(ctx, server, query, network)
		if err == nil {
			return answer, nil
		}
		errs = append(errs, err)
	}
	if len(errs) == 0 {
		return nil, errors.New("no upstream resolvers")
	}
	return nil, errors.Join(errs...)
}

func exchange(ctx context.Context, server string, query []byte, network string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	var dialer net.Dialer
	conn, err := dialer.DialContext(ctx, network, server)
	if err != nil {
		return nil, err
	}
	defer conn.Close()
	deadline, _ := ctx.Deadline()
	_ = conn.SetDeadline(deadline)
	if network == "tcp" {
		framed := binary.BigEndian.AppendUint16(nil, uint16(len(query))) //nolint:gosec // DNS messages fit 16 bits.
		if _, err := conn.Write(append(framed, query...)); err != nil {
			return nil, err
		}
		var size uint16
		if err := binary.Read(conn, binary.BigEndian, &size); err != nil {
			return nil, err
		}
		answer := make([]byte, size)
		_, err := io.ReadFull(conn, answer)
		return answer, err
	}
	if _, err := conn.Write(query); err != nil {
		return nil, err
	}
	buf := make([]byte, 65535)
	n, err := conn.Read(buf)
	if err != nil {
		return nil, err
	}
	return buf[:n], nil
}

// admit lets the sandbox reach every IPv4 address in answer, CNAME targets'
// included, until its TTL and admitGrace pass.
func (f *Filter) admit(ctx context.Context, source netip.Addr, answer []byte) error {
	var parser dnsmessage.Parser
	if _, err := parser.Start(answer); err != nil {
		return err
	}
	if err := parser.SkipAllQuestions(); err != nil {
		return err
	}
	type found struct {
		addr  netip.Addr
		until time.Time
	}
	var addrs []found
	for {
		header, err := parser.AnswerHeader()
		if errors.Is(err, dnsmessage.ErrSectionDone) {
			break
		}
		if err != nil {
			return err
		}
		if header.Type != dnsmessage.TypeA {
			if err := parser.SkipAnswer(); err != nil {
				return err
			}
			continue
		}
		a, err := parser.AResource()
		if err != nil {
			return err
		}
		addrs = append(addrs, found{netip.AddrFrom4(a.A), time.Now().Add(time.Duration(header.TTL)*time.Second + admitGrace)})
	}
	for _, a := range addrs {
		f.mu.Lock()
		reg, ok := f.sandboxes[source]
		if !ok {
			f.mu.Unlock()
			return errors.New("sandbox unregistered")
		}
		until, known := reg.admitted[a.addr]
		if !known && len(reg.admitted) >= MaxAdmitted {
			f.mu.Unlock()
			return errors.New("too many admitted addresses")
		}
		if !known || a.until.After(until) {
			reg.admitted[a.addr] = a.until
		}
		ns := reg.ns
		f.mu.Unlock()
		if known {
			continue
		}
		if err := f.Rules.Admit(ctx, ns, a.addr); err != nil {
			f.mu.Lock()
			delete(reg.admitted, a.addr)
			f.mu.Unlock()
			return err
		}
	}
	return nil
}

func (f *Filter) expire(ctx context.Context) {
	ticker := time.NewTicker(time.Minute)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case now := <-ticker.C:
			f.Expire(ctx, now)
		}
	}
}

// Expire revokes the addresses whose admission ended before now.
func (f *Filter) Expire(ctx context.Context, now time.Time) {
	type expired struct {
		ns   string
		addr netip.Addr
	}
	var due []expired
	f.mu.Lock()
	for _, reg := range f.sandboxes {
		for addr, until := range reg.admitted {
			if until.Before(now) {
				delete(reg.admitted, addr)
				due = append(due, expired{reg.ns, addr})
			}
		}
	}
	f.mu.Unlock()
	for _, e := range due {
		if err := f.Rules.Revoke(ctx, e.ns, e.addr); err != nil {
			f.Log.Warn("revoking an expired egress address failed", "ns", e.ns, "addr", e.addr, "error", err)
		}
	}
}
