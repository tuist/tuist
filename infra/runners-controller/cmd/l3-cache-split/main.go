// l3-cache-split runs as a DaemonSet on the Kata runner hosts labelled
// tuist.dev/l3-cache-split=true and gives each exclusive-CPU runner VM its
// own ways of its L3 cache through resctrl. Removing the label stops the Pod,
// which puts the whole cache back. See internal/l3split.
package main

import (
	"context"
	"flag"
	"log"
	"math/bits"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/tuist/tuist/infra/runners-controller/internal/l3split"
)

func main() {
	resctrl := flag.String("resctrl", "/host/resctrl", "host's mounted resctrl filesystem")
	proc := flag.String("proc", "/proc", "host /proc (the Pod runs with hostPID)")
	sys := flag.String("sys", "/sys", "sysfs with the host's CPU cache topology")
	interval := flag.Duration("interval", 2*time.Second, "how often to rescan VMs")
	monitorInterval := flag.Duration("monitor-interval", 30*time.Second, "how often to log each group's cache occupancy and memory traffic; 0 turns it off")
	waysPerCore := flag.Int("ways-per-core", 1, "L3 ways each physical core of a runner VM owns")
	sharedMB := flag.Uint64("shared-mb", 0, "memory-bandwidth limit of everything outside the runner VMs, in resctrl MB units (AMD: eighths of a GB/s, so 64 is 8 GB/s); 0 leaves it uncapped")
	runnerMB := flag.Uint64("runner-mb", 0, "memory-bandwidth limit of each runner VM, in the same units; 0 leaves it uncapped")
	pinVCPUs := flag.Bool("pin-vcpus", false, "pin each online vCPU of an exclusive runner VM to its own core's first thread, and QEMU's other threads to the cores' other threads")
	flag.Parse()

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	cache, err := l3split.ReadCache(*resctrl)
	if err != nil {
		log.Fatal(err)
	}
	topology, err := l3split.ReadTopology(*sys)
	if err != nil {
		log.Fatal(err)
	}
	allocator := &l3split.Allocator{
		Topology:    topology,
		Full:        cache.Full,
		WaysPerCore: *waysPerCore,
		MinShared:   max(cache.MinBits, bits.OnesCount64(cache.Full)/2),
	}
	current, err := l3split.ReadL3(*resctrl)
	if err != nil {
		log.Fatal(err)
	}
	log.Printf("default group at start: %s", current)
	var uncapped map[int]uint64
	if *sharedMB > 0 || *runnerMB > 0 {
		if uncapped, err = l3split.ReadMB(*resctrl); err != nil {
			log.Fatal(err)
		}
		log.Printf("memory bandwidth at start: %s; shared %d, runners %d (0 = uncapped)", l3split.FormatMB(uncapped), *sharedMB, *runnerMB)
	}
	mbLimit := func(value uint64) uint64 {
		if value == 0 {
			for _, v := range uncapped {
				value = max(value, v)
			}
		}
		return value
	}
	log.Printf("L3 cbm_mask %x, %d threads per core, domains %v; %d ways per core, at least %d ways shared",
		cache.Full, topology.ThreadsPerCore, topology.Domains, *waysPerCore, allocator.MinShared)

	ticker := time.NewTicker(*interval)
	defer ticker.Stop()
	var monitor <-chan time.Time
	if *monitorInterval > 0 {
		monitorTicker := time.NewTicker(*monitorInterval)
		defer monitorTicker.Stop()
		monitor = monitorTicker.C
	}
	for {
		reconcile(*resctrl, *proc, allocator, cache.Full)
		if *pinVCPUs {
			if moved, err := l3split.PinVCPUs(*proc, topology); err != nil {
				log.Printf("pin: %v", err)
			} else if len(moved) > 0 {
				log.Printf("pinned %v", moved)
			}
		}
		if uncapped != nil {
			if changed, err := l3split.ApplyMB(*resctrl, uncapped, mbLimit(*sharedMB), mbLimit(*runnerMB)); err != nil {
				log.Printf("apply MB: %v", err)
			} else if len(changed) > 0 {
				log.Printf("memory bandwidth: changed %v; shared %d, runners %d", changed, mbLimit(*sharedMB), mbLimit(*runnerMB))
			}
		}
		select {
		case <-ctx.Done():
			if uncapped != nil {
				if _, err := l3split.ApplyMB(*resctrl, uncapped, mbLimit(0), mbLimit(0)); err != nil {
					log.Printf("reset MB: %v", err)
				}
			}
			if err := l3split.Reset(*resctrl, cache.Full, topology.Domains); err != nil {
				log.Fatalf("reset: %v", err)
			}
			log.Print("removed every group and gave the default group the whole cache")
			return
		case <-monitor:
			for _, line := range l3split.Monitor(*resctrl) {
				log.Print("monitor ", line)
			}
			if meminfo, err := os.ReadFile(filepath.Join(*proc, "meminfo")); err == nil {
				for _, line := range strings.Split(string(meminfo), "\n") {
					if strings.HasPrefix(line, "ShmemHugePages:") || strings.HasPrefix(line, "AnonHugePages:") {
						log.Print("monitor ", strings.Join(strings.Fields(line), " "))
					}
				}
			}
		case <-ticker.C:
		}
	}
}

func reconcile(resctrl, proc string, allocator *l3split.Allocator, full uint64) {
	vms, err := l3split.ScanVMs(proc)
	if err != nil {
		log.Printf("scan: %v", err)
		return
	}
	plan := allocator.Plan(vms)
	changed, err := l3split.Apply(resctrl, plan, full)
	if err != nil {
		log.Printf("apply: %v", err)
	}
	if len(changed) == 0 {
		return
	}
	log.Printf("changed %v; default %s", changed, l3split.FormatL3(plan.Default))
	for name, group := range plan.Groups {
		log.Printf("  %s cpus %s %s", name, group.CPUs, l3split.FormatL3(group.L3))
	}
}
