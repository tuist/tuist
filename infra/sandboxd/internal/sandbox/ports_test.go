package sandbox

import (
	"testing"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/vsock"
)

func TestPortTicketsCarryTheirPortAndOpenOnlyPorts(t *testing.T) {
	m := &Manager{ptys: NewPTYs(), ports: NewPTYs()}
	args := ptyArgs("p", time.Now().Add(time.Minute))
	if err := m.ports.admitTicket(args.SandboxID, args.TicketSHA256, args.ExpiresAtMs, 3000, func() {}); err != nil {
		t.Fatal(err)
	}
	// A port ticket is not a terminal's.
	if _, _, err := m.OpenPTY(t.Context(), "p", vsock.PTYRequest{}); err != ErrPTYRefused {
		t.Fatalf("a port ticket opened a terminal: %v", err)
	}
	if admitted, ok := m.ports.takeTicket("p"); !ok || admitted.port != 3000 || admitted.sandboxID != "sbx" {
		t.Fatalf("take = %+v, %v", admitted, ok)
	}
	if _, _, err := m.OpenPort(t.Context(), "p"); err != ErrPortRefused {
		t.Fatalf("a ticket opened twice: %v", err)
	}
}
