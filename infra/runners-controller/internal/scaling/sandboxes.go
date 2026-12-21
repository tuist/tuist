package scaling

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"time"
)

// SandboxAllocation grants an upper bound, not a request to reserve warm memory.
// The server expires grants after 15 seconds and binds them to the daemon Pod.
type SandboxAllocation struct {
	Node        string    `json:"node"`
	Pod         string    `json:"pod"`
	ObservedAt  time.Time `json:"observed_at"`
	MemoryBytes int64     `json:"memory_bytes"`
	FreeBytes   int64     `json:"free_bytes"`
	// CPUFreeMilli is the node's allocatable CPU no Pod requests, with the
	// daemon counted at the CPU the kubelet allocated it: room its CPU
	// request can grow into at once.
	CPUFreeMilli int64 `json:"cpu_free_milli"`
	// CPUReclaimableMilli is the CPU idle warm runners on the node hold. A
	// growth into it is deferred by the kubelet until the autoscaler retires
	// them, as for memory; a deferred resize holds up the daemon's memory
	// growths with it, and the server lowers a growth that stops fitting.
	CPUReclaimableMilli int64 `json:"cpu_reclaimable_milli"`
	Reclaim             bool  `json:"reclaim"`
	// WarmBytes is the carve-out a remote execution worker is kept at while
	// this grant is fresh: its share of the fleet-wide floor. 0 for other
	// daemons, and from controllers that predate it.
	WarmBytes int64 `json:"warm_bytes,omitempty"`
	// WarmCPUMilli is the CPU request the same worker is kept at: its
	// warm slots' vCPUs, so the fleet-wide floor's CPU is reserved only
	// on the hosts that hold its slots. 0 for other daemons.
	WarmCPUMilli int64 `json:"warm_cpu_milli,omitempty"`
	// SiblingMemoryBytes is the memory this grant counted the host's other
	// carve-out at (the agent daemon or the remote execution worker). The
	// server takes what that carve-out grew by since off this grant, so the
	// two cannot grow into the same free memory between observations. Nil
	// when the host runs only one carve-out.
	SiblingMemoryBytes *int64 `json:"sibling_memory_bytes,omitempty"`
	// Avoid asks the server to place new sandboxes and remote execution VMs
	// on this host only when no other host can take them: it is kept whole
	// for a protected warm floor whose runner needs nearly all of it. The
	// grant's room is otherwise unchanged, so placement never fails for it.
	Avoid bool `json:"avoid,omitempty"`
	// DiskGuard says the host carries tuist.dev/disk-guard: its /data is
	// close to the kubelet's eviction threshold. Reclaim is set too; beyond
	// it, the server places no remote execution VM there, not even within
	// the worker's current carve-out, which a reclaim alone leaves open.
	DiskGuard bool `json:"disk_guard,omitempty"`
}

func (c *Client) PublishSandboxAllocation(ctx context.Context, allocation SandboxAllocation) error {
	u, err := url.Parse(c.BaseURL)
	if err != nil {
		return err
	}
	u.Path = "/api/internal/sandboxes/allocation"
	u.RawQuery = ""
	token, err := c.readToken()
	if err != nil {
		return err
	}
	body, err := json.Marshal(allocation)
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, u.String(), bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	httpClient := c.HTTPClient
	if httpClient == nil {
		httpClient = &http.Client{Timeout: 5 * time.Second}
	}
	resp, err := httpClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	// Drain a bounded response for connection reuse; never log credentials.
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 1<<20))
	if resp.StatusCode != http.StatusNoContent {
		return fmt.Errorf("sandbox allocation: HTTP %d", resp.StatusCode)
	}
	return nil
}

// EncryptionDrain reads the server's drain check for the sandbox encryption
// rollout (GET /api/internal/sandboxes/nodes/<node>/encryption-drain). Out
// is filled from the JSON answer.
func (c *Client) EncryptionDrain(ctx context.Context, node string, out any) error {
	u, err := url.Parse(c.BaseURL)
	if err != nil {
		return err
	}
	u.Path = "/api/internal/sandboxes/nodes/" + url.PathEscape(node) + "/encryption-drain"
	u.RawQuery = ""
	token, err := c.readToken()
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	httpClient := c.HTTPClient
	if httpClient == nil {
		httpClient = &http.Client{Timeout: 30 * time.Second}
	}
	resp, err := httpClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return err
	}
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("encryption drain: HTTP %d", resp.StatusCode)
	}
	return json.Unmarshal(body, out)
}
