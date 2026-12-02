package macosandbox

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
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
}
