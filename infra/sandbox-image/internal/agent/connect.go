package agent

import (
	"context"
	"fmt"
	"io"
	"net"
	"strconv"
	"time"

	"github.com/tuist/tuist/infra/sandbox-image/internal/protocol"
)

// connect splices conn with one TCP connection to req.Port on the guest's
// loopback once the started frame is out, for a forwarded port. Only the
// loopback: the caller chooses the port, never the address.
func (h *Handler) connect(ctx context.Context, req *protocol.Request, conn io.ReadWriter, w *protocol.Writer) error {
	if req.Port < 1 || req.Port > 65535 {
		return fmt.Errorf("connect: invalid port %d", req.Port)
	}
	dialer := net.Dialer{Timeout: 5 * time.Second}
	port := strconv.Itoa(req.Port)
	guest, err := dialer.DialContext(ctx, "tcp", net.JoinHostPort("127.0.0.1", port))
	if err != nil {
		var err6 error
		if guest, err6 = dialer.DialContext(ctx, "tcp", net.JoinHostPort("::1", port)); err6 != nil {
			return fmt.Errorf("connect: nothing listens on port %d: %w", req.Port, err)
		}
	}
	defer guest.Close()
	if err := w.Send(protocol.Started(req.ID, "")); err != nil {
		return nil
	}
	done := make(chan struct{}, 2)
	go func() {
		_, _ = io.Copy(guest, conn)
		if half, ok := guest.(*net.TCPConn); ok {
			_ = half.CloseWrite()
		}
		done <- struct{}{}
	}()
	go func() {
		_, _ = io.Copy(conn, guest)
		if half, ok := conn.(interface{ CloseWrite() error }); ok {
			_ = half.CloseWrite()
		}
		done <- struct{}{}
	}()
	// Both directions end before the vsock connection closes, so a client
	// that half-closes its side still reads the whole answer.
	<-done
	<-done
	return nil
}
