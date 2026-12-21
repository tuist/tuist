// Package fakevm is a test double for vm.Launcher: a Firecracker-shaped HTTP
// API on the jail's API socket and an sbx-agent-shaped vsock server on
// v.sock, so the sandbox manager and template builder run end to end
// without KVM.
package fakevm

import (
	"bufio"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/firecracker"
	"github.com/tuist/tuist/infra/sandboxd/internal/vm"
)

// Launcher records every instance it creates.
type Launcher struct {
	mu        sync.Mutex
	instances []*Instance
	// FailLaunch makes the next Launch fail with this error.
	FailLaunch error
	// Jailed mirrors vm.Spec.JailerEnabled for GuestPath.
	Jailed bool
	// AgentBootDelay delays the first successful ping after a boot or
	// restore.
	AgentBootDelay time.Duration
	// SizedMemory makes snapshots write a mem file as long as the guest's
	// memory (sparse) rather than a short marker, as Uffd loads need.
	SizedMemory bool
	// ModelMemory models three guest pages and the dirty log for snapshot
	// lifecycle tests, instead of writing marker strings into memory files.
	ModelMemory bool
	// HungRestores makes the guest of every snapshot load that resumes it
	// never answer, as one snapshotted while it hung does. Cold boots
	// answer as usual.
	HungRestores bool
	// FailKill makes Kill on instances launched after it is set return an
	// error and leave them running, as a Firecracker that does not die.
	FailKill bool
	// RefuseSnapshotLoads makes PUT /snapshot/load answer 400 before the
	// guest runs, as a KVM that cannot set the snapshot's MSRs does.
	RefuseSnapshotLoads bool
	// ExecHook becomes the Agent.ExecHook of every instance launched after
	// it is set.
	ExecHook func(req map[string]any, out func(stream string, data []byte)) (exitCode int, handled bool)
	// RefuseDetach makes Detach fail, as vmm does while its Pod stops.
	RefuseDetach bool
	// ConfigureError makes the agent of every instance launched after it is
	// set answer configure with this error message.
	ConfigureError string
	// WriteFileError makes the agent of every instance launched after it is
	// set answer write_file with this error message.
	WriteFileError string

	starts atomic.Uint64
}

func (l *Launcher) Launch(ctx context.Context, spec vm.Spec) (vm.Instance, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.FailLaunch != nil {
		err := l.FailLaunch
		l.FailLaunch = nil
		return nil, err
	}
	if err := vm.ValidateID(spec.ID); err != nil {
		return nil, err
	}
	root := vm.RootDir(spec.JailBase, spec.ID)
	if err := vm.Prepare(root, -1, -1); err != nil {
		return nil, err
	}
	inst := &Instance{
		spec:       spec,
		root:       root,
		done:       make(chan struct{}),
		Agent:      &Agent{delay: l.AgentBootDelay, started: time.Now(), ExecHook: l.ExecHook, ConfigureError: l.ConfigureError, WriteFileError: l.WriteFileError},
		jailed:     spec.JailerEnabled,
		bootedNow:  time.Now(),
		sizedMem:   l.SizedMemory,
		launcher:   l,
		startedAt:  l.starts.Add(1),
		hung:       l.HungRestores,
		failKill:   l.FailKill,
		refuseLoad: l.RefuseSnapshotLoads,
	}
	if l.ModelMemory {
		inst.model = make([]byte, 3*4096)
		inst.dirty = make(map[int]bool)
	}
	if err := inst.start(); err != nil {
		return nil, err
	}
	l.instances = append(l.instances, inst)
	return inst, nil
}

// List is vm.Attacher's: the detached instances, as vmm lists them.
func (l *Launcher) List(context.Context) ([]vm.VMMVM, error) {
	var vms []vm.VMMVM
	for _, inst := range l.Instances() {
		if !inst.detached.Load() {
			continue
		}
		vms = append(vms, vm.VMMVM{ID: inst.spec.ID, PID: inst.PID(), Start: inst.startedAt, Exited: inst.exited(), Detached: true})
	}
	return vms, nil
}

