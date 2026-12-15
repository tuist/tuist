package cachevolumes

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// GitHubResultsURL is the results service whose cache the mirror stands in for.
// Every other request to it passes through unchanged.
const GitHubResultsURL = "https://results-receiver.actions.githubusercontent.com"

const (
	actionsCacheService = "/twirp/github.actions.results.api.v1.CacheService/"
	actionsBlobPrefix   = "/actions-cache/blobs/"
	// ActionsHealthPath answers 200 while this host serves the cache. The runner's
	// node shim points jobs here only after it answered.
	ActionsHealthPath = "/actions-cache/healthz"
	actionsURLTTL     = 6 * time.Hour
	actionsServerWait = 5 * time.Second
	// The store counts as reachable for this long after it last answered.
	actionsStoreHealthy = 30 * time.Second
	actionsStoreProbe   = 10 * time.Second
	actionsCopies       = 4
	// The health check waits this long for the server to say whether the
	// caller's account uses the mirror, inside the node shim's 150 ms probe.
	actionsEnabledWait = 100 * time.Millisecond
	// A staged entry its job restored stays on the host this long after its
	// last read once the copy ended, so a restore in progress can finish.
	actionsStagedGrace = 5 * time.Minute
)

// ActionsCaller is the runner Pod a request came from.
type ActionsCaller struct {
	PodName string
	PodUID  string
}

// ActionsEntry is a committed entry the index matched.
type ActionsEntry struct {
	ID        string `json:"id"`
	Key       string `json:"key"`
	SizeBytes int64  `json:"size_bytes"`
	// DownloadURL reads the entry from its store.
	DownloadURL string `json:"download_url"`
}

// ActionsUpload is where the entry's store takes an entry this host received.
type ActionsUpload struct {
	URL      string `json:"upload_url"`
	Checksum string `json:"checksum"`
}

// ActionsIndex is the server's index of a repository's entries. It scopes
// every request by the job the caller's runner executes.
type ActionsIndex interface {
	// Enabled reports whether the account of the job the caller runs uses this
	// cache rather than GitHub's.
	Enabled(ctx context.Context, caller ActionsCaller) (bool, error)
	Lookup(ctx context.Context, caller ActionsCaller, key string, restoreKeys []string, version string) (*ActionsEntry, error)
	// Reserve returns ErrConflict when the job's ref already holds key and version.
	Reserve(ctx context.Context, caller ActionsCaller, id, key, version string) error
	// Upload returns where the entry's store takes the bytes of reservation id.
	Upload(ctx context.Context, id string, size int64, sha256 string) (ActionsUpload, error)
	// Commit makes reservation id restorable once its store holds the object.
	Commit(ctx context.Context, id string) error
}

// ActionsCache serves GitHub's cache v2 protocol to runner Pods on this host.
// Entries live in a store shared by every host: a save is staged here and
// copied there, a restore is relayed from there, and a lookup the mirror
// misses is asked of GitHub's cache with the job's own token. Any failure
// answers as a miss or a refused save, never an error a client retries, so a
// job falls back to building what it would have restored.
type ActionsCache struct {
	Index ActionsIndex
	// Store stages uploads until they are copied to the entry's store.
	Store *ActionsStore
	// StoreURL is the store's endpoint. The health check fails while it has not
	// answered recently, so the node shim leaves jobs on GitHub's cache.
	StoreURL string
	// Caller resolves a request's source address to a live runner Pod here.
	Caller func(ctx context.Context, ip string) (ActionsCaller, error)
	// Upstream receives every request that is not a cache request.
	Upstream *url.URL
	// Client copies entries to and reads them from their store.
	Client *http.Client
	// Record counts an operation by result and the bytes it moved.
	Record func(operation, result string, bytes int64, start time.Time)
	Log    *slog.Logger

	once      sync.Once
	key       []byte
	upstream  *url.URL
	proxy     *httputil.ReverseProxy
	mu        sync.Mutex
	saves     map[actionsSave]actionsPending
	staged    map[string]*actionsStaged
	remote    map[string]actionsRemote
	enabled   map[string]*actionsEnabled
	copies    chan actionsCopy
	reachable atomic.Int64
}

type actionsSave struct{ pod, key, version string }

type actionsPending struct {
	id    string
	since time.Time
}

// actionsStaged is a finalized save still on this host. Until its copy ends
// the server cannot match it, so this host answers its own job's restores of
// it: the job saved it under its own ref, which every lookup reads first.
type actionsStaged struct {
	pod, key, version string
	size              int64
	copying           bool
	readers           int
	// used is when the job was last given or read the entry; zero if never.
	used time.Time
}

