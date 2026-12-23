package direct

import (
	"bufio"
	"context"
	"encoding/base64"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/sandbox"
	"github.com/tuist/tuist/infra/sandboxd/internal/vsock"
)

type fakePTYs struct {
	ticket   string
	req      vsock.PTYRequest
	guest    net.Conn
	released chan struct{}
}

func (f *fakePTYs) OpenPTY(_ context.Context, ticket string, req vsock.PTYRequest) (net.Conn, func(), error) {
	if ticket != f.ticket {
		return nil, nil, sandbox.ErrPTYRefused
	}
	f.req = req
	return f.guest, func() { close(f.released) }, nil
}

func dialPTY(t *testing.T, server *httptest.Server, ticket string) (net.Conn, *bufio.Reader, *http.Response) {
	t.Helper()
	conn, err := net.Dial("tcp", strings.TrimPrefix(server.URL, "http://"))
	if err != nil {
		t.Fatal(err)
	}
	_ = conn.SetDeadline(time.Now().Add(10 * time.Second))
	command := base64.RawURLEncoding.EncodeToString([]byte("uname -a"))
	_, _ = io.WriteString(conn, "GET /v1/pty HTTP/1.1\r\nHost: node\r\nConnection: Upgrade\r\nUpgrade: tuist-pty\r\n"+
		"Authorization: Ticket "+ticket+"\r\nX-Tuist-Pty-Term: xterm\r\nX-Tuist-Pty-Size: 50x132\r\nX-Tuist-Pty-Pipes: true\r\nX-Tuist-Pty-Command: "+command+"\r\n\r\nearly")
	reader := bufio.NewReader(conn)
	res, err := http.ReadResponse(reader, nil)
	if err != nil {
		t.Fatal(err)
	}
	return conn, reader, res
}

func TestPTYSplicesTheTicketsTerminal(t *testing.T) {
	host, guest := net.Pipe()
	ptys := &fakePTYs{ticket: "good", guest: host, released: make(chan struct{})}
	server := httptest.NewServer(NewHandler(&fakeClaims{}, ptys))
	defer server.Close()

	conn, reader, res := dialPTY(t, server, "good")
	defer conn.Close()
	if res.StatusCode != http.StatusSwitchingProtocols {
		t.Fatalf("status = %d", res.StatusCode)
	}
	if ptys.req != (vsock.PTYRequest{Cmd: "uname -a", Term: "xterm", Rows: 50, Cols: 132, Pipes: true}) {
		t.Fatalf("request = %+v", ptys.req)
	}

	// Bytes sent with the request reach the guest first.
	_ = guest.SetDeadline(time.Now().Add(10 * time.Second))
	buf := make([]byte, 5)
	if _, err := io.ReadFull(guest, buf); err != nil || string(buf) != "early" {
		t.Fatalf("guest read %q, %v", buf, err)
	}
	_, _ = guest.Write([]byte("output"))
	got := make([]byte, 6)
	if _, err := io.ReadFull(reader, got); err != nil || string(got) != "output" {
		t.Fatalf("caller read %q, %v", got, err)
	}

	// The guest ending the session ends the caller's and frees the sandbox.
	guest.Close()
	if _, err := reader.ReadByte(); err != io.EOF {
		t.Fatalf("caller read after the guest closed: %v", err)
	}
	select {
	case <-ptys.released:
	case <-time.After(5 * time.Second):
		t.Fatal("the sandbox stayed busy after the session")
	}
}

func TestPTYRefusesUnknownTickets(t *testing.T) {
	ptys := &fakePTYs{ticket: "good", released: make(chan struct{})}
	server := httptest.NewServer(NewHandler(&fakeClaims{}, ptys))
	defer server.Close()

	conn, _, res := dialPTY(t, server, "stolen")
	defer conn.Close()
	if res.StatusCode != http.StatusNotFound {
		t.Fatalf("status = %d", res.StatusCode)
	}
}
