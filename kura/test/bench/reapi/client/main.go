package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"math/rand"
	"net/http"
	"os"
	"sort"
	"sync"
	"sync/atomic"
	"time"

	reapi "github.com/bazelbuild/remote-apis/build/bazel/remote/execution/v2"
	"google.golang.org/genproto/googleapis/bytestream"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

type Manifest struct {
	Blobs   []*reapi.Digest `json:"blobs"`
	Actions []*reapi.Digest `json:"actions"`
	Missing []*reapi.Digest `json:"missing"`
}

func runAuthMock(addr string) {
	mux := http.NewServeMux()
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if r.URL.Path == "/api/auth/introspect" || r.URL.Path == "/oauth/introspect" {
			_, _ = w.Write([]byte(`{"active":true,"exp":4102444800,"cache_grants":{"account_read":["bench"],"account_write":["bench"],"project_read":["bench/ios"],"project_write":["bench/ios"]}}`))
			return
		}
		_, _ = w.Write([]byte(`{"account_handle":"bench","cache_grants":{"account_read":["bench"],"account_write":["bench"],"project_read":["bench/ios"],"project_write":["bench/ios"]},"read":["bench/ios"],"write":["bench/ios"]}`))
	})
	if err := http.ListenAndServe(addr, mux); err != nil {
		fmt.Fprintf(os.Stderr, "auth mock failed: %v\n", err)
		os.Exit(1)
	}
}

// makeBuildArtifact generates a deterministic synthetic blob whose ZSTD
// compressibility (~3x) approximates real compiled build artifacts (.o,
// .swiftmodule, IR, and metadata tables): structured repeating symbol/table
// segments followed by a compact high-entropy tail.
func makeBuildArtifact(rng *rand.Rand, size int, idx int) []byte {
	buf := make([]byte, size)
	structured := (size * 4) / 5
	// Build a small dictionary of symbol-like patterns unique per blob.
	var dict [4][64]byte
	for d := range dict {
		base := fmt.Sprintf("_$s5Tuist%04d_sym%d_section_table_entry_%08x_", idx, d, rng.Uint32())
		copy(dict[d][:], base)
		for k := len(base); k < len(dict[d]); k++ {
			dict[d][k] = byte((idx + d*17 + k) & 0xff)
		}
	}
	for off := 0; off < structured; off += 64 {
		pat := &dict[rng.Intn(len(dict))]
		n := copy(buf[off:structured], pat[:])
		if n >= 8 && (off&255) == 0 {
			buf[off+n-1] = byte(off >> 8)
		}
	}
	for i := structured; i < size; i++ {
		buf[i] = byte(rng.Intn(256))
	}
	return buf
}

func digestOf(b []byte) *reapi.Digest {
	h := sha256.Sum256(b)
	return &reapi.Digest{Hash: hex.EncodeToString(h[:]), SizeBytes: int64(len(b))}
}

func percentile(sorted []float64, q float64) float64 {
	if len(sorted) == 0 {
		return 0
	}
	idx := int(float64(len(sorted)-1) * q)
	return sorted[idx]
}

