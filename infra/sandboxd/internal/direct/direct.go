// Package direct serves claims of claimed execs (DIRECT_EXEC_ADDR) to the
// execution gateway, so an action's request and result skip the server. A
// claim is authorized by its single-use nonce, which the server issues to
// the gateway with the claim; the network policy admits only gateway Pods.
//
// The same listener carries `ssh tuist.run` terminals (GET /v1/pty) to the
// SSH gateway, authorized the same way by a single-use ticket the server
// admitted with open_pty, so a terminal's bytes skip the server too.
package direct

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strings"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/sandbox"
	"github.com/tuist/tuist/infra/sandboxd/internal/vsock"
)

const (
	maxRequestBytes = 4 << 20
	// The server replies to the gateway while its exec is on the way here.
	registrationWait = 2 * time.Second
)

type Claimer interface {
	Claim(ctx context.Context, sandboxID string, nonce []byte, value string, registration time.Duration) (sandbox.ClaimOutcome, error)
}

type claimRequest struct {
	SandboxID string `json:"sandbox_id"`
	Nonce     []byte `json:"nonce"`
	Value     string `json:"value"`
}

type claimResponse struct {
	ExitCode int    `json:"exit_code"`
	Stdout   []byte `json:"stdout"`
}

// PTYOpener redeems a terminal's ticket (sandbox.Manager).
type PTYOpener interface {
	OpenPTY(ctx context.Context, ticket string, req vsock.PTYRequest) (net.Conn, func(), error)
}

func NewHandler(claims Claimer, ptys PTYOpener) http.Handler {
	mux := http.NewServeMux()
	if ptys != nil {
		mux.HandleFunc("GET /v1/pty", func(w http.ResponseWriter, r *http.Request) { servePTY(w, r, ptys) })
	}
	mux.HandleFunc("POST /v1/claims", func(w http.ResponseWriter, r *http.Request) {
		var req claimRequest
		if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxRequestBytes)).Decode(&req); err != nil || req.SandboxID == "" || len(req.Nonce) != 32 {
			http.Error(w, "invalid claim", http.StatusBadRequest)
			return
		}
		outcome, err := claims.Claim(r.Context(), req.SandboxID, req.Nonce, req.Value, registrationWait)
		switch {
		case errors.Is(err, sandbox.ErrClaimRefused):
			http.Error(w, "no such claim", http.StatusNotFound)
			return
		case err != nil:
			http.Error(w, "claim interrupted", http.StatusServiceUnavailable)
			return
		case outcome.Err != nil:
			http.Error(w, "exec failed", http.StatusBadGateway)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(claimResponse{ExitCode: outcome.ExitCode, Stdout: outcome.Stdout})
	})
	return mux
}

// servePTY upgrades to the terminal's PTY frames (sbx-agent's pty op). The
// ticket comes as `Authorization: Ticket <ticket>`; X-Tuist-Pty-Term,
// X-Tuist-Pty-Size (`<rows>x<cols>`) and X-Tuist-Pty-Command (base64url, a
// login shell when absent) shape it.
func servePTY(w http.ResponseWriter, r *http.Request, ptys PTYOpener) {
	ticket, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Ticket ")
	if !ok || ticket == "" || !strings.EqualFold(r.Header.Get("Upgrade"), "tuist-pty") {
		http.Error(w, "invalid terminal request", http.StatusBadRequest)
		return
	}
	req := vsock.PTYRequest{Term: r.Header.Get("X-Tuist-Pty-Term"), Pipes: r.Header.Get("X-Tuist-Pty-Pipes") == "true"}
	if size := r.Header.Get("X-Tuist-Pty-Size"); size != "" {
		if _, err := fmt.Sscanf(size, "%dx%d", &req.Rows, &req.Cols); err != nil {
			http.Error(w, "invalid terminal size", http.StatusBadRequest)
			return
		}
	}
	if command := r.Header.Get("X-Tuist-Pty-Command"); command != "" {
		decoded, err := base64.RawURLEncoding.DecodeString(command)
		if err != nil {
			http.Error(w, "invalid terminal command", http.StatusBadRequest)
			return
		}
		req.Cmd = string(decoded)
	}
	if strings.ContainsAny(req.Term, "\x00\n") || len(req.Term) > 64 {
		http.Error(w, "invalid terminal type", http.StatusBadRequest)
		return
	}
	// The terminal outlives the request; the ticket bounds who opens it.
	guest, release, err := ptys.OpenPTY(context.WithoutCancel(r.Context()), ticket, req)
	switch {
	case errors.Is(err, sandbox.ErrPTYRefused):
		http.Error(w, "no such terminal", http.StatusNotFound)
		return
	case err != nil:
		http.Error(w, "terminal unavailable", http.StatusServiceUnavailable)
		return
	}
	defer release()
	defer guest.Close()
	client, buffered, err := http.NewResponseController(w).Hijack()
	if err != nil {
		return
	}
	defer client.Close()
	if _, err := io.WriteString(client, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: tuist-pty\r\nConnection: Upgrade\r\n\r\n"); err != nil {
		return
	}
	done := make(chan struct{}, 2)
	go func() {
		// Bytes the caller sent after its request sit in the server's reader.
		_, _ = io.Copy(guest, buffered)
		closeWrite(guest)
		done <- struct{}{}
	}()
	go func() {
		_, _ = io.Copy(client, guest)
		closeWrite(client)
		done <- struct{}{}
	}()
	// Either side closing ends the session: the guest hangs its shell up
	// when the caller is gone, and the caller learns the exit from the
	// guest's last frame.
	<-done
}

func closeWrite(conn net.Conn) {
	if half, ok := conn.(interface{ CloseWrite() error }); ok {
		_ = half.CloseWrite()
		return
	}
	_ = conn.Close()
}
