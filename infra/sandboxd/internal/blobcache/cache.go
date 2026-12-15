// Package blobcache keeps a node's copy of large remote-execution input blobs
// and serves byte ranges of them to execution guests over vsock, so the CAS
// sends each blob to a node once instead of once per action.
package blobcache

import (
	"container/list"
	"context"
	"crypto/sha256"
	"crypto/tls"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	repb "github.com/bazelbuild/remote-apis/build/bazel/remote/execution/v2"
	"github.com/klauspost/compress/zstd"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/tuist/tuist/infra/sandboxd/internal/diskusage"
	"golang.org/x/sys/unix"
	bs "google.golang.org/genproto/googleapis/bytestream"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/keepalive"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

// MaxBlob matches the executor's per-blob bound.
const MaxBlob = 1 << 30

// fillTimeout bounds one CAS download. It does not depend on the requesting
// action, whose cancellation must not fail the other actions waiting on it.
const fillTimeout = 5 * time.Minute

// stallTimeout fails a download that receives nothing for this long, so the
// actions waiting on it read the blob from the CAS themselves instead of
// waiting out fillTimeout behind a stalled stream.
const stallTimeout = 30 * time.Second

var errStalled = errors.New("CAS download stalled")

// keepaliveParams ping a CAS connection while downloads run on it, so one
// that died silently fails its downloads within seconds and reconnects,
// instead of hanging every download on the node until TCP gives up.
var keepaliveParams = keepalive.ClientParameters{Time: 15 * time.Second, Timeout: 10 * time.Second}

// minFreeFraction is the share of the data filesystem the cache leaves free.
// It shares the filesystem with runner cache volumes, containerd and kubelet,
// and kubelet evicts Pods below 15% free, so the cache steps aside just
// before that. Its own bytes already come out of the workers' disk budget, so
// a higher floor only turns the cache off on busy runner hosts, which sends
// every VM there to read its inputs from Kura.
const minFreeFraction = 0.16

var (
	ErrInvalid = errors.New("invalid blob request")
	// ErrFull means the blob does not fit: every cached byte belongs to a
	// download in flight, or the data filesystem is short of free space. The
	// guest reads that blob from the CAS itself.
	ErrFull = errors.New("blob cache full")
)

// Scope is what an action may read: one project's CAS, with that project's
// credential. Cached blobs are never shared across scopes, so a cache hit
// grants nothing the credential would not.
type Scope struct {
	Endpoint string
	Account  string
	Instance string
	Token    string
}

// Key names the scope's directory in the cache, and identifies it in logs.
func (s Scope) Key() string {
	h := sha256.Sum256([]byte(s.Endpoint + "\n" + s.Account + "\n" + s.Instance))
	return hex.EncodeToString(h[:16])
}

type entry struct {
	key   string
	path  string
	size  int64
	ready chan struct{}
	err   error
	elem  *list.Element // in lru once ready
	// hits counts the requests that found or waited for it; see Image.
	hits int
	// dir marks a blob a guest listed as a Directory of its input tree.
	dir bool
	// touched is when its file's time last moved to a read; see noteRead.
	touched time.Time
}

type Metrics struct {
	Requests     *prometheus.CounterVec
	FetchedBytes prometheus.Counter
	Bytes        prometheus.Gauge
}

func NewMetrics(registry prometheus.Registerer) *Metrics {
	m := &Metrics{
		Requests: prometheus.NewCounterVec(prometheus.CounterOpts{
			Name: "sandboxd_blob_cache_requests_total", Help: "Guest blob reads by outcome: hit, miss (downloaded or waited for a download), full (no room in the budget or on disk; the guest reads the CAS), error, or want (an input a guest listed after reading it in a batch, downloaded in the background).",
		}, []string{"result"}),
		FetchedBytes: prometheus.NewCounter(prometheus.CounterOpts{
			Name: "sandboxd_blob_cache_fetched_bytes_total", Help: "Bytes the blob cache downloaded from CAS endpoints.",
		}),
		Bytes: prometheus.NewGauge(prometheus.GaugeOpts{
			Name: "sandboxd_blob_cache_bytes", Help: "Bytes held or reserved by the blob cache.",
		}),
	}
	if registry != nil {
		registry.MustRegister(m.Requests, m.FetchedBytes, m.Bytes)
	}
	return m
}

type Cache struct {
	dir     string
	budget  int64
	log     *slog.Logger
	metrics *Metrics
	// Dial opens a CAS connection; tests replace it.
	Dial func(endpoint string) (*grpc.ClientConn, error)
	// Filesystem reports the data filesystem's size and free bytes; tests
	// replace it.
	Filesystem func(path string) (total, available uint64, err error)
	stall      time.Duration // stallTimeout; tests shorten it
	// earlyRebuild is how many bytes of hot blobs the host serves past a
	// scope's image before it rebuilds early; see Image. Tests shorten it.
	earlyRebuild int64

	mu      sync.Mutex
	entries map[string]*entry
	lru     list.List // ready entries, least recently used first
	used    int64     // ready and reserved bytes
	pending int64     // reserved bytes not yet on disk
	conns   map[string]*grpc.ClientConn
	tmp     int
	images  map[string]*imageState // by scope key; see Image
	// Mkfs formats an inputs image around a tree; tests replace it.
	Mkfs func(ctx context.Context, image, root string) error
	// restored closes once restore indexed what a previous daemon left.
	restored chan struct{}
	// wantSlots bounds the downloads wants run at once; see Want.
	wantSlots chan struct{}
}

// New returns a cache bounded to budget bytes in dir, and restores the blobs a
// previous daemon left there (see restore): workers restart at every deploy,
// and an empty cache sends every node's inputs back to the CAS at once.
// Downloads in flight and inputs images are removed; images are rebuilt from
// the blobs.
func New(dir string, budget int64, log *slog.Logger, metrics *Metrics) (*Cache, error) {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	if log == nil {
		log = slog.Default()
	}
	found, err := leftBlobs(dir)
	if err != nil {
		return nil, err
	}
	c := &Cache{dir: dir, budget: budget, log: log, metrics: metrics, Dial: Dial, Filesystem: diskusage.Filesystem, stall: stallTimeout, earlyRebuild: earlyRebuildBytes, entries: map[string]*entry{}, conns: map[string]*grpc.ClientConn{}, restored: make(chan struct{}), wantSlots: make(chan struct{}, wantConcurrency)}
	go c.restore(found)
	return c, nil
}

type leftBlob struct {
	key, path, hash string
	size            int64
	modified        time.Time
}

// leftBlobs lists the blobs a previous daemon kept, most recently read first
// (a file's time follows its reads; see noteRead), and removes
// everything else: downloads it did not finish (a blob takes its name only
// once its digest matched), inputs images and their staging trees, and files
// whose size differs from their name.
func leftBlobs(dir string) ([]leftBlob, error) {
	top, err := os.ReadDir(dir)
	if err != nil {
		return nil, err
	}
	var found []leftBlob
	for _, ns := range top {
		nsPath := filepath.Join(dir, ns.Name())
		if !ns.IsDir() || !validScopeKey(ns.Name()) {
			os.RemoveAll(nsPath)
			continue
		}
		files, err := os.ReadDir(nsPath)
		if err != nil {
			return nil, err
		}
		for _, file := range files {
			path := filepath.Join(nsPath, file.Name())
			hash, sizeText, _ := strings.Cut(file.Name(), "-")
			size, sizeErr := strconv.ParseInt(sizeText, 10, 64)
			info, infoErr := file.Info()
			if !validHash(hash) || sizeErr != nil || infoErr != nil || !info.Mode().IsRegular() || info.Size() != size || size <= 0 {
				os.RemoveAll(path)
				continue
			}
			found = append(found, leftBlob{key: ns.Name() + "/" + file.Name(), path: path, hash: hash, size: size, modified: info.ModTime()})
		}
	}
	slices.SortFunc(found, func(a, b leftBlob) int { return b.modified.Compare(a.modified) })
	return found, nil
}

// restore indexes the blobs a previous daemon kept, newest first, each only
// once its content hashes to its name again: the daemon never synced a
// download to disk, so a crash can leave a blob with its size and the wrong
// bytes. A request meanwhile downloads as on a miss. Blobs past the budget
// are removed, oldest first, and the restored order is least recently
// written first.
func (c *Cache) restore(found []leftBlob) {
	defer close(c.restored)
	if len(found) == 0 {
		return
	}
	start := time.Now()
	var restored, dropped int
	var bytes int64
	// The request counts that put a blob in its scope's inputs image are
	// not kept, so restored blobs count as hot, newest first up to the
	// image's bound: the first builds after a restart read the inputs the
	// last ones did, and would otherwise read them over vsock until each
	// was requested again and the image rebuilt, minutes into the build.
	hotBytes := map[string]int64{}
	for _, b := range found {
		ok := fileHashes(b.path, b.hash)
		c.mu.Lock()
		switch {
		case c.entries[b.key] != nil:
			// Downloaded again meanwhile, to the same path.
		case !ok || c.used+b.size > c.budget:
			os.Remove(b.path)
			dropped++
		default:
			e := &entry{key: b.key, path: b.path, size: b.size, ready: make(chan struct{}), dir: markedDir(b.path), touched: b.modified}
			close(e.ready)
			if ns, _, _ := strings.Cut(b.key, "/"); hotBytes[ns]+b.size <= maxImageBlobBytes {
				hotBytes[ns] += b.size
				e.hits = hotRequests
			}
			e.elem = c.lru.PushFront(e)
			c.entries[b.key] = e
			c.used += b.size
			restored++
			bytes += b.size
		}
		c.gauge()
		c.mu.Unlock()
	}
	c.log.Info("restored blob cache", "blobs", restored, "bytes", bytes, "dropped", dropped, "duration", time.Since(start))
}

// dirXattr marks a cached blob a guest listed as a Directory of its input
// tree, so a restarted daemon builds that directory's tree again without
// waiting for actions to list it. The guest never links a Directory message
// into an action root, so actions never see it.
const dirXattr = "user.sbx.dir"

// markDir records the directory flag on a blob's file. A filesystem without
// user attributes keeps the flag in memory only, as before.
func markDir(path string) {
	_ = unix.Setxattr(path, dirXattr, []byte("1"), 0)
}

func markedDir(path string) bool {
	n, err := unix.Getxattr(path, dirXattr, make([]byte, 1))
	return err == nil && n == 1
}

func fileHashes(path, hash string) bool {
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return false
	}
	return hex.EncodeToString(h.Sum(nil)) == hash
}

