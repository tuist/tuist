// Package reapi implements the bounded, single-action worker run in a fresh VM.
package reapi

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"slices"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	re "github.com/bazelbuild/remote-apis/build/bazel/remote/execution/v2"
	bs "google.golang.org/genproto/googleapis/bytestream"
	"google.golang.org/genproto/googleapis/rpc/errdetails"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/peer"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/proto"
)

const MaxMetadata = 4 << 20

// MaxBlob matches Kura's max_cas_blob_size_bytes: a debug Rust binary passes 1 GiB.
const MaxBlob = 2 << 30
const MaxTransfer = 8 << 30
const MaxEntries = 50_000
const MaxResponse = 128 << 10

type CAS struct {
	Instance    string
	Stream      bs.ByteStreamClient
	Actions     re.ActionCacheClient
	Blobs       re.ContentAddressableStorageClient
	noBatch     atomic.Bool
	seeded      map[string][]byte
	mu          sync.Mutex
	transferred int64
	reads       map[string]*readTotal
	slowest     []casRead
	// Host, when set, serves input blobs from the node; see readHost.
	Host       HostBlobs
	hostFailed atomic.Bool
	// Reconnect, when set, opens a new connection to the same endpoint. A
	// read that finds its blob missing reconnects once per action and reads
	// it again before the action fails: a connection opened before the
	// cache's primary moved can still reach the old primary, which lacks
	// what clients uploaded to the new one. Later reads and output uploads
	// use the new connection.
	Reconnect      func() (grpc.ClientConnInterface, error)
	reconnectMu    sync.Mutex
	reconnectTried bool
	generation     int           // guarded by mu; bumped when Reconnect replaced the clients
	missingWaited  time.Duration // guarded by mu; see retryMissing
}

// A blob the cache's primary is missing can be on its way: a client that
// uploaded it to the old primary just before a move reaches the new one only
// once replication pulls it, usually within a second. retryMissing waits for
// it in these steps, up to missingWaitBudget per action, so an input missing
// everywhere still fails the action within seconds.
var (
	missingRetryDelay = 250 * time.Millisecond
	missingWaitBudget = 2 * time.Second
)

// connection returns the clients in use and their generation.
func (c *CAS) connection() (int, bs.ByteStreamClient, re.ContentAddressableStorageClient) {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.generation, c.Stream, c.Blobs
}

// freshConnection reports whether a read made on connection generation gen
// that found its blob missing can be retried on a newer connection, opening
// one the first time.
func (c *CAS) freshConnection(gen int) bool {
	if c.Reconnect == nil {
		return false
	}
	c.reconnectMu.Lock()
	defer c.reconnectMu.Unlock()
	if !c.reconnectTried {
		c.reconnectTried = true
		started := time.Now()
		conn, err := c.Reconnect()
		c.observeRead(casRead{rpc: "reconnect", took: time.Since(started), code: status.Code(err)})
		if err == nil {
			c.mu.Lock()
			c.Stream, c.Actions, c.Blobs = bs.NewByteStreamClient(conn), re.NewActionCacheClient(conn), re.NewContentAddressableStorageClient(conn)
			c.generation++
			c.mu.Unlock()
		}
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.generation != gen
}

// publishTimeout bounds the action-cache write before the executor answers;
// past it the gateway publishes the result after answering instead.
const publishTimeout = 5 * time.Second

// PublishResult stores a cacheable result in the action cache, without the
// executor's usage metadata. The executor calls it before answering, from
// beside the cache, so a client that asks the action cache as soon as
// Execute returns finds the entry.
func (c *CAS) PublishResult(ctx context.Context, digest *re.Digest, result *re.ActionResult) error {
	published := proto.Clone(result).(*re.ActionResult)
	StripUsage(published.ExecutionMetadata)
	c.mu.Lock()
	actions := c.Actions
	c.mu.Unlock()
	ctx, cancel := context.WithTimeout(ctx, publishTimeout)
	defer cancel()
	_, err := actions.UpdateActionResult(ctx, &re.UpdateActionResultRequest{InstanceName: c.Instance, ActionDigest: digest, ActionResult: published, DigestFunction: re.DigestFunction_SHA256})
	return err
}

// retryMissing reports whether a read made on connection generation gen that
// found its blob missing should be made again. Attempt 0 first opens a new
// connection (see Reconnect); later attempts, and attempt 0 when another read
// already reconnected, wait for the replica to pull the blob.
func (c *CAS) retryMissing(ctx context.Context, gen, attempt int) bool {
	if attempt == 0 && c.freshConnection(gen) {
		return true
	}
	if c.Reconnect == nil {
		return false
	}
	delay := missingRetryDelay << attempt
	c.mu.Lock()
	if c.missingWaited+delay > missingWaitBudget {
		c.mu.Unlock()
		return false
	}
	c.missingWaited += delay
	c.mu.Unlock()
	timer := time.NewTimer(delay)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-timer.C:
	}
	c.observeRead(casRead{rpc: "replica_wait", took: delay})
	return true
}

