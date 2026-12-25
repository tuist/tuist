package egress

import (
	"cmp"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net"
	"net/netip"
	"slices"
	"sync"
	"time"

	"golang.org/x/net/dns/dnsmessage"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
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

// maxResolvedBytes bounds Resolved as JSON. It travels in an archive's
// header, whose readers refuse one over 64 KiB, and the guest picks the
// names under a wildcard.
const maxResolvedBytes = 16 << 10

// Record types dnsmessage has no names for (RFC 9460).
const (
	typeSVCB  dnsmessage.Type = 64
	typeHTTPS dnsmessage.Type = 65
)

// Rules admits addresses into a sandbox's firewall and revokes them again.
type Rules interface {
	Admit(ctx context.Context, ns string, addr netip.Addr) error
	Revoke(ctx context.Context, ns string, addr netip.Addr) error
}

// Filter is the DNS server restricted sandboxes reach. It tells them apart by
// the address their network namespace sends from, answers names their
// policy allows through Upstream, admits the IPv4 addresses in the answers for
// names the firewall opens (ByAddress), and answers every other name NXDOMAIN,
// so a disallowed name never leaves the node. In observe mode it answers every name, admitting only the
// allowed ones' addresses. Traffic counts each lookup and its verdict.
type Filter struct {
	// Upstream are resolvers, as addresses with or without a port.
	Upstream []string
	Rules    Rules
	Log      *slog.Logger
	Traffic  *Log

	mu        sync.Mutex
	sandboxes map[netip.Addr]*registration
}

type registration struct {
	ns       string
	policy   *Policy
	admitted map[netip.Addr]time.Time
	// names are the names the guest's answers gave each address, admitted
	// or not, so a connection's log record names its host.
	names map[netip.Addr]resolved
}

type resolved struct {
	name  string
	until time.Time
}

// Register routes DNS from source, a sandbox namespace's address, through
// policy. Registering again keeps what was admitted. existing are addresses
// the namespace's firewall already admits, by the name the guest resolved
// each from: from before a pause (Resolved), or, without their names, from
// before a daemon restart. They stay admitted for admitGrace, so they are
// revoked again.
func (f *Filter) Register(source netip.Addr, ns string, policy *Policy, existing map[netip.Addr]string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.sandboxes == nil {
		f.sandboxes = map[netip.Addr]*registration{}
	}
	reg, ok := f.sandboxes[source]
	if !ok || reg.ns != ns {
		reg = &registration{ns: ns, admitted: map[netip.Addr]time.Time{}, names: map[netip.Addr]resolved{}}
		f.sandboxes[source] = reg
	}
	reg.policy = policy
	until := time.Now().Add(admitGrace)
	for addr, name := range existing {
		if _, known := reg.admitted[addr]; !known && len(reg.admitted) < MaxAdmitted {
			reg.admitted[addr] = until
			if name != "" {
				reg.name(found{addr, until}, name)
			}
		}
	}
}

// Resolved are ns's admitted addresses by the name the guest resolved each
// from, the longest-lived first up to maxResolvedBytes. A paused guest still
// holds them when it resumes, in a namespace whose firewall starts empty.
func (f *Filter) Resolved(ns string) map[netip.Addr]string {
	f.mu.Lock()
	defer f.mu.Unlock()
	resolved := map[netip.Addr]string{}
	for _, reg := range f.sandboxes {
		if reg.ns != ns {
			continue
		}
		var addrs []netip.Addr
		for addr := range reg.admitted {
			if _, named := reg.names[addr]; named {
				addrs = append(addrs, addr)
			}
		}
		slices.SortFunc(addrs, func(a, b netip.Addr) int {
			return cmp.Or(reg.admitted[b].Compare(reg.admitted[a]), a.Compare(b))
		})
		size := 0
		for _, addr := range addrs {
			name := reg.names[addr].name
			quoted, err := json.Marshal(name)
			if err != nil {
				continue
			}
			// With the address's quotes, the colon and the comma.
			if size += len(addr.String()) + len(quoted) + 4; size > maxResolvedBytes {
				break
			}
			resolved[addr] = name
		}
	}
	return resolved
}

// Replace gives ns policy and returns the admitted addresses it keeps: those
// the guest resolved from a name (ByAddress) policy still allows. The caller
// rebuilds the firewall's admitted addresses from them.
func (f *Filter) Replace(ns string, policy *Policy) []netip.Addr {
	f.mu.Lock()
	defer f.mu.Unlock()
	var kept []netip.Addr
	for _, reg := range f.sandboxes {
		if reg.ns != ns {
			continue
		}
		reg.policy = policy
		for addr := range reg.admitted {
			if named, ok := reg.names[addr]; ok && ByAddress(named.name) && policy.AllowsName(named.name) {
				kept = append(kept, addr)
			} else {
				delete(reg.admitted, addr)
			}
		}
	}
	return kept
}

// NameOf is the name the guest in ns last resolved addr from, if any.
func (f *Filter) NameOf(ns string, addr netip.Addr) string {
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, reg := range f.sandboxes {
		if reg.ns == ns {
			return reg.names[addr].name
		}
	}
	return ""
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
	name := CanonicalName(question.Name.String())
	allowed := policy.AllowsName(name)
	verdict := protocol.EgressAllowed
	switch {
	case allowed:
	case policy.Observe:
		verdict = protocol.EgressObserved
	default:
		verdict = protocol.EgressDenied
	}
	// Only the questions the guest asks are counted, not its retries'
	// record types: an A and an AAAA lookup of a name are two.
	f.Traffic.Record(reg.ns, protocol.EgressRecord{Kind: protocol.EgressDNS, Host: name, Verdict: verdict}, netip.Addr{})
	if verdict == protocol.EgressDenied {
		return reply(header, &question, dnsmessage.RCodeNameError)
	}
	if question.Type == typeSVCB || question.Type == typeHTTPS {
		// These records carry the keys a browser hides the site's name with
		// (Encrypted Client Hello), and the web proxy goes by that name.
		// Without them it names the site as it always could.
		return reply(header, &question, dnsmessage.RCodeSuccess)
	}
	upstream, err := forward(ctx, f.Upstream, query, network)
	if err != nil {
		f.Log.Warn("egress DNS upstream failed", "name", name, "error", err)
		return reply(header, &question, dnsmessage.RCodeServerFailure)
	}
	if !allowed || !ByAddress(name) {
		f.remember(source, name, upstream)
		return upstream
	}
	if err := f.admit(ctx, source, name, upstream); err != nil {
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

func forward(ctx context.Context, upstream []string, query []byte, network string) ([]byte, error) {
	var errs []error
	for _, server := range upstream {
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

type found struct {
	addr  netip.Addr
	until time.Time
}

// addresses are the IPv4 addresses in answer, CNAME targets' included, each
// until its TTL and admitGrace pass.
func addresses(answer []byte) ([]found, error) {
	var parser dnsmessage.Parser
	if _, err := parser.Start(answer); err != nil {
		return nil, err
	}
	if err := parser.SkipAllQuestions(); err != nil {
		return nil, err
	}
	var addrs []found
	for {
		header, err := parser.AnswerHeader()
		if errors.Is(err, dnsmessage.ErrSectionDone) {
			return addrs, nil
		}
		if err != nil {
			return nil, err
		}
		if header.Type != dnsmessage.TypeA {
			if err := parser.SkipAnswer(); err != nil {
				return nil, err
			}
			continue
		}
		a, err := parser.AResource()
		if err != nil {
			return nil, err
		}
		addrs = append(addrs, found{netip.AddrFrom4(a.A), time.Now().Add(time.Duration(header.TTL)*time.Second + admitGrace)})
	}
}

// remember notes that answer's addresses came from name, without admitting
// them.
func (f *Filter) remember(source netip.Addr, name string, answer []byte) {
	addrs, err := addresses(answer)
	if err != nil {
		return
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if reg, ok := f.sandboxes[source]; ok {
		for _, a := range addrs {
			reg.name(a, name)
		}
	}
}

// name notes addr's name under f.mu, within MaxAdmitted names.
func (reg *registration) name(a found, name string) {
	if _, known := reg.names[a.addr]; known || len(reg.names) < MaxAdmitted {
		reg.names[a.addr] = resolved{name: name, until: a.until}
	}
}

// admit lets the sandbox reach every address in answer, the answer to name,
// until its TTL and admitGrace pass.
func (f *Filter) admit(ctx context.Context, source netip.Addr, name string, answer []byte) error {
	addrs, err := addresses(answer)
	if err != nil {
		return err
	}
	for _, a := range addrs {
		f.mu.Lock()
		reg, ok := f.sandboxes[source]
		if !ok {
			f.mu.Unlock()
			return errors.New("sandbox unregistered")
		}
		reg.name(a, name)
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
		for addr, named := range reg.names {
			if _, admitted := reg.admitted[addr]; !admitted && named.until.Before(now) {
				delete(reg.names, addr)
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
