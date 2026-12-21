// kata-vcpu-pin runs as a DaemonSet on the Linux runner hosts and pins each
// exclusive Kata VM's vCPU threads one per physical core. See
// internal/vcpupin.
package main

import (
	"context"
	"flag"
	"log"
	"os/signal"
	"syscall"
	"time"

	"golang.org/x/sys/unix"

	"github.com/tuist/tuist/infra/runners-controller/internal/vcpupin"
)

func main() {
	host := &vcpupin.Host{Logf: log.Printf}
	flag.StringVar(&host.Proc, "proc", "/proc", "the host's /proc (run with hostPID)")
	flag.StringVar(&host.Sys, "sys", "/sys", "sysfs, for the CPU topology")
	flag.StringVar(&host.CPUManagerState, "cpu-manager-state", "/var/lib/kubelet/cpu_manager_state", "the kubelet's CPU manager checkpoint")
	interval := flag.Duration("interval", 2*time.Second, "time between passes")
	flag.Parse()

	host.SetAffinity = func(tid, cpu int) error {
		var set unix.CPUSet
		set.Set(cpu)
		return unix.SchedSetaffinity(tid, &set)
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	ticker := time.NewTicker(*interval)
	defer ticker.Stop()
	for {
		if err := host.Pass(); err != nil {
			log.Printf("pass: %v", err)
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}