// casRead is one input read RPC. It carries sizes, durations and the serving
// address, never digests.
type casRead struct {
	rpc       string
	blobs     int
	bytes     int64
	took      time.Duration
	firstByte time.Duration
	code      codes.Code
	peer      string
}

type readTotal struct {
	calls, blobs int
	bytes        int64
	took         time.Duration
}

const slowestReads = 5

func (c *CAS) observeRead(r casRead) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.reads == nil {
		c.reads = map[string]*readTotal{}
	}
	t := c.reads[r.rpc]
	if t == nil {
		t = &readTotal{}
		c.reads[r.rpc] = t
	}
	t.calls++
	t.blobs += r.blobs
	t.bytes += r.bytes
	t.took += r.took
	if r.rpc == "seeded" {
		return
	}
	i := sort.Search(len(c.slowest), func(i int) bool { return c.slowest[i].took < r.took })
	if i < slowestReads {
		c.slowest = slices.Insert(c.slowest, i, r)
		c.slowest = c.slowest[:min(len(c.slowest), slowestReads)]
	}
}

// ReadTimings summarizes the input reads so far: per-RPC totals and the
// slowest individual reads. Durations of concurrent reads overlap, so totals
// can exceed the input-fetch phase.
func (c *CAS) ReadTimings() map[string]any {
	c.mu.Lock()
	defer c.mu.Unlock()
	ms := func(d time.Duration) float64 { return float64(d.Milliseconds()) }
	totals := map[string]any{}
	for rpc, t := range c.reads {
		totals[rpc] = map[string]any{"calls": float64(t.calls), "blobs": float64(t.blobs), "bytes": float64(t.bytes), "ms": ms(t.took)}
	}
	slowest := make([]any, len(c.slowest))
	for i, r := range c.slowest {
		read := map[string]any{"rpc": r.rpc, "blobs": float64(r.blobs), "bytes": float64(r.bytes), "ms": ms(r.took), "code": r.code.String(), "peer": r.peer}
		if r.rpc == "stream" {
			read["first_byte_ms"] = ms(r.firstByte)
		}
		slowest[i] = read
	}
	return map[string]any{"totals": totals, "slowest": slowest}
}

func peerAddress(p *peer.Peer) string {
	if p == nil || p.Addr == nil {
		return ""
	}
	return p.Addr.String()
}

func NewCAS(conn grpc.ClientConnInterface, instance string) *CAS {
	return &CAS{Instance: instance, Stream: bs.NewByteStreamClient(conn), Actions: re.NewActionCacheClient(conn), Blobs: re.NewContentAddressableStorageClient(conn)}
}

const inputBatchEntries = 128
const inputBatchBytes = 1 << 20
const inputBatchFileBytes = 64 << 10

var errBatchUnsupported = errors.New("CAS batch reads unsupported")

// MaxSeed bounds the encoded blobs the gateway may prefetch for one action.
const MaxSeed = 512 << 10

// Seed adds blobs the gateway already read for this action. Only entries that
// match their digest are used; anything else is read from the CAS as usual.
func (c *CAS) Seed(encoded string) {
	b, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil || len(b) > MaxSeed {
		return
	}
	var seed re.BatchUpdateBlobsRequest
	if proto.Unmarshal(b, &seed) != nil {
		return
	}
	c.seeded = make(map[string][]byte, len(seed.Requests))
	for _, r := range seed.Requests {
		d := r.GetDigest()
		h := sha256.Sum256(r.Data)
		if ValidDigest(d) && int64(len(r.Data)) == d.SizeBytes && hex.EncodeToString(h[:]) == d.Hash {
			c.seeded[d.Hash] = r.Data
		}
	}
}

func (c *CAS) seededBlob(d *re.Digest) ([]byte, bool) {
	b, ok := c.seeded[d.Hash]
	return b, ok && int64(len(b)) == d.SizeBytes
}

