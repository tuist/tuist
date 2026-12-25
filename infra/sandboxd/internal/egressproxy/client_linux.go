package egressproxy

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

const (
	// controlTimeout bounds one exchange with the proxy.
	controlTimeout = 10 * time.Second
	netnsDir       = "/var/run/netns"
)

// Client is the daemon's side: it tells the proxy each restricted
// sandbox's policy, and again after the proxy restarted.
type Client struct {
	Socket   string
	Upstream []string
	Log      *slog.Logger

	mu   sync.Mutex
	conn *net.UnixConn
	want map[string]*protocol.Egress
}

// Connect greets the proxy, so a failure means there is none.
func (c *Client) Connect() error {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.connect()
}

// Watch keeps the connection up until ctx ends: a proxy that restarted knows
// no sandbox, and refuses every guest's web connections until told.
func (c *Client) Watch(ctx context.Context) {
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			c.mu.Lock()
			if _, err := c.call(request{Op: opPing}, nil); err != nil {
				c.Log.Warn("the egress proxy does not answer", "error", err)
			}
			c.mu.Unlock()
		}
	}
}

// Set gives the guest in ns policy, nil to let everything through.
func (c *Client) Set(ns string, policy *protocol.Egress) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if err := c.set(ns, policy); err != nil {
		return fmt.Errorf("egress proxy: %w", err)
	}
	if c.want == nil {
		c.want = map[string]*protocol.Egress{}
	}
	c.want[ns] = policy
	return nil
}

func (c *Client) set(ns string, policy *protocol.Egress) error {
	netns, err := os.Open(filepath.Join(netnsDir, ns))
	if err != nil {
		return err
	}
	defer netns.Close()
	_, err = c.call(request{Op: opSet, NS: ns, Policy: policy}, netns)
	return err
}

// Remove ends the connections of the guest in ns and forgets it.
func (c *Client) Remove(ns string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if _, ok := c.want[ns]; !ok {
		return
	}
	delete(c.want, ns)
	if _, err := c.call(request{Op: opRemove, NS: ns}, nil); err != nil {
		c.Log.Warn("removing a sandbox from the egress proxy failed", "ns", ns, "error", err)
	}
}

// Drain takes the proxy's records of the guests' connections (egress.Log).
func (c *Client) Drain() (map[string][]protocol.EgressRecord, map[string]int64) {
	c.mu.Lock()
	defer c.mu.Unlock()
	r, err := c.call(request{Op: opDrain}, nil)
	if err != nil {
		return nil, nil
	}
	return r.Records, r.Dropped
}

// errRefused is the proxy's own answer: the connection works.
var errRefused = errors.New("refused")

// call sends req, on a new connection when the last one broke.
func (c *Client) call(req request, file *os.File) (reply, error) {
	if c.conn != nil {
		r, err := c.exchange(req, file)
		if err == nil || errors.Is(err, errRefused) {
			return r, err
		}
	}
	if err := c.connect(); err != nil {
		return reply{}, err
	}
	return c.exchange(req, file)
}

func (c *Client) connect() error {
	c.disconnect()
	conn, err := net.DialTimeout("unix", c.Socket, controlTimeout)
	if err != nil {
		return err
	}
	c.conn = conn.(*net.UnixConn)
	if _, err := c.exchange(request{Op: opHello, Upstream: c.Upstream}, nil); err != nil {
		return err
	}
	for ns, policy := range c.want {
		netns, err := os.Open(filepath.Join(netnsDir, ns))
		if err != nil {
			continue // Being torn down.
		}
		_, err = c.exchange(request{Op: opSet, NS: ns, Policy: policy}, netns)
		_ = netns.Close()
		if err != nil {
			c.Log.Error("giving the egress proxy a sandbox again failed", "ns", ns, "error", err)
			if !errors.Is(err, errRefused) {
				return err
			}
		}
	}
	return nil
}

func (c *Client) disconnect() {
	if c.conn != nil {
		_ = c.conn.Close()
		c.conn = nil
	}
}

func (c *Client) exchange(req request, file *os.File) (reply, error) {
	_ = c.conn.SetDeadline(time.Now().Add(controlTimeout))
	var r reply
	err := writeMessage(c.conn, req, file)
	if err == nil {
		_, err = readMessage(c.conn, &r)
	}
	if err != nil {
		c.disconnect()
		return reply{}, err
	}
	if r.Error != "" {
		return reply{}, fmt.Errorf("%w: %s", errRefused, r.Error)
	}
	return r, nil
}
