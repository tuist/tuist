package main

// `run` is the driver. Every round, each of -sandboxes sandboxes goes through:
//
//	A  a burst that scatters the guest's free memory, a dwell while the
//	   daemon re-inflates the balloon, pause/resume with fresh buffer
//	   contents, a pause whose request is cancelled mid-snapshot, and another
//	   pause/resume (the diff snapshot that follows a lost one);
//	H  every -handover-every rounds, a daemon handover: soak.sh arms and
//	   restarts the sandboxd container in place, as the deploy's
//	   sandboxd-upgrade.sh does, while half the sandboxes keep pausing and
//	   resuming and the others stay running;
//	C  an archive with memory (lazy disks by default) to the store on the
//	   Pod's loopback, a delete, and a warm restore from the archive.
//
// After every step that must keep guest memory, the guest's holder checks
// its buffer and /dev/shm file and reports its boot id, so corruption,
// zeroed pages and a cold boot tell apart. A sampler counts each soak
// Firecracker's VMAs in /proc/<pid>/maps. Output is one JSON object per line;
// the last is the summary. The exit status is 1 when anything failed.
//
// Control files in -control-dir, shared with soak.sh:
//
//	handover-request   written here: the round that wants a handover
//	handover-done-<r>  written by soak.sh: {"ok": bool, ...}
//	heartbeat          touched by soak.sh; stale for -orphan-after: stop
//	stop               stop after the current phase

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"math/rand/v2"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

type config struct {
	admin, metrics, prefix, template, storeDir, storeAddr, controlDir, dataDir string

	sandboxes, vcpus, memoryMB, memoryRequestMB, workspaceGB int
	bufferMB, burstMB, handoverEvery, partMB, archiveParts   int
	maxVMAs, roomMarginMB                                    int

	rewriteFraction, burstRate float64
	lazyDisks, noRoomGuard     bool

	duration, burstHold, dwell, cancelMin, cancelMax time.Duration
	handoverTimeout, vmaInterval, orphanAfter        time.Duration
}

func parseConfig(args []string) (config, error) {
	var c config
	fs := flag.NewFlagSet("run", flag.ExitOnError)
	fs.StringVar(&c.admin, "admin", "", "admin API base URL, e.g. http://<pod ip>:9471")
	fs.StringVar(&c.metrics, "metrics", "", "the daemon's metrics URL, e.g. http://<pod ip>:9470/metrics, to wait for restores to finish loading")
	fs.StringVar(&c.prefix, "prefix", "", "run name; sandbox ids are s<n>-<prefix>")
	fs.IntVar(&c.sandboxes, "sandboxes", 4, "sandboxes run at once")
	fs.DurationVar(&c.duration, "duration", 6*time.Hour, "how long to keep starting rounds")
	fs.StringVar(&c.template, "template", "default", "template")
	fs.IntVar(&c.vcpus, "vcpus", 2, "vCPUs per sandbox")
	fs.IntVar(&c.memoryMB, "memory-mb", 4096, "guest memory")
	fs.IntVar(&c.memoryRequestMB, "memory-request-mb", 1024, "memory request; below memory-mb the guest bursts")
	fs.IntVar(&c.workspaceGB, "workspace-gb", 4, "workspace disk")
	fs.IntVar(&c.bufferMB, "buffer-mb", 256, "checked guest buffer")
	fs.Float64Var(&c.rewriteFraction, "rewrite-fraction", 0.5, "share of the buffer rewritten before each pause")
	fs.IntVar(&c.burstMB, "burst-mb", 0, "burst size (default: memory-mb less the buffer and 768 MiB)")
	fs.Float64Var(&c.burstRate, "burst-rate", 256, "MiB/s the burst grows at")
	fs.DurationVar(&c.burstHold, "burst-hold", 20*time.Second, "how long the burst holds its memory")
	fs.DurationVar(&c.dwell, "dwell", 75*time.Second, "wait after a burst, for the balloon's re-inflation (every 30 s)")
	fs.DurationVar(&c.cancelMin, "cancel-min", 50*time.Millisecond, "earliest cut of a cancelled pause")
	fs.DurationVar(&c.cancelMax, "cancel-max", 1500*time.Millisecond, "latest cut of a cancelled pause")
	fs.IntVar(&c.handoverEvery, "handover-every", 1, "rounds between handovers; 0 disables them")
	fs.DurationVar(&c.handoverTimeout, "handover-timeout", 20*time.Minute, "how long to wait for soak.sh's handover")
	fs.BoolVar(&c.lazyDisks, "lazy-disks", true, "archive the disks as chunks, restored by range")
	fs.IntVar(&c.partMB, "part-mb", 64, "archive part size")
	fs.IntVar(&c.archiveParts, "archive-parts", 1024, "archive part URLs offered")
	fs.StringVar(&c.storeDir, "store-dir", "", "where the archive store keeps objects")
	fs.StringVar(&c.storeAddr, "store-addr", "127.0.0.1:9479", "archive store listen address (the Pod's loopback)")
	fs.StringVar(&c.controlDir, "control-dir", "", "control files shared with soak.sh")
	fs.StringVar(&c.dataDir, "data-dir", "/data/sandboxes", "the daemon's DATA_DIR, for the jails' firecracker.pid")
	fs.DurationVar(&c.vmaInterval, "vma-interval", 10*time.Second, "VMA sampling interval")
	fs.IntVar(&c.maxVMAs, "max-vmas", 300000, "fail above this many VMAs in one Firecracker (at most half vm.max_map_count)")
	fs.IntVar(&c.roomMarginMB, "room-margin-mb", 512, "carve-out room kept above a sandbox's request before starting it")
	fs.BoolVar(&c.noRoomGuard, "no-room-guard", false, "start VMs without checking the carve-out's room")
	fs.DurationVar(&c.orphanAfter, "orphan-after", 10*time.Minute, "stop when soak.sh is silent this long")
	_ = fs.Parse(args)
	if c.admin == "" || c.metrics == "" || c.prefix == "" || c.storeDir == "" || c.controlDir == "" {
		return c, errors.New("-admin, -metrics, -prefix, -store-dir and -control-dir are required")
	}
	if c.burstMB == 0 {
		c.burstMB = max(256, c.memoryMB-c.bufferMB-768)
	}
	// The daemon names a sandbox's network namespace after the first 12
	// characters of its id, so those must differ.
	netns := map[string]bool{}
	for i := range c.sandboxes {
		id := sandboxID(c.prefix, i)
		if err := checkID(id); err != nil {
			return c, err
		}
		if netns[id[:min(12, len(id))]] {
			return c, fmt.Errorf("sandbox id %q shares its first 12 characters with another; the daemon names network namespaces after them", id)
		}
		netns[id[:min(12, len(id))]] = true
	}
	return c, nil
}