// ReadBatch holds at most one bounded response in memory. Duplicate inputs are
// requested once, but charged per file, just like the streaming download path.
// Seeded blobs are served without a request.
func (c *CAS) ReadBatch(ctx context.Context, digests []*re.Digest) ([][]byte, error) {
	if len(digests) > inputBatchEntries {
		return nil, status.Error(codes.ResourceExhausted, "too many batch inputs")
	}
	var total int64
	unique := map[string]*re.Digest{}
	data := map[string][]byte{}
	request := &re.BatchReadBlobsRequest{InstanceName: c.Instance, DigestFunction: re.DigestFunction_SHA256}
	for _, d := range digests {
		if !ValidDigest(d) || d.SizeBytes > inputBatchFileBytes {
			return nil, status.Error(codes.InvalidArgument, "invalid small input digest")
		}
		total += d.SizeBytes
		if old, ok := unique[d.Hash]; ok {
			if old.SizeBytes != d.SizeBytes {
				return nil, status.Error(codes.InvalidArgument, "inconsistent input digest size")
			}
			continue
		}
		unique[d.Hash] = d
		if b, ok := c.seededBlob(d); ok {
			data[d.Hash] = b
		} else {
			request.Digests = append(request.Digests, d)
		}
	}
	if total > inputBatchBytes {
		return nil, status.Error(codes.ResourceExhausted, "input batch too large")
	}
	if len(request.Digests) > 0 && (c.Blobs == nil || c.noBatch.Load()) {
		return nil, errBatchUnsupported
	}
	if err := c.reserve(total); err != nil {
		return nil, err
	}
	if seeded := len(unique) - len(request.Digests); seeded > 0 {
		c.observeRead(casRead{rpc: "seeded", blobs: seeded})
	}
	if len(request.Digests) > 0 {
		gen, _, blobs := c.connection()
		missing, err := c.readBatch(ctx, blobs, request, unique, data, total)
		for attempt := 0; err == nil && missing != nil && c.retryMissing(ctx, gen, attempt); attempt++ {
			for _, d := range request.Digests {
				delete(data, d.Hash)
			}
			gen, _, blobs = c.connection()
			missing, err = c.readBatch(ctx, blobs, request, unique, data, total)
		}
		if err != nil {
			return nil, err
		}
		if missing != nil {
			return nil, missingBlob(status.Error(codes.NotFound, "missing"), missing)
		}
	}
	if len(data) != len(unique) {
		return nil, status.Error(codes.DataLoss, "incomplete batch response")
	}
	result := make([][]byte, len(digests))
	for i, d := range digests {
		result[i] = data[d.Hash]
	}
	return result, nil
}

// readBatch returns the first digest the CAS reported missing, or an error.
func (c *CAS) readBatch(ctx context.Context, blobs re.ContentAddressableStorageClient, request *re.BatchReadBlobsRequest, unique map[string]*re.Digest, data map[string][]byte, total int64) (*re.Digest, error) {
	// Identity only. Leave generous protobuf overhead below the worker's normal
	// metadata cap; a malformed peer cannot return an unbounded response.
	var p peer.Peer
	started := time.Now()
	response, err := blobs.BatchReadBlobs(ctx, request, grpc.MaxCallRecvMsgSize(2*inputBatchBytes), grpc.Peer(&p))
	var size int64
	for _, d := range request.Digests {
		size += d.SizeBytes
	}
	c.observeRead(casRead{rpc: "batch", blobs: len(request.Digests), bytes: size, took: time.Since(started), code: status.Code(err), peer: peerAddress(&p)})
	if status.Code(err) == codes.Unimplemented {
		c.noBatch.Store(true)
		c.mu.Lock()
		c.transferred -= total // No blob response; streaming will reserve instead.
		c.mu.Unlock()
		return nil, errBatchUnsupported
	}
	if err != nil {
		return nil, err
	}
	for _, item := range response.GetResponses() {
		d := item.GetDigest()
		if !ValidDigest(d) {
			return nil, status.Error(codes.DataLoss, "invalid batch response digest")
		}
		want, ok := unique[d.Hash]
		_, duplicate := data[d.Hash]
		if !ok || want.SizeBytes != d.SizeBytes || duplicate || item.Status == nil {
			return nil, status.Error(codes.DataLoss, "unexpected batch response")
		}
		if err := status.FromProto(item.Status).Err(); status.Code(err) == codes.NotFound {
			return d, nil
		} else if err != nil {
			return nil, err
		}
		h := sha256.Sum256(item.Data)
		if item.Compressor != re.Compressor_IDENTITY || int64(len(item.Data)) != d.SizeBytes || hex.EncodeToString(h[:]) != d.Hash {
			return nil, status.Error(codes.DataLoss, "batch CAS digest mismatch")
		}
		data[d.Hash] = item.Data
	}
	return nil, nil
}

