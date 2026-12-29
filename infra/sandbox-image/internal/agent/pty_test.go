package agent

import (
	"bufio"
	"context"
	"encoding/binary"
	"encoding/json"
	"net"
	"strconv"
	"strings"
	"syscall"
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

// runPipes runs command without a terminal, sends stdin and its end, and
// returns stdout, stderr and the exit code.
func runPipes(t *testing.T, command, stdin string) (string, string, int32) {
	t.Helper()
	host, guest := net.Pipe()
	defer host.Close()
	go (&Handler{}).HandleConn(context.Background(), guest)
	_ = host.SetDeadline(time.Now().Add(20 * time.Second))
	req, _ := json.Marshal(protocol.Request{ID: "p", Op: protocol.OpPTY, Cmd: []string{command}, Pipes: true})
	go func() {
		_, _ = host.Write(append(req, '\n'))
		_ = writePTYFrame(host, protocol.PTYData, []byte(stdin))
		_ = writePTYFrame(host, protocol.PTYEOF, nil)
	}()
	r := bufio.NewReader(host)
	if started, err := protocol.ReadResponse(r); err != nil || started.Type != protocol.TypeStarted {
		t.Fatalf("started = %+v, %v", started, err)
	}
	var stdout, stderr strings.Builder
	for {
		typ, payload, err := readPTYFrame(r)
		if err != nil {
			t.Fatalf("reading frames after %q: %v", stdout.String(), err)
		}
		switch typ {
		case protocol.PTYData:
			stdout.Write(payload)
		case protocol.PTYStderr:
			stderr.Write(payload)
		case protocol.PTYExit:
			return stdout.String(), stderr.String(), int32(binary.BigEndian.Uint32(payload))
		}
	}
}

func TestPipesKeepStreamsApartAndByteExact(t *testing.T) {
	// ^D and ^C are data without a terminal, and newlines stay bare.
	script := "[ -t 0 ] && echo tty\nprintf 'a\\nb\\004\\003c\\n'\necho oops >&2\nexit 7\n"
	stdout, stderr, code := runPipes(t, "sh -s", script)
	// The login shell's profile may write to stderr before the command does.
	if stdout != "a\nb\x04\x03c\n" || !strings.HasSuffix(stderr, "oops\n") || code != 7 {
		t.Fatalf("stdout %q, stderr %q, code %d", stdout, stderr, code)
	}
}

func TestPipesEndWithTheCommandNotItsBackgroundJobs(t *testing.T) {
	begun := time.Now()
	stdout, _, code := runPipes(t, "sleep 15 & echo $!", "")
	if code != 0 || time.Since(begun) > 10*time.Second {
		t.Fatalf("code %d after %s", code, time.Since(begun))
	}
	pid, err := strconv.Atoi(strings.TrimSpace(stdout))
	if err != nil {
		t.Fatal(err)
	}
	// The job outlives the session: a server started over SSH keeps running.
	if err := syscall.Kill(pid, 0); err != nil {
		t.Fatalf("the background job ended with the session: %v", err)
	}
	_ = syscall.Kill(pid, syscall.SIGKILL)
}
