package sandbox

import (
	"crypto/sha256"
	"encoding/hex"
	"testing"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

func ptyArgs(ticket string, expires time.Time) protocol.OpenPTYArgs {
	digest := sha256.Sum256([]byte(ticket))
	return protocol.OpenPTYArgs{SandboxID: "sbx", TicketSHA256: hex.EncodeToString(digest[:]), ExpiresAtMs: expires.UnixMilli()}
}

func admit(p *PTYs, args protocol.OpenPTYArgs) error {
	return p.admitTicket(args.SandboxID, args.TicketSHA256, args.ExpiresAtMs, 0, func() {})
}

func TestPTYTicketsAreSingleUseAndExpire(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	ptys := NewPTYs()
	ptys.now = func() time.Time { return now }

	if err := admit(ptys, ptyArgs("a", now.Add(time.Minute))); err != nil {
		t.Fatal(err)
	}
	if ticket, ok := ptys.takeTicket("wrong"); ok {
		t.Fatalf("an unknown ticket opened %s", ticket.sandboxID)
	}
	if ticket, ok := ptys.takeTicket("a"); !ok || ticket.sandboxID != "sbx" {
		t.Fatalf("take = %q, %v", ticket.sandboxID, ok)
	}
	if _, ok := ptys.takeTicket("a"); ok {
		t.Fatal("a ticket opened twice")
	}

	if err := admit(ptys, ptyArgs("b", now.Add(time.Minute))); err != nil {
		t.Fatal(err)
	}
	now = now.Add(time.Minute)
	if _, ok := ptys.takeTicket("b"); ok {
		t.Fatal("an expired ticket opened")
	}

	// The server cannot leave a ticket waiting for long, nor admit one already expired.
	for _, expires := range []time.Time{now, now.Add(-time.Second), now.Add(3 * time.Minute)} {
		if err := admit(ptys, ptyArgs("c", expires)); err == nil {
			t.Errorf("admitted a ticket expiring at %v", expires.Sub(now))
		}
	}
	if err := admit(ptys, protocol.OpenPTYArgs{SandboxID: "sbx", TicketSHA256: "zz", ExpiresAtMs: now.Add(time.Minute).UnixMilli()}); err == nil {
		t.Error("admitted a malformed digest")
	}
}
