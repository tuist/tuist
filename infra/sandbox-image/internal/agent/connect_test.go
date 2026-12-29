package agent

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"net"
	"testing"
	"time"

	"github.com/tuist/tuist/infra/sandbox-image/internal/protocol"
)

func TestConnectSplicesALoopbackPort(t *testing.T) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	go func() {
		c, err := l.Accept()
		if err != nil {
			return
		}
		// Answers after the client's half-close, as an HTTP/1.0 server can.
		in, _ := io.ReadAll(c)
		_, _ = c.Write(append([]byte("echo:"), in...))
		c.Close()
	}()

	out := connect(t, l.Addr().(*net.TCPAddr).Port, "hello", true)
	if out != "echo:hello" {
		t.Fatalf("got %q", out)
	}
}

func TestConnectEndsWhenTheGuestCloses(t *testing.T) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	go func() {
		c, err := l.Accept()
		if err != nil {
			return
		}
		// Answers and closes while the caller keeps its side open, as a
		// WebSocket caller, which has no half-close, does.
		buf := make([]byte, 5)
		_, _ = io.ReadFull(c, buf)
		_, _ = c.Write(append([]byte("bye:"), buf...))
		c.Close()
	}()

	out := connect(t, l.Addr().(*net.TCPAddr).Port, "hello", false)
	if out != "bye:hello" {
		t.Fatalf("got %q", out)
	}
}

func TestConnectRefusesAPortNothingListensOn(t *testing.T) {
	l, _ := net.Listen("tcp", "127.0.0.1:0")
	port := l.Addr().(*net.TCPAddr).Port
	l.Close()

	host, guest := net.Pipe()
	defer host.Close()
	go (&Handler{}).HandleConn(context.Background(), guest)
	_ = host.SetDeadline(time.Now().Add(10 * time.Second))
	req, _ := json.Marshal(protocol.Request{ID: "c1", Op: protocol.OpConnect, Port: port})
	_, _ = host.Write(append(req, '\n'))
	resp, err := protocol.ReadResponse(bufio.NewReader(host))
	if err != nil || resp.Type != protocol.TypeError {
		t.Fatalf("response = %+v, %v; want an error", resp, err)
	}
}

func connect(t *testing.T, port int, payload string, halfClose bool) string {
	t.Helper()
	// A real socket pair, so half-closes travel like vsock's.
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	go func() {
		c, err := l.Accept()
		if err != nil {
			return
		}
		if !halfClose {
			// Like Firecracker's vsock, which does not carry a guest's
			// half-close to the host: only a full close ends the stream.
			c = struct{ net.Conn }{c}
		}
		(&Handler{}).HandleConn(context.Background(), c)
	}()
	host, err := net.Dial("tcp", l.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer host.Close()
	_ = host.SetDeadline(time.Now().Add(10 * time.Second))
	req, _ := json.Marshal(protocol.Request{ID: "c1", Op: protocol.OpConnect, Port: port})
	_, _ = host.Write(append(req, '\n'))
	r := bufio.NewReader(host)
	started, err := protocol.ReadResponse(r)
	if err != nil || started.Type != protocol.TypeStarted {
		t.Fatalf("started = %+v, %v", started, err)
	}
	_, _ = host.Write([]byte(payload))
	if halfClose {
		_ = host.(*net.TCPConn).CloseWrite()
	}
	out, err := io.ReadAll(r)
	if err != nil {
		t.Fatal(err)
	}
	return string(out)
}
