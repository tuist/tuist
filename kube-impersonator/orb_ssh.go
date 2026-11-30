// Orb SSH: a TCP tunnel from an Amp orb to one macOS or OVH Linux host's
// sshd, for a thread whose creator approved it in Atlas (`request_host_ssh`).
//
// Orbs are not on the tailnet, and the macOS hosts accept :22 only from it. The
// orb's ssh runs `infra/k8s/orb-host-ssh` as its ProxyCommand, which
// sends `GET /orb-ssh/<machine>` with `Upgrade: tuist-orb-ssh` and the
// orb's Amp token to this listener. The listener verifies the token as it
// does for kubectl, asks tuist-ops whether that thread holds an unexpired
// grant for that machine, approved by the thread's creator, checks that
// the machine's tailnet egress Service is a macOS host's, then answers 101
// and splices the connection to that Service's :22. An OVH Linux host is
// not on the tailnet; with ORB_SSH_LINUX_NODES its Node (labelled
// `node.cluster.x-k8s.io/instance-type=ovh`) is the target instead, dialled
// on its InternalIP:22 from this pod, so sshd sees a pod address. The
// tunnel closes when the grant expires.
//
// The tunnel is only transport. The host still requires the certificate
// tuist-ops signed for the orb's key (principal `diag@<machine>`, source
// the tailnet or the pod network, pty only), and it logs the certificate's
// KeyID.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const (
	orbSSHPrefix   = "/orb-ssh/"
	orbSSHUpgrade  = "tuist-orb-ssh"
	orbSSHDialWait = 15 * time.Second
	// The label the CAPI provider puts on every macOS host's tailnet egress
	// Service (cluster-api-provider-tuist, reconcileEgressService). Linux
	// nodes and the rack's first-dial `rack-<host>` Services lack it.
	macminiEgressLabel = "tuist.dev/macmini-egress"
	macminiMachineLbl  = "tuist.dev/macmini-machine"
	// The label the CAPI provider's OVH self-join gives every OVH Linux
	// Node (ovhInstanceType in cluster-api-provider-tuist).
	instanceTypeLabel = "node.cluster.x-k8s.io/instance-type"
	ovhInstanceType   = "ovh"
)

// A Machine name, which is also its Node and egress Service name.
var machineNamePattern = regexp.MustCompile(`^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$`)

type orbSSHConfig struct {
	// grantURL is tuist-ops' `/api/v1/ssh-grants` over the tailnet egress.
	grantURL string
	// egressNamespace holds the hosts' tailnet egress Services. Empty
	// turns the route off.
	egressNamespace string
	// linuxNodes also lets OVH Linux Nodes be targets.
	linuxNodes bool
}

func orbSSHConfigFromEnv() orbSSHConfig {
	return orbSSHConfig{
		grantURL:        envOr("SSH_GRANT_URL", "http://tuist-ops-egress/api/v1/ssh-grants"),
		egressNamespace: envOr("ORB_SSH_EGRESS_NAMESPACE", ""),
		linuxNodes:      envOr("ORB_SSH_LINUX_NODES", "") == "true",
	}
}

// orbSSHGrant is tuist-ops' answer for an allowed tunnel.
type orbSSHGrant struct {
	ID        int64     `json:"grant_id"`
	Approver  string    `json:"approver_email"`
	Serial    int64     `json:"serial"`
	ExpiresAt time.Time `json:"expires_at"`
}

type orbSSHHandler struct {
	cfg      orbSSHConfig
	verifier *orbVerifier
	client   *http.Client
	// serviceLabels reads the egress Service's labels through the
	// apiserver with the pod's ServiceAccount; nil when it does not exist.
	serviceLabels func(ctx context.Context, namespace, name string) (map[string]string, error)
	// node reads a Node's labels and InternalIP; nil labels when it does
	// not exist.
	node func(ctx context.Context, name string) (labels map[string]string, internalIP string, err error)
	dial func(ctx context.Context, address string) (net.Conn, error)
	now  func() time.Time
}