type actionsRemote struct {
	url   string
	size  int64
	until time.Time
}

// actionsEnabled is the server's answer for one runner Pod, closed once known.
type actionsEnabled struct {
	done    chan struct{}
	enabled bool
	since   time.Time
}

type actionsCopy struct {
	id   string
	size int64
}

func (c *ActionsCache) init() {
	c.once.Do(func() {
		c.key = make([]byte, 32)
		if _, err := rand.Read(c.key); err != nil {
			panic(err)
		}
		upstream := c.Upstream
		if upstream == nil {
			upstream, _ = url.Parse(GitHubResultsURL)
		}
		c.upstream = upstream
		c.proxy = &httputil.ReverseProxy{
			Rewrite: func(r *httputil.ProxyRequest) {
				r.SetURL(upstream)
				r.Out.Host = upstream.Host
			},
			FlushInterval: -1,
		}
		c.saves = map[actionsSave]actionsPending{}
		c.staged = map[string]*actionsStaged{}
		c.remote = map[string]actionsRemote{}
		c.enabled = map[string]*actionsEnabled{}
		c.copies = make(chan actionsCopy, 256)
	})
}

// ActionsCachePath reports whether path belongs to the mirror.
func ActionsCachePath(path string) bool {
	return strings.HasPrefix(path, "/twirp/") || strings.HasPrefix(path, "/actions-cache/")
}

// Run copies finished uploads to their store, a few at a time, and checks that
// the store answers, until ctx ends.
func (c *ActionsCache) Run(ctx context.Context) {
	c.init()
	for range actionsCopies {
		go func() {
			for {
				select {
				case <-ctx.Done():
					return
				case job := <-c.copies:
					c.copyOut(ctx, job)
				}
			}
		}()
	}
	ticker := time.NewTicker(actionsStoreProbe)
	defer ticker.Stop()
	for {
		c.probe(ctx)
		c.sweepStaged()
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}

// probe records whether the store answered; any HTTP answer will do.
func (c *ActionsCache) probe(ctx context.Context) {
	if c.StoreURL == "" {
		return
	}
	ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, c.StoreURL, nil)
	if err != nil {
		return
	}
	response, err := c.client().Do(request)
	if err != nil {
		logger(c.Log).Warn("actions cache store unreachable", "error", err.Error())
		return
	}
	io.Copy(io.Discard, io.LimitReader(response.Body, 64<<10))
	response.Body.Close()
	c.reachable.Store(time.Now().UnixNano())
}

func (c *ActionsCache) healthy() bool {
	return c.StoreURL == "" || time.Since(time.Unix(0, c.reachable.Load())) < actionsStoreHealthy
}

func (c *ActionsCache) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	c.init()
	switch {
	case r.URL.Path == ActionsHealthPath && (r.Method == http.MethodGet || r.Method == http.MethodHead):
		if !c.healthy() || !c.allowed(r) {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		w.WriteHeader(http.StatusOK)
	case strings.HasPrefix(r.URL.Path, actionsCacheService) && r.Method == http.MethodPost:
		c.serveTwirp(w, r, strings.TrimPrefix(r.URL.Path, actionsCacheService))
	case strings.HasPrefix(r.URL.Path, "/twirp/") && r.Method == http.MethodPost:
		start := time.Now()
		c.proxy.ServeHTTP(w, r)
		c.record("proxy", "ok", 0, start)
	case strings.HasPrefix(r.URL.Path, actionsBlobPrefix):
		c.serveBlob(w, r, strings.TrimPrefix(r.URL.Path, actionsBlobPrefix))
	default:
		http.NotFound(w, r)
	}
}

