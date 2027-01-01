// Package egressproxy carries restricted guests' web connections, those a
// domain in their policy opens. Each sandbox's network namespace redirects
// its guest's TCP ports 80 and 443 here (internal/network), except to the
// policy's CIDRs. The proxy reads the site each connection asks for, from
// the TLS server name or the Host header, and connects to that site itself,
// so the guest cannot reach another one through an address they share.
//
// Everything else stays in the kernel: open sandboxes, CIDRs and the
// cluster's own names, the cache's among them. A TLS connection is spliced
// (splice(2)) once its first message is read, so its bytes never enter this
// process either.
//
// Every restricted sandbox has a proxy process of its own (cmd/egress-proxy)
// in a cgroup of its own, so what a guest makes it hold or do ends at that
// guest. The daemon starts it beside the VMs, where it outlives a restart of
// the daemon, and tells it what to enforce over a unix socket (Client). See
// infra/sandboxd/AGENTS.md, "Egress".
package egressproxy

import (
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

const (
	// HTTPPort and HTTPSPort are where the proxy listens in its sandbox's
	// namespace, on the guest's gateway address.
	HTTPPort  = 10080
	HTTPSPort = 10443
	// ListenAddr is the namespace's side of the guest's link, where
	// REDIRECT sends what arrives from it (network.TapAddr).
	ListenAddr = "10.0.0.1"
	// MaxMemory caps the cgroup of all proxies together, their sockets'
	// buffers included, under the 512 MiB the server sets aside for the
	// processes beside the VMs.
	MaxMemory = 384 << 20
	// MaxProxyMemory caps each, or its share of MaxMemory when that is less
	// (hostinfo.ProxyCgroups). An idle one takes a few MiB.
	MaxProxyMemory = 128 << 20
	// MaxConnections bounds a guest's connections through its proxy.
	MaxConnections = 1024
)

// version is what a daemon wants of a proxy an earlier one started. One of
// another version is replaced, which ends its guest's web connections, so
// raise it only when running sandboxes cannot keep the old: others get the
// new proxy when they next resume.
const version = 1

const (
	opHello = "hello"
	opSet   = "set"
	opDrain = "drain"
)

type request struct {
	Op string `json:"op"`
	// Hello only: the resolvers to look sites up with.
	Upstream []string `json:"upstream,omitempty"`
	NS       string   `json:"ns,omitempty"`
	// Set only, with the namespace's descriptor; nil lets everything
	// through.
	Policy *protocol.Egress `json:"policy,omitempty"`
}

type reply struct {
	Error string `json:"error,omitempty"`
	// Hello only: the proxy's version and the inode of the namespace it
	// serves, zero before the first set.
	Version int    `json:"version,omitempty"`
	Netns   uint64 `json:"netns,omitempty"`
	// Drain only.
	Records map[string][]protocol.EgressRecord `json:"records,omitempty"`
	Dropped map[string]int64                   `json:"dropped,omitempty"`
}
