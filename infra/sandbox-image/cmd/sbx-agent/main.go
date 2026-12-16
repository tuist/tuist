// sbx-agent is the guest side of sandboxd's control channel: a vsock server
// that answers ping, set_time, configure, write_file, exec and kill. With a
// free-page-reporting balloon it also returns an idle guest's page cache to
// the host (guest.Reclaimer).
package main

import (
	"context"
	"flag"
	"fmt"
	"log/slog"
	"net"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"syscall"

	"github.com/tuist/tuist/infra/sandbox-image/internal/agent"
	"github.com/tuist/tuist/infra/sandbox-image/internal/exec"
	"github.com/tuist/tuist/infra/sandbox-image/internal/executor"
	"github.com/tuist/tuist/infra/sandbox-image/internal/guest"
	"github.com/tuist/tuist/infra/sandbox-image/internal/sysconfig"
)

// version is stamped by the build with -ldflags "-X main.version=...".
var version = "dev"

func main() {
	listen := flag.String("listen", "vsock://5000", "listen address: vsock://<port> or tcp://<host:port> (for development)")
	workspace := flag.String("workspace", guest.WorkspaceMount, "default working directory for exec")
	flag.Parse()

	logger := slog.New(slog.NewJSONHandler(os.Stderr, nil))
	slog.SetDefault(logger)

	l, err := listenOn(*listen)
	if err != nil {
		logger.Error("listen failed", slog.String("addr", *listen), slog.Any("error", err))
		os.Exit(1)
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()
	go func() {
		<-ctx.Done()
		l.Close()
	}()

	h := &agent.Handler{
		Version: version,
		System:  &guest.System{Logger: logger},
		Execs:   exec.NewRegistry(*workspace),
		Logger:  logger,
	}
	embedded, err := embeddedExecutor()
	if err != nil {
		logger.Error("cannot inspect executor mode", slog.Any("error", err))
		os.Exit(1)
	}
	if embedded {
		executor.ConfigureRuntime()
		session := &executor.Session{}
		h.Action = &agent.SingleAction{ClaimPath: "/run/tuist-executor.claim", Run: session.Run, PrepareCAS: session.Prepare}
	}
	go guest.NewReclaimer(logger).Run(ctx)
	logger.Info("sbx-agent listening", slog.String("addr", *listen), slog.String("version", version))
	if err := h.Serve(ctx, l); err != nil {
		logger.Error("serve failed", slog.Any("error", err))
		os.Exit(1)
	}
}

// embeddedExecutor reports whether the image carries the embedded executor
// marker or the kernel command line asks for it (sysconfig.CmdlineEmbeddedExecutor).
func embeddedExecutor() (bool, error) {
	if _, err := os.Stat("/etc/tuist-embedded-executor"); err == nil {
		return true, nil
	} else if !os.IsNotExist(err) {
		return false, err
	}
	cmdline, err := os.ReadFile("/proc/cmdline")
	if err != nil {
		// Off Linux (tcp:// development) there is no kernel command line.
		return false, nil
	}
	return sysconfig.ParseCmdline(string(cmdline))[sysconfig.CmdlineEmbeddedExecutor] == "1", nil
}

func listenOn(addr string) (net.Listener, error) {
	scheme, rest, ok := strings.Cut(addr, "://")
	if !ok {
		return nil, fmt.Errorf("invalid listen address %q", addr)
	}
	switch scheme {
	case "vsock":
		port, err := strconv.ParseUint(rest, 10, 32)
		if err != nil {
			return nil, fmt.Errorf("invalid vsock port %q", rest)
		}
		return listenVsock(uint32(port))
	case "tcp":
		return net.Listen("tcp", rest)
	default:
		return nil, fmt.Errorf("unsupported listen scheme %q", scheme)
	}
}