func main() {
	authMock := flag.String("auth-mock", "", "run local HTTP auth mock on addr (e.g. 127.0.0.1:18080)")
	addr := flag.String("addr", "127.0.0.1:8081", "Kura gRPC address")
	mode := flag.String("mode", "mixed", "workload: mixed, replay, read, read-zstd, gar, gar-miss, fmb, batch-id, batch-zstd, cap")
	connsN := flag.Int("conns", 4, "gRPC client connections")
	conc := flag.Int("c", 16, "concurrent worker goroutines")
	dur := flag.Duration("d", 6*time.Second, "measurement duration (ignored in replay mode)")
	replayOps := flag.Int("ops", 20000, "total operations in replay mode (split evenly across workers)")
	warmup := flag.Duration("warmup", 500*time.Millisecond, "warmup duration before sampling")
	seedOnly := flag.Bool("seed-only", false, "seed corpus and exit")
	skipSeed := flag.Bool("skip-seed", false, "load corpus digests from -manifest instead of seeding")
	manifestPath := flag.String("manifest", "/tmp/kura-reapi-bench-manifest.json", "seed manifest path")
	nBlobs := flag.Int("blobs", 2000, "number of CAS blobs to seed")
	nActions := flag.Int("actions", 400, "number of ActionCache entries to seed")
	outputsPerAction := flag.Int("outputs-per-action", 10, "output files per seeded ActionResult")
	useAuth := flag.Bool("auth", true, "send Bearer token header")
	instanceName := flag.String("instance", "ios", "REAPI instance_name")
	flag.Parse()

	if *authMock != "" {
		runAuthMock(*authMock)
		return
	}

	conns := make([]*grpc.ClientConn, *connsN)
	for i := range conns {
		c, err := grpc.NewClient(
			*addr,
			grpc.WithTransportCredentials(insecure.NewCredentials()),
			grpc.WithDefaultCallOptions(
				grpc.MaxCallRecvMsgSize(32<<20),
				grpc.MaxCallSendMsgSize(32<<20),
			),
		)
		if err != nil {
			panic(err)
		}
		conns[i] = c
		defer c.Close()
	}

	mkCtx := func() context.Context {
		ctx := context.Background()
		if *useAuth {
			ctx = metadata.NewOutgoingContext(ctx, metadata.Pairs("authorization", "Bearer bench-token-0123456789"))
		}
		return ctx
	}

	var m Manifest
	if !*skipSeed {
		rng := rand.New(rand.NewSource(42))
		sizes := []int{512, 2048, 8192, 32768, 98304, 262144}
		cas := reapi.NewContentAddressableStorageClient(conns[0])
		ac := reapi.NewActionCacheClient(conns[0])
		var batch []*reapi.BatchUpdateBlobsRequest_Request
		batchBytes := 0
		flush := func() {
			if len(batch) == 0 {
				return
			}
			_, err := cas.BatchUpdateBlobs(mkCtx(), &reapi.BatchUpdateBlobsRequest{
				InstanceName: *instanceName,
				Requests:     batch,
			})
			if err != nil {
				panic(err)
			}
			batch = nil
			batchBytes = 0
		}
		totalSeedBytes := int64(0)
		for i := 0; i < *nBlobs; i++ {
			b := makeBuildArtifact(rng, sizes[i%len(sizes)], i)
			d := digestOf(b)
			m.Blobs = append(m.Blobs, d)
			totalSeedBytes += int64(len(b))
			if batchBytes+len(b) > 2<<20 || len(batch) >= 32 {
				flush()
			}
			batch = append(batch, &reapi.BatchUpdateBlobsRequest_Request{Digest: d, Data: b})
			batchBytes += len(b)
		}
		flush()
		for i := 0; i < *nActions; i++ {
			ad := digestOf([]byte(fmt.Sprintf("action-%d", i)))
			m.Actions = append(m.Actions, ad)
			ar := &reapi.ActionResult{}
			for j := 0; j < *outputsPerAction; j++ {
				bd := m.Blobs[(i*(*outputsPerAction)+j)%len(m.Blobs)]
				ar.OutputFiles = append(ar.OutputFiles, &reapi.OutputFile{
					Path:   fmt.Sprintf("out/file_%d.o", j),
					Digest: bd,
				})
			}
			_, err := ac.UpdateActionResult(mkCtx(), &reapi.UpdateActionResultRequest{
				InstanceName: *instanceName,
				ActionDigest: ad,
				ActionResult: ar,
			})
			if err != nil {
				panic(err)
			}
		}
		for i := 0; i < 400; i++ {
			m.Missing = append(m.Missing, digestOf([]byte(fmt.Sprintf("missing-%d", i))))
		}
		raw, err := json.Marshal(&m)
		if err != nil {
			panic(err)
		}
		if err := os.WriteFile(*manifestPath, raw, 0o644); err != nil {
			panic(err)
		}
		if *seedOnly {
			fmt.Printf("seeded blobs=%d bytes_mb=%.1f actions=%d outputs_per_action=%d\n",
				len(m.Blobs), float64(totalSeedBytes)/(1024*1024), len(m.Actions), *outputsPerAction)
			return
		}
	} else {
		raw, err := os.ReadFile(*manifestPath)
		if err != nil {
			panic(err)
		}
		if err := json.Unmarshal(raw, &m); err != nil {
			panic(err)
		}
	}

	var mu sync.Mutex
	byRPC := map[string][]float64{}
	var payloadBytes atomic.Int64

	warmupEnd := time.Now().Add(*warmup)
	measureEnd := warmupEnd.Add(*dur)
	var measureStart time.Time
	var measureDone time.Time
	var wg sync.WaitGroup
	var startBarrier sync.WaitGroup
	startBarrier.Add(*conc)
	startRelease := make(chan struct{})

	// Realistic Bazel warm-build REAPI mix (weighted after typical build traffic):
	// 35% ByteStream.Read (identity + ZSTD), 25% GetActionResult OK,
	// 10% GetActionResult miss, 15% FindMissingBlobs, 14% BatchReadBlobs (identity + ZSTD),
	// 1% GetCapabilities.
	replaySchedule := []string{
		"READ", "READ", "READ", "READ",
		"READ_ZSTD", "READ_ZSTD", "READ_ZSTD",
		"GET_ACTION_RESULT_OK", "GET_ACTION_RESULT_OK", "GET_ACTION_RESULT_OK", "GET_ACTION_RESULT_OK", "GET_ACTION_RESULT_OK",
		"GET_ACTION_RESULT_NOT_FOUND", "GET_ACTION_RESULT_NOT_FOUND",
		"FIND_MISSING_BLOBS", "FIND_MISSING_BLOBS", "FIND_MISSING_BLOBS",
		"BATCH_READ_IDENTITY", "BATCH_READ_ZSTD",
		"GET_CAPABILITIES",
	}

	for w := 0; w < *conc; w++ {
		wg.Add(1)
		go func(id int) {
			defer wg.Done()
			conn := conns[id%len(conns)]
			cas := reapi.NewContentAddressableStorageClient(conn)
			ac := reapi.NewActionCacheClient(conn)
			bs := bytestream.NewByteStreamClient(conn)
			capc := reapi.NewCapabilitiesClient(conn)
			rng := rand.New(rand.NewSource(int64(1000 + id)))
			local := map[string][]float64{}
			baseCtx := mkCtx()

			doRPC := func(kind string, record bool) {
				t0 := time.Now()
				var ttfbMs float64
				hasTTFB := false
				var rxBytes int64

				switch kind {
				case "READ":
					d := m.Blobs[rng.Intn(len(m.Blobs))]
					st, err := bs.Read(baseCtx, &bytestream.ReadRequest{
						ResourceName: fmt.Sprintf("%s/blobs/%s/%d", *instanceName, d.Hash, d.SizeBytes),
					})
					if err != nil {
						panic(err)
					}
					for {
						msg, err := st.Recv()
						if err == io.EOF {
							break
						}
						if err != nil {
							panic(err)
						}
						if !hasTTFB {
							ttfbMs = float64(time.Since(t0).Nanoseconds()) / 1e6
							hasTTFB = true
						}
						rxBytes += int64(len(msg.Data))
					}
				case "READ_ZSTD":
					d := m.Blobs[rng.Intn(len(m.Blobs))]
					st, err := bs.Read(baseCtx, &bytestream.ReadRequest{
						ResourceName: fmt.Sprintf("%s/compressed-blobs/zstd/%s/%d", *instanceName, d.Hash, d.SizeBytes),
					})
					if err != nil {
						panic(err)
					}
					for {
						msg, err := st.Recv()
						if err == io.EOF {
							break
						}
						if err != nil {
							panic(err)
						}
						if !hasTTFB {
							ttfbMs = float64(time.Since(t0).Nanoseconds()) / 1e6
							hasTTFB = true
						}
						rxBytes += int64(len(msg.Data))
					}
				case "GET_ACTION_RESULT_OK":
					d := m.Actions[rng.Intn(len(m.Actions))]
					if _, err := ac.GetActionResult(baseCtx, &reapi.GetActionResultRequest{
						InstanceName: *instanceName,
						ActionDigest: d,
					}); err != nil {
						panic(err)
					}
				case "GET_ACTION_RESULT_NOT_FOUND":
					d := m.Missing[rng.Intn(len(m.Missing))]
					_, err := ac.GetActionResult(baseCtx, &reapi.GetActionResultRequest{
						InstanceName: *instanceName,
						ActionDigest: d,
					})
					if status.Code(err) != codes.NotFound {
						panic(fmt.Errorf("expected NotFound, got %v", err))
					}
				case "FIND_MISSING_BLOBS":
					digs := make([]*reapi.Digest, 50)
					for i := 0; i < 40; i++ {
						digs[i] = m.Blobs[rng.Intn(len(m.Blobs))]
					}
					for i := 40; i < 50; i++ {
						digs[i] = m.Missing[rng.Intn(len(m.Missing))]
					}
					if _, err := cas.FindMissingBlobs(baseCtx, &reapi.FindMissingBlobsRequest{
						InstanceName: *instanceName,
						BlobDigests:  digs,
					}); err != nil {
						panic(err)
					}
				case "BATCH_READ_IDENTITY":
					digs := make([]*reapi.Digest, 8)
					for i := 0; i < 8; i++ {
						digs[i] = m.Blobs[rng.Intn(len(m.Blobs))]
					}
					resp, err := cas.BatchReadBlobs(baseCtx, &reapi.BatchReadBlobsRequest{
						InstanceName: *instanceName,
						Digests:      digs,
					})
					if err != nil {
						panic(err)
					}
					for _, r := range resp.Responses {
						rxBytes += int64(len(r.Data))
					}
				case "BATCH_READ_ZSTD":
					digs := make([]*reapi.Digest, 8)
					for i := 0; i < 8; i++ {
						digs[i] = m.Blobs[rng.Intn(len(m.Blobs))]
					}
					resp, err := cas.BatchReadBlobs(baseCtx, &reapi.BatchReadBlobsRequest{
						InstanceName:          *instanceName,
						Digests:               digs,
						AcceptableCompressors: []reapi.Compressor_Value{reapi.Compressor_ZSTD},
					})
					if err != nil {
						panic(err)
					}
					for _, r := range resp.Responses {
						rxBytes += int64(len(r.Data))
					}
				case "GET_CAPABILITIES":
					if _, err := capc.GetCapabilities(baseCtx, &reapi.GetCapabilitiesRequest{
						InstanceName: *instanceName,
					}); err != nil {
						panic(err)
					}
				}
				if !record {
					return
				}
				ms := float64(time.Since(t0).Nanoseconds()) / 1e6
				local[kind] = append(local[kind], ms)
				if hasTTFB {
					local[kind+"_TTFB"] = append(local[kind+"_TTFB"], ttfbMs)
				}
				if rxBytes > 0 {
					payloadBytes.Add(rxBytes)
				}
			}

			if *mode == "replay" {
				// Short warmup so connections and caches are hot before timed replay.
				for i := 0; i < 40; i++ {
					doRPC(replaySchedule[i%len(replaySchedule)], false)
				}
				// Reset RNG to deterministic seed for exact identical replay sequence.
				rng = rand.New(rand.NewSource(int64(5000 + id)))
				startBarrier.Done()
				<-startRelease
				perWorker := *replayOps / *conc
				if id < (*replayOps % *conc) {
					perWorker++
				}
				for i := 0; i < perWorker; i++ {
					doRPC(replaySchedule[rng.Intn(len(replaySchedule))], true)
				}
			} else {
				mixedKinds := []string{
					"READ", "READ_ZSTD", "GET_ACTION_RESULT_OK", "GET_ACTION_RESULT_NOT_FOUND",
					"FIND_MISSING_BLOBS", "BATCH_READ_IDENTITY", "BATCH_READ_ZSTD",
				}
				for {
					now := time.Now()
					if !now.Before(measureEnd) {
						break
					}
					record := !now.Before(warmupEnd)
					switch *mode {
					case "mixed":
						if rng.Intn(71) == 0 {
							doRPC("GET_CAPABILITIES", record)
						} else {
							doRPC(mixedKinds[rng.Intn(len(mixedKinds))], record)
						}
					case "gar":
						doRPC("GET_ACTION_RESULT_OK", record)
					case "gar-miss":
						doRPC("GET_ACTION_RESULT_NOT_FOUND", record)
					case "batch-zstd":
						doRPC("BATCH_READ_ZSTD", record)
					case "batch-id":
						doRPC("BATCH_READ_IDENTITY", record)
					case "fmb":
						doRPC("FIND_MISSING_BLOBS", record)
					case "read":
						doRPC("READ", record)
					case "read-zstd":
						doRPC("READ_ZSTD", record)
					case "cap":
						doRPC("GET_CAPABILITIES", record)
					default:
						panic("unknown mode: " + *mode)
					}
				}
			}
			mu.Lock()
			for k, v := range local {
				byRPC[k] = append(byRPC[k], v...)
			}
			mu.Unlock()
		}(w)
	}
	if *mode == "replay" {
		startBarrier.Wait()
		measureStart = time.Now()
		close(startRelease)
	}
	wg.Wait()
	if *mode == "replay" {
		measureDone = time.Now()
	}

	elapsed := dur.Seconds()
	if *mode == "replay" {
		elapsed = measureDone.Sub(measureStart).Seconds()
	}
	total := 0
	for k, v := range byRPC {
		if k == "READ_TTFB" || k == "READ_ZSTD_TTFB" {
			continue
		}
		total += len(v)
	}
	rxMB := float64(payloadBytes.Load()) / (1024 * 1024)
	fmt.Printf("total=%d elapsed=%.2fs rps=%.1f payload_mb=%.1f throughput_mb_s=%.1f\n",
		total, elapsed, float64(total)/elapsed, rxMB, rxMB/elapsed)
	fmt.Printf("%-29s %8s %8s %8s %8s %8s\n", "rpc", "n", "mean_ms", "p50_ms", "p90_ms", "p99_ms")
	order := []string{
		"READ_TTFB", "READ",
		"READ_ZSTD_TTFB", "READ_ZSTD",
		"GET_ACTION_RESULT_OK", "GET_ACTION_RESULT_NOT_FOUND",
		"FIND_MISSING_BLOBS",
		"BATCH_READ_IDENTITY", "BATCH_READ_ZSTD",
		"GET_CAPABILITIES",
	}
	for _, k := range order {
		v := byRPC[k]
		if len(v) == 0 {
			continue
		}
		sort.Float64s(v)
		sum := 0.0
		for _, x := range v {
			sum += x
		}
		fmt.Printf("%-29s %8d %8.3f %8.3f %8.3f %8.3f\n",
			k, len(v), sum/float64(len(v)), percentile(v, 0.50), percentile(v, 0.90), percentile(v, 0.99))
	}
}