func (c *ActionsCache) serveTwirp(w http.ResponseWriter, r *http.Request, method string) {
	if method != "CreateCacheEntry" && method != "FinalizeCacheEntryUpload" && method != "GetCacheEntryDownloadURL" {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusNotFound)
		json.NewEncoder(w).Encode(map[string]string{"code": "bad_route", "msg": "unsupported method"})
		return
	}
	var request struct {
		Key         string          `json:"key"`
		RestoreKeys []string        `json:"restore_keys"`
		Version     string          `json:"version"`
		RawSize     json.RawMessage `json:"size_bytes"`
	}
	answer := map[string]any{"ok": false}
	body, readErr := io.ReadAll(http.MaxBytesReader(w, r.Body, 64<<10))
	// A restore the mirror cannot answer is asked of GitHub's cache, which
	// still holds what the job's repository saved before it used the mirror.
	defer func() {
		if method == "GetCacheEntryDownloadURL" && answer["ok"] != true && readErr == nil {
			c.lookupGitHub(w, r, body)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(answer)
	}()
	if readErr != nil || json.Unmarshal(body, &request) != nil {
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), actionsServerWait)
	defer cancel()
	ip, _, _ := net.SplitHostPort(r.RemoteAddr)
	caller, err := c.Caller(ctx, ip)
	if err != nil {
		c.record(actionsOperation(method), "unknown_caller", 0, time.Now())
		return
	}
	switch method {
	case "GetCacheEntryDownloadURL":
		c.lookup(ctx, r, caller, request.Key, request.RestoreKeys, request.Version, answer)
	case "CreateCacheEntry":
		c.reserve(ctx, r, caller, request.Key, request.Version, answer)
	case "FinalizeCacheEntryUpload":
		size, err := protoInt64(request.RawSize)
		if err == nil {
			c.finalize(ctx, caller, request.Key, request.Version, size, answer)
		}
	}
}

func (c *ActionsCache) lookup(ctx context.Context, r *http.Request, caller ActionsCaller, key string, restoreKeys []string, version string, answer map[string]any) {
	start := time.Now()
	// The job's own save of this exact key is what the server will answer
	// once it commits: nothing else in the job's ref holds the key (a second
	// reservation is refused) and that ref is read first.
	if id := c.stagedFor(caller, key, version); id != "" {
		c.record("lookup", "staged", 0, start)
		answer["ok"] = true
		answer["signed_download_url"] = c.blobURL(r, "d", id, caller)
		answer["matched_key"] = key
		return
	}
	entry, err := c.Index.Lookup(ctx, caller, key, restoreKeys, version)
	switch {
	case err != nil:
		c.fail("lookup", start, err)
		return
	case entry == nil || entry.DownloadURL == "":
		c.record("lookup", "miss", 0, start)
		return
	}
	c.mu.Lock()
	for id, remote := range c.remote {
		if time.Now().After(remote.until) {
			delete(c.remote, id)
		}
	}
	c.remote[entry.ID] = actionsRemote{url: entry.DownloadURL, size: entry.SizeBytes, until: time.Now().Add(actionsURLTTL)}
	c.mu.Unlock()
	c.record("lookup", "hit", 0, start)
	answer["ok"] = true
	answer["signed_download_url"] = c.blobURL(r, "d", entry.ID, caller)
	answer["matched_key"] = entry.Key
}

func (c *ActionsCache) reserve(ctx context.Context, r *http.Request, caller ActionsCaller, key, version string, answer map[string]any) {
	start := time.Now()
	id := newEntryID()
	err := c.Store.Begin(id)
	if err == nil {
		err = c.Index.Reserve(ctx, caller, id, key, version)
	}
	if errors.Is(err, ErrConflict) {
		c.Store.Remove(id)
		c.record("reserve", "exists", 0, start)
		answer["message"] = "cache entry already exists"
		return
	}
	if err != nil {
		c.Store.Remove(id)
		c.fail("reserve", start, err)
		return
	}
	c.mu.Lock()
	for save, pending := range c.saves {
		if time.Since(pending.since) > actionsURLTTL {
			delete(c.saves, save)
		}
	}
	c.saves[actionsSave{caller.PodUID, key, version}] = actionsPending{id: id, since: time.Now()}
	c.mu.Unlock()
	c.record("reserve", "ok", 0, start)
	answer["ok"] = true
	answer["signed_upload_url"] = c.blobURL(r, "u", id, caller)
}

func (c *ActionsCache) finalize(ctx context.Context, caller ActionsCaller, key, version string, size int64, answer map[string]any) {
	start := time.Now()
	save := actionsSave{caller.PodUID, key, version}
	c.mu.Lock()
	pending, ok := c.saves[save]
	delete(c.saves, save)
	c.mu.Unlock()
	if !ok {
		c.record("finalize", "unknown", 0, start)
		return
	}
	if err := c.Store.Seal(pending.id, size); err != nil {
		c.Store.Remove(pending.id)
		c.fail("finalize", start, err)
		return
	}
	// The copy runs after the answer: a job does not wait for it. Its entry
	// becomes restorable once the store holds it; until then only this job
	// restores it, from here.
	c.mu.Lock()
	c.staged[pending.id] = &actionsStaged{pod: caller.PodUID, key: key, version: version, size: size, copying: true}
	c.mu.Unlock()
	select {
	case c.copies <- actionsCopy{id: pending.id, size: size}:
	default:
		c.mu.Lock()
		delete(c.staged, pending.id)
		c.mu.Unlock()
		c.Store.Remove(pending.id)
		c.record("finalize", "busy", 0, start)
		return
	}
	c.record("finalize", "ok", size, start)
	answer["ok"] = true
	answer["entry_id"] = actionsEntryNumber(pending.id)
}

