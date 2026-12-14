package agent

import (
	"bufio"
	"context"
	"encoding/binary"
	"encoding/json"
	"net"
	"strings"
	"testing"
	"time"

	"github.com/tuist/tuist/infra/sandbox-image/internal/protocol"
)

func TestPTYRunsOnATerminalAndReportsTheExit(t *testing.T) {
	host, guest := net.Pipe()
	defer host.Close()
	h := &Handler{}
	go h.HandleConn(context.Background(), guest)
	_ = host.SetDeadline(time.Now().Add(20 * time.Second))

	// The command waits for a line, so the resize lands before stty reads the size.
	req, _ := json.Marshal(protocol.Request{ID: "p1", Op: protocol.OpPTY, Rows: 30, Cols: 100,
		Cmd: []string{`test -t 0 && echo on-a-tty; read line; echo "got $line"; stty size; exit 3`}})
	if _, err := host.Write(append(req, '\n')); err != nil {
		t.Fatal(err)
	}
	r := bufio.NewReader(host)
	started, err := protocol.ReadResponse(r)
	if err != nil || started.Type != protocol.TypeStarted {
		t.Fatalf("started = %+v, %v", started, err)
	}

	go func() {
		var size [4]byte
		binary.BigEndian.PutUint16(size[:], 40)
		binary.BigEndian.PutUint16(size[2:], 120)
		_ = writePTYFrame(host, protocol.PTYResize, size[:])
		_ = writePTYFrame(host, protocol.PTYData, []byte("abc\r"))
	}()

	var output strings.Builder
	for {
		typ, payload, err := readPTYFrame(r)
		if err != nil {
			t.Fatalf("reading frames after %q: %v", output.String(), err)
		}
		if typ == protocol.PTYData {
			output.Write(payload)
			continue
		}
		if typ != protocol.PTYExit || int32(binary.BigEndian.Uint32(payload)) != 3 {
			t.Fatalf("last frame = %d %v, want exit 3", typ, payload)
		}
		break
	}
	for _, want := range []string{"on-a-tty", "got abc", "40 120"} {
		if !strings.Contains(output.String(), want) {
			t.Errorf("output %q lacks %q", output.String(), want)
		}
	}
}

func TestPTYHangsUpWhenTheCallerLeaves(t *testing.T) {
	host, guest := net.Pipe()
	h := &Handler{}
	done := make(chan struct{})
	go func() {
		h.HandleConn(context.Background(), guest)
		close(done)
	}()
	_ = host.SetDeadline(time.Now().Add(20 * time.Second))
	req, _ := json.Marshal(protocol.Request{ID: "p2", Op: protocol.OpPTY, Cmd: []string{"sleep 600"}})
	_, _ = host.Write(append(req, '\n'))
	if started, err := protocol.ReadResponse(bufio.NewReader(host)); err != nil || started.Type != protocol.TypeStarted {
		t.Fatalf("started = %+v, %v", started, err)
	}
	host.Close()
	select {
	case <-done:
	case <-time.After(15 * time.Second):
		t.Fatal("the session outlived its caller")
	}
}
