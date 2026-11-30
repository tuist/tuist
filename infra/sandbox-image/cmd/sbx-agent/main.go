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
	if _, err := os.Stat("/etc/tuist-embedded-executor"); err == nil {
		executor.ConfigureRuntime()
		session := &executor.Session{}
		h.Action = &agent.SingleAction{ClaimPath: "/run/tuist-executor.claim", Run: session.Run, PrepareCAS: session.Prepare}
	} else if !os.IsNotExist(err) {
		logger.Error("cannot inspect executor mode")
		os.Exit(1)
	} else {
		// Remote execution guests meter and cap each action in its own cgroup
		// (reapi.CgroupMeter); every other guest caps what its execs start.
		capWorkload(logger, h.Execs)
	}
	go guest.NewReclaimer(logger).Run(ctx)
	logger.Info("sbx-agent listening", slog.String("addr", *listen), slog.String("version", version))
	if err := h.Serve(ctx, l); err != nil {
		logger.Error("serve failed", slog.Any("error", err))
		os.Exit(1)
	}
}

// capWorkload starts every exec in the guest's workload cgroup, capped below
// guest memory, so a workload that fills it is OOM-killed there while
// sbx-agent, the pre-pause sync and the kernel keep a reserve. Without cgroup
// v2 or its memory controller execs run uncapped, as before.
func capWorkload(logger *slog.Logger, execs *exec.Registry) {
	dir, limit, err := guest.SetupWorkloadCgroup("/sys/fs/cgroup")
	if err != nil {
		logger.Warn("execs run without a memory cap", slog.Any("error", err))
		return
	}
	f, err := os.Open(dir)
	if err != nil {
		logger.Warn("execs run without a memory cap", slog.Any("error", err))
		return
	}
	execs.Cgroup = f
	logger.Info("execs start in the workload cgroup", slog.String("cgroup", dir), slog.Uint64("memory_max", limit))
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
