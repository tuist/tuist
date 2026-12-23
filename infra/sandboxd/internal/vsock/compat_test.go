package vsock

import (
	"bufio"
	"context"
	"encoding/binary"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

// TestAgentCompat runs the ops sandboxd sends a running sandbox against real
// sbx-agent builds, one per entry of SBX_AGENT_COMPAT (`name=host:port,...`,
// agents started with -listen tcp://host:port and -workspace SBX_AGENT_COMPAT_DIR;
// the one named `current` must report a protocol version).
// validation/agent-compat.sh builds the agent of the last few releases and
// runs it, because a paused or archived sandbox keeps the agent it booted
// with while the daemon moves on. set_time and configure need a guest
// (clock_settime, /dev/vdb), so only their framing is covered by the unit
// tests.
func TestAgentCompat(t *testing.T) {
	spec := os.Getenv("SBX_AGENT_COMPAT")
	if spec == "" {
		t.Skip("SBX_AGENT_COMPAT is not set; see validation/agent-compat.sh")
	}
	dir := os.Getenv("SBX_AGENT_COMPAT_DIR")
	for _, entry := range strings.Split(spec, ",") {
		name, addr, ok := strings.Cut(entry, "=")
		if !ok {
			t.Fatalf("bad SBX_AGENT_COMPAT entry %q", entry)
		}
		t.Run(name, func(t *testing.T) {
			c := NewClient(func(ctx context.Context) (net.Conn, error) {
				var d net.Dialer
				return d.DialContext(ctx, "tcp", addr)
			})
			ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
			defer cancel()

			pong, err := c.WaitReady(ctx, 10*time.Second)
			if err != nil {
				t.Fatalf("ping: %v", err)
			}
			t.Logf("agent %q, protocol %d", pong.AgentVersion, pong.ProtocolVersion)
			if name == "current" && pong.ProtocolVersion < 1 {
				t.Fatalf("the current agent reports no protocol version")
			}

			path := filepath.Join(dir, name+".txt")
			if err := c.WriteFile(ctx, path, 0o640, []byte("written by sandboxd\n")); err != nil {
				t.Fatalf("write_file: %v", err)
			}
			if info, err := os.Stat(path); err != nil || info.Mode().Perm() != 0o640 {
				t.Fatalf("write_file left %v, %v", info, err)
			}

			var stdout, stderr strings.Builder
			code, err := c.Exec(ctx, ExecRequest{
				Cmd: []string{"/bin/sh", "-c", `cat "$F"; echo "cwd=$(pwd)"; echo oops >&2; exit 3`},
				Env: map[string]string{"F": path},
			}, func(stream string, data []byte) {
				if stream == "stdout" {
					stdout.Write(data)
				} else {
					stderr.Write(data)
				}
			})
			if err != nil || code != 3 {
				t.Fatalf("exec: code %d, %v", code, err)
			}
			if want := "written by sandboxd\ncwd=" + dir + "\n"; stdout.String() != want || stderr.String() != "oops\n" {
				t.Fatalf("exec output: stdout %q (want %q), stderr %q", stdout.String(), want, stderr.String())
			}

			code, err = c.Exec(ctx, ExecRequest{Cmd: []string{"/bin/sleep", "30"}, TimeoutMs: 200}, nil)
			if err != nil || code != 124 {
				t.Fatalf("exec timeout: code %d (want 124), %v", code, err)
			}

			proc, err := c.Start(ctx, ExecRequest{Cmd: []string{"/bin/sleep", "30"}}, nil)
			if err != nil {
				t.Fatalf("start: %v", err)
			}
			if err := c.Kill(ctx, proc.ID(), int(syscall.SIGTERM)); err != nil {
				t.Fatalf("kill: %v", err)
			}
			waitCtx, waitCancel := context.WithTimeout(ctx, 10*time.Second)
			defer waitCancel()
			if code, err := proc.Wait(waitCtx); err != nil || code == 0 {
				t.Fatalf("killed exec: code %d, %v", code, err)
			}

			if err := c.Kill(ctx, "no-such-exec", int(syscall.SIGTERM)); err == nil {
				t.Fatalf("kill of an unknown exec succeeded")
			}

			if pong.ProtocolVersion >= 2 {
				checkPTY(ctx, t, c)
			}
			if pong.ProtocolVersion >= 3 {
				checkConnect(ctx, t, c)
			}
			if pong.ProtocolVersion >= 4 {
				checkPipes(ctx, t, c)
			}
		})
	}
}

// checkPTY drives a terminal with sbx-agent's PTY frames: a type byte, a
// big-endian uint32 length and the payload (0 data, 4 exit).
func checkPTY(ctx context.Context, t *testing.T, c *Client) {
	conn, err := c.OpenPTY(ctx, PTYRequest{Cmd: `read line; echo "got-$line"; exit 5`, Term: "xterm", Rows: 30, Cols: 90})
	if err != nil {
		t.Fatalf("pty: %v", err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(20 * time.Second))
	input := []byte("abc\r")
	frame := append([]byte{0, 0, 0, 0, byte(len(input))}, input...)
	if _, err := conn.Write(frame); err != nil {
		t.Fatalf("pty write: %v", err)
	}
	var output strings.Builder
	for {
		var header [5]byte
		if _, err := io.ReadFull(conn, header[:]); err != nil {
			t.Fatalf("pty read after %q: %v", output.String(), err)
		}
		payload := make([]byte, binary.BigEndian.Uint32(header[1:]))
		if _, err := io.ReadFull(conn, payload); err != nil {
			t.Fatalf("pty read: %v", err)
		}
		if header[0] == 0 {
			output.Write(payload)
			continue
		}
		if header[0] != 4 || binary.BigEndian.Uint32(payload) != 5 || !strings.Contains(output.String(), "got-abc") {
			t.Fatalf("pty ended with frame %d %v after %q", header[0], payload, output.String())
		}
		return
	}
}

// checkConnect forwards a guest loopback port: the agent runs on this host,
// so its loopback is the test's.
func checkConnect(ctx context.Context, t *testing.T, c *Client) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	go func() {
		server, err := l.Accept()
		if err != nil {
			return
		}
		defer server.Close()
		line, _ := bufio.NewReader(server).ReadString('\n')
		_, _ = io.WriteString(server, "echo:"+line)
	}()
	conn, err := c.Connect(ctx, l.Addr().(*net.TCPAddr).Port)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(20 * time.Second))
	if _, err := io.WriteString(conn, "ping\n"); err != nil {
		t.Fatalf("connect write: %v", err)
	}
	if out, err := io.ReadAll(conn); err != nil || string(out) != "echo:ping\n" {
		t.Fatalf("connect read %q, %v", out, err)
	}
}

