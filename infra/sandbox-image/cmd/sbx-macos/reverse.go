//go:build darwin || linux

package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

// A reverse forward (`tuist sandbox port-forward -R`) listens on the guest's
// loopback and carries each connection a guest process makes back to the
// client that asked for it, like `ssh -R`. The listen op holds the listener
// and reports each accepted connection; the host then runs one take op per
// connection, which reaches the listen op through a Unix socket in the
// guest user's own directory, receives the connection's socket over it
// (SCM_RIGHTS) and splices it with its stdio. The listen op keeps no copy,
// so a connection lives exactly as long as its take op: the host ends a
// listen whenever the client's WebSocket drops, as on a server deploy, by
// killing its `tart exec`, which also ends the guest process (staging,
// 2026-12-04: a claimed connection the listen op still carried was cut
// within 3 s of the drop).
// Nothing here dials past the guest: the client decides where a connection
// goes.

// pendingTake is how long an accepted connection waits for its take op.
const pendingTake = time.Minute

// listenHeartbeat is how often the listen op writes {"type":"alive"}. The
// host ends a forward by killing its `tart exec`, which does not always pass
// stdin's end of stream on to the guest, so a failed write is how the listen
// op learns the forward is gone and frees the port. The host skips the line.
var listenHeartbeat = 5 * time.Second

// reverseDir holds one Unix socket per listening port.
var reverseDir = func() string { return filepath.Join(root(), "reverse") }

func reverseSocket(port int) string {
	return filepath.Join(reverseDir(), strconv.Itoa(port)+".sock")
}