func (h *orbSSHHandler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	machine := strings.TrimPrefix(r.URL.Path, orbSSHPrefix)
	if h.cfg.egressNamespace == "" {
		http.NotFound(w, r)
		return
	}
	if r.Method != http.MethodGet || !strings.EqualFold(r.Header.Get("Upgrade"), orbSSHUpgrade) ||
		!headerContainsToken(r.Header, "Connection", "upgrade") {
		http.Error(w, "send GET with Connection: Upgrade and Upgrade: "+orbSSHUpgrade, http.StatusBadRequest)
		return
	}
	if !machineNamePattern.MatchString(machine) {
		http.Error(w, "machine must be a Machine name", http.StatusBadRequest)
		return
	}

	token, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	if !ok || token == "" {
		http.Error(w, "Amp workload identity token required", http.StatusUnauthorized)
		return
	}
	orb, err := h.verifier.verify(r.Context(), strings.TrimSpace(token))
	if err != nil {
		log.Printf("orb-ssh: rejected token for machine=%s: %v", machine, err)
		http.Error(w, "invalid Amp workload identity token", http.StatusUnauthorized)
		return
	}

	deny := func(status int, reason, message string) {
		log.Printf("orb-ssh: email=%s thread=%s machine=%s event=denied reason=%q", orb.email, orb.threadID, machine, reason)
		http.Error(w, message, status)
	}

	grant, err := h.lookupGrant(r.Context(), orb, machine)
	switch {
	case errors.Is(err, errNoGrant):
		deny(http.StatusForbidden, "no grant", "no approved SSH grant for this thread and machine; request one with Atlas' request_host_ssh")
		return
	case err != nil:
		deny(http.StatusBadGateway, err.Error(), "SSH grant lookup unavailable")
		return
	}
	remaining := grant.ExpiresAt.Sub(h.now())
	if remaining <= 0 {
		deny(http.StatusForbidden, "grant expired", "the SSH grant has expired")
		return
	}

	address, status, reason, message := h.target(r.Context(), machine)
	if address == "" {
		deny(status, reason, message)
		return
	}
	dialCtx, cancel := context.WithTimeout(r.Context(), orbSSHDialWait)
	upstream, err := h.dial(dialCtx, address)
	cancel()
	if err != nil {
		deny(http.StatusBadGateway, "dial: "+err.Error(), "could not reach the host's sshd")
		return
	}

	hijacker, ok := w.(http.Hijacker)
	if !ok {
		_ = upstream.Close()
		deny(http.StatusInternalServerError, "connection cannot be hijacked", "upgrade unsupported")
		return
	}
	client, rw, err := hijacker.Hijack()
	if err != nil {
		_ = upstream.Close()
		log.Printf("orb-ssh: email=%s thread=%s machine=%s event=denied reason=%q", orb.email, orb.threadID, machine, "hijack: "+err.Error())
		return
	}
	_, _ = rw.WriteString("HTTP/1.1 101 Switching Protocols\r\nUpgrade: " + orbSSHUpgrade + "\r\nConnection: Upgrade\r\n\r\n")
	if err := rw.Flush(); err != nil {
		_ = client.Close()
		_ = upstream.Close()
		return
	}

	log.Printf("orb-ssh: email=%s thread=%s machine=%s grant=%d approver=%s serial=%d event=open expires_at=%s",
		orb.email, orb.threadID, machine, grant.ID, grant.Approver, grant.Serial, grant.ExpiresAt.UTC().Format(time.RFC3339))
	started := h.now()
	up, down, reason := splice(client, rw.Reader, upstream, remaining)
	log.Printf("orb-ssh: email=%s thread=%s machine=%s grant=%d event=close reason=%s duration=%s bytes_to_host=%d bytes_from_host=%d",
		orb.email, orb.threadID, machine, grant.ID, reason, h.now().Sub(started).Round(time.Second), up, down)
}

// target is the sshd address for machine: its macOS egress Service, or an
// OVH Linux Node's InternalIP. Otherwise it returns the refusal: the
// reason to log and the message for the orb.
func (h *orbSSHHandler) target(ctx context.Context, machine string) (address string, status int, reason, message string) {
	labels, err := h.serviceLabels(ctx, h.cfg.egressNamespace, machine)
	if err != nil {
		return "", http.StatusBadGateway, "egress service lookup: " + err.Error(), "egress Service lookup failed"
	}
	if labels[macminiEgressLabel] == "true" && labels[macminiMachineLbl] == machine {
		return net.JoinHostPort(fmt.Sprintf("%s.%s.svc.cluster.local", machine, h.cfg.egressNamespace), "22"), 0, "", ""
	}
	if !h.cfg.linuxNodes {
		return "", http.StatusNotFound, "not a macOS host egress Service", "no macOS host egress Service for this machine"
	}
	nodeLabels, internalIP, err := h.node(ctx, machine)
	if err != nil {
		return "", http.StatusBadGateway, "node lookup: " + err.Error(), "Node lookup failed"
	}
	if nodeLabels[instanceTypeLabel] != ovhInstanceType {
		return "", http.StatusNotFound, "neither a macOS host egress Service nor an OVH Linux Node",
			"no macOS host egress Service or OVH Linux Node for this machine"
	}
	ip := net.ParseIP(internalIP)
	if ip == nil {
		return "", http.StatusBadGateway, "node has no InternalIP", "the Node reports no InternalIP"
	}
	return net.JoinHostPort(ip.String(), "22"), 0, "", ""
}

var errNoGrant = errors.New("no grant")

