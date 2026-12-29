package executiongateway

import (
	"bytes"
	"encoding/base64"
	"log"
	"net/http"
	"os"
	"strings"
	"testing"
	"time"

	re "github.com/bazelbuild/remote-apis/build/bazel/remote/execution/v2"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/testutil"
	dto "github.com/prometheus/client_model/go"
	rpc "google.golang.org/genproto/googleapis/rpc/status"
	"google.golang.org/grpc/codes"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/anypb"
	"google.golang.org/protobuf/types/known/structpb"
	"google.golang.org/protobuf/types/known/timestamppb"
)

func TestExecutionsAreCountedByPathAndStatus(t *testing.T) {
	lab := newDirectLab(t, http.StatusOK)
	auth := jwt(time.Now().Add(time.Hour))
	lab.capabilities(auth)
	lab.execute(auth)
	lab.awaitLease()
	lab.execute(auth)

	m := lab.gateway.metrics
	if server, leased := testutil.ToFloat64(m.executions.WithLabelValues("server", "OK")), testutil.ToFloat64(m.executions.WithLabelValues("lease", "OK")); server != 1 || leased != 1 {
		t.Fatalf("server executions %v, leased executions %v; want one each", server, leased)
	}
	if n := testutil.CollectAndCount(m.duration); n != 2 {
		t.Fatalf("%d duration series; want one per path", n)
	}
	if streams := testutil.ToFloat64(m.streams); streams != 0 {
		t.Fatalf("%v streams still counted after both finished", streams)
	}
}

// An executor that gives up at its session deadline answers a completed
// operation whose response alone carries DEADLINE_EXCEEDED, so the Execute call
// counts as OK; a command killed at its timeout still returns a result.
func TestActionsTheExecutorGaveUpOnAreCounted(t *testing.T) {
	for _, test := range []struct {
		name     string
		response *re.ExecuteResponse
		counted  float64
	}{
		{"deadline without a result", &re.ExecuteResponse{Status: &rpc.Status{Code: int32(codes.DeadlineExceeded), Message: "DeadlineExceeded"}}, 1},
		{"command timed out", &re.ExecuteResponse{Status: &rpc.Status{}, Result: &re.ActionResult{ExitCode: 124}}, 0},
		{"other failure without a result", &re.ExecuteResponse{Status: &rpc.Status{Code: int32(codes.Unavailable)}}, 0},
	} {
		t.Run(test.name, func(t *testing.T) {
			b, _ := proto.Marshal(test.response)
			g := New("https://control.example")
			client, _ := gatewayWith(t, g, func(*http.Request) (*http.Response, error) {
				return response(202, `{"id":"`+id+`","state":"completed","done":true,"response":"`+base64.StdEncoding.EncodeToString(b)+`"}`), nil
			})
			stream, err := client.Execute(authenticated(), &re.ExecuteRequest{InstanceName: "app", ActionDigest: &re.Digest{Hash: strings.Repeat("a", 64), SizeBytes: 5}})
			if err != nil {
				t.Fatal(err)
			}
			if finished, err := stream.Recv(); err != nil || !finished.Done {
				t.Fatalf("completion: %v %v", finished, err)
			}
			if n := testutil.ToFloat64(g.metrics.deadlines); n != test.counted {
				t.Fatalf("%v actions counted as given up; want %v", n, test.counted)
			}
		})
	}
}

func TestPrefetchesAreCountedByHowTheInputsWereRead(t *testing.T) {
	for _, test := range []struct {
		name  string
		store *blobStore
		// dropAction removes the action from the cache before the prefetch.
		dropAction bool
	}{
		{"inputs", &blobStore{blobs: map[string][]byte{}, tree: true, inputs: true}, false},
		{"tree", &blobStore{blobs: map[string][]byte{}, tree: true}, false},
		{"walk", &blobStore{blobs: map[string][]byte{}}, false},
		{"timeout", &blobStore{blobs: map[string][]byte{}, inputs: true, delay: time.Minute}, false},
		{"missing", &blobStore{blobs: map[string][]byte{}, inputs: true}, true},
		{"failed", &blobStore{blobs: map[string][]byte{}, inputs: true, fail: true}, false},
	} {
		t.Run(test.name, func(t *testing.T) {
			prefetch, digests, g := prefetchLab(t, test.store)
			if test.dropAction {
				delete(test.store.blobs, digests[0].Hash)
			}
			prefetch()
			if n := testutil.ToFloat64(g.metrics.prefetches.WithLabelValues(test.name)); n != 1 {
				t.Fatalf("%v prefetches counted as %s", n, test.name)
			}
			if n := testutil.CollectAndCount(g.metrics.prefetchDuration); n != 1 {
				t.Fatalf("%d prefetch duration series; want one, for %s", n, test.name)
			}
		})
	}
}