// sandboxID puts the index first: the daemon tells sandboxes' network
// namespaces apart by the first 12 characters of their ids.
func sandboxID(prefix string, i int) string { return fmt.Sprintf("s%d-%s", i, prefix) }

var idPattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9_-]*$`)

// checkID refuses ids the server would take for its own: it deletes every
// sandbox a node reports whose id casts to a UUID (a dashed one, or any 16
// bytes) and that it has no row for.
func checkID(id string) error {
	if !idPattern.MatchString(id) {
		return fmt.Errorf("sandbox id %q is not a plain identifier", id)
	}
	if len(id) == 16 || len(id) == 36 {
		return fmt.Errorf("sandbox id %q has the length of a UUID, which the server would delete; change -prefix", id)
	}
	return nil
}

// admin API

type apiError struct {
	op     string
	status int
	msg    string
}

func (e *apiError) Error() string { return fmt.Sprintf("%s: HTTP %d: %s", e.op, e.status, e.msg) }

type adminClient struct {
	base   string
	client *http.Client
}

func (a *adminClient) do(ctx context.Context, method, path string, body, out any) error {
	var r io.Reader
	if body != nil {
		data, err := json.Marshal(body)
		if err != nil {
			return err
		}
		r = bytes.NewReader(data)
	}
	req, err := http.NewRequestWithContext(ctx, method, a.base+path, r)
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := a.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 16<<20))
	if err != nil {
		return err
	}
	if resp.StatusCode/100 != 2 {
		var e struct {
			Error string `json:"error"`
		}
		if json.Unmarshal(data, &e) != nil || e.Error == "" {
			e.Error = strings.TrimSpace(string(data))
		}
		return &apiError{op: method + " " + path, status: resp.StatusCode, msg: e.Error}
	}
	if out != nil && len(data) > 0 {
		return json.Unmarshal(data, out)
	}
	return nil
}

// call retries a busy refusal (a worker or exec still running, as right
// after a cancelled pause) for up to a minute.
func (a *adminClient) call(ctx context.Context, timeout time.Duration, method, path string, body, out any) error {
	deadline := time.Now().Add(time.Minute)
	for {
		cctx, cancel := context.WithTimeout(ctx, timeout)
		err := a.do(cctx, method, path, body, out)
		cancel()
		var ae *apiError
		if errors.As(err, &ae) && ae.status == http.StatusConflict && strings.Contains(ae.msg, "worker or exec") && time.Now().Before(deadline) {
			time.Sleep(2 * time.Second)
			continue
		}
		return err
	}
}

func (a *adminClient) healthy(ctx context.Context) bool {
	cctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	var list struct {
		Sandboxes []protocol.SandboxInfo `json:"sandboxes"`
	}
	return a.do(cctx, http.MethodGet, "/v1/sandboxes", nil, &list) == nil
}

// output

type output struct {
	mu  sync.Mutex
	seq int
	w   io.Writer
}

func (o *output) emit(event string, fields map[string]any) {
	o.mu.Lock()
	defer o.mu.Unlock()
	o.seq++
	line := map[string]any{"seq": o.seq, "ts": time.Now().UTC().Format(time.RFC3339Nano), "event": event}
	for k, v := range fields {
		line[k] = v
	}
	data, err := json.Marshal(line)
	if err != nil {
		data = fmt.Appendf(nil, `{"event":"emit_error","error":%q}`, err.Error())
	}
	_, _ = o.w.Write(append(data, '\n'))
}

type f = map[string]any

// soak

type sbox struct {
	id, host string
	exists   bool
	gen      int
	seed     int
	bootID   string
}

type vmaRecord struct {
	Sandbox string `json:"sandbox"`
	PID     int    `json:"pid"`
	First   int    `json:"first"`
	Last    int    `json:"last"`
	Max     int    `json:"max"`
}

type soak struct {
	c        config
	api      *adminClient
	out      *output
	guestBin []byte // gzipped sandbox-soak, copied into every guest
	binSum   string

	deadline time.Time
	stop     chan struct{}
	stopOnce sync.Once

	mu          sync.Mutex
	failures    []map[string]any
	counts      map[string]int
	latency     map[string][]int64
	vmas        map[int]*vmaRecord
	vmaFlagged  map[int]bool
	maxMapCount int
	vmaLimit    int

	boxes []*sbox
}

func run(args []string) int {
	c, err := parseConfig(args)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 2
	}
	s, err := newSoak(c, os.Stdout)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 2
	}
	if err := os.MkdirAll(c.storeDir, 0o755); err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 2
	}
	l, err := net.Listen("tcp", c.storeAddr)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 2
	}
	go func() { _ = http.Serve(l, store{root: c.storeDir}) }()
	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer cancel()
	go func() {
		<-ctx.Done()
		s.requestStop("signal")
	}()
	// Operations get their own context: a stop finishes the current phase.
	return s.run(context.Background())
}

func newSoak(c config, w io.Writer) (*soak, error) {
	self, err := os.ReadFile("/proc/self/exe")
	if err != nil {
		return nil, err
	}
	var gz bytes.Buffer
	zw, _ := gzip.NewWriterLevel(&gz, gzip.BestCompression)
	_, _ = zw.Write(self)
	_ = zw.Close()
	s := &soak{
		c: c, api: &adminClient{base: strings.TrimRight(c.admin, "/"), client: &http.Client{}},
		out: &output{w: w}, guestBin: gz.Bytes(), binSum: sha256hex(self),
		deadline: time.Now().Add(c.duration), stop: make(chan struct{}),
		counts: map[string]int{}, latency: map[string][]int64{}, vmas: map[int]*vmaRecord{}, vmaFlagged: map[int]bool{},
	}
	s.maxMapCount = 65530
	if data, err := os.ReadFile("/proc/sys/vm/max_map_count"); err == nil {
		if n, err := strconv.Atoi(strings.TrimSpace(string(data))); err == nil {
			s.maxMapCount = n
		}
	}
	s.vmaLimit = min(c.maxVMAs, s.maxMapCount/2)
	for i := range c.sandboxes {
		s.boxes = append(s.boxes, &sbox{id: sandboxID(c.prefix, i), host: fmt.Sprintf("soak-%d", i)})
	}
	return s, nil
}

// bookkeeping

func (s *soak) count(key string, n int) {
	s.mu.Lock()
	s.counts[key] += n
	s.mu.Unlock()
}

func (s *soak) timed(op string, fn func() error) (int64, error) {
	start := time.Now()
	err := fn()
	ms := time.Since(start).Milliseconds()
	if err != nil {
		s.count("ops."+op+".failed", 1)
		return ms, err
	}
	s.mu.Lock()
	s.latency[op] = append(s.latency[op], ms)
	s.mu.Unlock()
	s.count("ops."+op+".ok", 1)
	return ms, nil
}

func (s *soak) fail(sb *sbox, step, reason string, detail f) {
	rec := f{"step": step, "reason": reason}
	if sb != nil {
		rec["sandbox"] = sb.id
	}
	for k, v := range detail {
		rec[k] = v
	}
	s.mu.Lock()
	s.failures = append(s.failures, rec)
	s.mu.Unlock()
	s.out.emit("failure", rec)
}

func (s *soak) requestStop(reason string) {
	s.stopOnce.Do(func() {
		s.out.emit("stopping", f{"reason": reason})
		close(s.stop)
	})
}

func (s *soak) stopped() bool {
	select {
	case <-s.stop:
		return true
	default:
	}
	switch {
	case exists(filepath.Join(s.c.controlDir, "stop")):
		s.requestStop("stop file")
	case time.Now().After(s.deadline):
		s.requestStop("deadline")
	default:
		if info, err := os.Stat(filepath.Join(s.c.controlDir, "heartbeat")); err == nil && time.Since(info.ModTime()) > s.c.orphanAfter {
			s.requestStop("soak.sh stopped sending heartbeats")
		}
	}
	select {
	case <-s.stop:
		return true
	default:
		return false
	}
}

// VMAs

// firecrackerPID is the sandbox's Firecracker, from the pid file the daemon
// reads too, if that process is still a Firecracker.
func (s *soak) firecrackerPID(id string) int {
	data, err := os.ReadFile(filepath.Join(s.c.dataDir, "jail", "firecracker", id, "root", "firecracker.pid"))
	if err != nil {
		return 0
	}
	pid, err := strconv.Atoi(strings.TrimSpace(string(data)))
	if err != nil || pid <= 0 {
		return 0
	}
	comm, err := os.ReadFile(fmt.Sprintf("/proc/%d/comm", pid))
	if err != nil || !strings.HasPrefix(string(comm), "firecracker") {
		return 0
	}
	return pid
}

func mapCount(pid int) (int, bool) {
	file, err := os.Open(fmt.Sprintf("/proc/%d/maps", pid))
	if err != nil {
		return 0, false
	}
	defer file.Close()
	buf, n := make([]byte, 256<<10), 0
	for {
		read, err := file.Read(buf)
		n += bytes.Count(buf[:read], []byte{'\n'})
		if err == io.EOF {
			return n, true
		}
		if err != nil {
			return 0, false
		}
	}
}

func (s *soak) sample(sb *sbox, step string) {
	pid := s.firecrackerPID(sb.id)
	if pid == 0 {
		return
	}
	n, ok := mapCount(pid)
	if !ok {
		return
	}
	s.mu.Lock()
	rec := s.vmas[pid]
	if rec == nil {
		rec = &vmaRecord{Sandbox: sb.id, PID: pid, First: n}
		s.vmas[pid] = rec
	}
	rec.Last, rec.Max = n, max(rec.Max, n)
	flagged := n > s.vmaLimit && !s.vmaFlagged[pid]
	if flagged {
		s.vmaFlagged[pid] = true
	}
	s.mu.Unlock()
	s.out.emit("vma", f{"sandbox": sb.id, "pid": pid, "step": step, "count": n})
	if flagged {
		s.fail(sb, step, "vma count above limit", f{"pid": pid, "count": n, "limit": s.vmaLimit, "max_map_count": s.maxMapCount})
	}
}

// sampler reads every soak sandbox's Firecracker, whatever phase it is in;
// one without a live process is skipped.
func (s *soak) sampler() {
	t := time.NewTicker(s.c.vmaInterval)
	defer t.Stop()
	for {
		select {
		case <-s.stop:
			return
		case <-t.C:
			for i := range s.c.sandboxes {
				s.sample(&sbox{id: sandboxID(s.c.prefix, i)}, "periodic")
			}
		}
	}
}

// memory room

// carveOutRoomMiB is what the container's cgroup (vmm's, which the VMs are
// charged to) can still take: memory.max less memory.current, inactive page
// cache counted free, as hostinfo.MemoryRoom reads it. The process sits in a
// leaf of the container's cgroup, so it walks up to the first limit.
func carveOutRoomMiB() (int64, error) {
	data, err := os.ReadFile("/proc/self/cgroup")
	if err != nil {
		return 0, err
	}
	m := regexp.MustCompile(`(?m)^0::(.*)$`).FindStringSubmatch(string(data))
	if m == nil {
		return 0, errors.New("no cgroup v2 entry in /proc/self/cgroup")
	}
	path := m[1]
	for {
		if path == "" || path == "/" {
			return 1 << 40, nil
		}
		dir := filepath.Join("/sys/fs/cgroup", path)
		limit, err := os.ReadFile(filepath.Join(dir, "memory.max"))
		if err != nil {
			return 0, err
		}
		if v := strings.TrimSpace(string(limit)); v != "max" {
			return cgroupRoom(dir, v)
		}
		path = filepath.Dir(path)
	}
}

func cgroupRoom(dir, limit string) (int64, error) {
	limitBytes, err := strconv.ParseInt(limit, 10, 64)
	if err != nil {
		return 0, err
	}
	current, err := os.ReadFile(filepath.Join(dir, "memory.current"))
	if err != nil {
		return 0, err
	}
	used, err := strconv.ParseInt(strings.TrimSpace(string(current)), 10, 64)
	if err != nil {
		return 0, err
	}
	if stat, err := os.ReadFile(filepath.Join(dir, "memory.stat")); err == nil {
		if m := regexp.MustCompile(`(?m)^inactive_file (\d+)$`).FindSubmatch(stat); m != nil {
			inactive, _ := strconv.ParseInt(string(m[1]), 10, 64)
			used -= min(inactive, used)
		}
	}
	return (limitBytes - used) / mib, nil
}

func (s *soak) waitRoom(sb *sbox, step string) error {
	if s.c.noRoomGuard {
		return nil
	}
	need := int64(s.c.memoryRequestMB + s.c.roomMarginMB)
	deadline, said := time.Now().Add(15*time.Minute), time.Time{}
	for {
		room, err := carveOutRoomMiB()
		if err != nil {
			return fmt.Errorf("reading the carve-out's room: %w", err)
		}
		if room >= need {
			return nil
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("the carve-out has %d MiB of room, a start needs %d", room, need)
		}
		if time.Since(said) > time.Minute {
			s.out.emit("waiting_for_room", f{"sandbox": sb.id, "step": step, "room_mib": room, "need_mib": need})
			said = time.Now()
		}
		time.Sleep(5 * time.Second)
	}
}

// guest

func (s *soak) guest(ctx context.Context, sb *sbox, script string, env map[string]string, timeout time.Duration) (string, error) {
	var out struct {
		Stdout   string `json:"stdout"`
		Stderr   string `json:"stderr"`
		ExitCode int    `json:"exit_code"`
	}
	err := s.api.call(ctx, timeout+time.Minute, http.MethodPost, "/v1/sandboxes/"+sb.id+"/exec",
		f{"cmd": []string{"/bin/bash", "-c", script}, "env": env, "timeout_ms": timeout.Milliseconds()}, &out)
	if err != nil {
		return "", err
	}
	if out.ExitCode != 0 {
		return "", fmt.Errorf("guest exit %d: %s %s", out.ExitCode, tail(out.Stdout, 500), tail(out.Stderr, 500))
	}
	return out.Stdout, nil
}

// installBinary copies this binary into the guest's /run, which lives in
// guest memory. An argument or environment string holds at most 128 KiB, so
// it goes over in pieces.
func (s *soak) installBinary(ctx context.Context, sb *sbox) error {
	encoded := base64.StdEncoding.EncodeToString(s.guestBin)
	const piece = 96 << 10
	if _, err := s.guest(ctx, sb, "mkdir -p /run/soak && : > /run/soak/bin.gz.b64", nil, time.Minute); err != nil {
		return err
	}
	for off := 0; off < len(encoded); off += piece {
		if _, err := s.guest(ctx, sb, `printf %s "$SOAK_PIECE" >> /run/soak/bin.gz.b64`,
			map[string]string{"SOAK_PIECE": encoded[off:min(len(encoded), off+piece)]}, time.Minute); err != nil {
			return err
		}
	}
	_, err := s.guest(ctx, sb, `set -e; cd /run/soak
