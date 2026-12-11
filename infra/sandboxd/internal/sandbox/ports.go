package sandbox

import (
	"context"
	"errors"
	"fmt"
	"net"
	"sync"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

// ErrPortRefused answers a port relay connection whose ticket is unknown,
// used or expired.
var ErrPortRefused = errors.New("port refused")

// AdmitPort registers the server's ticket for one connection to a guest
// loopback port of a sandbox this node runs (open_port). The caller
// presents it on the port relay (PORT_RELAY_ADDR), which the node
// advertises in its hello. Connections are not resumable: a resumed
// session is gone, and a new one gets no session, so the caller carries
// raw bytes.
func (m *Manager) AdmitPort(args protocol.OpenPortArgs) error {
	if args.Port < 1 || args.Port > 65535 {
		return errors.New("invalid port")
	}
	if args.Session != "" && args.Session != "new" {
		return errors.New("the connection is gone")
	}
	if _, err := m.get(args.SandboxID); err != nil {
		return err
	}
	return m.ports.admitTicket(args.SandboxID, args.TicketSHA256, args.ExpiresAtMs, args.Port)
}

type portConnector interface {
	Connect(ctx context.Context, port int) (net.Conn, error)
}

// OpenPort redeems ticket and connects to its guest port through sbx-agent's
// connect op. The sandbox counts as busy, so it is not paused under the
// connection, until release is called.
func (m *Manager) OpenPort(ctx context.Context, ticket string) (conn net.Conn, release func(), err error) {
	admitted, ok := m.ports.takeTicket(ticket)
	if !ok {
		return nil, nil, ErrPortRefused
	}
	sb, agent, err := m.acquireAgent(admitted.sandboxID)
	if err != nil {
		return nil, nil, err
	}
	connector, ok := agent.(portConnector)
	if !ok {
		sb.releaseAgent()
		return nil, nil, fmt.Errorf("port: the agent of %s cannot connect to ports", admitted.sandboxID)
	}
	conn, err = connector.Connect(ctx, admitted.port)
	if err != nil {
		sb.releaseAgent()
		return nil, nil, err
	}
	var once sync.Once
	return conn, func() { once.Do(sb.releaseAgent) }, nil
}