// allowed reports whether the caller's account uses the mirror. The answer is
// kept for the Pod, which runs one job; until the server gave it, the caller
// stays on GitHub's cache while one check continues past the probe's deadline.
func (c *ActionsCache) allowed(r *http.Request) bool {
	ip, _, _ := net.SplitHostPort(r.RemoteAddr)
	caller, err := c.Caller(r.Context(), ip)
	if err != nil {
		return false
	}
	c.mu.Lock()
	for uid, check := range c.enabled {
		if time.Since(check.since) > actionsURLTTL {
			delete(c.enabled, uid)
		}
	}
	check, ok := c.enabled[caller.PodUID]
	if !ok {
		check = &actionsEnabled{done: make(chan struct{}), since: time.Now()}
		c.enabled[caller.PodUID] = check
		go c.checkEnabled(caller, check)
	}
	c.mu.Unlock()
	timer := time.NewTimer(actionsEnabledWait)
	defer timer.Stop()
	select {
	case <-check.done:
		return check.enabled
	case <-timer.C:
		return false
	case <-r.Context().Done():
		return false
	}
}

func (c *ActionsCache) checkEnabled(caller ActionsCaller, check *actionsEnabled) {
	start := time.Now()
	ctx, cancel := context.WithTimeout(context.Background(), actionsServerWait)
	defer cancel()
	enabled, err := c.Index.Enabled(ctx, caller)
	if err != nil {
		// Without an answer, such as for a job GitHub has not reported yet, the
		// next probe asks again.
		c.mu.Lock()
		if c.enabled[caller.PodUID] == check {
			delete(c.enabled, caller.PodUID)
		}
		c.mu.Unlock()
		c.fail("enabled", start, err)
	} else {
		c.record("enabled", strconv.FormatBool(enabled), 0, start)
	}
	check.enabled = enabled && err == nil
	close(check.done)
}

// lookupGitHub answers a restore from GitHub's cache with the job's own
// credentials, as the job would have without the mirror. GitHub's answer goes
// back unchanged; failing to reach it answers a miss.
func (c *ActionsCache) lookupGitHub(w http.ResponseWriter, r *http.Request, body []byte) {
	start := time.Now()
	result, status, answer := "error", http.StatusOK, []byte(`{"ok":false}`)
	defer func() {
		c.record("lookup_github", result, 0, start)
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(status)
		w.Write(answer)
	}()
	ctx, cancel := context.WithTimeout(r.Context(), actionsServerWait)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, c.upstream.JoinPath(r.URL.Path).String(), bytes.NewReader(body))
	if err != nil {
		return
	}
	for _, header := range []string{"Authorization", "Content-Type", "Accept", "User-Agent"} {
		if value := r.Header.Get(header); value != "" {
			request.Header.Set(header, value)
		}
	}
	response, err := c.client().Do(request)
	if err != nil {
		logger(c.Log).Warn("actions cache GitHub lookup failed", "error", signedURL.ReplaceAllString(err.Error(), "<url>"))
		return
	}
	defer response.Body.Close()
	data, err := io.ReadAll(io.LimitReader(response.Body, 64<<10))
	if err != nil {
		return
	}
	var found struct {
		OK bool `json:"ok"`
	}
	switch {
	case response.StatusCode != http.StatusOK:
		result = "status_" + strconv.Itoa(response.StatusCode)
	case json.Unmarshal(data, &found) == nil && found.OK:
		result = "hit"
	default:
		result = "miss"
	}
	status, answer = response.StatusCode, data
}

// serveBlob implements the parts of Azure Blob Storage the cache clients use:
// Put Blob, Put Block and Put Block List to save, and ranged reads to restore.
func (c *ActionsCache) serveBlob(w http.ResponseWriter, r *http.Request, id string) {
	query := r.URL.Query()
	operation := query.Get("op")
	ip, _, _ := net.SplitHostPort(r.RemoteAddr)
	caller, err := c.Caller(r.Context(), ip)
	if err != nil || !c.validBlobURL(operation, id, query.Get("exp"), query.Get("sig"), caller) {
		http.Error(w, "AuthenticationFailed", http.StatusForbidden)
		return
	}
	switch {
	case operation == "u" && r.Method == http.MethodPut:
		c.serveUpload(w, r, id, query)
	case operation == "d" && (r.Method == http.MethodGet || r.Method == http.MethodHead):
		c.serveDownload(w, r, id)
	default:
		http.Error(w, "UnsupportedHttpVerb", http.StatusMethodNotAllowed)
	}
}

