package egressproxy

import (
	"context"
	"errors"
	"log/slog"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"syscall"
	"time"
)

// Listen serves the proxy on socket until the listener closes.
func Listen(socket string, log *slog.Logger) (*net.UnixListener, error) {
	if err := os.MkdirAll(filepath.Dir(socket), 0o700); err != nil {
		return nil, err
	}
	_ = os.Remove(socket)
	ln, err := net.ListenUnix("unix", &net.UnixAddr{Name: socket, Net: "unix"})
	if err != nil {
		return nil, err
	}
	if err := os.Chmod(socket, 0o600); err != nil {
		_ = ln.Close()
		return nil, err
	}
	server := &Server{Log: log}
	go server.guard()
	go func() {
		if err := server.Serve(ln); err != nil {
			log.Error("the egress proxy stopped serving its daemon", "error", err)
		}
	}()
	return ln, nil
}

// Supervise runs the proxy as a process of its own, args of this binary, in
// cgroup when set, and starts it again whenever it ends: what a guest does to
// it stays away from the process that holds the VMs.
func Supervise(log *slog.Logger, cgroup *os.File, args ...string) {
	// A child's parent-death signal follows the thread that started it.
	runtime.LockOSThread()
	for {
		cmd := exec.Command("/proc/self/exe", args...)
		cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
		cmd.SysProcAttr = &syscall.SysProcAttr{Pdeathsig: syscall.SIGKILL}
		if cgroup != nil {
			cmd.SysProcAttr.UseCgroupFD, cmd.SysProcAttr.CgroupFD = true, int(cgroup.Fd())
		}
		err := cmd.Run()
		log.Error("the egress proxy ended; starting it again", "error", err)
		time.Sleep(time.Second)
	}
}

// Connect returns a client of the proxy at socket, or, where nothing serves
// it (no vmm container, or one from before the proxy), of one in this
// process, whose guests' web connections end with it.
func Connect(ctx context.Context, socket string, upstream []string, log *slog.Logger) (*Client, error) {
	client := &Client{Socket: socket, Upstream: upstream, Log: log}
	if socket != "" {
		err := client.Connect()
		// vmm starts it first, but it may still be on its way.
		for deadline := time.Now().Add(3 * time.Second); err != nil && time.Now().Before(deadline); err = client.Connect() {
			time.Sleep(100 * time.Millisecond)
		}
		if err == nil {
			go client.Watch(ctx)
			return client, nil
		}
		log.Warn("vmm serves no egress proxy; the daemon runs it, and restricted guests' web connections end when it restarts", "error", err)
	}
	client.Socket = filepath.Join(os.TempDir(), "sandboxd-egress", "egress.sock")
	if _, err := Listen(client.Socket, log); err != nil {
		return nil, errors.Join(errors.New("starting the egress proxy"), err)
	}
	return client, client.Connect()
}