func validScopeKey(name string) bool {
	return len(name) == 32 && validHash(name+strings.Repeat("0", 32))
}

// Dir is where the cache keeps its files, for disk accounting.
func (c *Cache) Dir() string { return c.dir }

// Open returns the blob, downloading it with the scope's credential unless
// the scope already has it. Concurrent requests share one download. The file
// stays readable after an eviction removes its name.
func (c *Cache) Open(ctx context.Context, s Scope, hash string, size int64) (*os.File, error) {
	if !validHash(hash) || size <= 0 || size > MaxBlob {
		return nil, ErrInvalid
	}
	if size > c.budget {
		c.count("full")
		return nil, ErrFull
	}
	ns := s.Key()
	name := hash + "-" + strconv.FormatInt(size, 10)
	key := ns + "/" + name
	result := "hit"
	for {
		c.mu.Lock()
		e, ok := c.entries[key]
		if !ok {
			var err error
			if e, err = c.reserve(key, filepath.Join(c.dir, ns, name), size); err != nil {
				c.mu.Unlock()
				c.count("full")
				return nil, err
			}
			go c.fill(e, s, hash)
		}
		c.mu.Unlock()
		select {
		case <-e.ready:
		default:
			result = "miss"
			select {
			case <-e.ready:
			case <-ctx.Done():
				c.count("error")
				return nil, ctx.Err()
			}
		}
		// A failed download is shared by everyone who waited for it.
		if e.err != nil {
			c.count("error")
			return nil, e.err
		}
		c.mu.Lock()
		if c.entries[key] != e {
			// Evicted between the download and this request; fetch again.
			c.mu.Unlock()
			continue
		}
		c.lru.MoveToBack(e.elem)
		e.hits++
		touch := c.noteRead(ns, e)
		f, err := os.Open(e.path)
		c.mu.Unlock()
		if touch {
			now := time.Now()
			os.Chtimes(e.path, now, now)
		}
		if err != nil {
			c.count("error")
			return nil, err
		}
		c.count(result)
		return f, nil
	}
}

