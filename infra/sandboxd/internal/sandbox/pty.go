package sandbox

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"sync"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/vsock"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

// ErrPTYRefused answers a terminal whose ticket is unknown, used or expired.
var ErrPTYRefused = errors.New("pty refused")

// maxPTYTicketLife bounds how long the server may let a ticket wait.
const maxPTYTicketLife = 2 * time.Minute

// PTYs holds the tickets the server admitted terminals with (open_pty)
// until the `ssh tuist.run` gateway presents one on the direct endpoint.
// Only the ticket's SHA-256 reaches the node, and each is single-use.
type PTYs struct {
	mu      sync.Mutex
	tickets map[[sha256.Size]byte]ptyTicket
	now     func() time.Time
}

type ptyTicket struct {
	sandboxID string
	// port is the guest loopback port of a port relay ticket (ports.go).
	port    int
	expires time.Time
}

func NewPTYs() *PTYs {
	return &PTYs{tickets: map[[sha256.Size]byte]ptyTicket{}, now: time.Now}
}

func (p *PTYs) admit(args protocol.OpenPTYArgs) error {
	return p.admitTicket(args.SandboxID, args.TicketSHA256, args.ExpiresAtMs, 0)
}

func (p *PTYs) admitTicket(sandboxID, ticketSHA256 string, expiresAtMs int64, port int) error {
	digest, err := hex.DecodeString(ticketSHA256)
	expires := time.UnixMilli(expiresAtMs)
	now := p.now()
	if err != nil || len(digest) != sha256.Size || sandboxID == "" || !expires.After(now) || expires.Sub(now) > maxPTYTicketLife {
		return errors.New("invalid ticket")
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	for key, ticket := range p.tickets {
		if !ticket.expires.After(now) {
			delete(p.tickets, key)
		}
	}
	p.tickets[[sha256.Size]byte(digest)] = ptyTicket{sandboxID: sandboxID, port: port, expires: expires}
	return nil
}

func (p *PTYs) take(ticket string) (string, bool) {
	admitted, ok := p.takeTicket(ticket)
	return admitted.sandboxID, ok
}

func (p *PTYs) takeTicket(ticket string) (ptyTicket, bool) {
	digest := sha256.Sum256([]byte(ticket))
	p.mu.Lock()
	defer p.mu.Unlock()
	admitted, ok := p.tickets[digest]
	delete(p.tickets, digest)
	if !ok || !admitted.expires.After(p.now()) {
		return ptyTicket{}, false
	}
	return admitted, true
}

func (m *Manager) PTYs() *PTYs { return m.ptys }

// AdmitPTY registers the server's ticket for a terminal in a sandbox this
// node runs.
func (m *Manager) AdmitPTY(args protocol.OpenPTYArgs) error {
	if _, err := m.get(args.SandboxID); err != nil {
		return err
	}
	return m.ptys.admit(args)
}

type ptyOpener interface {
	OpenPTY(ctx context.Context, req vsock.PTYRequest) (net.Conn, error)
}

// OpenPTY redeems ticket and starts its terminal. The sandbox counts as busy,
// so it is not paused under the session, until release is called.
func (m *Manager) OpenPTY(ctx context.Context, ticket string, req vsock.PTYRequest) (conn net.Conn, release func(), err error) {
	id, ok := m.ptys.take(ticket)
	if !ok {
		return nil, nil, ErrPTYRefused
	}
	sb, agent, err := m.acquireAgent(id)
	if err != nil {
		return nil, nil, err
	}
	opener, ok := agent.(ptyOpener)
	if !ok {
		sb.releaseAgent()
		return nil, nil, fmt.Errorf("pty: the agent of %s cannot open terminals", id)
	}
	conn, err = opener.OpenPTY(ctx, req)
	if err != nil {
		sb.releaseAgent()
		return nil, nil, err
	}
	m.log.Info("terminal opened", "sandbox", id)
	var once sync.Once
	return conn, func() { once.Do(sb.releaseAgent) }, nil
}
