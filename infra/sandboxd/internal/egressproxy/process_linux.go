package egressproxy

import (
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"sync"
	"syscall"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

const (
	// controlTimeout bounds one exchange with a proxy. One that takes longer
	// hangs and is replaced.
	controlTimeout = 5 * time.Second
	// watchInterval is how often a proxy's records are collected, so how much
	// of them one that crashes takes along, and how soon it is replaced.
	watchInterval = time.Second
	// farewell bounds the last look at the records of a proxy that is to go,
	// which a pause waits for.
	farewell = 500 * time.Millisecond
	netnsDir = "/var/run/netns"
)

// proxy is a sandbox's proxy process as the daemon sees it.
type proxy struct {
	client *Client
	ns     string
	done   chan struct{} // Closed once removed.

	mu      sync.Mutex
	removed bool
	policy  *protocol.Egress
	conn    *net.UnixConn // Nil when it broke.
	netns   uint64        // The inode of the namespace conn's proxy serves.
	known   bool          // It was connected to, so there is none to adopt.
	failing bool          // And logged.
	// child is the process when this daemon started it, and exited closes
	// once it ended.
	child  *os.Process
	exited chan struct{}
}

func (p *proxy) update(policy *protocol.Egress, created bool) (err error, removed bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.removed {
		return nil, true
	}
	if err := p.set(policy); err != nil {
		if created {
			p.end()
		}
		if errors.Is(err, errNone) {
			err = nil
		}
		return err, false
	}
	p.policy = policy
	if created {
		go p.watch()
	}
	return nil, false
}

// set tells the sandbox's proxy its policy, and starts it when there is none.
func (p *proxy) set(policy *protocol.Egress) error {
	netns, err := os.Open(filepath.Join(netnsDir, p.ns))
	if err != nil {
		return err
	}
	defer netns.Close()
	inode, err := inodeOf(netns)
	if err != nil {
		return err
	}
	req := request{Op: opSet, NS: p.ns, Policy: policy}
	if p.conn != nil && p.netns == inode {
		if _, err := p.exchange(req, netns, controlTimeout); err == nil || errors.Is(err, errRefused) {
			return err
		}
	}
	if p.known || !p.adopt(inode) {
		if policy == nil && !p.known {
			return errNone
		}
		p.kill()
		if err := p.start(); err != nil {
			p.kill()
			return err
		}
	}
	if _, err := p.exchange(req, netns, controlTimeout); err != nil {
		p.kill()
		return err
	}
	p.netns, p.known, p.failing = inode, true, false
	return nil
}

// adopt connects to a proxy an earlier daemon left. False when there is none
// to keep.
func (p *proxy) adopt(netns uint64) bool {
	conn, err := net.DialTimeout("unix", p.client.socket(p.ns), controlTimeout)
	if err != nil {
		return false
	}
	p.conn = conn.(*net.UnixConn)
	logs, err := logPipe()
	if err != nil {
		return false
	}
	defer logs.Close()
	r, err := p.hello(logs)
	return err == nil && r.Version == version && (r.Netns == 0 || r.Netns == netns)
}

// start runs a proxy. It listens from before it runs, so nothing waits for it
// to come up, and holds nothing of the daemon's: one that outlives the daemon
// must not keep its container's output open.
func (p *proxy) start() error {
	c := p.client
	if err := os.MkdirAll(c.Dir, 0o700); err != nil {
		return err
	}
	_ = os.Remove(p.client.socket(p.ns))
	ln, err := net.ListenUnix("unix", &net.UnixAddr{Name: p.client.socket(p.ns), Net: "unix"})
	if err != nil {
		return err
	}
	ln.SetUnlinkOnClose(false)
	control, err := ln.File()
	_ = ln.Close()
	if err != nil {
		return err
	}
	defer control.Close()
	logs, err := logPipe()
	if err != nil {
		return err
	}
	defer logs.Close()
	cmd := exec.Command(c.Command[0], c.Command[1:]...)
	cmd.Dir, cmd.Env = "/", []string{}
	cmd.Stderr = logs
	cmd.ExtraFiles = []*os.File{control} // controlFD
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if c.Cgroups != nil {
		cgroup, err := c.Cgroups.Open(p.ns)
		if err != nil {
			return err
		}
		defer cgroup.Close()
		cmd.SysProcAttr.UseCgroupFD, cmd.SysProcAttr.CgroupFD = true, int(cgroup.Fd())
	}
	if err := cmd.Start(); err != nil {
		return fmt.Errorf("starting it: %w", err)
	}
	// So that only the proxy answers there, and nobody once it ended.
	_ = control.Close()
	exited := make(chan struct{})
	p.child, p.exited = cmd.Process, exited
	go func() { _ = cmd.Wait(); close(exited) }()

	conn, err := net.DialTimeout("unix", p.client.socket(p.ns), controlTimeout)
	if err != nil {
		return err
	}
	p.conn = conn.(*net.UnixConn)
	_, err = p.hello(nil)
	return err
}

// logPipe is a pipe whose other end goes to the daemon's own log.
func logPipe() (*os.File, error) {
	r, w, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	go func() { _, _ = io.Copy(os.Stderr, r); _ = r.Close() }()
	return w, nil
}

// kill ends the sandbox's proxy, whichever daemon started it, and returns once
// it is gone: the next one needs its ports.
func (p *proxy) kill() {
	p.disconnect()
	if p.child != nil {
		_ = p.child.Kill()
		<-p.exited
		p.child = nil
	}
	if err := p.client.Cgroups.End(p.ns); err != nil {
		p.client.Log.Warn("ending an egress proxy failed", "ns", p.ns, "error", err)
	}
}

func (p *proxy) remove() {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.removed {
		return
	}
	if p.conn != nil {
		_ = p.drain(farewell)
	}
	p.end()
}

// end leaves nothing of the proxy, and its place to another.
func (p *proxy) end() {
	p.removed = true
	close(p.done)
	p.kill()
	_ = os.Remove(p.client.socket(p.ns))
	p.client.forget(p.ns)
}

// watch collects the proxy's records and replaces it when it ended.
func (p *proxy) watch() {
	ticker := time.NewTicker(watchInterval)
	defer ticker.Stop()
	for {
		select {
		case <-p.done:
			return
		case <-ticker.C:
			p.check()
		}
	}
}

func (p *proxy) check() {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.removed {
		return
	}
	if p.conn != nil {
		alive := func() error { return p.drain(controlTimeout) }
		if p.client.leaving.Load() {
			alive = func() error { _, err := p.hello(nil); return err }
		}
		if alive() == nil {
			return
		}
	}
	first := !p.failing
	if first {
		p.failing = true
		p.client.Log.Warn("a sandbox's egress proxy ended or hangs; starting another, which ends its guest's web connections",
			"ns", p.ns, "oom_kills", p.client.Cgroups.OOMKills(p.ns))
	}
	if err := p.set(p.policy); err != nil && first && !errors.Is(err, os.ErrNotExist) { // Being torn down.
		p.client.Log.Error("starting a sandbox's egress proxy again failed", "ns", p.ns, "error", err)
	}
}

func (p *proxy) collect() {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.conn != nil {
		_ = p.drain(controlTimeout)
	}
}

func (p *proxy) drain(timeout time.Duration) error {
	r, err := p.exchange(request{Op: opDrain}, nil, timeout)
	if err != nil {
		return err
	}
	p.client.records.Merge(r.Records, r.Dropped)
	return nil
}

func (p *proxy) hello(logs *os.File) (reply, error) {
	return p.exchange(request{Op: opHello, Upstream: p.client.Upstream}, logs, controlTimeout)
}

func (p *proxy) disconnect() {
	if p.conn != nil {
		_ = p.conn.Close()
		p.conn = nil
	}
}

// errNone is for an open guest, for which no proxy starts.
var errNone = errors.New("it has none")

// errRefused is the proxy's own answer: the connection works.
var errRefused = errors.New("refused")

func (p *proxy) exchange(req request, file *os.File, timeout time.Duration) (reply, error) {
	_ = p.conn.SetDeadline(time.Now().Add(timeout))
	var r reply
	err := writeMessage(p.conn, req, file)
	if err == nil {
		_, err = readMessage(p.conn, &r)
	}
	if err != nil {
		p.disconnect()
		return reply{}, err
	}
	if r.Error != "" {
		return reply{}, fmt.Errorf("%w: %s", errRefused, r.Error)
	}
	return r, nil
}