// Attach is vm.Attacher's: the next daemon takes a detached instance back.
func (l *Launcher) Attach(_ context.Context, spec vm.Spec, pid int) (vm.Instance, error) {
	all := l.Instances()
	for j := len(all) - 1; j >= 0; j-- {
		inst := all[j]
		if inst.spec.ID != spec.ID || !inst.detached.Load() {
			continue
		}
		if pid != inst.PID() {
			return nil, fmt.Errorf("vm %s is pid %d, not %d", spec.ID, inst.PID(), pid)
		}
		inst.detached.Store(false)
		if inst.exited() {
			return nil, vm.ErrExited
		}
		inst.Attaches.Add(1)
		return inst, nil
	}
	return nil, fmt.Errorf("vmm holds no vm %s", spec.ID)
}

func (l *Launcher) Instances() []*Instance {
	l.mu.Lock()
	defer l.mu.Unlock()
	return append([]*Instance(nil), l.instances...)
}

func (l *Launcher) Last() *Instance {
	all := l.Instances()
	if len(all) == 0 {
		return nil
	}
	return all[len(all)-1]
}

// Call is one recorded API request.
type Call struct {
	Method string
	Path   string
	Body   map[string]any
}

type Instance struct {
	spec      vm.Spec
	root      string
	jailed    bool
	bootedNow time.Time

	sockDir     string
	apiServer   *http.Server
	apiListener net.Listener
	agentLn     net.Listener
	client      *firecracker.Client
	Agent       *Agent

	mu       sync.Mutex
	calls    []Call
	state    string
	killed   atomic.Bool
	cpu      atomic.Int64
	resident vm.Memory
	done     chan struct{}
	once     sync.Once
	// FailSnapshotCreate makes PUT /snapshot/create answer 400.
	FailSnapshotCreate bool
	// HangPauseVM makes PATCH /vm never answer, as a Firecracker whose
	// main thread is stuck in the kernel does.
	HangPauseVM bool
	// AfterSnapshot runs after the files are written and the dirty log is
	// cleared, before the HTTP response. Set before making snapshot calls.
	AfterSnapshot func(context.Context)
	balloonStats  firecracker.BalloonStatistics
	model         []byte
	dirty         map[int]bool

	launcher  *Launcher
	startedAt uint64
	detached  atomic.Bool
	// Attaches counts the daemons that attached it after a detach.
	Attaches atomic.Int64

	// memBytes is the guest's memory size, from its machine config or the
	// snapshot it loaded. A snapshot's mem file is that long (sparse).
	memBytes   int64
	sizedMem   bool
	hung       bool
	failKill   bool
	refuseLoad bool
	// memory is the guest memory a Uffd load mapped and registered with a
	// userfaultfd, as Firecracker does; release unmaps it.
	memory  []byte
	release func()
}

// Memory is what a Uffd snapshot load mapped as the guest's memory. Read it
// only once the memory server installed every page: a missing page would
// stop the reading thread until it does.
func (i *Instance) Memory() []byte {
	i.mu.Lock()
	defer i.mu.Unlock()
	return i.memory
}

// start binds the fake API and agent sockets. They live in a short
// directory under the platform temp dir rather than in the jail root:
// unix socket paths are capped at 104 bytes on macOS and test jail roots
// are longer than that. The manager only ever learns socket paths from the
// instance, so this is invisible to it.
func (i *Instance) start() error {
	sockDir, err := os.MkdirTemp("", "sbxfake")
	if err != nil {
		return err
	}
	i.sockDir = sockDir
	apiPath := filepath.Join(sockDir, "api.sock")
	ln, err := net.Listen("unix", apiPath)
	if err != nil {
		return err
	}
	i.apiListener = ln
	i.client = firecracker.NewClient(apiPath)
	i.state = "Not started"
	i.apiServer = &http.Server{Handler: http.HandlerFunc(i.handle)}
	go func() { _ = i.apiServer.Serve(ln) }()

	agentLn, err := net.Listen("unix", filepath.Join(sockDir, "v.sock"))
	if err != nil {
		return err
	}
	i.agentLn = agentLn
	go i.Agent.serve(agentLn)
	return nil
}

