package egressproxy

import (
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/internal/egress"
	"github.com/tuist/tuist/infra/sandboxd/internal/hostinfo"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

const (
	// relieveInterval is how often the proxies' memory together is checked.
	relieveInterval = 50 * time.Millisecond
	// relieveRest lets the kernel free an ended proxy's memory before another
	// is judged by what is left.
	relieveRest = 500 * time.Millisecond
	// drainTimeout bounds a Drain that finds a proxy hanging. What it still
	// holds comes with a later one.
	drainTimeout = time.Second
)

// Client is the daemon's side: it runs a proxy for each restricted sandbox,
// starts it again when it ends, and finds those an earlier daemon started.
type Client struct {
	// Dir holds the proxies' sockets, where the next daemon looks for them.
	Dir string
	// Command runs cmd/egress-proxy.
	Command []string
	// Cgroups holds the proxies. Without it nothing limits their memory, and
	// they end with the daemon's container.
	Cgroups  *hostinfo.ProxyCgroups
	Upstream []string
	Log      *slog.Logger

	// records are those collected since the last Drain.
	records egress.Log
	// leaving is set once the proxies keep their records for the next daemon.
	leaving atomic.Bool

	mu      sync.Mutex
	proxies map[string]*proxy
}

// Set gives the guest in ns policy, nil to let everything through. That
// starts no proxy, and only finds the one a guest restricted before has.
func (c *Client) Set(ns string, policy *protocol.Egress) error {
	if policy == nil && !c.has(ns) {
		return nil
	}
	for {
		p, created := c.proxy(ns)
		err, removed := p.update(policy, created)
		if removed {
			continue // By a Remove that got to it first.
		}
		if err != nil {
			return fmt.Errorf("egress proxy: %w", err)
		}
		return nil
	}
}

func (c *Client) has(ns string) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	if _, ok := c.proxies[ns]; ok {
		return true
	}
	_, err := os.Stat(c.socket(ns))
	return err == nil
}

func (c *Client) socket(ns string) string { return filepath.Join(c.Dir, ns+".sock") }

func (c *Client) proxy(ns string) (p *proxy, created bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if p, ok := c.proxies[ns]; ok {
		return p, false
	}
	if c.proxies == nil {
		c.proxies = map[string]*proxy{}
	}
	p = &proxy{client: c, ns: ns, done: make(chan struct{})}
	c.proxies[ns] = p
	return p, true
}

func (c *Client) forget(ns string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	delete(c.proxies, ns)
}

// Remove ends the proxy of the guest in ns, if any, and its connections with
// it, also one of an earlier daemon that nothing claimed.
func (c *Client) Remove(ns string) {
	if c.has(ns) {
		p, _ := c.proxy(ns)
		p.remove()
	}
}

// Leave has the proxies keep what they record from now on for the next daemon.
// Only Drain still takes it.
func (c *Client) Leave() { c.leaving.Store(true) }

// Drain takes the proxies' records of the guests' connections (egress.Log).
func (c *Client) Drain() (map[string][]protocol.EgressRecord, map[string]int64) {
	c.mu.Lock()
	var collecting sync.WaitGroup
	for _, p := range c.proxies {
		collecting.Go(p.collect)
	}
	c.mu.Unlock()
	collected := make(chan struct{})
	go func() { collecting.Wait(); close(collected) }()
	select {
	case <-collected:
	case <-time.After(drainTimeout):
		c.Log.Warn("an egress proxy does not answer; its records come later")
	}
	return c.records.Drain()
}

// Sweep ends the proxies of an earlier daemon that no sandbox claimed. Call it
// once all it kept were given their policy.
func (c *Client) Sweep() {
	sockets, _ := filepath.Glob(c.socket("*"))
	for _, socket := range sockets {
		ns := strings.TrimSuffix(filepath.Base(socket), ".sock")
		c.mu.Lock()
		_, claimed := c.proxies[ns]
		c.mu.Unlock()
		if !claimed {
			c.Remove(ns)
		}
	}
}

// Relieve ends the proxy that holds the most whenever all of them together
// come near what they may hold, before the kernel picks one. It never returns.
func (c *Client) Relieve() {
	for {
		time.Sleep(relieveInterval)
		if err := c.Cgroups.Settle(); err != nil {
			c.Log.Warn("sharing the egress proxies' memory failed", "error", err)
		}
		if ns, held := c.Cgroups.Relieve(); ns != "" {
			c.Log.Warn("the egress proxies ran short of memory; ended the one holding the most", "ns", ns, "bytes", held)
			time.Sleep(relieveRest)
		}
	}
}