func (c *Cache) count(result string) {
	if c.metrics != nil {
		c.metrics.Requests.WithLabelValues(result).Inc()
	}
}

// reserve evicts least recently used blobs until size fits within the budget
// and the filesystem keeps its free share, and records a download in flight.
// c.mu is held.
func (c *Cache) reserve(key, path string, size int64) (*entry, error) {
	for c.used+size > c.budget || c.shortOfDisk(size) {
		oldest := c.lru.Front()
		if oldest == nil {
			// Inputs images count in the budget too; blobs come first.
			if st := c.oldestImage(nil); st != nil {
				c.dropImage(st)
				continue
			}
			c.gauge()
			return nil, ErrFull
		}
		victim := oldest.Value.(*entry)
		c.lru.Remove(oldest)
		delete(c.entries, victim.key)
		c.used -= victim.size
		if err := os.Remove(victim.path); err != nil && !errors.Is(err, os.ErrNotExist) {
			c.log.Warn("evicting cached blob", "error", err)
		}
	}
	e := &entry{key: key, path: path, size: size, ready: make(chan struct{})}
	c.entries[key] = e
	c.used += size
	c.pending += size
	c.gauge()
	return e, nil
}

// shortOfDisk reports whether writing size more bytes, beside the downloads
// still in flight, would leave the data filesystem under its free share. An
// unreadable filesystem counts as short.
func (c *Cache) shortOfDisk(size int64) bool {
	total, available, err := c.Filesystem(c.dir)
	if err != nil {
		return true
	}
	return float64(available)-float64(c.pending+size) < minFreeFraction*float64(total)
}

