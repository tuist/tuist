package executiongateway

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"io"
	"log"
	"net/http"
	"time"

	re "github.com/bazelbuild/remote-apis/build/bazel/remote/execution/v2"
	worker "github.com/tuist/tuist/infra/sandbox-image/internal/reapi"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/proto"
)

const (
	endpointTTL = 5 * time.Minute
	// The gateway reads from a cache in another datacenter, about 18 ms away,
	// and Kura walks the input tree level by level before it answers. A
	// prefetch that runs out of time costs the action this wait, a second read
	// of the action for its VM size and the VM's own reads of its inputs, so
	// the deadline covers the cache's slow reads instead of only its median.
	prefetchTimeout = 200 * time.Millisecond
	// Reading the action when the prefetch did not, for its VM size: the
	// delays between attempts (Gateway.ActionReadBudget bounds them all).
	actionReadBackoff    = 100 * time.Millisecond
	actionReadMaxBackoff = 5 * time.Second
	prefetchBytes        = 255 << 10
	prefetchFile         = 64 << 10
	prefetchPerBatch     = 128
	// The control plane accepts at most this much encoded input per action.
	prefetchEncoded = 349_528
	// Upper bound on one entry's protobuf framing around its data.
	prefetchEntry = 96
	// More directories than this cannot fit the byte budget anyway.
	prefetchTreeDirectories = 4096
	// Asks Kura to return an action's command, directories and files with it.
	actionInputsHeader = "x-tuist-action-inputs"
)

// The prefetch's total and per-blob budgets, as the header carries them.
var actionInputsLimits = fmt.Sprintf("%d,%d", prefetchBytes, prefetchFile)

