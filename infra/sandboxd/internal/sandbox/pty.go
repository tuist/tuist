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
	// release ends the hold the admission took on the sandbox
	// (Manager.admitTicket); it runs once the ticket is taken or expires.
	release func()
}

func NewPTYs() *PTYs {
	return &PTYs{tickets: map[[sha256.Size]byte]ptyTicket{}, now: time.Now}
}

func (p *PTYs) admitTicket(sandboxID, ticketSHA256 string, expiresAtMs int64, port int, release func()) error {
	digest, err := hex.DecodeString(ticketSHA256)
	expires := time.UnixMilli(expiresAtMs)
	now := p.now()
	if err != nil || len(digest) != sha256.Size || sandboxID == "" || !expires.After(now) || expires.Sub(now) > maxPTYTicketLife {
		return errors.New("invalid ticket")
	}
	key := [sha256.Size]byte(digest)
	p.mu.Lock()
	p.tickets[key] = ptyTicket{sandboxID: sandboxID, port: port, expires: expires, release: release}
	p.mu.Unlock()
	time.AfterFunc(expires.Sub(now), func() {
		p.mu.Lock()
		ticket, ok := p.tickets[key]
		delete(p.tickets, key)
		p.mu.Unlock()
		if ok {
			ticket.release()
		}
	})
	return nil
}

// takeTicket redeems ticket. The caller runs the release of the ticket it
// gets once it holds the sandbox itself.
func (p *PTYs) takeTicket(ticket string) (ptyTicket, bool) {
	digest := sha256.Sum256([]byte(ticket))
	p.mu.Lock()
	admitted, ok := p.tickets[digest]
	delete(p.tickets, digest)
	p.mu.Unlock()
	if !ok {
		return ptyTicket{}, false
	}
	if !admitted.expires.After(p.now()) {
		admitted.release()
		return ptyTicket{}, false
	}
	return admitted, true
}

// drop refuses every ticket not yet redeemed and ends its hold, so a
// shutdown can pause the sandboxes they were admitted for.
func (p *PTYs) drop() {
	p.mu.Lock()
	tickets := p.tickets
	p.tickets = map[[sha256.Size]byte]ptyTicket{}
	p.mu.Unlock()
	for _, ticket := range tickets {
		ticket.release()
	}
}

func (m *Manager) PTYs() *PTYs { return m.ptys }

// AdmitPTY registers the server's ticket for a terminal in a sandbox this
// node runs.
func (m *Manager) AdmitPTY(args protocol.OpenPTYArgs) error {
	return m.admitTicket(m.ptys, args.SandboxID, args.TicketSHA256, args.ExpiresAtMs, 0)
}

// admitTicket registers a ticket of tickets and keeps the sandbox busy, as
// an exec does, until it is redeemed or expires: the caller dials the node
// right after the server's call, and a pause in between would refuse it.
// It refuses a sandbox that is pausing or paused, which the server answers
// by waiting for the pause and resuming the sandbox
// (Tuist.Sandboxes.await_pause/1).
func (m *Manager) admitTicket(tickets *PTYs, sandboxID, ticketSHA256 string, expiresAtMs int64, port int) error {
	sb, _, err := m.acquireAgent(sandboxID)
	if err != nil {
		return err
	}
	var once sync.Once
	release := func() { once.Do(sb.releaseAgent) }
	if err := tickets.admitTicket(sandboxID, ticketSHA256, expiresAtMs, port, release); err != nil {
		release()
		return err
	}
	return nil
}

type ptyOpener interface {
	OpenPTY(ctx context.Context, req vsock.PTYRequest) (net.Conn, error)
}

// OpenPTY redeems ticket and starts its terminal. The sandbox counts as busy,
// so it is not paused under the session, until release is called.
func (m *Manager) OpenPTY(ctx context.Context, ticket string, req vsock.PTYRequest) (conn net.Conn, release func(), err error) {
	admitted, ok := m.ptys.takeTicket(ticket)
	if !ok {
		return nil, nil, ErrPTYRefused
	}
	defer admitted.release()
	id := admitted.sandboxID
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