// lookupGrant asks tuist-ops for the thread's grant. Like the policy call,
// it sends only the verified identity, and the Host comes from the
// verified audience.
func (h *orbSSHHandler) lookupGrant(ctx context.Context, orb orbIdentity, machine string) (orbSSHGrant, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, strings.TrimSuffix(h.cfg.grantURL, "/")+"/"+url.PathEscape(machine), nil)
	if err != nil {
		return orbSSHGrant{}, err
	}
	req.Host = h.verifier.policyHost()
	req.Header.Set("X-Tuist-Amp-Email", orb.email)
	req.Header.Set("X-Tuist-Amp-Thread-Id", orb.threadID)

	resp, err := h.client.Do(req)
	if err != nil {
		return orbSSHGrant{}, fmt.Errorf("dial tuist-ops: %w", err)
	}
	defer func() { _ = resp.Body.Close() }()
	switch resp.StatusCode {
	case http.StatusOK:
	case http.StatusForbidden:
		return orbSSHGrant{}, errNoGrant
	default:
		return orbSSHGrant{}, fmt.Errorf("tuist-ops status %d", resp.StatusCode)
	}
	var grant orbSSHGrant
	if err := json.NewDecoder(io.LimitReader(resp.Body, 4096)).Decode(&grant); err != nil {
		return orbSSHGrant{}, fmt.Errorf("decode grant: %w", err)
	}
	if grant.ExpiresAt.IsZero() {
		return orbSSHGrant{}, errors.New("grant without expires_at")
	}
	return grant, nil
}

// splice copies both ways until either side closes or the grant expires.
// clientReader carries any bytes the HTTP server buffered past the
// request headers.
func splice(client net.Conn, clientReader io.Reader, upstream net.Conn, lifetime time.Duration) (up, down int64, reason string) {
	var once sync.Once
	var why atomic.Value
	closeBoth := func(r string) {
		once.Do(func() {
			why.Store(r)
			_ = client.Close()
			_ = upstream.Close()
		})
	}
	expiry := time.AfterFunc(lifetime, func() { closeBoth("grant expired") })
	defer expiry.Stop()

	done := make(chan struct{}, 2)
	go func() {
		up, _ = io.Copy(upstream, clientReader)
		closeBoth("orb closed")
		done <- struct{}{}
	}()
	go func() {
		down, _ = io.Copy(client, upstream)
		closeBoth("host closed")
		done <- struct{}{}
	}()
	<-done
	<-done
	return up, down, why.Load().(string)
}

func headerContainsToken(h http.Header, name, token string) bool {
	for _, v := range h.Values(name) {
		for _, part := range strings.Split(v, ",") {
			if strings.EqualFold(strings.TrimSpace(part), token) {
				return true
			}
		}
	}
	return false
}

// apiserverServiceLabels reads a Service's labels with the pod's
// ServiceAccount. A missing Service yields nil labels.
func apiserverServiceLabels(apiURL *url.URL, transport http.RoundTripper, tokens *tokenStore) func(context.Context, string, string) (map[string]string, error) {
	client := &http.Client{Transport: transport, Timeout: 10 * time.Second}
	return func(ctx context.Context, namespace, name string) (map[string]string, error) {
		u := *apiURL
		u.Path = fmt.Sprintf("/api/v1/namespaces/%s/services/%s", url.PathEscape(namespace), url.PathEscape(name))
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
		if err != nil {
			return nil, err
		}
		req.Header.Set("Authorization", "Bearer "+tokens.get())
		resp, err := client.Do(req)
		if err != nil {
			return nil, err
		}
		defer func() { _ = resp.Body.Close() }()
		if resp.StatusCode == http.StatusNotFound {
			return nil, nil
		}
		if resp.StatusCode != http.StatusOK {
			return nil, fmt.Errorf("apiserver status %d", resp.StatusCode)
		}
		var svc struct {
			Metadata struct {
				Labels map[string]string `json:"labels"`
			} `json:"metadata"`
		}
		if err := json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&svc); err != nil {
			return nil, err
		}
		return svc.Metadata.Labels, nil
	}
}

// apiserverNode reads a Node's labels and InternalIP with the pod's
// ServiceAccount. A missing Node yields nil labels.
func apiserverNode(apiURL *url.URL, transport http.RoundTripper, tokens *tokenStore) func(context.Context, string) (map[string]string, string, error) {
	client := &http.Client{Transport: transport, Timeout: 10 * time.Second}
	return func(ctx context.Context, name string) (map[string]string, string, error) {
		u := *apiURL
		u.Path = "/api/v1/nodes/" + url.PathEscape(name)
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
		if err != nil {
			return nil, "", err
		}
		req.Header.Set("Authorization", "Bearer "+tokens.get())
		resp, err := client.Do(req)
		if err != nil {
			return nil, "", err
		}
		defer func() { _ = resp.Body.Close() }()
		if resp.StatusCode == http.StatusNotFound {
			return nil, "", nil
		}
		if resp.StatusCode != http.StatusOK {
			return nil, "", fmt.Errorf("apiserver status %d", resp.StatusCode)
		}
		var node struct {
			Metadata struct {
				Labels map[string]string `json:"labels"`
			} `json:"metadata"`
			Status struct {
				Addresses []struct {
					Type    string `json:"type"`
					Address string `json:"address"`
				} `json:"addresses"`
			} `json:"status"`
		}
		if err := json.NewDecoder(io.LimitReader(resp.Body, 4<<20)).Decode(&node); err != nil {
			return nil, "", err
		}
		for _, a := range node.Status.Addresses {
			if a.Type == "InternalIP" {
				return node.Metadata.Labels, a.Address, nil
			}
		}
		return node.Metadata.Labels, "", nil
	}
}