func ValidDigest(d *re.Digest) bool {
	if d == nil || len(d.Hash) != 64 || strings.ToLower(d.Hash) != d.Hash || d.SizeBytes < 0 || d.SizeBytes > MaxBlob {
		return false
	}
	_, err := hex.DecodeString(d.Hash)
	return err == nil
}

func (c *CAS) reserve(n int64) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if n < 0 || n > MaxBlob || n > MaxTransfer-c.transferred {
		return status.Error(codes.ResourceExhausted, "action transfer budget exceeded")
	}
	c.transferred += n
	return nil
}

func (c *CAS) Read(ctx context.Context, d *re.Digest, out io.Writer) error {
	if !ValidDigest(d) {
		return status.Error(codes.InvalidArgument, "invalid SHA-256 digest")
	}
	if err := c.reserve(d.SizeBytes); err != nil {
		return err
	}
	if b, ok := c.seededBlob(d); ok {
		c.observeRead(casRead{rpc: "seeded", blobs: 1, bytes: d.SizeBytes})
		_, err := out.Write(b)
		return err
	}
	if f, ok := out.(rewindable); ok && c.Host != nil && !c.hostFailed.Load() {
		if c.readHost(ctx, d, f) == nil {
			return nil
		}
		// Read this and every later blob from the CAS.
		c.hostFailed.Store(true)
		if err := f.Truncate(0); err != nil {
			return err
		}
		if _, err := f.Seek(0, io.SeekStart); err != nil {
			return err
		}
	}
	gen, stream, _ := c.connection()
	written, err := c.readStream(ctx, stream, d, out)
	for attempt := 0; status.Code(err) == codes.NotFound && written == 0 && c.retryMissing(ctx, gen, attempt); attempt++ {
		gen, stream, _ = c.connection()
		written, err = c.readStream(ctx, stream, d, out)
	}
	return missingBlob(err, d)
}

// readStream reads one blob with ByteStream and returns how many bytes it
// wrote to out, so a caller retries only a read that wrote nothing.
func (c *CAS) readStream(ctx context.Context, stream bs.ByteStreamClient, d *re.Digest, out io.Writer) (int64, error) {
	var p peer.Peer
	started := time.Now()
	read := casRead{rpc: "stream", blobs: 1, bytes: d.SizeBytes}
	// Recorded however the read ends, including a stall the action's deadline
	// cuts short.
	defer func() {
		read.took = time.Since(started)
		read.peer = peerAddress(&p)
		c.observeRead(read)
	}()
	r, err := stream.Read(ctx, &bs.ReadRequest{ResourceName: fmt.Sprintf("%s/blobs/%s/%d", c.Instance, d.Hash, d.SizeBytes)}, grpc.Peer(&p))
	if err != nil {
		read.code = status.Code(err)
		return 0, err
	}
	h := sha256.New()
	w := io.MultiWriter(out, h)
	var size int64
	for {
		part, err := r.Recv()
		if read.firstByte == 0 {
			read.firstByte = time.Since(started)
		}
		if err == io.EOF {
			break
		}
		if err != nil {
			read.code = status.Code(err)
			return size, err
		}
		if size+int64(len(part.Data)) > d.SizeBytes {
			return size, status.Error(codes.DataLoss, "CAS blob exceeds digest size")
		}
		if _, err := w.Write(part.Data); err != nil {
			return size, err
		}
		size += int64(len(part.Data))
	}
	if size != d.SizeBytes || hex.EncodeToString(h.Sum(nil)) != d.Hash {
		return size, status.Error(codes.DataLoss, "CAS digest mismatch")
	}
	return size, nil
}

func missingBlob(err error, d *re.Digest) error {
	if status.Code(err) != codes.NotFound {
		return err
	}
	s, detailErr := status.New(codes.FailedPrecondition, "missing action input").WithDetails(&errdetails.PreconditionFailure{
		Violations: []*errdetails.PreconditionFailure_Violation{{Type: "MISSING", Subject: fmt.Sprintf("blobs/%s/%d", d.Hash, d.SizeBytes)}},
	})
	if detailErr != nil {
		return status.Error(codes.FailedPrecondition, "missing action input")
	}
	return s.Err()
}