// checkPipes runs a command without a terminal: stderr comes in frames of its
// own (5), and stdout byte-exact.
func checkPipes(ctx context.Context, t *testing.T, c *Client) {
	conn, err := c.OpenPTY(ctx, PTYRequest{Cmd: `cat; echo oops >&2; exit 6`, Pipes: true})
	if err != nil {
		t.Fatalf("pipes: %v", err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(20 * time.Second))
	// Data "a\nb\x04", then the end of input.
	if _, err := conn.Write([]byte{0, 0, 0, 0, 4, 'a', '\n', 'b', 4, 2, 0, 0, 0, 0}); err != nil {
		t.Fatalf("pipes write: %v", err)
	}
	output := map[byte]string{}
	for {
		var header [5]byte
		if _, err := io.ReadFull(conn, header[:]); err != nil {
			t.Fatalf("pipes read after %q: %v", output, err)
		}
		payload := make([]byte, binary.BigEndian.Uint32(header[1:]))
		if _, err := io.ReadFull(conn, payload); err != nil {
			t.Fatalf("pipes read: %v", err)
		}
		if header[0] != 4 {
			output[header[0]] += string(payload)
			continue
		}
		if code := binary.BigEndian.Uint32(payload); code != 6 || output[0] != "a\nb\x04" || !strings.Contains(output[5], "oops\n") {
			t.Fatalf("pipes ended with %d after %q", code, output)
		}
		return
	}
}
