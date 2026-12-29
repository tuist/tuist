package macosandbox

import (
	"bufio"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"net"
	"strconv"
	"testing"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

// Connect stands in for the guest bridge: it dials the port on this host.
func (f *fakeRuntime) Connect(_ context.Context, _ *Record, port int) (io.ReadWriteCloser, error) {
	return net.Dial("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)))
}

func TestPortTicketForwardsOneConnectionToTheGuestPort(t *testing.T) {
	m, _, _, a := harness(t)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	if err := m.Pause(ctx, a.SandboxID); err != nil {
		t.Fatal(err)
	}
	guest, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer guest.Close()
	go func() {
		conn, err := guest.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		data, _ := io.ReadAll(conn)
		_, _ = conn.Write(append([]byte("echo:"), data...))
	}()
	relay, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	m.PortRelay = relay.Addr().String()
	go ServePorts(ctx, relay, func() *Manager { return m })

	open := func(ticket string, life time.Duration) error {
		sum := sha256.Sum256([]byte(ticket))
		_, err := m.OpenPort(ctx, protocol.OpenPortArgs{SandboxID: a.SandboxID, Port: guest.Addr().(*net.TCPAddr).Port, TicketSHA256: hex.EncodeToString(sum[:]), ExpiresAtMs: time.Now().Add(life).UnixMilli()})
		return err
	}
	if err = open("too-long", time.Hour); err == nil {
		t.Fatal("accepted a ticket that outlives a connection attempt")
	}
	if err = open("ticket-1", time.Minute); err != nil {
		t.Fatal(err)
	}
	if m.Snapshot()[0].State != "running" {
		t.Fatal("open_port did not resume the paused sandbox")
	}
	forward := func(preface string) string {
		conn, err := net.Dial("tcp", relay.Addr().String())
		if err != nil {
			t.Fatal(err)
		}
		defer conn.Close()
		// Stream bytes in the preface's segment must reach the guest too.
		if _, err = conn.Write([]byte(preface + "GET / HTTP/1.0\r\n\r\n")); err != nil {
			t.Fatal(err)
		}
		_ = conn.(*net.TCPConn).CloseWrite()
		_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
		out, _ := io.ReadAll(conn)
		return string(out)
	}
	if out := forward("tuist-port-ticket wrong\n"); out != "" {
		t.Fatalf("unknown ticket forwarded: %q", out)
	}
	if out := forward("tuist-port-ticket ticket-1\n"); out != "echo:GET / HTTP/1.0\r\n\r\n" {
		t.Fatalf("out=%q", out)
	}
	if out := forward("tuist-port-ticket ticket-1\n"); out != "" {
		t.Fatalf("ticket honoured twice: %q", out)
	}
	waitForGuestWork(t, m, a.SandboxID)
}

// waitForGuestWork waits until a forward's guest work has ended. That happens
// after the client sees the forward close, and persists the record under Root
// while holding Gate, so returning earlier races TempDir's cleanup.
func waitForGuestWork(t *testing.T, m *Manager, sandboxID string) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		m.Gate.Lock()
		active := m.active[sandboxID]
		m.Gate.Unlock()
		if active == 0 {
			return
		}
		if time.Now().After(deadline) {
			t.Fatal("the forward's guest work never ended")
		}
		time.Sleep(time.Millisecond)
	}
}

// fakeGuestListener stands in for sbx-macos's listen op: the test announces
// accepted connections on it, and Take dials the matching test server.
type fakeGuestListener struct {
	io.Reader
	w      *io.PipeWriter
	closed chan struct{}
}

func (l *fakeGuestListener) Write(p []byte) (int, error) { return len(p), nil }
func (l *fakeGuestListener) Close() error {
	select {
	case <-l.closed:
	default:
		close(l.closed)
		_ = l.w.Close()
	}
	return nil
}

var (
	reverseListeners = map[int]*fakeGuestListener{}
	reverseTakes     = map[string]string{}
)

func (f *fakeRuntime) Listen(_ context.Context, _ *Record, port int) (io.ReadWriteCloser, error) {
	r, w := io.Pipe()
	l := &fakeGuestListener{Reader: r, w: w, closed: make(chan struct{})}
	reverseListeners[port] = l
	return l, nil
}

func (f *fakeRuntime) Take(_ context.Context, _ *Record, _ int, guestID string) (io.ReadWriteCloser, error) {
	addr, ok := reverseTakes[guestID]
	if !ok {
		return nil, io.ErrUnexpectedEOF
	}
	return net.Dial("tcp", addr)
}

func TestReverseTicketsAnnounceAndCarryGuestConnections(t *testing.T) {
	m, _, _, a := harness(t)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	if err := m.Create(ctx, a); err != nil {
		t.Fatal(err)
	}
	relay, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	m.PortRelay = relay.Addr().String()
	go ServePorts(ctx, relay, func() *Manager { return m })
	open := func(ticket, connection string) error {
		sum := sha256.Sum256([]byte(ticket))
		_, err := m.OpenReversePort(ctx, protocol.OpenReversePortArgs{SandboxID: a.SandboxID, Port: 8443, TicketSHA256: hex.EncodeToString(sum[:]), ExpiresAtMs: time.Now().Add(time.Minute).UnixMilli(), ConnectionID: connection})
		return err
	}
	dial := func(ticket string) (net.Conn, *bufio.Reader) {
		conn, err := net.Dial("tcp", relay.Addr().String())
		if err != nil {
			t.Fatal(err)
		}
		if _, err = conn.Write([]byte("tuist-port-ticket " + ticket + "\n")); err != nil {
			t.Fatal(err)
		}
		_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
		return conn, bufio.NewReader(conn)
	}

	if err = open("listen-1", ""); err != nil {
		t.Fatal(err)
	}
	control, lines := dial("listen-1")
	defer control.Close()
	if line, _ := lines.ReadString('\n'); line != "{\"type\":\"listening\"}\n" {
		t.Fatalf("first line %q", line)
	}

	// The guest accepted a connection; the client's target is a test server.
	target, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer target.Close()
	go func() {
		conn, err := target.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		data, _ := io.ReadAll(conn)
		_, _ = conn.Write(append([]byte("echo:"), data...))
	}()
	reverseTakes["g1"] = target.Addr().String()
	_, _ = reverseListeners[8443].w.Write([]byte("{\"type\":\"accepted\",\"id\":\"g1\"}\n"))
	line, _ := lines.ReadString('\n')
	var announced struct{ Type, ID string }
	if err = json.Unmarshal([]byte(line), &announced); err != nil || announced.Type != "connection" || len(announced.ID) != 32 {
		t.Fatalf("announce %q", line)
	}
	if err = open("bogus", "not-announced"); err == nil {
		t.Fatal("admitted a connection nobody announced")
	}
	if err = open("take-1", announced.ID); err != nil {
		t.Fatal(err)
	}
	conn, _ := dial("take-1")
	if _, err = conn.Write([]byte("hello")); err != nil {
		t.Fatal(err)
	}
	_ = conn.(*net.TCPConn).CloseWrite()
	out, _ := io.ReadAll(conn)
	conn.Close()
	if string(out) != "echo:hello" {
		t.Fatalf("out=%q", out)
	}
	if err = open("take-2", announced.ID); err == nil {
		t.Fatal("a connection was claimed twice")
	}

	// The client closing its control connection ends the guest listener.
	control.Close()
	select {
	case <-reverseListeners[8443].closed:
	case <-time.After(5 * time.Second):
		t.Fatal("listener outlived the forward")
	}
	waitForGuestWork(t, m, a.SandboxID)
}
