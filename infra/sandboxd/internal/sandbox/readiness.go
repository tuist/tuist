package sandbox

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/vsock"
)

// slowReadiness is how long a guest may take to answer before its readiness
// pings are logged at info: a healthy restore answers in milliseconds.
const slowReadiness = 2 * time.Second

// maxLoggedPings bounds the pings a readiness line lists. Fast refusals are
// counted but not listed; the slow ones are what tell a guest that answers
// late from one that never answers.
const maxLoggedPings = 16

// readinessLog collects one restore's readiness pings for a single log line.
type readinessLog struct {
	attempts int
	counts   map[string]int
	slow     []string
	dropped  int
}

func newReadinessLog() *readinessLog {
	return &readinessLog{counts: map[string]int{}}
}

func (r *readinessLog) add(a vsock.PingAttempt) {
	r.attempts++
	class := pingClass(a.Err)
	r.counts[class]++
	if a.Err != nil && a.Duration < 500*time.Millisecond {
		return
	}
	if len(r.slow) == maxLoggedPings {
		r.slow = r.slow[1:]
		r.dropped++
	}
	r.slow = append(r.slow, fmt.Sprintf("%s+%s/%s:%s", round(a.At), round(a.Duration), round(a.Budget), class))
}

// report logs the pings of a restore that answered slowly or never, and the
// rest at debug.
func (r *readinessLog) report(log *slog.Logger, id string, elapsed time.Duration, err error) {
	level := slog.LevelDebug
	if err != nil || elapsed >= slowReadiness {
		level = slog.LevelInfo
	}
	outcome := "ready"
	if err != nil {
		outcome = "not_ready"
	}
	counts := make([]string, 0, len(r.counts))
	for _, class := range []string{"answered", "timeout", "refused", "other"} {
		if n := r.counts[class]; n > 0 {
			counts = append(counts, fmt.Sprintf("%s=%d", class, n))
		}
	}
	log.Log(context.Background(), level, "guest agent readiness", "sandbox", id, "outcome", outcome,
		"elapsed", round(elapsed), "attempts", r.attempts, "counts", strings.Join(counts, " "),
		"slow_pings", strings.Join(r.slow, " "), "slow_pings_dropped", r.dropped)
}

// maxStackFrames bounds the kernel frames logged per thread: the innermost
// ones say where a blocked thread waits.
const maxStackFrames = 8

// logStall logs where a VM's guest may be stuck when it stopped answering
// (a pre-pause sync or a restore's readiness timed out): every thread of
// its VMM process with its state, wait channel and innermost kernel frames,
// and the memory and I/O state of its cgroups. With the Sync I/O engine
// one VMM thread does every disk write and serves vsock too, so a VMM
// thread asleep in the kernel (state D, say in balance_dirty_pages) stalls
// the agent, which only the host side can show.
func (m *Manager) logStall(event, id string, pid int) {
	attrs := []any{"sandbox", id, "event", event, "vmm_threads", vmmThreads(pid)}
	attrs = append(attrs, m.cgroups.StallReport(id)...)
	m.log.Warn("guest stall diagnostics", attrs...)
}

// vmmThreads describes each thread of process pid as
// "name:state:wchan[frame<frame...]", the frames innermost first.
func vmmThreads(pid int) string {
	if pid <= 0 {
		return ""
	}
	base := fmt.Sprintf("/proc/%d/task", pid)
	tids, err := os.ReadDir(base)
	if err != nil {
		return "unreadable: " + err.Error()
	}
	threads := make([]string, 0, len(tids))
	for _, tid := range tids {
		dir := filepath.Join(base, tid.Name())
		read := func(file string) string {
			data, _ := os.ReadFile(filepath.Join(dir, file))
			return strings.TrimSpace(string(data))
		}
		state := "?"
		if stat := read("stat"); stat != "" {
			if i := strings.LastIndexByte(stat, ')'); i >= 0 {
				if fields := strings.Fields(stat[i+1:]); len(fields) > 0 {
					state = fields[0]
				}
			}
		}
		thread := fmt.Sprintf("%s:%s:%s", read("comm"), state, read("wchan"))
		if frames := stackFrames(read("stack")); len(frames) > 0 {
			thread += "[" + strings.Join(frames, "<") + "]"
		}
		threads = append(threads, thread)
	}
	return strings.Join(threads, " ")
}

// stackFrames reads the function names of /proc/<pid>/task/<tid>/stack
// ("[<0>] balance_dirty_pages+0x2f0/0xd40"), innermost first.
func stackFrames(stack string) []string {
	var frames []string
	for _, line := range strings.Split(stack, "\n") {
		if len(frames) == maxStackFrames {
			break
		}
		fields := strings.Fields(line)
		if len(fields) == 0 {
			continue
		}
		name, _, _ := strings.Cut(fields[len(fields)-1], "+")
		frames = append(frames, name)
	}
	return frames
}

func pingClass(err error) string {
	switch {
	case err == nil:
		return "answered"
	case errors.Is(err, context.DeadlineExceeded), errors.Is(err, os.ErrDeadlineExceeded):
		return "timeout"
	case errors.Is(err, syscall.ECONNREFUSED):
		return "refused"
	default:
		return "other"
	}
}

func round(d time.Duration) time.Duration { return d.Round(10 * time.Millisecond) }