func (c *ActionsCache) serveUpload(w http.ResponseWriter, r *http.Request, id string, query url.Values) {
	// An upload can outlast the server's read timeout for metadata requests.
	controller := http.NewResponseController(w)
	_ = controller.SetReadDeadline(time.Now().Add(30 * time.Minute))
	_ = controller.SetWriteDeadline(time.Now().Add(30 * time.Minute))
	start := time.Now()
	var written int64
	var err error
	switch query.Get("comp") {
	case "":
		written, err = c.Store.PutBlob(r.Context(), id, r.Body)
	case "block":
		written, err = c.Store.PutBlock(r.Context(), id, query.Get("blockid"), r.Body)
	case "blocklist":
		var blocks []string
		blocks, err = blockList(io.LimitReader(r.Body, 8<<20))
		if err == nil {
			err = c.Store.CommitBlocks(r.Context(), id, blocks)
		}
	default:
		err = ErrActionsUpload
	}
	if err != nil {
		c.fail("upload", start, err)
		// Neither client retries a 4xx: a host that cannot take the entry
		// refuses the save at once.
		status := http.StatusBadRequest
		if errors.Is(err, ErrCapacity) {
			status = http.StatusRequestEntityTooLarge
		}
		http.Error(w, "InvalidInput", status)
		return
	}
	c.record("upload", "ok", written, start)
	w.Header().Set("ETag", `"`+id+`"`)
	w.Header().Set("Last-Modified", time.Now().UTC().Format(http.TimeFormat))
	w.Header().Set("x-ms-request-id", newEntryID())
	w.WriteHeader(http.StatusCreated)
}

func (c *ActionsCache) serveDownload(w http.ResponseWriter, r *http.Request, id string) {
	_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(30 * time.Minute))
	if r.Header.Get("Range") == "" && r.Header.Get("x-ms-range") != "" {
		r.Header.Set("Range", r.Header.Get("x-ms-range"))
	}
	start := time.Now()
	if c.serveStaged(w, r, id, start) {
		return
	}
	c.mu.Lock()
	remote, ok := c.remote[id]
	c.mu.Unlock()
	if !ok || time.Now().After(remote.until) {
		http.Error(w, "BlobNotFound", http.StatusNotFound)
		return
	}
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("Accept-Ranges", "bytes")
	w.Header().Set("ETag", `"`+id+`"`)
	if r.Method == http.MethodHead {
		w.Header().Set("Content-Length", strconv.FormatInt(remote.size, 10))
		w.WriteHeader(http.StatusOK)
		return
	}
	if first, last, ok := blobRange(r.Header.Get("Range"), remote.size); ok && last-first+1 >= 2*actionsReadPart {
		status := http.StatusOK
		if r.Header.Get("Range") != "" {
			status = http.StatusPartialContent
			w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", first, last, remote.size))
		}
		w.Header().Set("Content-Length", strconv.FormatInt(last-first+1, 10))
		written, answered, err := c.relayParts(r.Context(), w, remote.url, first, last, status)
		switch {
		case err != nil && !answered:
			c.fail("download", start, err)
			w.Header().Del("Content-Range")
			w.Header().Del("Content-Length")
			http.Error(w, "BlobNotFound", http.StatusNotFound)
		case err != nil:
			c.fail("download", start, err)
		default:
			c.record("download", "storage", written, start)
		}
		return
	}
	request, err := http.NewRequestWithContext(r.Context(), http.MethodGet, remote.url, nil)
	if err != nil {
		http.Error(w, "InternalError", http.StatusBadGateway)
		return
	}
	if ranges := r.Header.Get("Range"); ranges != "" {
		request.Header.Set("Range", ranges)
	}
	response, err := c.client().Do(request)
	if err != nil {
		c.fail("download", start, err)
		http.Error(w, "InternalError", http.StatusBadGateway)
		return
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK && response.StatusCode != http.StatusPartialContent {
		c.fail("download", start, &RemoteError{Operation: "download", StatusCode: response.StatusCode})
		http.Error(w, "BlobNotFound", http.StatusNotFound)
		return
	}
	for _, header := range []string{"Content-Length", "Content-Range"} {
		if value := response.Header.Get(header); value != "" {
			w.Header().Set(header, value)
		}
	}
	w.WriteHeader(response.StatusCode)
	written, _ := io.Copy(w, response.Body)
	c.record("download", "storage", written, start)
}

