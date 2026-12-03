package macosandbox

import (
	"bufio"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net"
	"time"
)

// Reverse forwards (`tuist sandbox port-forward -R`): a ticket without a
// connection opens the guest listener (sbx-macos's listen op) and its relay
// connection then carries newline-delimited JSON: {"type":"listening"}, then
// {"type":"connection","id":…} for each connection a guest process made. The
// client claims each with a ticket naming that ID, and the host splices it
// with the guest connection through sbx-macos's take op. The guest never
// dials anything; the client decides where a connection goes.

// reverseClaimWindow is how long an announced connection waits for its
// ticket; the guest drops it a little later (sbx-macos pendingTake).
const reverseClaimWindow = 50 * time.Second

type reverseConnection struct {
	sandbox string
	port    int
	guestID string
	expires time.Time
}

// reverseRuntime is a runtime that can listen on a guest loopback port and
// hand over the connections it accepts.
type reverseRuntime interface {
	// Listen returns a stream of the listen op's lines after "listening";
	// closing it ends the listener.
	Listen(context.Context, *Record, int) (io.ReadWriteCloser, error)
	// Take returns the bytes of the accepted connection guestID.
	Take(context.Context, *Record, int, string) (io.ReadWriteCloser, error)
}

func (m *Manager) reverseConnectionOf(id, sandbox string, port int) bool {
	m.portsMu.Lock()
	defer m.portsMu.Unlock()
	c, ok := m.reverse[id]
	return ok && c.sandbox == sandbox && c.port == port && time.Now().Before(c.expires)
}

func (m *Manager) announceReverse(sandbox string, port int, guestID string) (string, error) {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	id := hex.EncodeToString(b[:])
	m.portsMu.Lock()
	defer m.portsMu.Unlock()
	if m.reverse == nil {
		m.reverse = map[string]reverseConnection{}
	}
	for old, c := range m.reverse {
		if time.Now().After(c.expires) {
			delete(m.reverse, old)
		}
	}
	m.reverse[id] = reverseConnection{sandbox: sandbox, port: port, guestID: guestID, expires: time.Now().Add(reverseClaimWindow)}
	return id, nil
}

func (m *Manager) claimReverse(id string) (reverseConnection, bool) {
	m.portsMu.Lock()
	defer m.portsMu.Unlock()
	c, ok := m.reverse[id]
	delete(m.reverse, id)
	return c, ok && time.Now().Before(c.expires)
}

func (m *Manager) serveReverse(ctx context.Context, clientReader *bufio.Reader, client net.Conn, t portTicket) error {
	runtime, ok := m.Runtime.(reverseRuntime)
	if !ok {
		return errors.New("runtime cannot forward ports")
	}
	ctx, cancel := context.WithTimeout(ctx, maxPortConnection)
	defer cancel()
	if t.connection != "" {
		c, ok := m.claimReverse(t.connection)
		if !ok || c.sandbox != t.sandbox || c.port != t.port {
			return errors.New("the connection is gone")
		}
		r, done, err := m.startGuestWork(ctx, t.sandbox)
		if err != nil {
			return err
		}
		defer done()
		guest, err := runtime.Take(ctx, r, t.port, c.guestID)
		if err != nil {
			return err
		}
		defer guest.Close()
		splice(ctx, clientReader, client, guest)
		return nil
	}

	r, done, err := m.startGuestWork(ctx, t.sandbox)
	if err != nil {
		return err
	}
	defer done()
	listener, err := runtime.Listen(ctx, r, t.port)
	if err != nil {
		// The client learns why (port taken) from the first line.
		_ = json.NewEncoder(client).Encode(map[string]string{"type": "error", "error": err.Error()})
		return err
	}
	defer listener.Close()
	enc := json.NewEncoder(client)
	if err = enc.Encode(map[string]string{"type": "listening"}); err != nil {
		return err
	}
	// The client closing its side ends the forward.
	go func() {
		_, _ = io.Copy(io.Discard, clientReader)
		cancel()
	}()
	go func() {
		<-ctx.Done()
		_ = listener.Close()
		_ = client.Close()
	}()
	lines := bufio.NewScanner(listener)
	for lines.Scan() {
		var reply guestReply
		if json.Unmarshal(lines.Bytes(), &reply) != nil || reply.Type != "accepted" || reply.ID == "" {
			continue
		}
		id, err := m.announceReverse(t.sandbox, t.port, reply.ID)
		if err != nil {
			return err
		}
		if err = enc.Encode(map[string]string{"type": "connection", "id": id}); err != nil {
			return nil
		}
	}
	return nil
}

// Listen runs the guest bridge's listen op on port.
func (t *TartRuntime) Listen(ctx context.Context, r *Record, port int) (io.ReadWriteCloser, error) {
	return t.bridgeStream(ctx, r, map[string]any{"op": "listen", "port": port}, "listening")
}

// Take runs the guest bridge's take op for one accepted connection.
func (t *TartRuntime) Take(ctx context.Context, r *Record, port int, guestID string) (io.ReadWriteCloser, error) {
	return t.bridgeStream(ctx, r, map[string]any{"op": "take", "port": port, "id": guestID}, "connected")
}
