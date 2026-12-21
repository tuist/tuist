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
	// A caller that half-closes its side still reads the whole answer: its
	// end of stream reaches the guest's port as a half-close.
	go func() {
		_, _ = io.Copy(guest, conn)
		if half, ok := guest.(*net.TCPConn); ok {
			_ = half.CloseWrite()
		}
	}()
	// The guest's end of stream ends the whole connection. Firecracker does
	// not pass a guest's vsock half-close on to the host, so a half-close
	// here would leave the host waiting, and the caller's WebSocket open,
	// until the caller gave up.
	_, _ = io.Copy(conn, guest)
	return nil
}