func (g *Gateway) remember(account, project, url string, leases bool) {
	if url == "" {
		return
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	if len(g.endpoints) >= 4096 {
		clear(g.endpoints)
	}
	g.endpoints[account+"/"+project] = endpoint{url: url, expires: time.Now().Add(endpointTTL), leases: leases}
}

// setSized replaces the project's sized keys with the ones its last
// capability check listed.
func (g *Gateway) setSized(account, project string, keys []string) {
	set := make(map[string]bool, len(keys))
	for _, k := range keys {
		set[k] = true
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	if len(g.sized) >= 4096 {
		clear(g.sized)
	}
	g.sized[account+"/"+project] = set
}

// markSized adds a key the server will size up once it reads the action's
// record, such as one an OOM kill ended, until the next capability check.
func (g *Gateway) markSized(account, project, key string) {
	g.mu.Lock()
	defer g.mu.Unlock()
	set := g.sized[account+"/"+project]
	if set == nil {
		set = map[string]bool{}
		g.sized[account+"/"+project] = set
	}
	set[key] = true
}

// isSized reports whether the action runs in more than a default VM, so it
// must go through the server rather than on a leased default VM.
func (g *Gateway) isSized(account, project, key string) bool {
	if key == "" {
		return false
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	return g.sized[account+"/"+project][key]
}

func (g *Gateway) leasable(account, project string) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	e, ok := g.endpoints[account+"/"+project]
	return ok && e.leases && time.Now().Before(e.expires)
}

func (g *Gateway) endpoint(account, project string) string {
	g.mu.Lock()
	defer g.mu.Unlock()
	e, ok := g.endpoints[account+"/"+project]
	if !ok || time.Now().After(e.expires) {
		return ""
	}
	return e.url
}

// learnEndpoint asks the control plane for the project's cache endpoint when
// this gateway does not know it: clients check capabilities once per build,
// and a build can outlive endpointTTL.
func (g *Gateway) learnEndpoint(ctx context.Context, account, project, auth string) error {
	if g.endpoint(account, project) != "" {
		return nil
	}
	op, err := g.call(ctx, http.MethodGet, account, project, capabilitiesSuffix, auth, nil)
	if err != nil {
		return err
	}
	g.remember(account, project, op.CASEndpoint, op.Leases)
	g.setSized(account, project, op.SizedKeys)
	return nil
}

// memory returns the VM memory the action asks for, and whether it asks with
// tuist-memory-gb rather than taking the default, reading the action when
// the prefetch did not. Running an action in a smaller VM than it asked for
// only fails it, so the size must be read. A cache under load can take longer
// than any one attempt, and Bazel fails the build after a few quick retries of
// the call, so a slow or failed read is retried here with backoff for up to
// ActionReadBudget before the call fails. A missing action runs at the default
// size, where the VM reports it missing and Bazel uploads it again.
func (g *Gateway) memory(parent context.Context, account, project, auth string, digest *re.Digest, action *re.Action) (int, bool, *re.Action, error) {
	if action == nil {
		url := g.endpoint(account, project)
		if url == "" {
			return worker.DefaultMemoryGB, false, nil, nil
		}
		conn, err := g.conn(url)
		if err != nil {
			return 0, false, nil, err
		}
		ctx, cancel := context.WithTimeout(parent, g.ActionReadBudget)
		defer cancel()
		ctx = metadata.NewOutgoingContext(ctx, metadata.Pairs("authorization", auth, "x-tuist-account-handle", account))
		cas := re.NewContentAddressableStorageClient(conn)
		for delay := actionReadBackoff; ; delay = min(2*delay, actionReadMaxBackoff) {
			response, err := cas.BatchReadBlobs(ctx, &re.BatchReadBlobsRequest{InstanceName: project, Digests: []*re.Digest{digest}, DigestFunction: re.DigestFunction_SHA256})
			if err == nil && len(response.Responses) == 1 {
				if response.Responses[0].GetStatus().GetCode() == int32(codes.NotFound) {
					return worker.DefaultMemoryGB, false, nil, nil
				}
				if matches(response.Responses[0], digest) {
					action = &re.Action{}
					if proto.Unmarshal(response.Responses[0].Data, action) != nil {
						return 0, false, nil, status.Error(codes.InvalidArgument, "invalid action")
					}
					break
				}
				err = status.Errorf(codes.Code(response.Responses[0].GetStatus().GetCode()), "unusable blob: %s", response.Responses[0].GetStatus().GetMessage())
			}
			select {
			case <-ctx.Done():
				// The client only learns that the read failed; why (a cache
				// this host cannot reach, a refusal) is for the operator.
				log.Printf("reading the action failed: project=%s/%s endpoint=%s error=%v", account, project, url, err)
				return 0, false, nil, status.Error(codes.Unavailable, "reading the action")
			case <-time.After(delay):
			}
		}
	}
	memory, explicit, err := worker.MemoryGB(action.Platform)
	return memory, explicit, action, err
}

// prefetch reads the action, its command and its input tree's directories and
// small files with the client's credential, one to a few round trips from here
// instead of one per blob from inside a fresh VM. The VM verifies every blob
// against its digest. It is best-effort: it stops at the byte budget, and any
// failure leaves the VM to read from the cache itself. It also returns the
// action when it read it.
func (g *Gateway) prefetch(parent context.Context, account, project, auth string, action *re.Digest) (encoded string, parsed *re.Action) {
	started := time.Now()
	// failure is what a prefetch that seeded nothing is counted as: the
	// deadline, a missing action, or any other failure.
	result, failure := "skipped", "failed"
	defer func() {
		if encoded == "" && result != "skipped" {
			result = failure
		}
		g.metrics.prefetches.WithLabelValues(result).Inc()
		g.metrics.prefetchDuration.WithLabelValues(result).Observe(time.Since(started).Seconds())
	}()
	url := g.endpoint(account, project)
	if url == "" {
		return "", nil
	}
	result = "failed"
	conn, err := g.conn(url)
	if err != nil {
		return "", nil
	}
	ctx, cancel := context.WithTimeout(parent, prefetchTimeout)
	defer cancel()
	ctx = metadata.NewOutgoingContext(ctx, metadata.Pairs("authorization", auth, "x-tuist-account-handle", account))
	cas := re.NewContentAddressableStorageClient(conn)
	seed := &re.BatchUpdateBlobsRequest{}
	seen := map[string]bool{}
	directories := map[string]bool{}
	size := 0
	read := func(digests []*re.Digest) ([][]byte, bool) {
		out := make([][]byte, 0, len(digests))
		for start := 0; start < len(digests); start += prefetchPerBatch {
			batch := digests[start:min(start+prefetchPerBatch, len(digests))]
			response, err := cas.BatchReadBlobs(ctx, &re.BatchReadBlobsRequest{InstanceName: project, Digests: batch, DigestFunction: re.DigestFunction_SHA256})
			if err != nil || len(response.Responses) != len(batch) {
				return nil, false
			}
			for i, item := range response.Responses {
				if !matches(item, batch[i]) {
					return nil, false
				}
				out = append(out, item.Data)
				seed.Requests = append(seed.Requests, &re.BatchUpdateBlobsRequest_Request{Digest: batch[i], Data: item.Data})
			}
		}
		return out, true
	}
	// Queues digests that fit the budget and were not read already.
	take := func(queue []*re.Digest, d *re.Digest, limit int64) []*re.Digest {
		if !worker.ValidDigest(d) || d.SizeBytes > limit || seen[d.Hash] || size+int(d.SizeBytes)+prefetchEntry > prefetchBytes {
			return queue
		}
		seen[d.Hash] = true
		size += int(d.SizeBytes) + prefetchEntry
		return append(queue, d)
	}
	encode := func() string {
		if len(seed.Requests) == 0 {
			return ""
		}
		b, err := proto.Marshal(seed)
		if err != nil || base64.StdEncoding.EncodedLen(len(b)) > prefetchEncoded {
			return ""
		}
		return base64.StdEncoding.EncodeToString(b)
	}
	// Kura answers the header with the action's inputs after the action; each
	// is kept when it fits the budget and its bytes match its digest. Any other
	// cache returns the action alone, and the tree is read below.
	first := take(nil, action, prefetchFile)
	if len(first) == 0 {
		return "", nil
	}
	response, err := cas.BatchReadBlobs(metadata.AppendToOutgoingContext(ctx, actionInputsHeader, actionInputsLimits), &re.BatchReadBlobsRequest{InstanceName: project, Digests: first, DigestFunction: re.DigestFunction_SHA256})
	var a re.Action
	if err != nil || len(response.Responses) == 0 || !matches(response.Responses[0], action) || proto.Unmarshal(response.Responses[0].Data, &a) != nil {
		switch {
		case status.Code(err) == codes.DeadlineExceeded:
			failure = "timeout"
		case err == nil && len(response.Responses) > 0 && response.Responses[0].GetStatus().GetCode() == int32(codes.NotFound):
			failure = "missing"
		}
		return "", nil
	}
	seed.Requests = append(seed.Requests, &re.BatchUpdateBlobsRequest_Request{Digest: action, Data: response.Responses[0].Data})
	// Kura spends the budget on each level's files before its directories. A
	// macOS VM keeps its project's files (executor/blobs.go) but reads every
	// directory left out one level per round trip, so its actions are seeded
	// with the command and directories first, from GetTree when Kura's answer
	// lacks some.
	darwin, _ := worker.DarwinPlatform(a.Platform)
	if inputs := response.Responses[1:]; len(inputs) > 0 {
		have := make(map[string][]byte, len(inputs))
		var digests []*re.Digest
		for _, item := range inputs {
			if matches(item, item.GetDigest()) {
				have[item.Digest.Hash] = item.Data
				digests = append(digests, item.Digest)
			}
		}
		// Seeds what fits of a queue from the answer and returns the rest.
		put := func(queue []*re.Digest) (rest []*re.Digest) {
			for _, d := range queue {
				if data, ok := have[d.Hash]; ok {
					seed.Requests = append(seed.Requests, &re.BatchUpdateBlobsRequest_Request{Digest: d, Data: data})
				} else {
					rest = append(rest, d)
				}
			}
			return rest
		}
		result = "inputs"
		if darwin {
			if _, ok := have[a.CommandDigest.GetHash()]; ok {
				put(take(nil, a.CommandDigest, prefetchFile))
			}
			directories, whole := heldTree(have, a.InputRootDigest)
			if !whole && g.treeSupported(url) {
				if dirs := g.readTree(ctx, cas, project, url, a.InputRootDigest); dirs != nil {
					read(put(seedTree(dirs, a.InputRootDigest, seed, take)))
					result = "tree"
					return encode(), &a
				}
			}
			for _, d := range directories {
				put(take(nil, d, prefetchFile))
			}
		}
		for _, d := range digests {
			put(take(nil, d, prefetchFile))
		}
		return encode(), &a
	}
	if worker.ValidDigest(a.InputRootDigest) && g.treeSupported(url) {
		// The whole input tree in one call, beside the command.
		tree := make(chan []*re.Directory, 1)
		go func() { tree <- g.readTree(ctx, cas, project, url, a.InputRootDigest) }()
		_, commandRead := read(take(nil, a.CommandDigest, prefetchFile))
		if dirs := <-tree; dirs != nil {
			if commandRead {
				read(seedTree(dirs, a.InputRootDigest, seed, take))
			}
			result = "tree"
			return encode(), &a
		}
	}
	result = "walk"
	next := take(take(nil, a.CommandDigest, prefetchFile), a.InputRootDigest, prefetchFile)
	if worker.ValidDigest(a.InputRootDigest) {
		directories[a.InputRootDigest.Hash] = true
	}
	// Each round reads one level of directories with the files beside them.
	for len(next) > 0 {
		blobs, ok := read(next)
		if !ok {
			return encode(), &a
		}
		var queue []*re.Digest
		for i, d := range next {
			if !directories[d.Hash] {
				continue
			}
			var dir re.Directory
			if proto.Unmarshal(blobs[i], &dir) != nil {
				continue
			}
			for _, f := range dir.Files {
				queue = take(queue, f.Digest, prefetchFile)
			}
			for _, child := range dir.Directories {
				if worker.ValidDigest(child.Digest) {
					directories[child.Digest.Hash] = true
				}
				queue = take(queue, child.Digest, prefetchFile)
			}
		}
		next = queue
	}
	return encode(), &a
}

// heldTree returns the directories under root that have holds, top down, and
// whether those are all of them.
func heldTree(have map[string][]byte, root *re.Digest) (held []*re.Digest, whole bool) {
	whole = true
	seen := map[string]bool{root.GetHash(): true}
	for next := []*re.Digest{root}; len(next) > 0; next = next[1:] {
		b, ok := have[next[0].GetHash()]
		var dir re.Directory
		if !ok || proto.Unmarshal(b, &dir) != nil {
			whole = false
			continue
		}
		held = append(held, next[0])
		for _, child := range dir.Directories {
			if h := child.GetDigest().GetHash(); !seen[h] {
				seen[h] = true
				next = append(next, child.Digest)
			}
		}
	}
	return held, whole
}

// seedTree seeds the directories GetTree returned that the tree references by
// digest and returns the files to read beside them. GetTree returns decoded
// directories, so each is encoded again and kept only when that encoding
// matches a referenced digest; the VM reads any other directory itself. All
// directories come before any file, so files never push a directory out of the
// budget: a missing one costs the VM a round trip per level.
func seedTree(dirs []*re.Directory, root *re.Digest, seed *re.BatchUpdateBlobsRequest, take func([]*re.Digest, *re.Digest, int64) []*re.Digest) []*re.Digest {
	referenced := map[string]int64{root.Hash: root.SizeBytes}
	for _, dir := range dirs {
		for _, child := range dir.Directories {
			if worker.ValidDigest(child.Digest) {
				referenced[child.Digest.Hash] = child.Digest.SizeBytes
			}
		}
	}
	var kept []*re.Directory
	for _, dir := range dirs {
		b, err := proto.MarshalOptions{Deterministic: true}.Marshal(dir)
		if err != nil {
			continue
		}
		h := sha256.Sum256(b)
		d := &re.Digest{Hash: hex.EncodeToString(h[:]), SizeBytes: int64(len(b))}
		if size, ok := referenced[d.Hash]; !ok || size != d.SizeBytes || len(take(nil, d, prefetchFile)) == 0 {
			continue
		}
		seed.Requests = append(seed.Requests, &re.BatchUpdateBlobsRequest_Request{Digest: d, Data: b})
		kept = append(kept, dir)
	}
	var files []*re.Digest
	for _, dir := range kept {
		for _, f := range dir.Files {
			files = take(files, f.Digest, prefetchFile)
		}
	}
	return files
}

// readTree returns the directories under root, or nil when GetTree failed or
// returned more than a prefetch can use. A cache that does not implement
// GetTree is not asked again.
func (g *Gateway) readTree(ctx context.Context, cas re.ContentAddressableStorageClient, project, url string, root *re.Digest) []*re.Directory {
	stream, err := cas.GetTree(ctx, &re.GetTreeRequest{InstanceName: project, RootDigest: root, DigestFunction: re.DigestFunction_SHA256})
	var dirs []*re.Directory
	for err == nil {
		var page *re.GetTreeResponse
		if page, err = stream.Recv(); err == nil {
			dirs = append(dirs, page.Directories...)
			if len(dirs) > prefetchTreeDirectories {
				return nil
			}
		}
	}
	if err == io.EOF {
		return dirs
	}
	if status.Code(err) == codes.Unimplemented {
		g.mu.Lock()
		g.noTree[url] = true
		g.mu.Unlock()
	}
	return nil
}

func (g *Gateway) treeSupported(url string) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	return !g.noTree[url]
}

// matches reports whether a read item holds d's bytes.
func matches(item *re.BatchReadBlobsResponse_Response, d *re.Digest) bool {
	h := sha256.Sum256(item.GetData())
	return item.GetStatus().GetCode() == 0 && worker.ValidDigest(d) && item.GetDigest().GetHash() == d.Hash &&
		int64(len(item.GetData())) == d.SizeBytes && hex.EncodeToString(h[:]) == d.Hash
}
