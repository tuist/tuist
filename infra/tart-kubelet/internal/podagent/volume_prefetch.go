package podagent

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"

	cachevolumes "github.com/tuist/tuist/infra/runner-cache"
	authenticationv1 "k8s.io/api/authentication/v1"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/kubernetes"
	"sigs.k8s.io/controller-runtime/pkg/log"
)

// RunnerHostAudience is the audience of the token a host presents to list the
// masters to prefetch. Must match `Tuist.Kubernetes.Client.runner_host_audience/0`.
// It differs from the dispatch audience so no token a guest holds is accepted:
// the list carries download URLs for every account on the fleet.
const RunnerHostAudience = "tuist-runner-host"

const (
	runnerDispatchURLEnv = "TUIST_RUNNER_DISPATCH_URL"
	runnerDispatchPath   = "/api/internal/runners/dispatch"
	cacheMastersPath     = "/api/internal/runners/cache-masters"
	serviceAccountPrefix = "system:serviceaccount:"
	// hostTokenSeconds is the host token's lifetime, the TokenRequest minimum.
	hostTokenSeconds = 600
	// prefetchRequestTimeout bounds one listing, token mint included.
	prefetchRequestTimeout = 30 * time.Second
	// prefetchResponseMaxBytes bounds the list, a handful of entries each
	// carrying one presigned URL.
	prefetchResponseMaxBytes = 1 << 20
)

// errPrefetchUnavailable: the host has not run a runner Pod yet, so it does not
// know where the server is.
var errPrefetchUnavailable = errors.New("cache master prefetch endpoint unknown")

// PrefetchMaster is one HEAD the server wants this host to hold, of Kind "custom" or "checkout".
// A checkout HEAD also carries what the host restores its master with.
type PrefetchMaster struct {
	Kind          string `json:"kind"`
	ID            string `json:"id"`
	AccountID     int64  `json:"account_id"`
	Scope         string `json:"scope"`
	Generation    int    `json:"generation"`
	ImageDigest   string `json:"image_digest"`
	ContentDigest string `json:"content_digest"`
	VolumeBytes   int64  `json:"volume_bytes"`
	HeadSizeBytes int64  `json:"head_size_bytes"`
	// Reason is why the server lists a custom HEAD: "prewarm" (an idle volume
	// several workflow runs used this week) or "recent" (used in the last day).
	Reason string `json:"reason"`

	CheckoutGeneration int64  `json:"checkout_generation"`
	CloneURL           string `json:"clone_url"`
	DefaultBranch      string `json:"default_branch"`
	UID                int    `json:"uid"`
	VolumeKey          string `json:"volume_key"`
	// Format is "asif" for a checkout lineage macOS 27 guests get as a USB disk.
	Format string `json:"format"`
}

// PrefetchSource lists the masters the server wants this host to hold, most
// wanted first.
type PrefetchSource interface {
	CacheMasters(ctx context.Context) ([]PrefetchMaster, error)
}

// ServerPrefetch asks the Tuist server which masters this host's fleet needs.
//
// The host authenticates as itself: its kubeconfig identity is the per-machine
// `tart-kubelet-<machine>` ServiceAccount, for which it mints a short-lived
// token bound to RunnerHostAudience. The server reviews that token and derives
// the Node from the ServiceAccount's name, so a host can only ask about its own
// fleet. The list cannot travel through a guest the way a job's own HEAD does,
// since it carries download URLs for accounts other than the job's.
type ServerPrefetch struct {
	Client kubernetes.Interface
	HTTP   *http.Client

	// mu guards endpoint, which the reconcile loop writes. tokenMu guards the
	// identity and token, held across apiserver calls, so a slow apiserver never
	// blocks a reconcile.
	mu          sync.Mutex
	endpoint    string
	tokenMu     sync.Mutex
	namespace   string
	name        string
	token       string
	tokenExpiry time.Time
}

