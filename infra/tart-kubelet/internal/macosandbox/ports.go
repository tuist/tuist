package macosandbox

import (
	"bufio"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

// Port forwarding: the server authorizes a caller, mints a ticket and sends
// its hash with open_port. The caller dials PortRelay and sends
// "tuist-port-ticket <ticket>\n" (the VNC relay's preface shape); the host
// honours the ticket once and splices the connection with the guest's
// loopback port through sbx-macos's connect op. The guest never dials
// another address, so a forward cannot reach the host or other guests.
const (
	portTicketPrefix = "tuist-port-ticket "
	// A ticket is minted for one connection that follows at once.
	maxPortTicketLife = 5 * time.Minute
	// A forwarded connection counts as guest work, which holds eviction, so
	// it ends after the longest exec.
	maxPortConnection = time.Hour
)

type portTicket struct {
	sandbox string
	port    int
	expires time.Time
	// reverse marks a reverse forward's ticket: without connection it opens
	// the guest listener, with one it carries that announced connection.
	reverse    bool
	connection string
	// session names a resumable connection (sessions.go); fresh tickets
	// start it, others carry it on a new relay connection.
	session string
	fresh   bool
}

// portConnector is a runtime that can splice a guest loopback port.
type portConnector interface {
	Connect(context.Context, *Record, int) (io.ReadWriteCloser, error)
}

func (m *Manager) OpenPort(ctx context.Context, a protocol.OpenPortArgs) (protocol.OpenPortResult, error) {
	t := portTicket{port: a.Port}
	if a.Session != "" && a.Session != "new" {
		// Resumes a session whichever op opened it.
		s, ok := m.session(a.Session, a.SandboxID, a.Port)
		if !ok {
			return protocol.OpenPortResult{}, errors.New("the connection is gone")
		}
		t.session, t.reverse = s.id, false
		return m.admitPort(ctx, a.SandboxID, a.TicketSHA256, a.ExpiresAtMs, t)
	}
	return m.admitPort(ctx, a.SandboxID, a.TicketSHA256, a.ExpiresAtMs, withNewSession(t, a.Session))
}

// withNewSession makes t start a resumable session when asked to.
func withNewSession(t portTicket, session string) portTicket {
	if session == "new" {
		t.fresh = true
	}
	return t
}

// OpenReversePort admits a reverse forward's listener, or one connection it
// announced (reverse.go).
func (m *Manager) OpenReversePort(ctx context.Context, a protocol.OpenReversePortArgs) (protocol.OpenPortResult, error) {
	if a.ConnectionID != "" && !m.reverseConnectionOf(a.ConnectionID, a.SandboxID, a.Port) {
		return protocol.OpenPortResult{}, errors.New("the connection is gone")
	}
	t := portTicket{port: a.Port, reverse: true, connection: a.ConnectionID}
	if a.ConnectionID != "" {
		t = withNewSession(t, a.Session)
	}
	return m.admitPort(ctx, a.SandboxID, a.TicketSHA256, a.ExpiresAtMs, t)
}

func (m *Manager) admitPort(ctx context.Context, sandboxID, ticketSHA256 string, expiresAtMs int64, t portTicket) (protocol.OpenPortResult, error) {
	host, port, err := net.SplitHostPort(m.PortRelay)
	if err != nil {
		return protocol.OpenPortResult{}, errors.New("port forwarding is not enabled on this host")
	}
	relayPort, _ := strconv.Atoi(port)
	expires := time.UnixMilli(expiresAtMs)
	if t.port < 1 || t.port > 65535 || len(ticketSHA256) != 64 || !time.Now().Before(expires) || time.Until(expires) > maxPortTicketLife {
		return protocol.OpenPortResult{}, errors.New("invalid port ticket")
	}
	if _, err = hex.DecodeString(ticketSHA256); err != nil {
		return protocol.OpenPortResult{}, errors.New("invalid port ticket")
	}
	// Resume a paused sandbox now, so the connection does not wait for it.
	_, done, err := m.startGuestWork(ctx, sandboxID)
	if err != nil {
		return protocol.OpenPortResult{}, err
	}
	done()
	m.portsMu.Lock()
	defer m.portsMu.Unlock()
	if m.ports == nil {
		m.ports = map[string]portTicket{}
	}
	for hash, old := range m.ports {
		if time.Now().After(old.expires) {
			delete(m.ports, hash)
		}
	}
	if t.fresh {
		if t.session, err = newSessionID(); err != nil {
			return protocol.OpenPortResult{}, err
		}
	}
	t.sandbox = sandboxID
	t.expires = expires
	m.ports[ticketSHA256] = t
	return protocol.OpenPortResult{RelayHost: host, RelayPort: relayPort, Session: t.session}, nil
}

// takePortTicket redeems a ticket once.
func (m *Manager) takePortTicket(ticket string) (portTicket, bool) {
	sum := sha256.Sum256([]byte(ticket))
	hash := hex.EncodeToString(sum[:])
	m.portsMu.Lock()
	defer m.portsMu.Unlock()
	t, ok := m.ports[hash]
	delete(m.ports, hash)
	return t, ok && time.Now().Before(t.expires)
}

// ServePorts accepts ticketed connections on l until ctx ends. manager
// returns the current manager, nil before the host has one.
func ServePorts(ctx context.Context, l net.Listener, manager func() *Manager) {
	go func() {
		<-ctx.Done()
		l.Close()
	}()
	for {
		conn, err := l.Accept()
		if err != nil {
			if ctx.Err() == nil {
				slog.Warn("macOS sandbox port relay stopped", "error", err)
			}
			return
		}
		go func() {
			defer conn.Close()
			if err := servePort(ctx, conn, manager()); err != nil {
				// The caller learns only that the forward closed.
				slog.Info("macOS sandbox port forward refused", "remote", conn.RemoteAddr().String(), "error", err)
			}
		}()
	}
}

func servePort(ctx context.Context, conn net.Conn, m *Manager) error {
	if m == nil {
		return errors.New("host has no sandbox manager")
	}
	_ = conn.SetReadDeadline(time.Now().Add(10 * time.Second))
	reader := bufio.NewReaderSize(conn, 512)
	line, err := reader.ReadSlice('\n')
	if err != nil {
		return errors.New("no ticket preface")
	}
	ticket, ok := strings.CutPrefix(strings.TrimRight(string(line), "\r\n"), portTicketPrefix)
	if !ok || ticket == "" {
		return errors.New("no ticket preface")
	}
	t, ok := m.takePortTicket(ticket)
	if !ok {
		return errors.New("unknown or expired ticket")
	}
	_ = conn.SetReadDeadline(time.Time{})
	if t.reverse && t.connection == "" {
		return m.serveReverse(ctx, reader, conn, t)
	}
	if t.session != "" && !t.fresh {
		s, ok := m.session(t.session, t.sandbox, t.port)
		if !ok {
			return errors.New("the connection is gone")
		}
		s.attach(conn, reader)
		return nil
	}
	// A session outlives this relay connection, so its guest connection
	// gets its own context.
	guestCtx, cancel := context.WithTimeout(ctx, maxPortConnection)
	guest, done, err := m.openGuest(guestCtx, t)
	if err != nil {
		cancel()
		return err
	}
	if t.session != "" {
		m.startSession(guestCtx, cancel, t, guest, done).attach(conn, reader)
		return nil
	}
	defer cancel()
	defer done()
	defer guest.Close()
	splice(guestCtx, reader, conn, guest)
	return nil
}

// openGuest connects t's guest port, or takes the guest connection a
// reverse forward announced, and counts it as guest work until done.
func (m *Manager) openGuest(ctx context.Context, t portTicket) (io.ReadWriteCloser, func(), error) {
	var claimed reverseConnection
	if t.reverse {
		c, ok := m.claimReverse(t.connection)
		if !ok || c.sandbox != t.sandbox || c.port != t.port {
			return nil, nil, errors.New("the connection is gone")
		}
		claimed = c
	}
	r, done, err := m.startGuestWork(ctx, t.sandbox)
	if err != nil {
		return nil, nil, err
	}
	var guest io.ReadWriteCloser
	if t.reverse {
		runtime, ok := m.Runtime.(reverseRuntime)
		if !ok {
			err = errors.New("runtime cannot forward ports")
		} else {
			guest, err = runtime.Take(ctx, r, t.port, claimed.guestID)
		}
	} else {
		connector, ok := m.Runtime.(portConnector)
		if !ok {
			err = errors.New("runtime cannot forward ports")
		} else {
			guest, err = connector.Connect(ctx, r, t.port)
		}
	}
	if err != nil {
		done()
		return nil, nil, err
	}
	return guest, done, nil
}

type closeWriter interface{ CloseWrite() error }

// splice copies both ways, passing each side's end of stream on as a half
// close, and returns when both directions finished or ctx ends.
func splice(ctx context.Context, clientReader io.Reader, client net.Conn, guest io.ReadWriteCloser) {
	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		_, _ = io.Copy(guest, clientReader)
		if cw, ok := guest.(closeWriter); ok {
			_ = cw.CloseWrite()
		}
	}()
	go func() {
		defer wg.Done()
		_, _ = io.Copy(client, guest)
		if cw, ok := client.(closeWriter); ok {
			_ = cw.CloseWrite()
		}
	}()
	finished := make(chan struct{})
	go func() {
		wg.Wait()
		close(finished)
	}()
	select {
	case <-finished:
	case <-ctx.Done():
		_ = client.Close()
		_ = guest.Close()
		<-finished
	}
}