type boundedBuffer struct{ data []byte }

func (b *boundedBuffer) Write(p []byte) (int, error) {
	if len(b.data)+len(p) > MaxMetadata {
		return 0, status.Error(codes.ResourceExhausted, "metadata too large")
	}
	b.data = append(b.data, p...)
	return len(p), nil
}

func (c *CAS) Message(ctx context.Context, d *re.Digest, m proto.Message) error {
	return c.Messages(ctx, []*re.Digest{d}, []proto.Message{m})
}

// Messages reads small protobufs with one unary batch call. Larger ones, or
// peers without BatchReadBlobs, use one ByteStream read each.
func (c *CAS) Messages(ctx context.Context, digests []*re.Digest, messages []proto.Message) error {
	batch := len(digests) <= inputBatchEntries
	var total int64
	for _, d := range digests {
		if !ValidDigest(d) || d.SizeBytes > MaxMetadata {
			return status.Error(codes.InvalidArgument, "invalid metadata digest")
		}
		total += d.SizeBytes
		batch = batch && d.SizeBytes <= inputBatchFileBytes
	}
	if batch && total <= inputBatchBytes {
		data, err := c.ReadBatch(ctx, digests)
		if err == nil {
			for i, b := range data {
				if err := proto.Unmarshal(b, messages[i]); err != nil {
					return status.Error(codes.InvalidArgument, "invalid CAS protobuf")
				}
			}
			return nil
		}
		if !errors.Is(err, errBatchUnsupported) {
			return err
		}
	}
	for i, d := range digests {
		var b boundedBuffer
		if err := c.Read(ctx, d, &b); err != nil {
			return err
		}
		if err := proto.Unmarshal(b.data, messages[i]); err != nil {
			return status.Error(codes.InvalidArgument, "invalid CAS protobuf")
		}
	}
	return nil
}

func (c *CAS) Write(ctx context.Context, r io.ReadSeeker) (*re.Digest, error) {
	if _, err := r.Seek(0, io.SeekStart); err != nil {
		return nil, err
	}
	h := sha256.New()
	n, err := io.Copy(h, io.LimitReader(r, MaxBlob+1))
	if err != nil {
		return nil, err
	}
	if err = c.reserve(n); err != nil {
		return nil, err
	}
	d := &re.Digest{Hash: hex.EncodeToString(h.Sum(nil)), SizeBytes: n}
	if _, err = r.Seek(0, io.SeekStart); err != nil {
		return nil, err
	}
	_, stream, _ := c.connection()
	w, err := stream.Write(ctx)
	if err != nil {
		return nil, err
	}
	// Each worker has a private VM, and each upload uses an independent stream.
	name := fmt.Sprintf("%s/uploads/%s/blobs/%s/%d", c.Instance, uploadID(), d.Hash, n)
	buf := make([]byte, 256<<10)
	var offset int64
	for {
		size, readErr := r.Read(buf)
		if readErr != nil && readErr != io.EOF {
			return nil, readErr
		}
		finish := offset+int64(size) == n
		if err = w.Send(&bs.WriteRequest{ResourceName: name, WriteOffset: offset, Data: buf[:size], FinishWrite: finish}); err != nil {
			return nil, err
		}
		offset += int64(size)
		if finish {
			break
		}
		if readErr == io.EOF {
			return nil, status.Error(codes.DataLoss, "output changed during upload")
		}
	}
	res, err := w.CloseAndRecv()
	if err != nil {
		return nil, err
	}
	if res.CommittedSize != n {
		return nil, status.Error(codes.DataLoss, "incomplete CAS upload")
	}
	return d, nil
}

func (c *CAS) WriteMessage(ctx context.Context, m proto.Message) (*re.Digest, error) {
	b, err := (proto.MarshalOptions{Deterministic: true}).Marshal(m)
	if err != nil {
		return nil, err
	}
	if len(b) > MaxMetadata {
		return nil, status.Error(codes.ResourceExhausted, "output metadata too large")
	}
	return c.Write(ctx, strings.NewReader(string(b)))
}

func uploadID() string { // UUIDs do not carry action or tenant information.
	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return hex.EncodeToString(b)
}