func (i *Instance) handle(w http.ResponseWriter, r *http.Request) {
	call := Call{Method: r.Method, Path: r.URL.Path}
	data, _ := io.ReadAll(r.Body)
	if len(data) > 0 {
		_ = json.Unmarshal(data, &call.Body)
	}
	i.mu.Lock()
	i.calls = append(i.calls, call)
	i.mu.Unlock()

	fault := func(status int, msg string) {
		w.WriteHeader(status)
		fmt.Fprintf(w, `{"fault_message":%q}`, msg)
	}
	switch {
	case r.Method == http.MethodGet && r.URL.Path == "/":
		i.mu.Lock()
		state := i.state
		i.mu.Unlock()
		fmt.Fprintf(w, `{"app_name":"Firecracker","id":%q,"state":%q,"vmm_version":"1.16.1"}`, i.spec.ID, state)
	case r.Method == http.MethodGet && r.URL.Path == "/balloon/statistics":
		i.mu.Lock()
		stats := i.balloonStats
		i.mu.Unlock()
		_ = json.NewEncoder(w).Encode(stats)
	case r.Method == http.MethodGet && r.URL.Path == "/version":
		_, _ = w.Write([]byte(`{"firecracker_version":"v1.16.1"}`))
	case r.Method == http.MethodPut && r.URL.Path == "/machine-config":
		if mib, ok := call.Body["mem_size_mib"].(float64); ok {
			i.mu.Lock()
			i.memBytes = int64(mib) << 20
			i.mu.Unlock()
		}
		w.WriteHeader(http.StatusNoContent)
	case r.Method == http.MethodPut && r.URL.Path == "/actions":
		i.setState("Running")
		i.Agent.boot()
		w.WriteHeader(http.StatusNoContent)
	case r.Method == http.MethodPatch && r.URL.Path == "/vm":
		if i.HangPauseVM {
			<-r.Context().Done()
			return
		}
		if call.Body["state"] == "Paused" {
			i.setState("Paused")
		} else {
			i.setState("Running")
		}
		w.WriteHeader(http.StatusNoContent)
	case r.Method == http.MethodPut && r.URL.Path == "/snapshot/create":
		if i.FailSnapshotCreate {
			fault(400, "snapshot creation failed (test)")
			return
		}
		if i.getState() != "Paused" {
			fault(400, "vm must be paused")
			return
		}
		i.mu.Lock()
		memBytes := i.memBytes
		i.mu.Unlock()
		for _, key := range []string{"snapshot_path", "mem_file_path"} {
			p, _ := call.Body[key].(string)
			if key == "mem_file_path" && i.model != nil {
				if err := i.snapshotMemory(i.HostPath(p), call.Body["snapshot_type"] == "Diff"); err != nil {
					fault(500, err.Error())
					return
				}
				continue
			}
			content := key + " " + i.spec.ID + " " + strconv.FormatInt(time.Now().UnixNano(), 10)
			if key == "snapshot_path" {
				content += " mem_bytes=" + strconv.FormatInt(memBytes, 10)
			}
			// A Diff merges into a memory file that already exists, as
			// Firecracker does when its size matches: the base stays and
			// the diff's line follows it.
			if key == "mem_file_path" && call.Body["snapshot_type"] == "Diff" {
				if base, err := os.ReadFile(i.HostPath(p)); err == nil {
					content = strings.TrimRight(string(base), "\x00") + "\ndiff " + content
				}
			}
			if err := os.WriteFile(i.HostPath(p), []byte(content), 0o644); err != nil {
				fault(500, err.Error())
				return
			}
			if key == "mem_file_path" && i.sizedMem && memBytes > int64(len(content)) {
				if err := os.Truncate(i.HostPath(p), memBytes); err != nil {
					fault(500, err.Error())
					return
				}
			}
		}
		if i.AfterSnapshot != nil {
			i.AfterSnapshot(r.Context())
		}
		w.WriteHeader(http.StatusNoContent)
	case r.Method == http.MethodPut && r.URL.Path == "/snapshot/load":
		if i.refuseLoad {
			fault(400, "Load snapshot error: Failed to restore from snapshot: Failed to build microVM from snapshot: Failed to restore vCPUs: Failed to run action on vcpu: Failed to set all KVM MSRs for this vCPU. Only a partial write was done.")
			return
		}
		snap, _ := call.Body["snapshot_path"].(string)
		backend, _ := call.Body["mem_backend"].(map[string]any)
		mem, _ := backend["backend_path"].(string)
		if !vm.Exists(i.HostPath(snap)) || !vm.Exists(i.HostPath(mem)) {
			fault(400, "Load snapshot error: missing snapshot or memory file")
			return
		}
		state, _ := os.ReadFile(i.HostPath(snap))
		_, size, _ := strings.Cut(string(state), " mem_bytes=")
		memBytes, _ := strconv.ParseInt(size, 10, 64)
		i.mu.Lock()
		i.memBytes = memBytes
		i.mu.Unlock()
		if i.model != nil {
			data, err := os.ReadFile(i.HostPath(mem))
			if err != nil || len(data) != len(i.model) {
				fault(400, "invalid modeled memory image")
				return
			}
			i.mu.Lock()
			copy(i.model, data)
			clear(i.dirty)
			i.mu.Unlock()
		}
		if backend["backend_type"] == "Uffd" {
			memory, release, err := guestMemory(i.HostPath(mem), memBytes)
			if err != nil {
				fault(400, "Load snapshot error: "+err.Error())
				return
			}
			i.mu.Lock()
			i.memory, i.release = memory, release
			i.mu.Unlock()
		}
		if resume, _ := call.Body["resume_vm"].(bool); resume {
			i.setState("Running")
			if !i.hung {
				i.Agent.boot()
			}
		} else {
			i.setState("Paused")
		}
		w.WriteHeader(http.StatusNoContent)
	default:
		w.WriteHeader(http.StatusNoContent)
	}
}

