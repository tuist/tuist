//go:build darwin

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
// guest user's own directory and splices that connection with its stdio.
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
// op claimed, so the port is free for the next forward at once. It returns
// once the connections take ops claimed have finished too: they are carried
// by this process, and a listen ends whenever the client's WebSocket drops,
// as on a server deploy, while the connections it handed out resume.
func listenReverse(port int, in io.Reader, out io.Writer) error {
	if port < 1 || port > 65535 {
		return errors.New("invalid port")
	}
	// When the host's `tart exec` is gone, the next heartbeat goes to a closed
	// stdout, and Go ends a process whose write to fd 1 fails with SIGPIPE,
	// taking the claimed connections with it (staging, 2026-12-04: every -R
	// connection cut about 5 s after a server deploy). Ignored, the write
	// fails and stops the listener instead. The listen op starts no process
	// that would inherit it.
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
	// claimed counts the connections take ops are carrying.
	var claimed sync.WaitGroup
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
				if ok {
					claimed.Add(1)
				}
				mu.Unlock()
				if !ok {
					_, _ = conn.Write([]byte("-\n"))
					return
				}
				defer claimed.Done()
				defer accepted.Close()
				if _, err = conn.Write([]byte("+\n")); err != nil {
					return
				}
				splicePair(conn, accepted)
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
	// Once stop finished, pending is empty and no take op claims another.
	stop()
	claimed.Wait()
	return nil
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
	// One byte at a time, so nothing of the stream is read into a buffer here.
	reply := make([]byte, 2)
	if _, err = io.ReadFull(conn, reply); err != nil || string(reply) != "+\n" {
		return errors.New("the connection is gone")
	}
	return spliceStdio(conn, in, out, halfCloseGrace)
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