func (c *Cache) gauge() {
	if c.metrics != nil {
		c.metrics.Bytes.Set(float64(c.used))
	}
}

func (c *Cache) fill(e *entry, s Scope, hash string) {
	ctx, cancel := context.WithTimeout(context.Background(), fillTimeout)
	defer cancel()
	c.finish(e, c.download(ctx, e, s, hash))
}

// finish ends a download: the blob is ready, or the entry is forgotten so the
// next request downloads it again.
func (c *Cache) finish(e *entry, err error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if err == nil && e.dir {
		markDir(e.path)
	}
	c.pending -= e.size
	if err != nil {
		// Forget it so the next request downloads again.
		delete(c.entries, e.key)
		c.used -= e.size
		c.gauge()
		e.err = err
	} else {
		e.elem = c.lru.PushBack(e)
	}
	close(e.ready)
}

func (c *Cache) download(ctx context.Context, e *entry, s Scope, hash string) (err error) {
	conn, err := c.conn(s.Endpoint)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(e.path), 0o700); err != nil {
		return err
	}
	c.mu.Lock()
	c.tmp++
	tmp := filepath.Join(filepath.Dir(e.path), ".download-"+strconv.Itoa(c.tmp))
	c.mu.Unlock()
	f, err := os.OpenFile(tmp, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	defer func() {
		if f != nil {
			f.Close()
		}
		if err != nil {
			os.Remove(tmp)
		}
	}()
	ctx, cancel := context.WithCancelCause(ctx)
	defer cancel(nil)
	defer func() {
		if err != nil && errors.Is(context.Cause(ctx), errStalled) {
			err = errStalled
		}
	}()
	stall := time.AfterFunc(c.stall, func() { cancel(errStalled) })
	defer stall.Stop()
	ctx = metadata.NewOutgoingContext(ctx, metadata.Pairs("authorization", "Bearer "+s.Token, "x-tuist-account-handle", s.Account))
	// Negotiate for this instance with this credential. Older CAS servers may
	// not implement capabilities; they keep the identity read path. Do not
	// cache an auth failure or a capability across project scopes or rollouts.
	caps, err := repb.NewCapabilitiesClient(conn).GetCapabilities(ctx, &repb.GetCapabilitiesRequest{InstanceName: s.Instance})
	if err != nil && status.Code(err) != codes.Unimplemented {
		return err
	}
	compressed := false
	for _, compressor := range caps.GetCacheCapabilities().GetSupportedCompressors() {
		compressed = compressed || compressor == repb.Compressor_ZSTD
	}
	resource := "blobs"
	if compressed {
		resource = "compressed-blobs/zstd"
	}
	stall.Reset(c.stall)
	stream, err := bs.NewByteStreamClient(conn).Read(ctx, &bs.ReadRequest{ResourceName: fmt.Sprintf("%s/%s/%s/%d", s.Instance, resource, hash, e.size)})
	if err != nil {
		return err
	}
	var reader io.Reader = &blobReader{stream: stream, stall: stall, timeout: c.stall}
	if compressed {
		// Stream to disk, never allocate the advertised blob size. Bound the
		// decoder's history as well as its concurrency; an oversized frame fails
		// this fill and leaves the guest's ordinary CAS fallback available.
		decoder, err := zstd.NewReader(reader, zstd.WithDecoderConcurrency(1), zstd.WithDecoderMaxMemory(8<<20), zstd.WithDecoderMaxWindow(8<<20))
		if err != nil {
			return err
		}
		defer decoder.Close()
		reader = recoveringDecoder{decoder}
	}
	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(f, h), io.LimitReader(reader, e.size+1))
	if err != nil {
		return err
	}
	if n > e.size {
		return errors.New("CAS blob exceeds digest size")
	}
	if n != e.size || hex.EncodeToString(h.Sum(nil)) != hash {
		return errors.New("CAS digest mismatch")
	}
	if c.metrics != nil {
		c.metrics.FetchedBytes.Add(float64(n))
	}
	err = f.Close()
	f = nil
	if err != nil {
		return err
	}
	return os.Rename(tmp, e.path)
}