func (i *Instance) setState(s string) {
	i.mu.Lock()
	i.state = s
	i.mu.Unlock()
}

func (i *Instance) getState() string {
	i.mu.Lock()
	defer i.mu.Unlock()
	return i.state
}

func (i *Instance) Calls() []Call {
	i.mu.Lock()
	defer i.mu.Unlock()
	return append([]Call(nil), i.calls...)
}

func (i *Instance) CallPaths() []string {
	var out []string
	for _, c := range i.Calls() {
		out = append(out, c.Method+" "+c.Path)
	}
	return out
}

func (i *Instance) ID() string                    { return i.spec.ID }
func (i *Instance) Root() string                  { return i.root }
func (i *Instance) HostPath(inJail string) string { return filepath.Join(i.root, inJail) }
func (i *Instance) API() *firecracker.Client      { return i.client }
func (i *Instance) VsockPath() string             { return filepath.Join(i.sockDir, "v.sock") }
func (i *Instance) PID() int                      { return 4242 }
func (i *Instance) Done() <-chan struct{}         { return i.done }
func (i *Instance) Killed() bool                  { return i.killed.Load() }

// CPUTime reports what SetCPUTime last set.
func (i *Instance) CPUTime() (time.Duration, bool) { return time.Duration(i.cpu.Load()), true }

func (i *Instance) SetCPUTime(d time.Duration) { i.cpu.Store(int64(d)) }