// A restore relayed from the store reads it in parts of actionsReadPart bytes,
// actionsReadAhead parts at once, and writes them back in order. buildx's gha
// importer reads each layer as one stream, three layers at a time, and each
// got 23 to 32 MB/s: a runnersbench cached build restored 367 MB at 54 to
// 78 MB/s, where actions/cache, which reads in parallel ranges, restored at
// 85 to 87 MB/s on the same 1 Gbps private ports (production, 2026-12-15).
// Smaller reads go to the store as asked. actionsReadBuffers bounds the parts held
// across all restores on the host, since the agent runs under a memory limit.
const (
	actionsReadPart  = 4 << 20
	actionsReadAhead = 4
)

var actionsReadBuffers = make(chan struct{}, 16)

// NewActionsClient is the client ActionsCache reads and writes its store with.
// It keeps a connection per part a restore reads at once, where the default
// transport keeps two per host and reconnects for every other part.
func NewActionsClient() *http.Client {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.MaxIdleConnsPerHost = cap(actionsReadBuffers)
	return &http.Client{Transport: transport}
}

// blobRange is the inclusive byte range a GET of a size-byte blob asks for:
// the whole blob without a Range, else a single `bytes=first-` or
// `bytes=first-last` range inside it. Anything else is not ok, and goes to the
// store as asked.
func blobRange(header string, size int64) (first, last int64, ok bool) {
	if size <= 0 {
		return 0, 0, false
	}
	if header == "" {
		return 0, size - 1, true
	}
	spec, found := strings.CutPrefix(header, "bytes=")
	from, to, dash := strings.Cut(spec, "-")
	if !found || !dash || from == "" || strings.Contains(spec, ",") {
		return 0, 0, false
	}
	first, err := strconv.ParseInt(from, 10, 64)
	if err != nil || first < 0 || first >= size {
		return 0, 0, false
	}
	last = size - 1
	if to != "" {
		if last, err = strconv.ParseInt(to, 10, 64); err != nil || last < first {
			return 0, 0, false
		}
		last = min(last, size-1)
	}
	return first, last, true
}

// relayParts writes bytes first through last of source with status, reading
// them from the store in parallel parts. answered reports whether it wrote
// the status: it does once the first part arrived, so a store that refuses
// the read leaves the caller to answer.
func (c *ActionsCache) relayParts(ctx context.Context, w http.ResponseWriter, source string, first, last int64, status int) (written int64, answered bool, err error) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	type part struct {
		data []byte
		err  error
	}
	parts := make(chan chan part, actionsReadAhead-1)
	go func() {
		defer close(parts)
		for offset := first; offset <= last; offset += actionsReadPart {
			select {
			case actionsReadBuffers <- struct{}{}:
			case <-ctx.Done():
				return
			}
			result := make(chan part, 1)
			select {
			case parts <- result:
			case <-ctx.Done():
				<-actionsReadBuffers
				return
			}
			go func(from, to int64) {
				data, err := c.readPart(ctx, source, from, to)
				result <- part{data, err}
			}(offset, min(offset+actionsReadPart-1, last))
		}
	}()
	defer func() {
		// Parts already started end quickly once ctx is canceled; each holds a buffer.
		cancel()
		for result := range parts {
			<-result
			<-actionsReadBuffers
		}
	}()
	for result := range parts {
		next := <-result
		if next.err == nil && !answered {
			w.WriteHeader(status)
			answered = true
		}
		if next.err == nil {
			var n int
			n, next.err = w.Write(next.data)
			written += int64(n)
		}
		<-actionsReadBuffers
		if next.err != nil {
			return written, answered, next.err
		}
	}
	if want := last - first + 1; written != want && ctx.Err() == nil {
		return written, answered, fmt.Errorf("relayed %d of %d bytes", written, want)
	}
	return written, answered, ctx.Err()
}

// readPart reads bytes first through last of source, trying twice.
func (c *ActionsCache) readPart(ctx context.Context, source string, first, last int64) ([]byte, error) {
	var err error
	for attempt := 0; attempt < 2 && ctx.Err() == nil; attempt++ {
		var data []byte
		if data, err = c.readRange(ctx, source, first, last); err == nil {
			return data, nil
		}
	}
	if err == nil {
		err = ctx.Err()
	}
	return nil, err
}