base64 -d bin.gz.b64 | gunzip > sandbox-soak.new; rm bin.gz.b64; chmod 755 sandbox-soak.new
echo "$SOAK_SUM  sandbox-soak.new" | sha256sum -c --quiet; mv sandbox-soak.new sandbox-soak`, map[string]string{"SOAK_SUM": s.binSum}, time.Minute)
	return err
}

func (s *soak) holder(ctx context.Context, sb *sbox, req holderRequest) (string, *holderReply, error) {
	data, _ := json.Marshal(req)
	out, err := s.guest(ctx, sb, `cat /proc/sys/kernel/random/boot_id
/run/soak/sandbox-soak ctl "$SOAK_REQ" 2>/dev/null || echo holder-missing`,
		map[string]string{"SOAK_REQ": string(data)}, 5*time.Minute)
	if err != nil {
		return "", nil, err
	}
	lines := strings.Split(strings.TrimSpace(out), "\n")
	if len(lines) < 2 || lines[len(lines)-1] == "holder-missing" {
		return lines[0], nil, nil
	}
	var reply holderReply
	if err := json.Unmarshal([]byte(lines[1]), &reply); err != nil {
		return lines[0], nil, fmt.Errorf("holder reply %q: %w", lines[1], err)
	}
	return lines[0], &reply, nil
}

func (s *soak) startHolder(ctx context.Context, sb *sbox) error {
	if err := s.installBinary(ctx, sb); err != nil {
		return fmt.Errorf("installing the guest binary: %w", err)
	}
	if _, err := s.guest(ctx, sb, fmt.Sprintf(`setsid nohup /run/soak/sandbox-soak hold -mb %d >/run/soak/holder.log 2>&1 </dev/null &
