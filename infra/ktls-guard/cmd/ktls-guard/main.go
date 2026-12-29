// ktls-guard runs on every Linux node and keeps setsockopt(SOL_TCP, TCP_ULP)
// refused for as long as it runs. See internal/guard for why.
//
//	ktls-guard        attach, verify, and hold until SIGTERM (detaches on exit)
//	ktls-guard check  exit 0 only if this host refuses TCP_ULP now (counts as a refusal)
//	ktls-guard ready  exit 0 once the running guard has attached and verified
//
// While it holds, it verifies the block every interval and exits non-zero if
// it is gone, so the kubelet restarts it and it attaches again. It logs when
// other processes were refused, so a legitimate TCP_ULP user shows up.
package main

import (
	"flag"
	"fmt"
	"log"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/tuist/tuist/infra/ktls-guard/internal/guard"
)

// readyFile is written once the guard has attached and verified the block,
// for the readiness probe, so a surged pod is Ready only when its own link
// holds and the old pod's can go. The probe does not call setsockopt, which
// would count as a refusal.
const readyFile = "/tmp/ktls-guard-ready"

func main() {
	if len(os.Args) > 1 && os.Args[1] == "check" {
		blocked, err := guard.Blocked()
		if err != nil || !blocked {
			fmt.Fprintf(os.Stderr, "TCP_ULP is not refused on this host (err=%v)\n", err)
			os.Exit(1)
		}
		fmt.Println("TCP_ULP is refused on this host")
		return
	}
	if len(os.Args) > 1 && os.Args[1] == "ready" {
		if _, err := os.Stat(readyFile); err != nil {
			fmt.Fprintln(os.Stderr, "ktls-guard has not attached yet")
			os.Exit(1)
		}
		return
	}
	interval := flag.Duration("interval", 30*time.Second, "how often to verify the block and report refusals")
	flag.Parse()

	g, err := guard.Attach()
	if err != nil {
		log.Fatalf("ktls-guard: %v", err)
	}
	var checks uint64
	verify := func() {
		checks++
		if blocked, err := guard.Blocked(); err != nil || !blocked {
			g.Close()
			log.Fatalf("ktls-guard: attached to %s but TCP_ULP is not refused (err=%v)", guard.Target, err)
		}
	}
	verify()
	os.Remove(readyFile)
	if err := os.WriteFile(readyFile, nil, 0o644); err != nil {
		log.Printf("ktls-guard: write %s: %v", readyFile, err)
	}
	log.Printf("ktls-guard: refusing setsockopt(SOL_TCP, TCP_ULP) host-wide (fmod_ret on %s, link %d)", guard.Target, g.LinkID())

	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGTERM, syscall.SIGINT)
	tick := time.NewTicker(*interval)
	defer tick.Stop()
	var reported uint64
	for {
		select {
		case s := <-sig:
			os.Remove(readyFile)
			g.Close()
			log.Printf("ktls-guard: %v, detached", s)
			return
		case <-tick.C:
			verify()
			total, err := g.Refused()
			if err != nil {
				log.Printf("ktls-guard: read counter: %v", err)
				continue
			}
			if others := total - checks; others != reported {
				log.Printf("ktls-guard: refused %d TCP_ULP setsockopt calls from other processes since start", others)
				reported = others
			}
		}
	}
}