// Connect runs the guest bridge's connect op and returns its stream once the
// guest reports the port connected.
func (t *TartRuntime) Connect(ctx context.Context, r *Record, port int) (io.ReadWriteCloser, error) {
	stream, err := t.bridgeStream(ctx, r, map[string]any{"op": "connect", "port": port}, "connected")
	if err != nil {
		return nil, errors.New("nothing is listening on the guest port")
	}
	return stream, nil
}

// bridgeStream runs one guest bridge op that answers a first line of type
// want and then streams, and returns that stream.
func (t *TartRuntime) bridgeStream(ctx context.Context, r *Record, req map[string]any, want string) (*guestStream, error) {
	data, err := json.Marshal(req)
	if err != nil {
		return nil, err
	}
	c := t.client(r)
	cmd := exec.CommandContext(ctx, c.Binary, "exec", "-i", r.VMName(), "/bin/sh", "-c", guestBridge)
	cmd.Env = append(os.Environ(), "TART_HOME="+c.HomeDir)
	cmd.WaitDelay = time.Second
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return nil, err
	}
	if err = cmd.Start(); err != nil {
		return nil, err
	}
	g := &guestStream{stdin: stdin, cmd: cmd}
	// The request and its newline go in one write, before any stream bytes
	// (sbx-macos afterRequestLine).
	if _, err = stdin.Write(append(data, '\n')); err != nil {
		g.Close()
		return nil, err
	}
	reader := bufio.NewReader(stdout)
	line, err := reader.ReadSlice('\n')
	var reply guestReply
	if err == nil {
		err = json.Unmarshal(line, &reply)
	}
	if err != nil || reply.Type != want {
		g.Close()
		if reply.Error != "" {
			return nil, errors.New(reply.Error)
		}
		return nil, errors.New("guest bridge did not answer")
	}
	g.Reader = reader
	return g, nil
}

type guestStream struct {
	io.Reader
	stdin io.WriteCloser
	cmd   *exec.Cmd
	once  sync.Once
}

func (g *guestStream) Write(p []byte) (int, error) { return g.stdin.Write(p) }
func (g *guestStream) CloseWrite() error           { return g.stdin.Close() }
func (g *guestStream) Close() error {
	g.once.Do(func() {
		_ = g.stdin.Close()
		_ = g.cmd.Process.Kill()
		_ = g.cmd.Wait()
	})
	return nil
}