// recoveringDecoder fails the fill when the decoder panics on a malformed
// frame (GHSA-fpmh-frq8-7rj8 was one) instead of crashing the daemon and
// every VM on the node. With concurrency 1 the decoder runs on the calling
// goroutine, so the panic reaches this recover.
type recoveringDecoder struct{ d *zstd.Decoder }

func (r recoveringDecoder) Read(p []byte) (n int, err error) {
	defer func() {
		if v := recover(); v != nil {
			n, err = 0, fmt.Errorf("zstd decoder panicked: %v", v)
		}
	}()
	return r.d.Read(p)
}

// blobReader resets the stall timer on wire progress, not decoded output:
// a frame may span many responses before the decoder can emit any bytes.
type blobReader struct {
	stream  bs.ByteStream_ReadClient
	stall   *time.Timer
	timeout time.Duration
	pending []byte
}

func (r *blobReader) Read(p []byte) (int, error) {
	for len(r.pending) == 0 {
		part, err := r.stream.Recv()
		if err != nil {
			return 0, err
		}
		if len(part.Data) > 0 {
			r.stall.Reset(r.timeout)
		}
		r.pending = part.Data
	}
	n := copy(p, r.pending)
	r.pending = r.pending[n:]
	return n, nil
}

func (c *Cache) conn(endpoint string) (*grpc.ClientConn, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if conn, ok := c.conns[endpoint]; ok {
		return conn, nil
	}
	conn, err := c.Dial(endpoint)
	if err != nil {
		return nil, err
	}
	c.conns[endpoint] = conn
	return conn, nil
}

// Dial opens a lazy connection to a grpc:// or grpcs:// CAS endpoint, as the
// guest executor does. Credentials are per-RPC metadata.
func Dial(endpoint string) (*grpc.ClientConn, error) {
	if len(endpoint) > 4096 {
		return nil, ErrInvalid
	}
	var transport credentials.TransportCredentials
	switch {
	case strings.HasPrefix(endpoint, "grpcs://"):
		transport = credentials.NewTLS(&tls.Config{MinVersion: tls.VersionTLS12})
		endpoint = strings.TrimPrefix(endpoint, "grpcs://")
	case strings.HasPrefix(endpoint, "grpc://"):
		transport = insecure.NewCredentials()
		endpoint = strings.TrimPrefix(endpoint, "grpc://")
	default:
		return nil, ErrInvalid
	}
	return grpc.NewClient(endpoint, grpc.WithTransportCredentials(transport), grpc.WithKeepaliveParams(keepaliveParams))
}

func validHash(h string) bool {
	if len(h) != 64 {
		return false
	}
	for _, c := range h {
		if !('0' <= c && c <= '9' || 'a' <= c && c <= 'f') {
			return false
		}
	}
	return true
}
