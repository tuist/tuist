//go:build darwin || linux

package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net"
	"os"
	"os/exec"
	"strconv"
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
	// A listen op in its own process, as the host runs it.
	if dir := os.Getenv("SBX_TEST_LISTEN_DIR"); dir != "" {
		reverseDir = func() string { return dir }
		listenHeartbeat = 50 * time.Millisecond
		port, _ := strconv.Atoi(os.Getenv("SBX_TEST_LISTEN_PORT"))
		if listenReverse(port, os.Stdin, os.Stdout) != nil {
			os.Exit(1)
		}
		os.Exit(0)
	}
	os.Exit(m.Run())
}

// The host ending a forward kills its `tart exec`, which ends the listen op's
// process; the connections it handed out must outlive it.
func TestReverseForwardKeepsClaimedConnectionsAfterTheListenProcessDies(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "rev")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	previous := reverseDir
	reverseDir = func() string { return dir }
	defer func() { reverseDir = previous }()
	free, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := free.Addr().(*net.TCPAddr).Port
	free.Close()

	listen := exec.Command(os.Args[0])
	listen.Env = append(os.Environ(), "SBX_TEST_LISTEN_DIR="+dir, "SBX_TEST_LISTEN_PORT="+strconv.Itoa(port))
	stdin, err := listen.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	defer stdin.Close()
	stdout, err := listen.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err = listen.Start(); err != nil {
		t.Fatal(err)
	}
	defer listen.Process.Kill()
	lines := bufio.NewReader(stdout)
	next := func() response {
		t.Helper()
		for {
			line, err := lines.ReadBytes('\n')
			var r response
			if err != nil || json.Unmarshal(line, &r) != nil {
				t.Fatalf("line %q, %v", line, err)
			}
			if r.Type != "alive" {
				return r
			}
		}
	}
	if r := next(); r.Type != "listening" {
		t.Fatalf("first line %+v", r)
	}
	app, err := net.Dial("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)))
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()
	accepted := next()
	clientIn, clientStdin := io.Pipe()
	clientOut, clientStdout := io.Pipe()
	took := make(chan error, 1)
	go func() { took <- take(port, accepted.ID, clientIn, clientStdout); clientStdout.Close() }()
	fromGuest := bufio.NewReader(clientOut)
	if line, err := fromGuest.ReadBytes('\n'); err != nil || !bytes.Contains(line, []byte(`"connected"`)) {
		t.Fatalf("take line %q, %v", line, err)
	}

	if err = listen.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	_ = listen.Wait()

	if _, err = clientStdin.Write([]byte("after the drop")); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, len("after the drop"))
	_ = app.SetReadDeadline(time.Now().Add(5 * time.Second))
	if _, err = io.ReadFull(app, got); err != nil || string(got) != "after the drop" {
		t.Fatalf("app got %q, %v", got, err)
	}
	if _, err = app.Write([]byte("reply")); err != nil {
		t.Fatal(err)
	}
	app.(*net.TCPConn).CloseWrite()
	clientStdin.Close()
	if reply, _ := io.ReadAll(fromGuest); string(reply) != "reply" {
		t.Fatalf("client got %q, take: %v", reply, <-took)
	}
	if err = <-took; err != nil {
		t.Fatal(err)
	}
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

