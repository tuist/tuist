package linux

import (
	"context"
	"crypto/ecdsa"
	"crypto/ed25519"
	"crypto/elliptic"
	"crypto/rand"
	"encoding/pem"
	"errors"
	"net"
	"testing"
	"time"

	"golang.org/x/crypto/ssh"

	"github.com/tuist/tuist/infra/macos-host-bootstrap"
)

// startSSHServer serves SSH on a loopback port with the given host keys,
// accepting any client key, and points sshPort at it.
func startSSHServer(t *testing.T, hostKeys ...ssh.Signer) {
	t.Helper()
	cfg := &ssh.ServerConfig{PublicKeyCallback: func(ssh.ConnMetadata, ssh.PublicKey) (*ssh.Permissions, error) { return nil, nil }}
	for _, k := range hostKeys {
		cfg.AddHostKey(k)
	}
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	go func() {
		for {
			conn, err := l.Accept()
			if err != nil {
				return
			}
			go func() {
				defer conn.Close()
				_, chans, reqs, err := ssh.NewServerConn(conn, cfg)
				if err != nil {
					return
				}
				go ssh.DiscardRequests(reqs)
				for ch := range chans {
					ch.Reject(ssh.Prohibited, "test server")
				}
			}()
		}
	}()
	_, port, _ := net.SplitHostPort(l.Addr().String())
	previous := sshPort
	sshPort = port
	t.Cleanup(func() { sshPort = previous })
}

func testSigners(t *testing.T) (ed, ec ssh.Signer, clientKey []byte) {
	t.Helper()
	_, edKey, _ := ed25519.GenerateKey(rand.Reader)
	ecKey, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	_, clientPriv, _ := ed25519.GenerateKey(rand.Reader)
	var err error
	if ed, err = ssh.NewSignerFromKey(edKey); err != nil {
		t.Fatal(err)
	}
	if ec, err = ssh.NewSignerFromKey(ecKey); err != nil {
		t.Fatal(err)
	}
	block, err := ssh.MarshalPrivateKey(clientPriv, "")
	if err != nil {
		t.Fatal(err)
	}
	return ed, ec, pem.EncodeToMemory(block)
}

// A rack host's install pins its ed25519 key, and openssh-server's package
// scripts later add ECDSA and RSA keys that Go's client prefers.
func TestDialRackSSHChecksTheInstallsEd25519KeyOnAHostThatGainedOthers(t *testing.T) {
	ed, ec, clientKey := testSigners(t)
	startSSHServer(t, ec, ed)
	ctx := context.Background()
	pinned := ssh.FingerprintSHA256(ed.PublicKey())

	if _, _, err := dialSSH(ctx, "tuist", "127.0.0.1", clientKey, 10*time.Second, bootstrap.NewHostKeyState(pinned)); !errors.Is(err, bootstrap.ErrHostKeyMismatch) {
		t.Fatalf("the test server must reproduce the mismatch a default dial sees, got %v", err)
	}

	hk := bootstrap.NewHostKeyState(pinned)
	_, closeSSH, err := dialRackSSH(ctx, "tuist", "127.0.0.1", clientKey, 10*time.Second, hk)
	if err != nil {
		t.Fatalf("dial a host whose pinned ed25519 key is still there: %v", err)
	}
	closeSSH()
	if hk.Observed() != pinned {
		t.Fatalf("observed %s, want the pinned %s", hk.Observed(), pinned)
	}

	first := bootstrap.NewHostKeyState("")
	_, closeSSH, err = dialRackSSH(ctx, "tuist", "127.0.0.1", clientKey, 10*time.Second, first)
	if err != nil {
		t.Fatal(err)
	}
	closeSSH()
	if first.Observed() != pinned {
		t.Fatalf("first contact pinned %s, want the ed25519 key %s", first.Observed(), pinned)
	}
}

func TestDialRackSSHStillAcceptsAHostPinnedToAnotherKeyType(t *testing.T) {
	ed, ec, clientKey := testSigners(t)
	startSSHServer(t, ec, ed)
	pinned := ssh.FingerprintSHA256(ec.PublicKey())

	_, closeSSH, err := dialRackSSH(context.Background(), "tuist", "127.0.0.1", clientKey, 10*time.Second, bootstrap.NewHostKeyState(pinned))
	if err != nil {
		t.Fatalf("a host pinned to its ECDSA key before rack dials asked for ed25519: %v", err)
	}
	closeSSH()
}

func TestDialRackSSHRejectsAKeyNobodyPinned(t *testing.T) {
	ed, ec, clientKey := testSigners(t)
	startSSHServer(t, ec, ed)
	_, other, _ := testSigners(t)

	_, _, err := dialRackSSH(context.Background(), "tuist", "127.0.0.1", clientKey, 10*time.Second, bootstrap.NewHostKeyState(ssh.FingerprintSHA256(other.PublicKey())))
	if !errors.Is(err, bootstrap.ErrHostKeyMismatch) {
		t.Fatalf("got %v, want a host key mismatch", err)
	}
}

func TestDialRackSSHReachesAHostWithoutAnEd25519Key(t *testing.T) {
	_, ec, clientKey := testSigners(t)
	startSSHServer(t, ec)

	_, closeSSH, err := dialRackSSH(context.Background(), "tuist", "127.0.0.1", clientKey, 10*time.Second, bootstrap.NewHostKeyState(ssh.FingerprintSHA256(ec.PublicKey())))
	if err != nil {
		t.Fatalf("a host with only an ECDSA key: %v", err)
	}
	closeSSH()
}