func TestExecutedActionPhasesAreAttributed(t *testing.T) {
	var out bytes.Buffer
	log.SetOutput(&out)
	defer log.SetOutput(os.Stderr)
	m := newMetrics(prometheus.NewRegistry())
	at := func(s float64) *timestamppb.Timestamp {
		return timestamppb.New(time.Unix(1_000, 0).Add(time.Duration(s * float64(time.Second))))
	}
	m.observePhases("acme/app", &re.ExecutedActionMetadata{
		QueuedTimestamp:                at(0),
		WorkerStartTimestamp:           at(2),
		InputFetchStartTimestamp:       at(2),
		InputFetchCompletedTimestamp:   at(172),
		ExecutionStartTimestamp:        at(172.5),
		ExecutionCompletedTimestamp:    at(176),
		OutputUploadStartTimestamp:     at(177),
		OutputUploadCompletedTimestamp: at(176), // reversed: skipped
	}, map[string]int64{"vm_preparing": 1500, "account_limit": 500})
	m.observePhases("acme/app", nil, nil)
	if got, want := strings.TrimSpace(out.String()), "waits=account_limit:500,vm_preparing:1500"; !strings.HasSuffix(got, want) {
		t.Fatalf("phase line %q; want it to end with %q", got, want)
	}
	if got := out.String(); !strings.Contains(got, "action phases: project=acme/app queued=2s") {
		t.Fatalf("phase line %q; want it to name the project first", got)
	}

	for phase, want := range map[string]float64{"queued": 2, "input_fetch": 170, "execution": 3.5} {
		var metric dto.Metric
		if err := m.phases.WithLabelValues(phase).(prometheus.Histogram).Write(&metric); err != nil {
			t.Fatal(err)
		}
		if got := metric.GetHistogram().GetSampleSum(); got != want || metric.GetHistogram().GetSampleCount() != 1 {
			t.Fatalf("%s: %d samples summing to %vs; want one of %vs", phase, metric.GetHistogram().GetSampleCount(), got, want)
		}
	}
	if n := testutil.CollectAndCount(m.phases); n != 3 {
		t.Fatalf("%d phase series; the reversed output upload must not be recorded", n)
	}

	// The executor's usage splits the execution into CPU and cold disk reads.
	out.Reset()
	usage, _ := structpb.NewStruct(map[string]any{"kind": "tuist.usage", "cpu_ms": 900, "wall_ms": 1200, "disk_read_ms": 280, "disk_read_bytes": 48 << 20, "major_faults": 3100})
	usageAny, _ := anypb.New(usage)
	m.observePhases("acme/app", &re.ExecutedActionMetadata{
		ExecutionStartTimestamp: at(0), ExecutionCompletedTimestamp: at(1.2), AuxiliaryMetadata: []*anypb.Any{usageAny},
	}, nil)
	if got, want := strings.TrimSpace(out.String()), "execution=1.2s cpu=900ms disk_read=280ms/48MiB major_faults=3100"; !strings.HasSuffix(got, want) {
		t.Fatalf("phase line %q; want it to end with %q", got, want)
	}
}

func TestPhaseLogIncludesCASReadsOnlyForSlowInputFetches(t *testing.T) {
	var out bytes.Buffer
	log.SetOutput(&out)
	defer log.SetOutput(os.Stderr)
	reads, _ := structpb.NewStruct(map[string]any{"kind": "tuist.cas_reads", "slowest": []any{map[string]any{"rpc": "stream", "ms": 160000}}})
	other, _ := structpb.NewStruct(map[string]any{"kind": "other"})
	readsAny, _ := anypb.New(reads)
	otherAny, _ := anypb.New(other)
	delete(reads.Fields, "kind")
	start := time.Unix(1_000, 0)
	for _, fetch := range []time.Duration{slowInputFetch - time.Millisecond, slowInputFetch} {
		out.Reset()
		newMetrics(prometheus.NewRegistry()).observePhases("acme/app", &re.ExecutedActionMetadata{
			InputFetchStartTimestamp: timestamppb.New(start), InputFetchCompletedTimestamp: timestamppb.New(start.Add(fetch)),
			AuxiliaryMetadata: []*anypb.Any{otherAny, readsAny},
		}, nil)
		line := strings.TrimSpace(out.String())
		_, suffix, logged := strings.Cut(line, " cas_reads=")
		if slow := fetch >= slowInputFetch; logged != slow {
			t.Fatalf("input fetch %v logged %q; want CAS reads only from %v", fetch, line, slowInputFetch)
		}
		if !logged {
			continue
		}
		var got structpb.Struct
		if protojson.Unmarshal([]byte(suffix), &got) != nil || !proto.Equal(&got, reads) {
			t.Fatalf("logged CAS reads %q; want %v", suffix, reads)
		}
	}
}