// ObservePod records the server's cache-masters endpoint from a runner Pod's
// dispatch URL. The runners-controller writes that URL into the Pod spec; the
// guest never sees the spec, so it cannot redirect the host.
func (s *ServerPrefetch) ObservePod(pod *corev1.Pod) {
	if s == nil || pod == nil {
		return
	}
	for _, container := range pod.Spec.Containers {
		for _, env := range container.Env {
			if env.Name != runnerDispatchURLEnv || !strings.HasSuffix(env.Value, runnerDispatchPath) {
				continue
			}
			endpoint := strings.TrimSuffix(env.Value, runnerDispatchPath) + cacheMastersPath
			s.mu.Lock()
			s.endpoint = endpoint
			s.mu.Unlock()
			return
		}
	}
}

func (s *ServerPrefetch) currentEndpoint() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.endpoint
}

// CacheMasters implements PrefetchSource.
func (s *ServerPrefetch) CacheMasters(ctx context.Context) ([]PrefetchMaster, error) {
	endpoint := s.currentEndpoint()
	if endpoint == "" {
		return nil, errPrefetchUnavailable
	}
	ctx, cancel := context.WithTimeout(ctx, prefetchRequestTimeout)
	defer cancel()
	token, err := s.hostToken(ctx)
	if err != nil {
		return nil, err
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	client := s.HTTP
	if client == nil {
		client = prefetchHTTPClient
	}
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("list cache masters: HTTP %d", resp.StatusCode)
	}
	var body struct {
		Masters []PrefetchMaster `json:"masters"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, prefetchResponseMaxBytes)).Decode(&body); err != nil {
		return nil, fmt.Errorf("decode cache masters: %w", err)
	}
	return body.Masters, nil
}

var prefetchHTTPClient = cachevolumes.NewServerClient(0)

// hostToken returns a RunnerHostAudience token for this host's own
// ServiceAccount, minting a new one shortly before the last expires.
func (s *ServerPrefetch) hostToken(ctx context.Context) (string, error) {
	if s.Client == nil {
		return "", errPrefetchUnavailable
	}
	s.tokenMu.Lock()
	defer s.tokenMu.Unlock()
	if s.token != "" && time.Until(s.tokenExpiry) > time.Minute {
		return s.token, nil
	}
	if s.name == "" {
		review, err := s.Client.AuthenticationV1().SelfSubjectReviews().Create(ctx, &authenticationv1.SelfSubjectReview{}, metav1.CreateOptions{})
		if err != nil {
			return "", fmt.Errorf("look up the host's identity: %w", err)
		}
		namespace, name, ok := serviceAccountFromUsername(review.Status.UserInfo.Username)
		if !ok {
			return "", fmt.Errorf("host identity %q is not a ServiceAccount", review.Status.UserInfo.Username)
		}
		s.namespace, s.name = namespace, name
	}
	seconds := int64(hostTokenSeconds)
	resp, err := s.Client.CoreV1().ServiceAccounts(s.namespace).CreateToken(ctx, s.name, &authenticationv1.TokenRequest{
		Spec: authenticationv1.TokenRequestSpec{
			Audiences:         []string{RunnerHostAudience},
			ExpirationSeconds: &seconds,
		},
	}, metav1.CreateOptions{})
	if err != nil {
		return "", fmt.Errorf("mint host token: %w", err)
	}
	s.token = resp.Status.Token
	s.tokenExpiry = resp.Status.ExpirationTimestamp.Time
	return s.token, nil
}

func serviceAccountFromUsername(username string) (namespace, name string, ok bool) {
	rest, found := strings.CutPrefix(username, serviceAccountPrefix)
	if !found {
		return "", "", false
	}
	namespace, name, found = strings.Cut(rest, ":")
	if !found || namespace == "" || name == "" {
		return "", "", false
	}
	return namespace, name, true
}

const (
	prefetchPollInterval    = 15 * time.Second
	prefetchRefreshInterval = 10 * time.Minute
)

// PrefetchPoller hands the HEADs the server lists for this host's fleet to the
// custom-volume agent, and the checkout HEADs to the checkout populator.
type PrefetchPoller struct {
	Source PrefetchSource
	Custom interface {
		PrefetchMaster(cachevolumes.Identity, string) bool
		// ListMasters records every scope of the listing, custom and checkout,
		// before any of its downloads is queued.
		ListMasters(map[string]bool)
	}
	Checkouts interface {
		PrefetchCheckout(cachevolumes.CheckoutTask) bool
	}

	pollInterval    time.Duration
	refreshInterval time.Duration
	now             func() time.Time

	mu          sync.Mutex
	lastRefresh time.Time
}

// ObservePod lets the source learn where the server is from the runner Pods this host runs.
func (p *PrefetchPoller) ObservePod(pod *corev1.Pod) {
	if p == nil {
		return
	}
	if observer, ok := p.Source.(interface{ ObservePod(*corev1.Pod) }); ok {
		observer.ObservePod(pod)
	}
}

// Start implements manager.Runnable.
func (p *PrefetchPoller) Start(ctx context.Context) error {
	interval := p.pollInterval
	if interval <= 0 {
		interval = prefetchPollInterval
	}
	t := time.NewTicker(interval)
	defer t.Stop()
	for {
		p.refresh(ctx)
		select {
		case <-ctx.Done():
			return nil
		case <-t.C:
		}
	}
}

func (p *PrefetchPoller) clock() time.Time {
	if p.now != nil {
		return p.now()
	}
	return time.Now()
}

// refresh lists the HEADs at most once per refresh interval, and as soon as the server is known.
func (p *PrefetchPoller) refresh(ctx context.Context) {
	if p.Source == nil || p.Custom == nil || ctx.Err() != nil {
		return
	}
	interval := p.refreshInterval
	if interval <= 0 {
		interval = prefetchRefreshInterval
	}
	now := p.clock()
	p.mu.Lock()
	due := p.lastRefresh.IsZero() || now.Sub(p.lastRefresh) >= interval
	if due {
		p.lastRefresh = now
	}
	p.mu.Unlock()
	if !due {
		return
	}
	masters, err := p.Source.CacheMasters(ctx)
	if errors.Is(err, errPrefetchUnavailable) {
		p.mu.Lock()
		p.lastRefresh = time.Time{}
		p.mu.Unlock()
		return
	}
	if err != nil {
		log.Log.WithName("custom-cache-volumes").Error(err, "list the custom cache masters to prefetch")
		return
	}
	scopes := make(map[string]bool, len(masters))
	for _, master := range masters {
		scopes[master.Scope] = true
	}
	p.Custom.ListMasters(scopes)
	for _, master := range masters {
		switch master.Kind {
		case "custom":
			p.Custom.PrefetchMaster(cachevolumes.Identity{
				ID: master.ID, Account: master.AccountID, Scope: master.Scope, BaseGeneration: int64(master.Generation),
				ImageDigest: master.ImageDigest, ContentDigest: master.ContentDigest, VolumeBytes: master.VolumeBytes, HeadSizeBytes: master.HeadSizeBytes,
			}, master.Reason)
		case cachevolumes.KindCheckout:
			if p.Checkouts != nil {
				p.Checkouts.PrefetchCheckout(cachevolumes.CheckoutTask{
					Scope: master.Scope, Generation: master.CheckoutGeneration, CloneURL: master.CloneURL, DefaultBranch: master.DefaultBranch,
					Use: master.ID, BaseGeneration: int64(master.Generation), ImageDigest: master.ImageDigest, ContentDigest: master.ContentDigest,
					UID: master.UID, VolumeKey: master.VolumeKey, Format: master.Format, Spare: true,
				})
			}
		}
	}
}

// masterDownloadClient refuses redirects: a presigned object-storage URL is
// served directly, so following one could only bounce this host to an address
// the server never vetted.
var masterDownloadClient = &http.Client{
	CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	Transport: &http.Transport{
		Proxy:                 http.ProxyFromEnvironment,
		ResponseHeaderTimeout: time.Minute,
		TLSHandshakeTimeout:   30 * time.Second,
	},
}
