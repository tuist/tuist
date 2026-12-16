package direct

import (
	"bufio"
	"context"
	"io"
	"log/slog"
	"net"
	"testing"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/sandbox"
)

type fakePorts struct {
	ticket   string
	guest    net.Conn
	released chan struct{}
}

func (f *fakePorts) OpenPort(_ context.Context, ticket string) (net.Conn, func(), error) {
	if ticket != f.ticket {
		return nil, nil, sandbox.ErrPortRefused
	}
	return f.guest, func() { close(f.released) }, nil
}

func startRelay(t *testing.T, ports PortOpener) string {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	go func() { _ = ServePortRelay(ctx, l, ports, slog.New(slog.DiscardHandler)) }()
	return l.Addr().String()
}

func TestPortRelaySplicesTheTicketsPort(t *testing.T) {
	host, guest := net.Pipe()
	ports := &fakePorts{ticket: "good", guest: host, released: make(chan struct{})}
	conn, err := net.Dial("tcp", startRelay(t, ports))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(10 * time.Second))
	// Bytes sent with the preface reach the guest too.
	if _, err := io.WriteString(conn, "tuist-port-ticket good\nGET / HTTP/1.0\r\n\r\n"); err != nil {
		t.Fatal(err)
	}
	_ = guest.SetDeadline(time.Now().Add(10 * time.Second))
	request, err := bufio.NewReader(guest).ReadString('\n')
	if err != nil || request != "GET / HTTP/1.0\r\n" {
		t.Fatalf("guest read %q, %v", request, err)
	}
	if _, err := io.WriteString(guest, "HTTP/1.0 200 OK\r\n\r\n"); err != nil {
		t.Fatal(err)
	}
	guest.Close()
	out, _ := io.ReadAll(conn)
	if string(out) != "HTTP/1.0 200 OK\r\n\r\n" {
		t.Fatalf("caller read %q", out)
	}
	conn.Close()
	select {
	case <-ports.released:
	case <-time.After(5 * time.Second):
		t.Fatal("the sandbox stayed busy after the connection ended")
	}
}

func TestPortRelayClosesARefusedTicket(t *testing.T) {
	ports := &fakePorts{ticket: "good", released: make(chan struct{})}
	addr := startRelay(t, ports)
	for _, preface := range []string{"tuist-port-ticket bad\n", "GET / HTTP/1.1\r\n\r\n"} {
		conn, err := net.Dial("tcp", addr)
		if err != nil {
			t.Fatal(err)
		}
		_ = conn.SetDeadline(time.Now().Add(10 * time.Second))
		_, _ = io.WriteString(conn, preface)
		if out, err := io.ReadAll(conn); err != nil || len(out) != 0 {
			t.Fatalf("preface %q: read %q, %v; want a silent close", preface, out, err)
		}
		conn.Close()
	}
}