func (c *ActionsCache) readRange(ctx context.Context, source string, first, last int64) ([]byte, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, source, nil)
	if err != nil {
		return nil, err
	}
	request.Header.Set("Range", fmt.Sprintf("bytes=%d-%d", first, last))
	response, err := c.client().Do(request)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusPartialContent {
		return nil, &RemoteError{Operation: "download", StatusCode: response.StatusCode}
	}
	data := make([]byte, last-first+1)
	if _, err := io.ReadFull(response.Body, data); err != nil {
		return nil, err
	}
	return data, nil
}

// copyOut hashes a finished upload, copies it to the entry's store and commits
// it. The staged upload goes either way, once its job no longer reads it.
func (c *ActionsCache) copyOut(ctx context.Context, job actionsCopy) {
	defer c.copied(job.id)
	start := time.Now()
	err := func() error {
		// Hashed here, after the job's answer: a block list's parts take the
		// agent about 1.6 s per GB to read and hash.
		sum, err := c.Store.Digest(ctx, job.id)
		if err != nil {
			return err
		}
		indexed, cancel := context.WithTimeout(ctx, 30*time.Second)
		upload, err := c.Index.Upload(indexed, job.id, job.size, sum)
		cancel()
		if err != nil {
			return err
		}
		for attempt := 1; ; attempt++ {
			err = c.put(ctx, job, upload)
			var remote *RemoteError
			retryable := err != nil && (!errors.As(err, &remote) || remote.StatusCode >= 500 || remote.StatusCode == http.StatusTooManyRequests)
			if !retryable || attempt == 3 || ctx.Err() != nil {
				break
			}
			time.Sleep(time.Duration(attempt) * time.Second)
		}
		if err != nil {
			return err
		}
		committed, cancel := context.WithTimeout(ctx, 30*time.Second)
		defer cancel()
		return c.Index.Commit(committed, job.id)
	}()
	if err != nil {
		c.fail("store", start, err)
		return
	}
	c.record("store", "ok", job.size, start)
}

// stagedFor returns the entry the caller's job saved under key and version
// that is still being copied, or "".
func (c *ActionsCache) stagedFor(caller ActionsCaller, key, version string) string {
	c.mu.Lock()
	defer c.mu.Unlock()
	for id, staged := range c.staged {
		if staged.copying && staged.pod == caller.PodUID && staged.key == key && staged.version == version {
			staged.used = time.Now()
			return id
		}
	}
	return ""
}

// serveStaged answers a read of entry id from this host while it is staged
// here, and reports whether it did.
func (c *ActionsCache) serveStaged(w http.ResponseWriter, r *http.Request, id string, start time.Time) bool {
	c.mu.Lock()
	staged, ok := c.staged[id]
	if ok {
		staged.readers++
	}
	c.mu.Unlock()
	if !ok {
		return false
	}
	defer func() {
		c.mu.Lock()
		staged.readers--
		staged.used = time.Now()
		c.mu.Unlock()
	}()
	content, err := c.Store.Open(id)
	if err != nil || content.Size() != staged.size {
		if err == nil {
			content.Close()
			err = ErrActionsUpload
		}
		c.fail("download", start, err)
		http.Error(w, "BlobNotFound", http.StatusNotFound)
		return true
	}
	defer content.Close()
	counted := &countingReadSeeker{ReadSeeker: content}
	http.ServeContent(w, r, "", time.Time{}, counted)
	c.record("download", "staged", counted.n, start)
	return true
}

// copied drops entry id's staged upload once its copy ended, unless its job
// was given it: then sweepStaged drops it once the job stopped reading.
func (c *ActionsCache) copied(id string) {
	c.mu.Lock()
	staged, ok := c.staged[id]
	if ok && !staged.used.IsZero() {
		staged.copying = false
		c.mu.Unlock()
		return
	}
	delete(c.staged, id)
	c.mu.Unlock()
	c.Store.Remove(id)
}

func (c *ActionsCache) sweepStaged() {
	var done []string
	c.mu.Lock()
	for id, staged := range c.staged {
		if !staged.copying && staged.readers == 0 && time.Since(staged.used) > actionsStagedGrace {
			delete(c.staged, id)
			done = append(done, id)
		}
	}
	c.mu.Unlock()
	for _, id := range done {
		c.Store.Remove(id)
	}
}

type countingReadSeeker struct {
	io.ReadSeeker
	n int64
}

func (r *countingReadSeeker) Read(p []byte) (int, error) {
	n, err := r.ReadSeeker.Read(p)
	r.n += int64(n)
	return n, err
}