for _ in $(seq 1 150); do [ -S /run/soak/holder.sock ] && exit 0; sleep 0.2; done
cat /run/soak/holder.log; exit 1`, s.c.bufferMB), nil, time.Minute); err != nil {
		return fmt.Errorf("starting the holder: %w", err)
	}
	return s.fill(ctx, sb, 1)
}

func (s *soak) fill(ctx context.Context, sb *sbox, fraction float64) error {
	sb.seed++
	bootID, reply, err := s.holder(ctx, sb, holderRequest{Op: "fill", Seed: fmt.Sprintf("%s-g%d-s%d", sb.id, sb.gen, sb.seed), Fraction: fraction})
	if err != nil {
		return err
	}
	if reply == nil || reply.Error != "" {
		return fmt.Errorf("fill failed: %+v", reply)
	}
	sb.bootID = bootID
	return nil
}

// verify is the memory check: false means the guest lost or corrupted what
// it held, and the sandbox is recreated.
func (s *soak) verify(ctx context.Context, sb *sbox, step string) (bool, error) {
	s.count("memory_checks", 1)
	bootID, reply, err := s.holder(ctx, sb, holderRequest{Op: "verify"})
	if err != nil {
		return false, err
	}
	ok := reply != nil && reply.Error == "" && reply.BadChunks == 0 && reply.ShmOK && bootID == sb.bootID
	s.out.emit("memory_check", f{"sandbox": sb.id, "step": step, "ok": ok, "boot_id": bootID, "expected_boot_id": sb.bootID, "result": reply})
	if ok {
		return true, nil
	}
	s.count("memory_checks_failed", 1)
	if reply == nil || bootID != sb.bootID {
		s.fail(sb, step, "guest memory lost: the guest rebooted or its holder is gone", f{"boot_id": bootID, "expected_boot_id": sb.bootID, "result": reply})
	} else {
		s.fail(sb, step, "guest memory corrupted", f{"result": reply})
	}
	return false, nil
}

// lifecycle

func (s *soak) status(ctx context.Context, sb *sbox) (protocol.SandboxInfo, error) {
	var info protocol.SandboxInfo
	err := s.api.call(ctx, 30*time.Second, http.MethodGet, "/v1/sandboxes/"+sb.id, nil, &info)
	return info, err
}

func (s *soak) create(ctx context.Context, sb *sbox, from *protocol.ArchiveSource) error {
	if err := s.waitRoom(sb, "create"); err != nil {
		return err
	}
	body := f{"id": sb.id, "template": s.c.template, "vcpus": s.c.vcpus, "memory_mb": s.c.memoryMB,
		"memory_request_mb": s.c.memoryRequestMB, "workspace_gb": s.c.workspaceGB, "hostname": sb.host}
	op := "create"
	if from != nil {
		body["from_archive"], op = from, "restore"
	}
	var out struct {
		BootMs int64 `json:"boot_ms"`
	}
	ms, err := s.timed(op, func() error {
		return s.api.call(ctx, 15*time.Minute, http.MethodPost, "/v1/sandboxes", body, &out)
	})
	if err != nil {
		return err
	}
	sb.exists = true
	s.out.emit(op, f{"sandbox": sb.id, "ms": ms, "boot_ms": out.BootMs})
	return nil
}

func (s *soak) pause(ctx context.Context, sb *sbox, step string, syncDisks bool) error {
	var out protocol.PauseResult
	ms, err := s.timed("pause", func() error {
		return s.api.call(ctx, 10*time.Minute, http.MethodPost, "/v1/sandboxes/"+sb.id+"/pause", f{"sync_disks": syncDisks}, &out)
	})
	if err != nil {
		return err
	}
	s.out.emit("pause", f{"sandbox": sb.id, "step": step, "ms": ms, "result": out})
	return s.checkPaused(ctx, sb, step)
}

func (s *soak) checkPaused(ctx context.Context, sb *sbox, step string) error {
	info, err := s.status(ctx, sb)
	if err != nil {
		return err
	}
	if info.ColdBoot {
		s.fail(sb, step, "a cleanly paused sandbox will cold boot", f{"info": info})
	}
	return nil
}

func (s *soak) resume(ctx context.Context, sb *sbox, step string) error {
	if err := s.waitRoom(sb, step); err != nil {
		return err
	}
	var out protocol.ResumeResult
	ms, err := s.timed("resume", func() error {
		return s.api.call(ctx, 5*time.Minute, http.MethodPost, "/v1/sandboxes/"+sb.id+"/resume", nil, &out)
	})
	if err != nil {
		return err
	}
	s.out.emit("resume", f{"sandbox": sb.id, "step": step, "ms": ms, "result": out})
	s.sample(sb, step)
	return nil
}

func (s *soak) delete(ctx context.Context, sb *sbox) error {
	err := s.api.call(ctx, 5*time.Minute, http.MethodPost, "/v1/sandboxes/"+sb.id+"/delete", nil, nil)
	var ae *apiError
	if err == nil || errors.As(err, &ae) && ae.status == http.StatusNotFound {
		sb.exists = false
		return nil
	}
	return err
}

func (s *soak) ensure(ctx context.Context, sb *sbox) error {
	if sb.exists {
		return nil
	}
	sb.gen++
	sb.seed = 0
	if err := s.create(ctx, sb, nil); err != nil {
		return err
	}
	s.sample(sb, "create")
	return s.startHolder(ctx, sb)
}

// abandon records a failed step and deletes the sandbox, which the next
// round creates afresh.
func (s *soak) abandon(ctx context.Context, sb *sbox, step string, err error) {
	s.fail(sb, step, "operation failed", f{"error": err.Error()})
	if err := s.delete(ctx, sb); err != nil {
		s.fail(sb, step, "delete after a failure failed", f{"error": err.Error()})
		sb.exists = false
	}
}

func (s *soak) pauseResume(ctx context.Context, sb *sbox, step string) (bool, error) {
	if err := s.fill(ctx, sb, s.c.rewriteFraction); err != nil {
		return false, err
	}
	if err := s.pause(ctx, sb, step, false); err != nil {
		return false, err
	}
	if err := s.resume(ctx, sb, step); err != nil {
		return false, err
	}
	return s.verify(ctx, sb, step)
}

// cancelledPause cuts a pause request mid-way: the admin API runs it under
// the request's context, so the snapshot Firecracker may already have
// written (clearing KVM's dirty log) is never installed.
func (s *soak) cancelledPause(ctx context.Context, sb *sbox) (bool, error) {
	if err := s.fill(ctx, sb, s.c.rewriteFraction); err != nil {
		return false, err
	}
	cut := s.c.cancelMin + rand.N(max(1, s.c.cancelMax-s.c.cancelMin))
	cctx, cancel := context.WithTimeout(ctx, cut)
	err := s.api.do(cctx, http.MethodPost, "/v1/sandboxes/"+sb.id+"/pause", f{}, nil)
	cancel()
	finished := !errors.Is(err, context.DeadlineExceeded)
	if !finished {
		s.count("pauses_cancelled", 1)
	}
	s.out.emit("cancelled_pause", f{"sandbox": sb.id, "cut_ms": cut.Milliseconds(), "finished": finished, "error": errString(err)})
	// The cancelled request settles with the sandbox running or paused; it
	// reads running while a pause is still under way, so the state counts
	// only once three reads agree.
	deadline, seen, same := time.Now().Add(10*time.Minute), "", 0
	for same < 3 {
		if time.Now().After(deadline) {
			return false, errors.New("the sandbox did not settle after a cancelled pause")
		}
		time.Sleep(time.Second)
		info, err := s.status(ctx, sb)
		if err != nil {
			return false, err
		}
		if info.State == protocol.StateError {
			return false, errors.New("the sandbox is in error after a cancelled pause")
		}
		if info.State == seen {
			same++
		} else {
			seen, same = info.State, 1
		}
	}
	if seen == protocol.StatePaused {
		if err := s.checkPaused(ctx, sb, "cancelled_pause"); err != nil {
			return false, err
		}
		if err := s.resume(ctx, sb, "after_cancelled_pause"); err != nil {
			return false, err
		}
	}
	return s.verify(ctx, sb, "cancelled_pause")
}

func (s *soak) phaseA(ctx context.Context, sb *sbox) {
	ok, err := func() (bool, error) {
		if err := s.ensure(ctx, sb); err != nil {
			return false, err
		}
		if _, err := s.guest(ctx, sb, fmt.Sprintf("/run/soak/sandbox-soak burst -mb %d -rate %g -hold %s",
			s.c.burstMB, s.c.burstRate, s.c.burstHold), nil, 15*time.Minute); err != nil {
			return false, fmt.Errorf("burst: %w", err)
		}
		s.count("bursts", 1)
		s.sample(sb, "burst")
		for end := time.Now().Add(s.c.dwell); time.Now().Before(end); {
			time.Sleep(min(10*time.Second, time.Until(end)))
			s.sample(sb, "dwell")
		}
		for _, step := range []func() (bool, error){
			func() (bool, error) { return s.verify(ctx, sb, "after_burst") },
			func() (bool, error) { return s.pauseResume(ctx, sb, "pause_resume") },
			func() (bool, error) { return s.cancelledPause(ctx, sb) },
			func() (bool, error) { return s.pauseResume(ctx, sb, "pause_after_cancel") },
		} {
			if ok, err := step(); !ok || err != nil {
				return ok, err
			}
		}
		return true, nil
	}()
	switch {
	case err != nil:
		s.abandon(ctx, sb, "phase_a", err)
	case !ok:
		_ = s.delete(ctx, sb)
	default:
		s.count("cycles.a", 1)
	}
}

func (s *soak) phaseC(ctx context.Context, sb *sbox, round int) {
	if !sb.exists {
		return
	}
	key := fmt.Sprintf("%s-g%d-r%d", sb.id, sb.gen, round)
	// Once the restore loaded, or the sandbox is gone, nothing reads it.
	defer os.RemoveAll(filepath.Join(s.c.storeDir, key))
	ok, err := func() (bool, error) {
		if err := s.fill(ctx, sb, s.c.rewriteFraction); err != nil {
			return false, err
		}
		if err := s.pause(ctx, sb, "archive", true); err != nil {
			return false, err
		}
		urls := make([]string, s.c.archiveParts)
		for i := range urls {
			urls[i] = fmt.Sprintf("http://%s/%s?partNumber=%d", s.c.storeAddr, key, i+1)
		}
		var res protocol.ArchiveResult
		ms, err := s.timed("archive", func() error {
			return s.api.call(ctx, 30*time.Minute, http.MethodPost, "/v1/sandboxes/"+sb.id+"/archive",
				f{"part_size": int64(s.c.partMB) * mib, "part_urls": urls, "memory": true, "lazy_disks": s.c.lazyDisks}, &res)
		})
		if err != nil {
			return false, err
		}
		s.out.emit("archive", f{"sandbox": sb.id, "ms": ms, "bytes": res.Bytes, "memory_bytes": res.MemoryBytes,
			"lazy_disks": res.LazyDisks, "disks_synced": res.DisksSynced})
		if res.TailOffset == 0 {
			s.fail(sb, "archive", "the archive holds no memory image", f{"result": res})
		}
		if err := s.delete(ctx, sb); err != nil {
			return false, err
		}
		source := &protocol.ArchiveSource{URL: fmt.Sprintf("http://%s/%s", s.c.storeAddr, key), Bytes: res.Bytes,
			SHA256: res.SHA256, TailOffset: res.TailOffset, TailSHA256: res.TailSHA256, LazyDisks: res.LazyDisks}
		if err := s.create(ctx, sb, source); err != nil {
			return false, err
		}
		s.sample(sb, "restore")
		ok, err := s.verify(ctx, sb, "archive_restore")
		if err != nil || !ok {
			return ok, err
		}
		// Until its memory and disks are all on the node, the sandbox
		// reads them from the archive, cannot pause, and a handover leaves
		// it in error. After that the archive is no longer read.
		return true, s.waitLoaded(ctx)
	}()
	switch {
	case err != nil:
		s.abandon(ctx, sb, "phase_c", err)
	case !ok:
		_ = s.delete(ctx, sb)
	default:
		s.count("cycles.c", 1)
	}
}

// waitLoaded waits until no sandbox on the node still receives its memory
// or disks from an archive, as the deploy's sandboxd-upgrade.sh does before
// a handover.
func (s *soak) waitLoaded(ctx context.Context) error {
	deadline := time.Now().Add(10 * time.Minute)
	for {
		n, err := s.restoresLoading(ctx)
		if err == nil && n == 0 {
			return nil
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("restores still loading after 10 minutes (%d, %v)", n, err)
		}
		time.Sleep(2 * time.Second)
	}
}

var blockedMetric = regexp.MustCompile(`(?m)^sandboxd_handover_blocked\{reason="(?:lazy_disks|memory_loading)"\} (\S+)$`)

func (s *soak) restoresLoading(ctx context.Context) (int, error) {
	cctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(cctx, http.MethodGet, s.c.metrics, nil)
	if err != nil {
		return 0, err
	}
	resp, err := s.api.client.Do(req)
	if err != nil {
		return 0, err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 32<<20))
	if err != nil {
		return 0, err
	}
	if resp.StatusCode != http.StatusOK {
		return 0, fmt.Errorf("metrics: HTTP %d", resp.StatusCode)
	}
	n := 0
	for _, m := range blockedMetric.FindAllSubmatch(body, -1) {
		v, err := strconv.ParseFloat(string(m[1]), 64)
		if err != nil {
			return 0, err
		}
		n += int(v)
	}
	return n, nil
}

func sha256hex(b []byte) string {
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}

// handover

type handoverResult struct {
	OK     bool   `json:"ok"`
	Reason string `json:"reason,omitempty"`
}

func (s *soak) handover(ctx context.Context, round int) {
	var live, churn []*sbox
	pids := map[string]int{}
	for _, sb := range s.boxes {
		if sb.exists {
			live = append(live, sb)
			pids[sb.id] = s.firecrackerPID(sb.id)
		}
	}
	for i := 0; i < len(live); i += 2 {
		churn = append(churn, live[i])
	}
	done := filepath.Join(s.c.controlDir, fmt.Sprintf("handover-done-%d", round))
	request := filepath.Join(s.c.controlDir, "handover-request")
	_ = os.Remove(done)
	if err := os.WriteFile(request, []byte(strconv.Itoa(round)), 0o644); err != nil {
		s.fail(nil, "handover", "cannot request a handover", f{"error": err.Error()})
		return
	}
	churnIDs := []string{}
	for _, sb := range churn {
		churnIDs = append(churnIDs, sb.id)
	}
	s.out.emit("handover_request", f{"round": round, "churn": churnIDs})

	// Half the sandboxes pause and resume until the daemon is back, so some
	// pauses land on the handover. Their errors are expected then.
	stopChurn := make(chan struct{})
	var wg sync.WaitGroup
	for _, sb := range churn {
		wg.Go(func() {
			for {
				select {
				case <-stopChurn:
					return
				default:
				}
				err := s.fill(ctx, sb, s.c.rewriteFraction)
				if err == nil {
					err = s.pause(ctx, sb, "handover_churn", false)
				}
				if err == nil {
					err = s.resume(ctx, sb, "handover_churn")
				}
				if err != nil {
					s.out.emit("handover_churn_error", f{"sandbox": sb.id, "error": tail(err.Error(), 300)})
					time.Sleep(2 * time.Second)
					continue
				}
				s.count("handover_churn_cycles", 1)
			}
		})
	}
	var result *handoverResult
	for end := time.Now().Add(s.c.handoverTimeout); time.Now().Before(end); time.Sleep(2 * time.Second) {
		if data, err := os.ReadFile(done); err == nil {
			result = &handoverResult{}
			if err := json.Unmarshal(data, result); err != nil {
				result = &handoverResult{Reason: "unreadable result: " + err.Error()}
			}
			break
		}
	}
	close(stopChurn)
	wg.Wait()
	_ = os.Remove(request)
	switch {
	case result == nil:
		s.fail(nil, "handover", "soak.sh did not perform the handover in time", f{"round": round})
		s.count("handovers.failed", 1)
	case !result.OK:
		s.fail(nil, "handover", "handover failed", f{"round": round, "result": result})
		s.count("handovers.failed", 1)
	default:
		s.count("handovers.ok", 1)
	}
	s.out.emit("handover_result", f{"round": round, "result": result})
	for end := time.Now().Add(5 * time.Minute); !s.api.healthy(ctx); time.Sleep(2 * time.Second) {
		if time.Now().After(end) {
			s.fail(nil, "handover", "the admin API did not come back", nil)
			return
		}
	}
	for _, sb := range live {
		ok, err := func() (bool, error) {
			info, err := s.status(ctx, sb)
			if err != nil {
				return false, err
			}
			after := s.firecrackerPID(sb.id)
			churned := slices.Contains(churn, sb)
			if !churned {
				if after != 0 && after == pids[sb.id] {
					s.count("handover.reattached", 1)
				} else {
					s.count("handover.not_reattached", 1)
				}
			}
			s.out.emit("after_handover", f{"sandbox": sb.id, "state": info.State, "cold_boot": info.ColdBoot,
				"pid_before": pids[sb.id], "pid_after": after, "churned": churned})
			if info.State == protocol.StateError {
				return false, errors.New("the sandbox is in error after the handover")
			}
			if info.ColdBoot {
				s.fail(sb, "handover", "the sandbox lost its VM in the handover (cold_boot)", f{"info": info})
			}
			if info.State == protocol.StatePaused {
				if err := s.resume(ctx, sb, "after_handover"); err != nil {
					return false, err
				}
			}
			return s.verify(ctx, sb, "after_handover")
		}()
		switch {
		case err != nil:
			s.abandon(ctx, sb, "after_handover", err)
		case !ok:
			_ = s.delete(ctx, sb)
		}
	}
}

func (s *soak) parallel(fn func(*sbox)) {
	var wg sync.WaitGroup
	for _, sb := range s.boxes {
		wg.Go(func() { fn(sb) })
	}
	wg.Wait()
}

func (s *soak) run(ctx context.Context) int {
	var templates struct {
		Templates []protocol.TemplateInfo `json:"templates"`
	}
	if err := s.api.call(ctx, time.Minute, http.MethodGet, "/v1/templates", nil, &templates); err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 2
	}
	if !slices.ContainsFunc(templates.Templates, func(t protocol.TemplateInfo) bool { return t.Name == s.c.template && t.Ready }) {
		fmt.Fprintf(os.Stderr, "template %q is not ready on this node: %+v\n", s.c.template, templates.Templates)
		return 2
	}
	room, roomErr := carveOutRoomMiB()
	if roomErr != nil && !s.c.noRoomGuard {
		fmt.Fprintf(os.Stderr, "cannot read the carve-out's room (%v); pass -no-room-guard to start VMs without it\n", roomErr)
		return 2
	}
	s.out.emit("start", f{"config": fmt.Sprintf("%+v", s.c), "max_map_count": s.maxMapCount, "vma_limit": s.vmaLimit,
		"room_mib": room, "room_error": errString(roomErr), "deadline": s.deadline})
	go s.sampler()
	round := 0
	for !s.stopped() {
		round++
		s.out.emit("round", f{"round": round, "phase": "a"})
		s.parallel(func(sb *sbox) { s.phaseA(ctx, sb) })
		if s.stopped() {
			break
		}
		// A round no sandbox got through (the node refuses every create, say)
		// waits a minute instead of retrying at once.
		if !slices.ContainsFunc(s.boxes, func(sb *sbox) bool { return sb.exists }) {
			s.out.emit("backoff", f{"round": round})
			select {
			case <-s.stop:
			case <-time.After(time.Minute):
			}
			continue
		}
		if s.c.handoverEvery > 0 && round%s.c.handoverEvery == 0 {
			s.out.emit("round", f{"round": round, "phase": "handover"})
			s.handover(ctx, round)
			if s.stopped() {
				break
			}
		}
		s.out.emit("round", f{"round": round, "phase": "c"})
		s.parallel(func(sb *sbox) { s.phaseC(ctx, sb, round) })
		s.count("rounds", 1)
	}
	s.requestStop("done")
	return s.finish(ctx)
}

func (s *soak) finish(ctx context.Context) int {
	for _, sb := range s.boxes {
		if err := s.delete(ctx, sb); err != nil {
			s.out.emit("cleanup_error", f{"sandbox": sb.id, "error": err.Error()})
		}
	}
	_ = os.RemoveAll(s.c.storeDir)
	s.mu.Lock()
	defer s.mu.Unlock()
	latency := f{}
	for op, v := range s.latency {
		latency[op] = percentiles(v)
	}
	var vmas []*vmaRecord
	for _, r := range s.vmas {
		vmas = append(vmas, r)
	}
	slices.SortFunc(vmas, func(a, b *vmaRecord) int { return b.Max - a.Max })
	peak := 0
	if len(vmas) > 0 {
		peak = vmas[0].Max
	}
	ok := len(s.failures) == 0
	s.out.emit("summary", f{"ok": ok, "counts": s.counts, "latency": latency,
		"vma":      f{"max_map_count": s.maxMapCount, "limit": s.vmaLimit, "peak": peak, "processes": len(vmas), "top": vmas[:min(10, len(vmas))]},
		"failures": len(s.failures), "first_failures": s.failures[:min(50, len(s.failures))]})
	if ok {
		return 0
	}
	return 1
}

func percentiles(v []int64) f {
	v = slices.Clone(v)
	slices.Sort(v)
	at := func(p float64) int64 { return v[min(len(v)-1, int(float64(len(v))*p))] }
	return f{"n": len(v), "p50_ms": at(0.5), "p95_ms": at(0.95), "max_ms": v[len(v)-1]}
}

func tail(s string, n int) string {
	if len(s) > n {
		return s[len(s)-n:]
	}
	return s
}

func errString(err error) string {
	if err == nil {
		return ""
	}
	return err.Error()
}

func exists(path string) bool {
	_, err := os.Stat(path)
	return err == nil
}