// ResidentMemory reports what SetResidentMemory last set.
func (i *Instance) ResidentMemory() (vm.Memory, bool) {
	i.mu.Lock()
	defer i.mu.Unlock()
	return i.resident, true
}

// SetBalloonStatistics sets what GET /balloon/statistics answers.
func (i *Instance) SetBalloonStatistics(stats firecracker.BalloonStatistics) {
	i.mu.Lock()
	i.balloonStats = stats
	i.mu.Unlock()
}

func (i *Instance) SetResidentMemory(mem vm.Memory) {
	i.mu.Lock()
	i.resident = mem
	i.mu.Unlock()
}

func (i *Instance) GuestPath(inJail string) string {
	if i.jailed {
		return inJail
	}
	return i.HostPath(inJail)
}

func (i *Instance) ExitError() error {
	select {
	case <-i.done:
		if i.killed.Load() {
			return nil
		}
		return errors.New("firecracker crashed (test)")
	default:
		return nil
	}
}

func (i *Instance) Kill(ctx context.Context) error {
	i.killed.Store(true)
	if i.failKill {
		return errors.New("firecracker did not die (test)")
	}
	i.stop()
	return nil
}

// Detach is vm.Handoff's: the instance keeps running for the next daemon.
func (i *Instance) Detach(context.Context) error {
	if i.exited() {
		return errors.New("the vm already exited (test)")
	}
	if i.launcher != nil && i.launcher.RefuseDetach {
		return errors.New("vmm refuses the detach (test)")
	}
	i.detached.Store(true)
	return nil
}

// Start is vm.Handoff's process start time, unique per instance.
func (i *Instance) Start() uint64 { return i.startedAt }

// Detached reports whether the last daemon handed the instance over.
func (i *Instance) Detached() bool { return i.detached.Load() }

func (i *Instance) exited() bool {
	select {
	case <-i.done:
		return true
	default:
		return false
	}
}

// Crash simulates Firecracker dying on its own.
func (i *Instance) Crash() { i.stop() }

func (i *Instance) stop() {
	i.once.Do(func() {
		_ = i.apiServer.Close()
		_ = i.agentLn.Close()
		i.Agent.stop()
		_ = os.RemoveAll(i.sockDir)
		i.mu.Lock()
		if i.release != nil {
			i.release()
			i.memory, i.release = nil, nil
		}
		i.mu.Unlock()
		close(i.done)
	})
}

// Agent emulates sbx-agent over the vsock UDS.
type Agent struct {
	mu       sync.Mutex
	delay    time.Duration
	started  time.Time
	readyAt  time.Time
	booted   bool
	Requests []map[string]any
	execs    map[string]*fakeExec
	seq      int
	stopped  bool
	// ExecHook, when set, controls exec behaviour; return false to fall
	// through to the default (echo cmd, exit 0).
	ExecHook func(req map[string]any, out func(stream string, data []byte)) (exitCode int, handled bool)
	// ConfigureError, when set, is the error configure answers.
	ConfigureError string
	// WriteFileError, when set, is the error write_file answers.
	WriteFileError string
}

type fakeExec struct {
	kill chan int
}

func (a *Agent) boot() {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.booted = true
	a.readyAt = time.Now().Add(a.delay)
}

func (a *Agent) stop() {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.stopped = true
	for _, e := range a.execs {
		select {
		case e.kill <- 9:
		default:
		}
	}
}

func (a *Agent) RequestsOf(op string) []map[string]any {
	a.mu.Lock()
	defer a.mu.Unlock()
	var out []map[string]any
	for _, r := range a.Requests {
		if r["op"] == op {
			out = append(out, r)
		}
	}
	return out
}

func (a *Agent) serve(ln net.Listener) {
	for {
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		go a.handle(conn)
	}
}