func (c *ActionsCache) put(ctx context.Context, job actionsCopy, upload ActionsUpload) error {
	content, err := c.Store.Open(job.id)
	if err != nil {
		return err
	}
	defer content.Close()
	ctx, cancel := context.WithTimeout(ctx, time.Hour)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodPut, upload.URL, content)
	if err != nil {
		return err
	}
	request.ContentLength = job.size
	if upload.Checksum != "" {
		request.Header.Set("x-amz-checksum-sha256", upload.Checksum)
	}
	response, err := c.client().Do(request)
	if err != nil {
		return err
	}
	io.Copy(io.Discard, io.LimitReader(response.Body, 64<<10))
	response.Body.Close()
	if response.StatusCode/100 != 2 {
		return &RemoteError{Operation: "upload", StatusCode: response.StatusCode}
	}
	return nil
}

func (c *ActionsCache) client() *http.Client {
	if c.Client != nil {
		return c.Client
	}
	return http.DefaultClient
}

func (c *ActionsCache) record(operation, result string, bytes int64, start time.Time) {
	if c.Record != nil {
		c.Record(operation, result, bytes, start)
	}
}

func (c *ActionsCache) fail(operation string, start time.Time, err error) {
	c.record(operation, Result(err), 0, start)
	logger(c.Log).Warn("actions cache operation failed", "operation", operation, "error", signedURL.ReplaceAllString(err.Error(), "<url>"))
}

// blobURL is a link to entry id on this host for the caller, which the clients
// extend with Azure's `comp` and `blockid` parameters.
func (c *ActionsCache) blobURL(r *http.Request, operation, id string, caller ActionsCaller) string {
	expires := strconv.FormatInt(time.Now().Add(actionsURLTTL).Unix(), 10)
	query := url.Values{"op": {operation}, "exp": {expires}, "sig": {c.signature(operation, id, expires, caller)}}
	return (&url.URL{Scheme: "http", Host: r.Host, Path: actionsBlobPrefix + id, RawQuery: query.Encode()}).String()
}

func (c *ActionsCache) validBlobURL(operation, id, expires, signature string, caller ActionsCaller) bool {
	seconds, err := strconv.ParseInt(expires, 10, 64)
	if err != nil || time.Now().Unix() > seconds || !actionsEntryID.MatchString(id) {
		return false
	}
	expected := c.signature(operation, id, expires, caller)
	return hmac.Equal([]byte(expected), []byte(signature))
}

func (c *ActionsCache) signature(operation, id, expires string, caller ActionsCaller) string {
	mac := hmac.New(sha256.New, c.key)
	fmt.Fprintf(mac, "%s\n%s\n%s\n%s", operation, id, expires, caller.PodUID)
	return hex.EncodeToString(mac.Sum(nil))
}

func actionsOperation(method string) string {
	switch method {
	case "CreateCacheEntry":
		return "reserve"
	case "FinalizeCacheEntryUpload":
		return "finalize"
	default:
		return "lookup"
	}
}

// blockList reads a Put Block List body in order, whatever list each ID names.
func blockList(body io.Reader) ([]string, error) {
	decoder := xml.NewDecoder(body)
	var blocks []string
	for {
		token, err := decoder.Token()
		if err == io.EOF {
			return blocks, nil
		}
		if err != nil {
			return nil, ErrActionsUpload
		}
		start, ok := token.(xml.StartElement)
		if !ok || (start.Name.Local != "Latest" && start.Name.Local != "Committed" && start.Name.Local != "Uncommitted") {
			continue
		}
		var id string
		if err := decoder.DecodeElement(&id, &start); err != nil {
			return nil, ErrActionsUpload
		}
		blocks = append(blocks, strings.TrimSpace(id))
		if len(blocks) > actionsMaxBlocks {
			return nil, ErrActionsUpload
		}
	}
}

// protoInt64 reads an int64 the protobuf JSON mapping sends as a string or a number.
func protoInt64(raw json.RawMessage) (int64, error) {
	var text string
	if err := json.Unmarshal(raw, &text); err == nil {
		return strconv.ParseInt(text, 10, 64)
	}
	var number int64
	err := json.Unmarshal(raw, &number)
	return number, err
}

func newEntryID() string {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		panic(err)
	}
	b[6] = b[6]&0x0f | 0x40
	b[8] = b[8]&0x3f | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:16])
}

// actionsEntryNumber is the int64 entry ID the protocol answers a save with,
// derived from the entry's UUID. Clients only log it.
func actionsEntryNumber(id string) string {
	number, _ := strconv.ParseUint(strings.ReplaceAll(id, "-", "")[:15], 16, 64)
	return strconv.FormatUint(number, 10)
}