// listenReverse binds port on 127.0.0.1 (and ::1 when the guest has it) and
// writes {"type":"listening"}, then {"type":"accepted","id":…} for each
// connection, to out. When in reaches end of stream, which is the host ending
// the forward, it closes the listener, its socket and every connection no take
// op claimed, and returns, so the port is free for the next forward at once.
func listenReverse(port int, in io.Reader, out io.Writer) error {
	if port < 1 || port > 65535 {
		return errors.New("invalid port")
	}
	// When the host's `tart exec` is gone, the next heartbeat goes to a closed
	// stdout, and Go ends a process whose write to fd 1 fails with SIGPIPE.
	// Ignored, the write fails and stops the listener, which removes its
	// socket. The listen op starts no process that would inherit it.
	signal.Ignore(syscall.SIGPIPE)
	tcp, err := net.Listen("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)))
	if err != nil {
		return fmt.Errorf("cannot listen on port %d: %w", port, err)
	}
	listeners := []net.Listener{tcp}
	if tcp6, err := net.Listen("tcp", net.JoinHostPort("::1", strconv.Itoa(port))); err == nil {
		listeners = append(listeners, tcp6)
	}
	if err = os.MkdirAll(reverseDir(), 0o700); err != nil {
		closeAll(listeners)
		return err
	}
	// The TCP port is ours, so a socket left at its path is a dead listener's.
	path := reverseSocket(port)
	_ = os.Remove(path)
	takes, err := net.Listen("unix", path)
	if err != nil {
		closeAll(listeners)
		return err
	}
	var outMu sync.Mutex
	write := func(r response) error {
		outMu.Lock()
		defer outMu.Unlock()
		return json.NewEncoder(out).Encode(r)
	}
	var mu sync.Mutex
	pending := map[string]net.Conn{}
	next := 0
	done := make(chan struct{})
	stop := sync.OnceFunc(func() {
		close(done)
		// Removed before the TCP port is freed, so a later listen on it
		// cannot have its socket removed by this one.
		_ = os.Remove(path)
		_ = takes.Close()
		closeAll(listeners)
		mu.Lock()
		for id, conn := range pending {
			_ = conn.Close()
			delete(pending, id)
		}
		mu.Unlock()
	})
	defer stop()

	if err = write(response{Type: "listening"}); err != nil {
		return err
	}
	for _, l := range listeners {
		go func() {
			for {
				conn, err := l.Accept()
				if err != nil {
					return
				}
				mu.Lock()
				next++
				id := strconv.Itoa(next)
				pending[id] = conn
				mu.Unlock()
				time.AfterFunc(pendingTake, func() {
					mu.Lock()
					defer mu.Unlock()
					if pending[id] == conn {
						delete(pending, id)
						_ = conn.Close()
					}
				})
				if write(response{Type: "accepted", ID: id}) != nil {
					stop()
					return
				}
			}
		}()
	}
	go func() {
		for {
			conn, err := takes.Accept()
			if err != nil {
				return
			}
			go func() {
				defer conn.Close()
				_ = conn.SetReadDeadline(time.Now().Add(10 * time.Second))
				line, err := bufio.NewReaderSize(conn, 64).ReadString('\n')
				if err != nil {
					return
				}
				_ = conn.SetReadDeadline(time.Time{})
				id := strings.TrimSpace(line)
				mu.Lock()
				accepted, ok := pending[id]
				delete(pending, id)
				mu.Unlock()
				if !ok {
					_, _ = conn.Write([]byte("-\n"))
					return
				}
				defer accepted.Close()
				if handOver(conn.(*net.UnixConn), accepted.(*net.TCPConn)) != nil {
					return
				}
				// Keep this copy of the socket until the take op closes its
				// end, which it does once it holds the connection: closing it
				// while the handover is in flight made the take op read a
				// false end of stream from the guest process (macOS, 6 of 40
				// runs).
				_ = conn.SetReadDeadline(time.Now().Add(handOverWait))
				_, _ = io.Copy(io.Discard, conn)
			}()
		}
	}()
	ticker := time.NewTicker(listenHeartbeat)
	go func() {
		defer ticker.Stop()
		for {
			select {
			case <-done:
				return
			case <-ticker.C:
				if write(response{Type: "alive"}) != nil {
					stop()
					return
				}
			}
		}
	}()
	// The host keeps stdin open for as long as it forwards; when it is gone
	// without closing stdin, a failed write stops the listener instead.
	go func() {
		_, _ = io.Copy(io.Discard, in)
		stop()
	}()
	<-done
	stop()
	return nil
}

// handOverWait bounds how long the listen op keeps a handed-over socket for a
// take op that never confirms it.
const handOverWait = 10 * time.Second

// handOver sends a take op "+\n" with the accepted connection's socket.
func handOver(to *net.UnixConn, accepted *net.TCPConn) error {
	f, err := accepted.File()
	if err != nil {
		return err
	}
	defer f.Close()
	_, _, err = to.WriteMsgUnix([]byte("+\n"), syscall.UnixRights(int(f.Fd())), nil)
	return err
}

// take splices stdio with connection id of the listen op on port, after a
// "connected" line, as connect does with a loopback port.
func take(port int, id string, in io.Reader, out io.Writer) error {
	if port < 1 || port > 65535 || id == "" || strings.ContainsAny(id, "\r\n") {
		return errors.New("invalid connection")
	}
	conn, err := net.DialTimeout("unix", reverseSocket(port), 5*time.Second)
	if err != nil {
		return errors.New("nothing forwards that port")
	}
	defer conn.Close()
	if _, err = conn.Write([]byte(id + "\n")); err != nil {
		return err
	}
	// At most the reply's two bytes, so nothing of the stream is read into a
	// buffer here when a listen op from before the handover splices it.
	reply := make([]byte, 2)
	oob := make([]byte, syscall.CmsgSpace(4))
	n, oobn, _, _, err := conn.(*net.UnixConn).ReadMsgUnix(reply, oob)
	if err == nil && n < 2 {
		_, err = io.ReadFull(conn, reply[n:])
	}
	if err != nil || string(reply) != "+\n" {
		return errors.New("the connection is gone")
	}
	accepted, err := receivedConn(oob[:oobn])
	if err != nil {
		return err
	}
	if accepted == nil {
		return spliceStdio(conn, in, out, halfCloseGrace)
	}
	defer accepted.Close()
	_ = conn.Close()
	return spliceStdio(accepted, in, out, halfCloseGrace)
}

// receivedConn is the connection a listen op handed over in oob, or nil when
// it sent none.
func receivedConn(oob []byte) (net.Conn, error) {
	msgs, err := syscall.ParseSocketControlMessage(oob)
	if err != nil || len(msgs) == 0 {
		return nil, nil
	}
	var fds []int
	for i := range msgs {
		if more, err := syscall.ParseUnixRights(&msgs[i]); err == nil {
			fds = append(fds, more...)
		}
	}
	if len(fds) != 1 {
		for _, fd := range fds {
			_ = syscall.Close(fd)
		}
		return nil, errors.New("the connection is gone")
	}
	f := os.NewFile(uintptr(fds[0]), "reverse-connection")
	defer f.Close()
	return net.FileConn(f)
}

// halfCloseGrace is how long the take op still passes in to conn after conn
// ended its side. The host normally closes in sooner; the cap covers a host
// that went away without closing it.
const halfCloseGrace = 10 * time.Second

// spliceStdio writes a "connected" line, then copies in to conn and conn to
// out until conn ends, passing in's end of stream on as a half close. For up
// to grace after conn ends, bytes from in still reach conn: a reverse
// forward's guest process is a client that may send its request and close
// its write side before the reply comes. A forward's guest process is the
// server, whose end is the end of the connection, so connect passes 0: the
// client's end of stream would otherwise come grace late, as every forward
// to a server that closes did (2026-12-03, 10 s per connection).
func spliceStdio(conn net.Conn, in io.Reader, out io.Writer, grace time.Duration) error {
	if err := json.NewEncoder(out).Encode(response{Type: "connected"}); err != nil {
		return err
	}
	sent := make(chan struct{})
	go func() {
		defer close(sent)
		_, _ = io.Copy(conn, in)
		closeWrite(conn)
	}()
	_, err := io.Copy(out, conn)
	if grace > 0 {
		select {
		case <-sent:
		case <-time.After(grace):
		}
	}
	return err
}

// splicePair copies both ways between a and b, passing each end of stream on
// as a half close, until both directions finished.
func splicePair(a, b net.Conn) {
	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		_, _ = io.Copy(a, b)
		closeWrite(a)
	}()
	go func() {
		defer wg.Done()
		_, _ = io.Copy(b, a)
		closeWrite(b)
	}()
	wg.Wait()
}

func closeWrite(conn net.Conn) {
	if cw, ok := conn.(interface{ CloseWrite() error }); ok {
		_ = cw.CloseWrite()
	}
}

func closeAll(listeners []net.Listener) {
	for _, l := range listeners {
		_ = l.Close()
	}
}
