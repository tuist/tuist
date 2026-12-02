// Command sandbox-data-key opens the node's encrypted /data/sandboxes before
// sandboxd starts. It fetches the node's key from the Tuist server
// (pkg/nodekey) and hands it, base64 on stdin, to
// provision-sandbox-filesystem, which creates the LUKS2 volume on first use
// and otherwise reopens and mounts it. It runs as the sandboxd DaemonSet's
// first init container on every Pod start; the key is never written to disk.
//
//	sandbox-data-key <script> <root> <size GB>
//
// Environment: TUIST_URL, KEY_SERVICE_PUBLIC_KEY, NODE_NAME, POD_NAME,
// POD_UID, POD_NAMESPACE, SERVICE_ACCOUNT_NAME, and optionally
// KUBE_TOKEN_DIR (token and ca.crt for the Kubernetes API; default
// /var/run/secrets/kubernetes.io/serviceaccount) and FETCH_TIMEOUT (default
// 10m).
package main

import (
	"context"
	"encoding/base64"
	"fmt"
	"log/slog"
	"os"
	"os/exec"
	"os/signal"
	"syscall"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/pkg/nodekey"
)

func main() {
	logger := slog.New(slog.NewTextHandler(os.Stderr, nil))
	if err := run(logger); err != nil {
		logger.Error("sandbox data key", "error", err)
		os.Exit(1)
	}
}

func run(logger *slog.Logger) error {
	if len(os.Args) != 4 {
		return fmt.Errorf("usage: %s <script> <root> <size GB>", os.Args[0])
	}
	env := func(name string) string { return os.Getenv(name) }
	for _, name := range []string{"TUIST_URL", "KEY_SERVICE_PUBLIC_KEY", "NODE_NAME", "POD_NAME", "POD_UID", "POD_NAMESPACE", "SERVICE_ACCOUNT_NAME"} {
		if env(name) == "" {
			return fmt.Errorf("%s is required", name)
		}
	}
	serverPublic, err := nodekey.ParseServerPublicKey(env("KEY_SERVICE_PUBLIC_KEY"))
	if err != nil {
		return err
	}
	tokenDir := env("KUBE_TOKEN_DIR")
	if tokenDir == "" {
		tokenDir = "/var/run/secrets/kubernetes.io/serviceaccount"
	}
	tokens, err := nodekey.InClusterPodTokens(tokenDir, env("POD_NAMESPACE"), env("SERVICE_ACCOUNT_NAME"), env("POD_NAME"), env("POD_UID"))
	if err != nil {
		return err
	}
	timeout := 10 * time.Minute
	if value := env("FETCH_TIMEOUT"); value != "" {
		if timeout, err = time.ParseDuration(value); err != nil {
			return fmt.Errorf("FETCH_TIMEOUT: %w", err)
		}
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer stop()
	fetchCtx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()

	// The server may be rolling out or unreachable while the node boots;
	// Fetch retries until the deadline, and the kubelet restarts the init
	// container after that.
	client := &nodekey.Client{Endpoint: env("TUIST_URL"), ServerPublic: serverPublic, Tokens: tokens, Node: env("NODE_NAME")}
	key, version, err := client.Fetch(fetchCtx)
	if err != nil {
		return err
	}
	defer clear(key)
	logger.Info("fetched the node key", "node", env("NODE_NAME"), "key_version", version)

	encoded := make([]byte, base64.StdEncoding.EncodedLen(len(key))+1)
	defer clear(encoded)
	base64.StdEncoding.Encode(encoded, key)
	encoded[len(encoded)-1] = '\n'

	cmd := exec.CommandContext(ctx, os.Args[1], os.Args[2], os.Args[3])
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	_, writeErr := stdin.Write(encoded)
	_ = stdin.Close()
	if err := cmd.Wait(); err != nil {
		return fmt.Errorf("%s: %w", os.Args[1], err)
	}
	return writeErr
}