// A bridge that dies mid-exec leaves its marker; busy must not report it
// forever, while a live bridge's marker and a fresh legacy one still count.
func TestBusyIgnoresMarkersOfDeadBridges(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	if err := os.MkdirAll(root(), 0700); err != nil {
		t.Fatal(err)
	}
	write := func(name, content string, age time.Duration) string {
		path := root() + "/" + name
		if err := os.WriteFile(path, []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
		at := time.Now().Add(-age)
		if err := os.Chtimes(path, at, at); err != nil {
			t.Fatal(err)
		}
		return path
	}
	dead := exec.Command("/usr/bin/true")
	if err := dead.Run(); err != nil {
		t.Fatal(err)
	}
	stale := write("exec-dead", strconv.Itoa(dead.Process.Pid), 0)
	legacyOld := write("exec-legacy-old", "", 2*time.Hour)
	if busy, err := busy(); err != nil || busy {
		t.Fatalf("dead bridge's markers kept the sandbox busy: busy=%v err=%v", busy, err)
	}
	for _, path := range []string{stale, legacyOld} {
		if _, err := os.Stat(path); !os.IsNotExist(err) {
			t.Fatalf("stale marker %s not removed", path)
		}
	}

	legacy := write("exec-legacy", "", time.Minute)
	if busy, _ := busy(); !busy {
		t.Fatal("a fresh marker from an older bridge must count")
	}
	os.Remove(legacy)
	write("exec-live", strconv.Itoa(os.Getpid()), 0)
	if busy, _ := busy(); !busy {
		t.Fatal("a live bridge's marker must count")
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

	// The host keeps its side open after the guest server's reply, as for
	// any forwarded HTTP request: the server ending the connection ends it.
	go func() {
		conn, err := listener.Accept()
		if err != nil {
			return
		}
		_, _ = conn.Write([]byte("bye"))
		conn.Close()
	}()
	open, keep := io.Pipe()
	defer keep.Close()
	out.Reset()
	started := time.Now()
	if err = connect(port, open, &out); err != nil {
		t.Fatal(err)
	}
	if elapsed := time.Since(started); elapsed > 2*time.Second || !strings.HasSuffix(out.String(), "\nbye") {
		t.Fatalf("connect returned after %v with out=%q", elapsed, out.String())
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

func TestReverseForwardCarriesAGuestConnectionToTheTakeOp(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "rev")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	previous := reverseDir
	reverseDir = func() string { return dir }
	defer func() { reverseDir = previous }()

	free, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := free.Addr().(*net.TCPAddr).Port
	free.Close()

	hostIn, hostStdin := io.Pipe()
	hostStdout, hostOut := io.Pipe()
	listened := make(chan error, 1)
	go func() { listened <- listenReverse(port, hostIn, hostOut); hostOut.Close() }()
	lines := bufio.NewReader(hostStdout)
	readLine := func() response {
		t.Helper()
		line, err := lines.ReadBytes('\n')
		if err != nil {
			t.Fatal(err)
		}
		var r response
		if err = json.Unmarshal(line, &r); err != nil {
			t.Fatal(err)
		}
		return r
	}
	if r := readLine(); r.Type != "listening" {
		t.Fatalf("first line %+v", r)
	}

	// A guest process, such as the simulator's app, connects to the port.
	app, err := net.Dial("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)))
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()
	accepted := readLine()
	if accepted.Type != "accepted" || accepted.ID == "" {
		t.Fatalf("accept line %+v", accepted)
	}
	if err = take(port, "nope", strings.NewReader(""), io.Discard); err == nil {
		t.Fatal("took an unknown connection")
	}

	if _, err = app.Write([]byte("GET /from-guest")); err != nil {
		t.Fatal(err)
	}
	app.(*net.TCPConn).CloseWrite()
	var out bytes.Buffer
	if err = take(port, accepted.ID, strings.NewReader("200 from client"), &out); err != nil {
		t.Fatal(err)
	}
	want := "{\"type\":\"connected\",\"running\":false,\"exit_code\":0}\nGET /from-guest"
	if out.String() != want {
		t.Fatalf("take out=%q", out.String())
	}
	reply, _ := io.ReadAll(app)
	if string(reply) != "200 from client" {
		t.Fatalf("app got %q", reply)
	}
	if err = take(port, accepted.ID, strings.NewReader(""), io.Discard); err == nil {
		t.Fatal("took a connection twice")
	}

	// The host ending the forward closes the listener and its socket.
	hostStdin.Close()
	if err = <-listened; err != nil {
		t.Fatal(err)
	}
	if _, err = net.Dial("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(port))); err == nil {
		t.Fatal("port still listening")
	}
	if _, err = os.Stat(reverseSocket(port)); !os.IsNotExist(err) {
		t.Fatalf("socket left behind: %v", err)
	}
}

// The host ends a forward by killing its `tart exec`, which can leave the
// listen op's stdin open; the port must still free up, or the next forward on
// it fails with "address already in use".
func TestReverseForwardFreesThePortWhenTheHostIsGoneWithoutClosingStdin(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "rev")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	previous, previousHeartbeat := reverseDir, listenHeartbeat
	reverseDir = func() string { return dir }
	listenHeartbeat = 20 * time.Millisecond
	defer func() { reverseDir, listenHeartbeat = previous, previousHeartbeat }()

	free, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := free.Addr().(*net.TCPAddr).Port
	free.Close()

	hostIn, hostStdin := io.Pipe()
	defer hostStdin.Close()
	hostStdout, hostOut := io.Pipe()
	listened := make(chan error, 1)
	go func() { listened <- listenReverse(port, hostIn, hostOut) }()
	lines := bufio.NewReader(hostStdout)
	if line, err := lines.ReadBytes('\n'); err != nil || !bytes.Contains(line, []byte(`"listening"`)) {
		t.Fatalf("first line %q, %v", line, err)
	}

	// The host is gone: nothing reads the output, and stdin stays open.
	hostStdout.Close()
	select {
	case err = <-listened:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("listen op still running")
	}
	l, err := net.Listen("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)))
	if err != nil {
		t.Fatalf("port not freed: %v", err)
	}
	l.Close()
	if _, err = os.Stat(reverseSocket(port)); !os.IsNotExist(err) {
		t.Fatalf("socket left behind: %v", err)
	}
}

// A listen ends whenever the client's WebSocket drops, as on a server deploy,
// while the connections it handed out resume on their own: those must outlive
// it, and the port must still be free for the client's next listen.
func TestReverseForwardKeepsClaimedConnectionsAfterTheListenEnds(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "rev")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	previous := reverseDir
	reverseDir = func() string { return dir }
	defer func() { reverseDir = previous }()

	free, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := free.Addr().(*net.TCPAddr).Port
	free.Close()

	hostIn, hostStdin := io.Pipe()
	hostStdout, hostOut := io.Pipe()
	listened := make(chan error, 1)
	go func() { listened <- listenReverse(port, hostIn, hostOut); hostOut.Close() }()
	lines := bufio.NewReader(hostStdout)
	// The next line other than a heartbeat.
	readLine := func() response {
		t.Helper()
		for {
			line, err := lines.ReadBytes('\n')
			var r response
			if err != nil || json.Unmarshal(line, &r) != nil {
				t.Fatalf("line %q, %v", line, err)
			}
			if r.Type != "alive" {
				return r
			}
		}
	}
	if r := readLine(); r.Type != "listening" {
		t.Fatalf("first line %+v", r)
	}
	app, err := net.Dial("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)))
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()
	accepted := readLine()
	if accepted.Type != "accepted" || accepted.ID == "" {
		t.Fatalf("accept line %+v", accepted)
	}
	// The host keeps reading until it ends the forward.
	go func() { _, _ = io.Copy(io.Discard, lines) }()

	clientIn, clientStdin := io.Pipe()
	clientOut, clientStdout := io.Pipe()
	took := make(chan error, 1)
	go func() { took <- take(port, accepted.ID, clientIn, clientStdout); clientStdout.Close() }()
	fromGuest := bufio.NewReader(clientOut)
	if line, err := fromGuest.ReadBytes('\n'); err != nil || !bytes.Contains(line, []byte(`"connected"`)) {
		t.Fatalf("take line %q, %v", line, err)
	}

	// The client's WebSocket for the listen drops.
	hostStdin.Close()
	deadline := time.Now().Add(5 * time.Second)
	for {
		l, err := net.Listen("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)))
		if err == nil {
			l.Close()
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("port not freed: %v", err)
		}
		time.Sleep(10 * time.Millisecond)
	}
	if _, err = os.Stat(reverseSocket(port)); !os.IsNotExist(err) {
		t.Fatalf("socket left behind: %v", err)
	}
	select {
	case err = <-listened:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("listen op still running after the host ended it")
	}

	// The claimed connection still carries bytes both ways.
	if _, err = clientStdin.Write([]byte("after the drop")); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, len("after the drop"))
	_ = app.SetReadDeadline(time.Now().Add(5 * time.Second))
	if _, err = io.ReadFull(app, got); err != nil || string(got) != "after the drop" {
		t.Fatalf("app got %q, %v", got, err)
	}
	if _, err = app.Write([]byte("reply")); err != nil {
		t.Fatal(err)
	}
	app.(*net.TCPConn).CloseWrite()
	clientStdin.Close()
	reply, _ := io.ReadAll(fromGuest)
	if string(reply) != "reply" {
		t.Fatalf("client got %q", reply)
	}
	if err = <-took; err != nil {
		t.Fatal(err)
	}
}