func (a *Agent) handle(conn net.Conn) {
	defer conn.Close()
	reader := bufio.NewReader(conn)
	line, err := reader.ReadString('\n')
	if err != nil {
		return
	}
	if !strings.HasPrefix(line, "CONNECT 5000\n") {
		return
	}
	a.mu.Lock()
	ready := a.booted && !a.stopped && time.Now().After(a.readyAt)
	a.mu.Unlock()
	if !ready {
		// Firecracker drops the host connection when nothing listens.
		return
	}
	if _, err := conn.Write([]byte("OK 1024\n")); err != nil {
		return
	}
	line, err = reader.ReadString('\n')
	if err != nil {
		return
	}
	var req map[string]any
	if err := json.Unmarshal([]byte(line), &req); err != nil {
		return
	}
	a.mu.Lock()
	a.Requests = append(a.Requests, req)
	a.mu.Unlock()
	id, _ := req["id"].(string)
	write := func(frame map[string]any) {
		frame["id"] = id
		data, _ := json.Marshal(frame)
		_, _ = conn.Write(append(data, '\n'))
	}
	switch req["op"] {
	case "ping":
		write(map[string]any{"type": "pong", "uptime_s": time.Since(a.started).Seconds(), "agent_version": "fake", "protocol_version": 1})
	case "configure":
		if a.ConfigureError != "" {
			write(map[string]any{"type": "error", "message": a.ConfigureError})
			return
		}
		write(map[string]any{"type": "ok"})
	case "write_file":
		if a.WriteFileError != "" {
			write(map[string]any{"type": "error", "message": a.WriteFileError})
			return
		}
		write(map[string]any{"type": "ok"})
	case "set_time":
		write(map[string]any{"type": "ok"})
	case "kill":
		target, _ := req["target"].(string)
		sig, _ := req["signal"].(float64)
		a.mu.Lock()
		e := a.execs[target]
		a.mu.Unlock()
		if e == nil {
			write(map[string]any{"type": "error", "message": "no such exec"})
			return
		}
		select {
		case e.kill <- int(sig):
		default:
		}
		write(map[string]any{"type": "ok"})
	case "exec":
		a.exec(req, write)
	default:
		write(map[string]any{"type": "error", "message": "unknown op"})
	}
}

func (a *Agent) exec(req map[string]any, write func(map[string]any)) {
	a.mu.Lock()
	a.seq++
	execID := "e" + strconv.Itoa(a.seq)
	e := &fakeExec{kill: make(chan int, 1)}
	if a.execs == nil {
		a.execs = map[string]*fakeExec{}
	}
	a.execs[execID] = e
	hook := a.ExecHook
	a.mu.Unlock()
	defer func() {
		a.mu.Lock()
		delete(a.execs, execID)
		a.mu.Unlock()
	}()
	write(map[string]any{"type": "started", "exec_id": execID})
	out := func(stream string, data []byte) {
		write(map[string]any{"type": stream, "data_b64": base64.StdEncoding.EncodeToString(data)})
	}
	var cmd []string
	if raw, ok := req["cmd"].([]any); ok {
		for _, c := range raw {
			cmd = append(cmd, fmt.Sprint(c))
		}
	}
	if hook != nil {
		if code, handled := hook(req, out); handled {
			write(map[string]any{"type": "exit", "code": code})
			return
		}
	}
	if len(cmd) > 0 && cmd[0] == "/usr/local/bin/sbx-worker" {
		out("stdout", []byte("worker started\n"))
		sig := <-e.kill
		out("stderr", []byte(fmt.Sprintf("worker got signal %d\n", sig)))
		write(map[string]any{"type": "exit", "code": 128 + sig})
		return
	}
	if len(cmd) > 0 && cmd[0] == "sleep" {
		select {
		case sig := <-e.kill:
			write(map[string]any{"type": "exit", "code": 128 + sig})
		case <-time.After(10 * time.Second):
			write(map[string]any{"type": "exit", "code": 0})
		}
		return
	}
	out("stdout", []byte(strings.Join(cmd, " ")+"\n"))
	write(map[string]any{"type": "exit", "code": 0})
}
