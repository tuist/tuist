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
// It runs beside the VMs, in the vmm container, so guests' connections
// outlive a restart of the daemon, which tells it what to enforce over a unix
// socket (Client). See infra/sandboxd/AGENTS.md, "Egress".
package egressproxy

import (
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
)

const (
	// HTTPPort and HTTPSPort are where the proxy listens in each sandbox's
	// namespace, on the guest's gateway address.
	HTTPPort  = 10080
	HTTPSPort = 10443
	// ListenAddr is the namespace's side of the guest's link, where
	// REDIRECT sends what arrives from it (network.TapAddr).
	ListenAddr = "10.0.0.1"
	// SocketName is the proxy's socket for the daemon, beside vmm's.
	SocketName = "egress.sock"
	// MaxMemory caps the proxy's cgroup, its sockets' buffers included, under
	// the 512 MiB the server sets aside for the processes beside the VMs.
	MaxMemory = 384 << 20
	// MaxConnections bounds one guest's connections through the proxy, so it
	// cannot take the memory of the others'.
	MaxConnections = 1024
)

const (
	opHello  = "hello"
	opPing   = "ping"
	opSet    = "set"
	opRemove = "remove"
	opDrain  = "drain"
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
	Error   string                             `json:"error,omitempty"`
	Records map[string][]protocol.EgressRecord `json:"records,omitempty"`
	Dropped map[string]int64                   `json:"dropped,omitempty"`
}
