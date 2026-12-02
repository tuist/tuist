//go:build darwin

package main

import (
	"bytes"
	"context"
	"io"
	"net"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"
)

func TestExecExitCodeAndTimeoutFence(t *testing.T) {
	cmd, err := command(request{Cmd: []string{"/bin/sh", "-c", "exit 7"}, Cwd: t.TempDir()})
	if err != nil {
		t.Fatal(err)
	}
	code, err := run(context.Background(), cmd)
	if err != nil || code != 7 {
		t.Fatalf("code=%d err=%v", code, err)
	}
	cmd, err = command(request{Cmd: []string{"/bin/sh", "-c", "sleep 30 & wait"}, Cwd: t.TempDir()})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
	defer cancel()
	code, err = run(ctx, cmd)
	if err != nil || code != 124 {
		t.Fatalf("timeout code=%d err=%v", code, err)
	}
}
func TestExecFencesBackgroundChildrenAfterLeaderExit(t *testing.T) {
	dir := t.TempDir()
	cmd, err := command(request{Cmd: []string{"/bin/sh", "-c", "sleep 30 </dev/null >/dev/null 2>&1 & echo $! > child"}, Cwd: dir})
	if err != nil {
		t.Fatal(err)
	}
	if _, err = run(context.Background(), cmd); err != nil {
		t.Fatal(err)
	}
	// waitGroup returns only after the process group has disappeared. Checking
	// the actual process table exercises descendant cleanup, not a mocked signal.
	probe := exec.Command("/bin/sh", "-c", "kill -0 $(cat child) 2>/dev/null")
	probe.Dir = dir
	if probe.Run() == nil {
		t.Fatal("background child escaped exec")
	}
}

// start re-executes this binary as the worker; stand in for one that reads
// its request and exits.
func TestMain(m *testing.M) {
	if len(os.Args) == 2 && strings.HasPrefix(os.Args[1], "--worker=") {
		_, _ = io.Copy(io.Discard, os.Stdin)
		os.Exit(0)
	}
	os.Exit(m.Run())
}
func TestStartReusesOnlyARunningWorkerWithTheSameID(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	if err := os.MkdirAll(root(), 0700); err != nil {
		t.Fatal(err)
	}
	running := response{ID: "sesn_1", Running: true, PID: 1}
	if err := save(running); err != nil {
		t.Fatal(err)
	}
	if err := dispatch(request{Op: "start", ID: "sesn_1"}); err != nil {
		t.Fatal(err)
	}
	if s, _ := status(); s.PID != 1 {
		t.Fatalf("retried start replaced the running worker: %+v", s)
	}

	// The previous turn's worker of the same session has exited.
	if err := save(response{ID: "sesn_1", ExitCode: 0, PID: 1}); err != nil {
		t.Fatal(err)
	}
	if err := dispatch(request{Op: "start", ID: "sesn_1"}); err != nil {
		t.Fatal(err)
	}
	if s, _ := status(); s.PID == 1 || !s.Running {
		t.Fatalf("next turn did not start a worker: %+v", s)
	}
}
func TestRejectsMalformedEnvironmentBeforeSpawn(t *testing.T) {
	if _, err := command(request{Cmd: []string{"/usr/bin/true"}, Env: map[string]string{"BAD=KEY": "secret"}}); err == nil {
		t.Fatal("invalid environment accepted")
	}
}

func TestConnectSplicesLoopbackPortAndReportsClosedPorts(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	go func() {
		conn, err := listener.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		data, _ := io.ReadAll(conn)
		_, _ = conn.Write(append([]byte("echo:"), data...))
	}()
	port := listener.Addr().(*net.TCPAddr).Port
	var out bytes.Buffer
	if err = connect(port, strings.NewReader("GET / HTTP/1.1\r\n\r\n"), &out); err != nil {
		t.Fatal(err)
	}
	want := "{\"type\":\"connected\",\"running\":false,\"exit_code\":0}\necho:GET / HTTP/1.1\r\n\r\n"
	if out.String() != want {
		t.Fatalf("out=%q", out.String())
	}

	closed, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	closedPort := closed.Addr().(*net.TCPAddr).Port
	closed.Close()
	out.Reset()
	if err = connect(closedPort, strings.NewReader(""), &out); err == nil || out.Len() != 0 {
		t.Fatalf("err=%v out=%q", err, out.String())
	}
	if err = connect(70000, strings.NewReader(""), &out); err == nil {
		t.Fatal("accepted an invalid port")
	}

	// The request line's newline is not stream data, but a stream that
	// starts with a blank line keeps it.
	rest, _ := io.ReadAll(afterRequestLine(strings.NewReader("\r\n\nGET")))
	if string(rest) != "\nGET" {
		t.Fatalf("rest=%q", rest)
	}
}
