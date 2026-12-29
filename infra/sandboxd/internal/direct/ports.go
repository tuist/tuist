package direct

import (
	"bufio"
	"context"
	"errors"
	"io"
	"log/slog"
	"net"
	"strings"
	"time"
)

const (
	portTicketPrefix = "tuist-port-ticket "
	// The caller sends its preface right after it connects.
	portPrefaceTimeout = 10 * time.Second
	// A forwarded connection holds its sandbox busy, so it ends after the
	// longest exec, as on a macOS host.
	maxPortConnection = time.Hour
)

// PortOpener redeems a port relay ticket (sandbox.Manager).
type PortOpener interface {
	OpenPort(ctx context.Context, ticket string) (net.Conn, func(), error)
}

// ServePortRelay serves PORT_RELAY_ADDR, the Linux counterpart of a macOS
// host's port relay: a caller the server admitted with open_port sends
// "tuist-port-ticket <ticket>\n" and then the connection's bytes, which the
// node splices with the guest's loopback port. A refused ticket, or nothing
// listening on the port, closes the connection without an answer, so the
// caller learns no more than on a macOS host.
func ServePortRelay(ctx context.Context, l net.Listener, ports PortOpener, log *slog.Logger) error {
	go func() {
		<-ctx.Done()
		_ = l.Close()
	}()
	for {
		conn, err := l.Accept()
		if err != nil {
			if ctx.Err() != nil {
				return nil
			}
			var netErr net.Error
			if errors.As(err, &netErr) && netErr.Timeout() {
				time.Sleep(100 * time.Millisecond)
				continue
			}
			return err
		}
		go relayPort(ctx, conn, ports, log)
	}
}

func relayPort(ctx context.Context, client net.Conn, ports PortOpener, log *slog.Logger) {
	defer client.Close()
	_ = client.SetReadDeadline(time.Now().Add(portPrefaceTimeout))
	reader := bufio.NewReaderSize(client, 512)
	line, err := reader.ReadSlice('\n')
	if err != nil {
		return
	}
	ticket, ok := strings.CutPrefix(strings.TrimSuffix(string(line), "\n"), portTicketPrefix)
	if !ok || ticket == "" {
		return
	}
	_ = client.SetReadDeadline(time.Time{})
	ctx, cancel := context.WithTimeout(ctx, maxPortConnection)
	defer cancel()
	guest, release, err := ports.OpenPort(ctx, ticket)
	if err != nil {
		log.Info("port relay connection refused", "error", err)
		return
	}
	defer release()
	defer guest.Close()
	stop := context.AfterFunc(ctx, func() {
		_ = client.Close()
		_ = guest.Close()
	})
	defer stop()
	done := make(chan struct{}, 2)
	go func() {
		// Bytes the caller sent after its preface sit in the reader.
		_, _ = io.Copy(guest, reader)
		closeWrite(guest)
		done <- struct{}{}
	}()
	go func() {
		_, _ = io.Copy(client, guest)
		closeWrite(client)
		done <- struct{}{}
	}()
	<-done
	<-done
}
