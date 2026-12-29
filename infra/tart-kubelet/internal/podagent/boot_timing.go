package podagent

import (
	"context"
	"math"
	"strconv"
	"strings"
	"time"

	corev1 "k8s.io/api/core/v1"
	"sigs.k8s.io/controller-runtime/pkg/log"
)

// Boot stage markers the guest writes into the status share. Their mtimes are
// stamped by the host, so they share a clock with the host-side stages.
const (
	bootAgentFile     = "boot-agent"
	bootPollerFile    = "boot-poller"
	bootFirstPollFile = "boot-first-poll"

	// Written after the claim, for a GitHub job: the runner starting, its
	// Listener receiving the job request, and the job-started hook.
	bootListenerFile   = "boot-listener"
	bootJobMessageFile = "boot-job-message"
	bootJobStartedFile = "boot-job-started"

	// curl's phase timings, as `http=200 dns=0.004 connect=0.031 …`: of the
	// guest's first dispatch poll, and of the request inject-env.sh sends the
	// dispatch host at boot to warm its name lookup.
	firstPollTimingFile = "first-poll-timing"
	prewarmTimingFile   = "prewarm-timing"
)

// firstPollTimingGrace is how long after the first-poll marker the host waits
// for the poll's timings before logging the boot without them. The guest
// writes the marker before the request and the timings after it, and an image
// older than the timings never writes them.
const firstPollTimingGrace = 15 * time.Second

// curlTimingKeys maps the guest's timing keys to the `runner boot` field
// suffixes, in the order they are logged.
var curlTimingKeys = []struct{ key, field string }{
	{"http", "HTTP"},
	{"dns", "DNS"},
	{"connect", "Connect"},
	{"tls", "TLS"},
	{"ttfb", "TTFB"},
	{"total", "Total"},
}

// curlTimingFields reads a guest-written curl timing file as log key-value
// pairs named prefix+suffix: the HTTP status as a string, the phases as
// seconds. Anything malformed is left out, since the file is guest-written.
func curlTimingFields(statusDir, name, prefix string) []any {
	b, ok := readGuestFile(statusDir, name, guestMarkerMaxBytes)
	if !ok {
		return nil
	}
	values := map[string]string{}
	for _, pair := range strings.Fields(string(b)) {
		if k, v, ok := strings.Cut(pair, "="); ok {
			values[k] = v
		}
	}
	var fields []any
	for _, t := range curlTimingKeys {
		v, ok := values[t.key]
		if !ok {
			continue
		}
		if t.key == "http" {
			if _, err := strconv.Atoi(v); err == nil && len(v) == 3 {
				fields = append(fields, prefix+t.field, v)
			}
			continue
		}
		if s, err := strconv.ParseFloat(v, 64); err == nil && s >= 0 && s < 3600 {
			fields = append(fields, prefix+t.field, math.Round(s*1000)/1000)
		}
	}
	return fields
}

func readBootMark(statusDir, name string) (time.Time, bool) {
	f, fi, ok := openGuestFile(statusDir, name)
	if !ok {
		return time.Time{}, false
	}
	f.Close()
	return fi.ModTime(), true
}

// bootTimingFields returns how long each stage from Pod creation to the guest's
// first dispatch poll took, as log key-value pairs. False until the guest has
// polled. Stages with a missing marker are left out.
func bootTimingFields(created, run, ip time.Time, statusDir string) ([]any, bool) {
	firstPoll, ok := readBootMark(statusDir, bootFirstPollFile)
	if !ok {
		return nil, false
	}
	agent, _ := readBootMark(statusDir, bootAgentFile)
	poller, _ := readBootMark(statusDir, bootPollerFile)

	stages := []struct {
		key      string
		from, to time.Time
	}{
		{"createdToRun", created, run},
		{"runToIP", run, ip},
		{"ipToAgent", ip, agent},
		{"agentToPoller", agent, poller},
		{"pollerToFirstPoll", poller, firstPoll},
		{"runToFirstPoll", run, firstPoll},
		{"createdToFirstPoll", created, firstPoll},
	}
	fields := make([]any, 0, 2*len(stages))
	for _, s := range stages {
		if s.from.IsZero() || s.to.IsZero() {
			continue
		}
		fields = append(fields, s.key, math.Round(s.to.Sub(s.from).Seconds()*100)/100)
	}
	return fields, true
}

// jobStartFields returns how long each stage from the claim to the job-started
// hook took, as log key-value pairs. The claim is the mtime of a `claimed`
// heartbeat, written once when the guest takes its job. A long
// listenerToJobMessage is GitHub being late to send the job; a long
// jobMessageToJobStarted is this VM being slow to run it. False when the guest
// claimed nothing or wrote no stage after the claim.
func jobStartFields(statusDir string) ([]any, bool) {
	state, claimed, ok := readRunnerHeartbeat(statusDir)
	if !ok || state != heartbeatStateClaimed {
		return nil, false
	}
	listener, _ := readBootMark(statusDir, bootListenerFile)
	message, _ := readBootMark(statusDir, bootJobMessageFile)
	started, _ := readBootMark(statusDir, bootJobStartedFile)

	stages := []struct {
		key      string
		from, to time.Time
	}{
		{"claimedToListener", claimed, listener},
		{"listenerToJobMessage", listener, message},
		{"jobMessageToJobStarted", message, started},
		{"claimedToJobStarted", claimed, started},
	}
	fields := make([]any, 0, 2*len(stages))
	for _, s := range stages {
		if s.from.IsZero() || s.to.IsZero() {
			continue
		}
		fields = append(fields, s.key, math.Round(s.to.Sub(s.from).Seconds()*100)/100)
	}
	return fields, len(fields) > 0
}

// logJobStart logs jobStartFields once the VM ended, before teardown removes the
// status share.
func logJobStart(ctx context.Context, entry *Entry) {
	fields, ok := jobStartFields(entry.StatusDir)
	if !ok {
		return
	}
	log.FromContext(ctx).Info("runner job start", append(fields, "vm", entry.VMName)...)
}

// logBootTiming logs the boot stages of a VM this host started, once, after the
// guest's first dispatch poll.
func (r *Reconciler) logBootTiming(ctx context.Context, pod *corev1.Pod) {
	entry := r.Store.Get(pod.Namespace, pod.Name)
	if entry == nil || entry.BootTimingLogged || entry.IPAt.IsZero() {
		return
	}
	fields, ok := bootTimingFields(pod.CreationTimestamp.Time, entry.StartTS.Time, entry.IPAt, entry.StatusDir)
	if !ok || !firstPollTimingSettled(entry.StatusDir, time.Now()) {
		return
	}
	entry.BootTimingLogged = true
	fields = append(fields, curlTimingFields(entry.StatusDir, firstPollTimingFile, "firstPoll")...)
	fields = append(fields, curlTimingFields(entry.StatusDir, prewarmTimingFile, "prewarm")...)
	fields = append(fields, "vm", entry.VMName, "pool", pod.Labels["tuist.dev/runner-pool"])
	log.FromContext(ctx).Info("runner boot", fields...)
}

// firstPollTimingSettled reports whether the boot can be logged: the guest wrote
// its first poll's timings, or firstPollTimingGrace passed since the first-poll
// marker without them.
func firstPollTimingSettled(statusDir string, now time.Time) bool {
	if _, ok := readBootMark(statusDir, firstPollTimingFile); ok {
		return true
	}
	firstPoll, ok := readBootMark(statusDir, bootFirstPollFile)
	return !ok || now.Sub(firstPoll) >= firstPollTimingGrace
}
