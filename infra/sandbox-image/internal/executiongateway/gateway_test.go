package executiongateway

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	re "github.com/bazelbuild/remote-apis/build/bazel/remote/execution/v2"
	"github.com/prometheus/client_golang/prometheus/testutil"
	worker "github.com/tuist/tuist/infra/sandbox-image/internal/reapi"
	rpc "google.golang.org/genproto/googleapis/rpc/status"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
	"google.golang.org/grpc/test/bufconn"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/anypb"
	"google.golang.org/protobuf/types/known/structpb"
	"google.golang.org/protobuf/types/known/timestamppb"
)

type transport func(*http.Request) (*http.Response, error)

func (f transport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
func response(code int, body string) *http.Response {
	return &http.Response{StatusCode: code, Body: io.NopCloser(strings.NewReader(body)), Header: http.Header{}}
}

const id = "11111111-2222-3333-4444-555555555555"

// gateway serves a control plane that advertises no cache, so actions run at the
// default size without being read.
func gateway(t *testing.T, roundtrip transport) (re.ExecutionClient, re.CapabilitiesClient) {
	t.Helper()
	return gatewayWith(t, New("https://control.example"), func(r *http.Request) (*http.Response, error) {
		if strings.HasSuffix(r.URL.Path, "/capabilities") {
			return response(200, `{}`), nil
		}
		return roundtrip(r)
	})
}

// serveCache serves store as the gateway's cache.
func serveCache(t *testing.T, g *Gateway, store *blobStore) {
	t.Helper()
	l := bufconn.Listen(1 << 20)
	s := grpc.NewServer()
	re.RegisterContentAddressableStorageServer(s, store)
	go s.Serve(l)
	t.Cleanup(s.Stop)
	g.Dial = func(string) (*grpc.ClientConn, error) {
		return grpc.NewClient("passthrough:///cache", grpc.WithTransportCredentials(insecure.NewCredentials()), grpc.WithContextDialer(func(context.Context, string) (net.Conn, error) { return l.Dial() }))
	}
}

func gatewayWith(t *testing.T, g *Gateway, roundtrip transport) (re.ExecutionClient, re.CapabilitiesClient) {
	t.Helper()
	g.Client.Transport = roundtrip
	l := bufconn.Listen(1 << 20)
	s := grpc.NewServer()
	g.Register(s)
	go s.Serve(l)
	t.Cleanup(s.Stop)
	c, err := grpc.NewClient("passthrough:///gateway", grpc.WithTransportCredentials(insecure.NewCredentials()), grpc.WithContextDialer(func(context.Context, string) (net.Conn, error) { return l.Dial() }))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	return re.NewExecutionClient(c), re.NewCapabilitiesClient(c)
}
func authenticated() context.Context {
	return metadata.NewOutgoingContext(context.Background(), metadata.Pairs("authorization", "Bearer secret", "x-tuist-account-handle", "tuist"))
}

func TestExecuteAndReconnectAcrossGateways(t *testing.T) {
	started := timestamppb.New(time.UnixMicro(1793157000123956))
	b, _ := proto.Marshal(&re.ExecuteResponse{Result: &re.ActionResult{ExitCode: 7, ExecutionMetadata: &re.ExecutedActionMetadata{WorkerStartTimestamp: started}}})
	control := transport(func(r *http.Request) (*http.Response, error) {
		if r.Header.Get("Authorization") != "Bearer secret" || !strings.HasPrefix(r.URL.Path, "/api/remote-execution/tuist/app/") {
			t.Errorf("wrong auth/scope: %v", r.URL)
		}
		if r.Method == http.MethodPost {
			return response(202, `{"id":"`+id+`","state":"queued"}`), nil
		}
		return response(200, `{"id":"`+id+`","state":"completed","queued_at_unix_us":1793157000123456,"response":"`+base64.StdEncoding.EncodeToString(b)+`"}`), nil
	})
	client, _ := gateway(t, control)
	ctx, cancel := context.WithCancel(authenticated())
	stream, err := client.Execute(ctx, &re.ExecuteRequest{InstanceName: "app", ActionDigest: &re.Digest{Hash: strings.Repeat("a", 64), SizeBytes: 5}})
	if err != nil {
		t.Fatal(err)
	}
	first, err := stream.Recv()
	if err != nil {
		t.Fatal(err)
	}
	cancel()
	if first.Done {
		t.Fatal("queued operation completed")
	}
	other, _ := gateway(t, control)
	wait, err := other.WaitExecution(authenticated(), &re.WaitExecutionRequest{Name: first.Name})
	if err != nil {
		t.Fatal(err)
	}
	finished, err := wait.Recv()
	if err != nil {
		t.Fatal(err)
	}
	var result re.ExecuteResponse
	if !finished.Done || finished.GetResponse().UnmarshalTo(&result) != nil || result.Result.ExitCode != 7 {
		t.Fatalf("completion: %v", finished)
	}
	if got := result.Result.ExecutionMetadata.GetQueuedTimestamp().AsTime().UnixMicro(); got != 1793157000123456 {
		t.Fatalf("reconnected gateway lost precise admission time: %d", got)
	}
	if !proto.Equal(result.Result.ExecutionMetadata.WorkerStartTimestamp, started) {
		t.Fatal("gateway changed guest execution timing")
	}
}

func TestCredentialExpiringWhileWaitingAsksTheClientToReconnect(t *testing.T) {
	for _, refusal := range []int{401, 403} {
		polls := 0
		client, _ := gateway(t, func(r *http.Request) (*http.Response, error) {
			if r.Method == http.MethodPost {
				return response(202, `{"id":"`+id+`","state":"executing"}`), nil
			}
			polls++
			return response(refusal, `{}`), nil
		})
		stream, err := client.Execute(authenticated(), &re.ExecuteRequest{InstanceName: "app", ActionDigest: &re.Digest{Hash: strings.Repeat("a", 64), SizeBytes: 5}})
		if err != nil {
			t.Fatal(err)
		}
		if first, err := stream.Recv(); err != nil || first.Name != "accounts/tuist/projects/app/operations/"+id {
			t.Fatalf("first message: %v %v", first, err)
		}
		if _, err = stream.Recv(); status.Code(err) != codes.Unavailable || polls != 1 {
			t.Fatalf("%d while waiting: %v after %d polls", refusal, err, polls)
		}
		// Reconnecting with the same refused credential fails instead of looping.
		wait, err := client.WaitExecution(authenticated(), &re.WaitExecutionRequest{Name: "accounts/tuist/projects/app/operations/" + id})
		if err == nil {
			_, err = wait.Recv()
		}
		if code := status.Code(err); code != codes.PermissionDenied && code != codes.Unauthenticated {
			t.Fatalf("%d on reconnect: %v", refusal, err)
		}
	}
}

func TestQueueTimePreservesCachedAndLegacyMetadata(t *testing.T) {
	for _, tc := range []struct {
		name     string
		queued   int64
		cached   bool
		noResult bool
	}{
		{"cached", 1793157000123456, true, false},
		{"legacy", 0, false, false},
		{"invalid", 9223372036854775807, false, false},
		{"failure", 1793157000123456, false, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			original := &re.ExecuteResponse{CachedResult: tc.cached, Status: &rpc.Status{}}
			if !tc.noResult {
				original.Result = &re.ActionResult{ExecutionMetadata: &re.ExecutedActionMetadata{
					QueuedTimestamp:      timestamppb.New(time.Unix(100, 0)),
					WorkerStartTimestamp: timestamppb.New(time.Unix(101, 0)),
				}}
			}
			b, _ := proto.Marshal(original)
			body, _ := json.Marshal(operation{ID: id, State: "completed", QueuedAtUnixUS: tc.queued, Response: base64.StdEncoding.EncodeToString(b)})
			client, _ := gateway(t, func(*http.Request) (*http.Response, error) { return response(200, string(body)), nil })
			stream, err := client.WaitExecution(authenticated(), &re.WaitExecutionRequest{Name: "accounts/tuist/projects/app/operations/" + id})
			if err != nil {
				t.Fatal(err)
			}
			finished, err := stream.Recv()
			if err != nil {
				t.Fatal(err)
			}
			var got re.ExecuteResponse
			if err := finished.GetResponse().UnmarshalTo(&got); err != nil {
				t.Fatal(err)
			}
			if !proto.Equal(original, &got) {
				t.Fatalf("metadata changed: %v", &got)
			}
		})
	}
}

func TestGatewayRejectsMissingDuplicateAndForeignCredentials(t *testing.T) {
	client, capabilities := gateway(t, func(*http.Request) (*http.Response, error) {
		t.Error("unauthorized request reached control plane")
		return response(500, ""), nil
	})
	for _, ctx := range []context.Context{context.Background(), metadata.NewOutgoingContext(context.Background(), metadata.Pairs("authorization", "Bearer a", "authorization", "Bearer b", "x-tuist-account-handle", "tuist"))} {
		_, err := capabilities.GetCapabilities(ctx, &re.GetCapabilitiesRequest{InstanceName: "app"})
		if status.Code(err) != codes.Unauthenticated {
			t.Fatalf("auth: %v", err)
		}
	}
	stream, err := client.WaitExecution(authenticated(), &re.WaitExecutionRequest{Name: "accounts/other/projects/app/operations/" + id})
	if err == nil {
		_, err = stream.Recv()
	}
	if status.Code(err) != codes.PermissionDenied {
		t.Fatalf("foreign operation: %v", err)
	}
}

func TestDisabledCapabilityAndBoundedResponse(t *testing.T) {
	_, caps := gatewayWith(t, New("https://control.example"), func(*http.Request) (*http.Response, error) { return response(403, `{}`), nil })
	if _, err := caps.GetCapabilities(authenticated(), &re.GetCapabilitiesRequest{InstanceName: "app"}); status.Code(err) != codes.PermissionDenied {
		t.Fatalf("disabled: %v", err)
	}
	_, caps = gatewayWith(t, New("https://control.example"), func(*http.Request) (*http.Response, error) { return response(200, strings.Repeat("x", 300000)), nil })
	if _, err := caps.GetCapabilities(authenticated(), &re.GetCapabilitiesRequest{InstanceName: "app"}); status.Code(err) != codes.ResourceExhausted {
		t.Fatalf("oversized: %v", err)
	}
}

func TestRequestsPastTheStreamLimitWaitForASlot(t *testing.T) {
	g := New("https://control.example")
	_, caps := gatewayWith(t, g, func(*http.Request) (*http.Response, error) { return response(200, `{}`), nil })
	for range maxStreams {
		g.slots <- struct{}{}
	}
	ctx, cancel := context.WithTimeout(authenticated(), 100*time.Millisecond)
	defer cancel()
	if _, err := caps.GetCapabilities(ctx, &re.GetCapabilitiesRequest{InstanceName: "app"}); status.Code(err) != codes.DeadlineExceeded {
		t.Fatalf("full gateway: %v, want the request to wait until its deadline", err)
	}
	done := make(chan error, 1)
	go func() {
		_, err := caps.GetCapabilities(authenticated(), &re.GetCapabilitiesRequest{InstanceName: "app"})
		done <- err
	}()
	select {
	case err := <-done:
		t.Fatalf("answered before a slot was free: %v", err)
	case <-time.After(100 * time.Millisecond):
	}
	<-g.slots
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("after a slot was freed: %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("still waiting after a slot was freed")
	}
}

func TestExecuteForwardsBazelRequestMetadata(t *testing.T) {
	bodies := make(chan map[string]any, 2)
	client, _ := gateway(t, func(r *http.Request) (*http.Response, error) {
		var body map[string]any
		_ = json.NewDecoder(r.Body).Decode(&body)
		bodies <- body
		return response(202, `{"id":"`+id+`","state":"completed","done":true}`), nil
	})
	execute := func(m *re.RequestMetadata) map[string]any {
		b, _ := proto.Marshal(m)
		ctx := metadata.AppendToOutgoingContext(authenticated(), "build.bazel.remote.execution.v2.requestmetadata-bin", string(b))
		stream, err := client.Execute(ctx, &re.ExecuteRequest{InstanceName: "app", ActionDigest: &re.Digest{Hash: strings.Repeat("a", 64), SizeBytes: 5}})
		if err != nil {
			t.Fatal(err)
		}
		if result, err := stream.Recv(); err != nil || !result.Done {
			t.Fatalf("result: %v %v", result, err)
		}
		return <-bodies
	}

	body := execute(&re.RequestMetadata{ToolInvocationId: "inv-1", ActionMnemonic: "CppCompile", TargetId: "//app:lib", ActionId: "ignored"})
	if body["invocation_id"] != "inv-1" || body["mnemonic"] != "CppCompile" || body["target"] != "//app:lib" || body["action_id"] != nil {
		t.Fatalf("body %v", body)
	}
	// An oversized value is dropped on its own; the action still runs.
	body = execute(&re.RequestMetadata{ToolInvocationId: "inv-2", TargetId: strings.Repeat("t", maxMetadataBytes+1)})
	if body["invocation_id"] != "inv-2" || body["target"] != nil || body["mnemonic"] != nil {
		t.Fatalf("body %v", body)
	}
}

func TestExecuteUsesBoundedStateChangeWait(t *testing.T) {
	polling := make(chan struct{})
	release := make(chan struct{})
	client, _ := gateway(t, func(r *http.Request) (*http.Response, error) {
		if r.Method == http.MethodPost {
			return response(202, `{"id":"`+id+`","state":"queued"}`), nil
		}
		if got := r.URL.Query().Get("after"); got != "queued" {
			t.Errorf("missing state cursor: %q", got)
		}
		close(polling)
		select {
		case <-release:
			return response(200, `{"id":"`+id+`","state":"completed"}`), nil
		case <-r.Context().Done():
			return nil, r.Context().Err()
		}
	})
	stream, err := client.Execute(authenticated(), &re.ExecuteRequest{InstanceName: "app", ActionDigest: &re.Digest{Hash: strings.Repeat("a", 64), SizeBytes: 5}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := stream.Recv(); err != nil {
		t.Fatal(err)
	}
	select {
	case <-polling:
	case <-time.After(500 * time.Millisecond):
		t.Fatal("gateway delayed the state-change subscription")
	}
	close(release)
	op, err := stream.Recv()
	if err != nil || !op.Done {
		t.Fatalf("completion: %v, %v", op, err)
	}
}

func TestRefusalsCarryTheServersReason(t *testing.T) {
	for _, c := range []struct {
		status int
		code   codes.Code
	}{{402, codes.FailedPrecondition}, {429, codes.ResourceExhausted}} {
		_, caps := gatewayWith(t, New("https://control.example"), func(*http.Request) (*http.Response, error) {
			return response(c.status, `{"message":"Upgrade to Tuist Pro."}`), nil
		})
		_, err := caps.GetCapabilities(authenticated(), &re.GetCapabilitiesRequest{InstanceName: "app"})
		if status.Code(err) != c.code || status.Convert(err).Message() != "Tuist remote execution: Upgrade to Tuist Pro." {
			t.Fatalf("%d: %v", c.status, err)
		}
	}
}

func TestOldControlPlaneCannotCauseBusyPolling(t *testing.T) {
	var reads atomic.Int32
	client, _ := gateway(t, func(r *http.Request) (*http.Response, error) {
		if r.Method == http.MethodGet {
			reads.Add(1)
		}
		return response(200, `{"id":"`+id+`","state":"queued"}`), nil
	})
	ctx, cancel := context.WithTimeout(authenticated(), 250*time.Millisecond)
	defer cancel()
	stream, err := client.Execute(ctx, &re.ExecuteRequest{InstanceName: "app", ActionDigest: &re.Digest{Hash: strings.Repeat("a", 64), SizeBytes: 5}})
	if err != nil {
		t.Fatal(err)
	}
	for err == nil {
		_, err = stream.Recv()
	}
	if n := reads.Load(); n > 3 {
		t.Fatalf("legacy control plane was busy-polled %d times", n)
	}
}

func TestDurableResultIsDeliveredBeforeCleanupAcrossGateways(t *testing.T) {
	b, _ := proto.Marshal(&re.ExecuteResponse{Result: &re.ActionResult{ExitCode: 0}})
	var reads atomic.Int32
	control := transport(func(r *http.Request) (*http.Response, error) {
		if r.Method == http.MethodPost {
			return response(202, `{"id":"`+id+`","state":"executing","done":false}`), nil
		}
		reads.Add(1)
		// Cleanup never finishes in this test. Returning a result must not
		// require a transition to completed or another control-plane read.
		return response(200, `{"id":"`+id+`","state":"cleaning","done":true,"response":"`+base64.StdEncoding.EncodeToString(b)+`"}`), nil
	})
	client, _ := gateway(t, control)
	ctx, cancel := context.WithTimeout(authenticated(), time.Second)
	defer cancel()
	stream, err := client.Execute(ctx, &re.ExecuteRequest{InstanceName: "app", ActionDigest: &re.Digest{Hash: strings.Repeat("a", 64), SizeBytes: 5}})
	if err != nil {
		t.Fatal(err)
	}
	if first, err := stream.Recv(); err != nil || first.Done {
		t.Fatalf("initial: %v %v", first, err)
	}
	finished, err := stream.Recv()
	if err != nil || !finished.Done {
		t.Fatalf("result: %v %v", finished, err)
	}
	if _, err := stream.Recv(); err != io.EOF {
		t.Fatalf("stream remained open: %v", err)
	}
	other, _ := gateway(t, control)
	resumed, err := other.WaitExecution(ctx, &re.WaitExecutionRequest{Name: finished.Name})
	if err != nil {
		t.Fatal(err)
	}
	result, err := resumed.Recv()
	if err != nil || !result.Done || !proto.Equal(result.GetResponse(), finished.GetResponse()) {
		t.Fatalf("reconnect: %v %v", result, err)
	}
	if reads.Load() != 2 {
		t.Fatalf("unexpected cleanup polling: %d", reads.Load())
	}
}

type actionCache struct {
	re.UnimplementedActionCacheServer
	updates chan *re.UpdateActionResultRequest
	auth    chan []string
}

func (a *actionCache) UpdateActionResult(ctx context.Context, r *re.UpdateActionResultRequest) (*re.ActionResult, error) {
	md, _ := metadata.FromIncomingContext(ctx)
	a.auth <- append(md.Get("authorization"), md.Get("x-tuist-account-handle")...)
	a.updates <- r
	return r.ActionResult, nil
}

func TestSuccessfulResultIsPublishedAfterTheClientHasIt(t *testing.T) {
	for _, test := range []struct {
		name      string
		cacheable bool
		exit      int32
		published bool
	}{{"cacheable", true, 0, true}, {"not cacheable", false, 0, false}, {"failed", true, 1, false}} {
		t.Run(test.name, func(t *testing.T) {
			cache := &actionCache{updates: make(chan *re.UpdateActionResultRequest, 1), auth: make(chan []string, 1)}
			l := bufconn.Listen(1 << 20)
			s := grpc.NewServer()
			re.RegisterActionCacheServer(s, cache)
			re.RegisterContentAddressableStorageServer(s, &blobStore{blobs: map[string][]byte{}})
			go s.Serve(l)
			t.Cleanup(s.Stop)
			g := New("https://control.example")
			var dialed atomic.Value
			g.Dial = func(endpoint string) (*grpc.ClientConn, error) {
				dialed.Store(endpoint)
				return grpc.NewClient("passthrough:///cache", grpc.WithTransportCredentials(insecure.NewCredentials()), grpc.WithContextDialer(func(context.Context, string) (net.Conn, error) { return l.Dial() }))
			}
			hash := strings.Repeat("a", 64)
			reads, _ := structpb.NewStruct(map[string]any{"kind": "tuist.cas_reads"})
			other, _ := structpb.NewStruct(map[string]any{"kind": "other"})
			readsAny, _ := anypb.New(reads)
			otherAny, _ := anypb.New(other)
			b, _ := proto.Marshal(&re.ExecuteResponse{Result: &re.ActionResult{ExitCode: test.exit, ExecutionMetadata: &re.ExecutedActionMetadata{AuxiliaryMetadata: []*anypb.Any{readsAny, otherAny}}}})
			// The executor's CAS read summary is logged, never returned or stored.
			onlyOther := func(md *re.ExecutedActionMetadata) bool {
				return len(md.GetAuxiliaryMetadata()) == 1 && proto.Equal(md.AuxiliaryMetadata[0], otherAny)
			}
			op, _ := json.Marshal(map[string]any{"id": id, "state": "completed", "done": true, "response": base64.StdEncoding.EncodeToString(b),
				"cacheable": test.cacheable, "action_hash": hash, "action_size": 5, "cas_endpoint": "grpcs://cache.example"})
			client, _ := gatewayWith(t, g, func(*http.Request) (*http.Response, error) { return response(202, string(op)), nil })
			stream, err := client.Execute(authenticated(), &re.ExecuteRequest{InstanceName: "app", ActionDigest: &re.Digest{Hash: hash, SizeBytes: 5}})
			if err != nil {
				t.Fatal(err)
			}
			result, err := stream.Recv()
			var got re.ExecuteResponse
			if err != nil || !result.Done || result.GetResponse().UnmarshalTo(&got) != nil || !onlyOther(got.Result.GetExecutionMetadata()) {
				t.Fatalf("result: %v %v", result, err)
			}
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			g.Wait(ctx)
			if !test.published {
				if len(cache.updates) != 0 {
					t.Fatal("result was published")
				}
				return
			}
			var update *re.UpdateActionResultRequest
			select {
			case update = <-cache.updates:
			case <-ctx.Done():
				t.Fatal("result was not published")
			}
			if update.InstanceName != "app" || update.ActionDigest.Hash != hash || update.ActionDigest.SizeBytes != 5 || update.ActionResult.ExitCode != 0 || !onlyOther(update.ActionResult.GetExecutionMetadata()) {
				t.Fatalf("update: %v", update)
			}
			if auth := <-cache.auth; len(auth) != 2 || auth[0] != "Bearer secret" || auth[1] != "tuist" {
				t.Fatalf("credentials: %v", auth)
			}
			if dialed.Load() != "grpcs://cache.example" {
				t.Fatalf("endpoint: %v", dialed.Load())
			}
			g.Wait(ctx)
			if stored := testutil.ToFloat64(g.metrics.publications.WithLabelValues("stored")); stored != 1 {
				t.Fatalf("%v publications counted as stored", stored)
			}
		})
	}
}

type blobStore struct {
	re.UnimplementedContentAddressableStorageServer
	blobs map[string][]byte
	auth  atomic.Value
	// tree serves GetTree; without it the store answers Unimplemented.
	tree bool
	// inputs answers a read of one action that asks for its inputs with them
	// too, as Kura does; tamper corrupts the last input it returns.
	inputs, tamper bool
	// leaveOut is a blob the returned inputs lack, as one past Kura's budget.
	leaveOut string
	// fail answers every read with an error, unavailable its first reads.
	fail        bool
	unavailable int32
	// delay holds every read back, until the caller gives up.
	delay     time.Duration
	reads     atomic.Int32
	treeCalls atomic.Int32
}

func (b *blobStore) GetTree(r *re.GetTreeRequest, s grpc.ServerStreamingServer[re.GetTreeResponse]) error {
	b.treeCalls.Add(1)
	if !b.tree {
		return status.Error(codes.Unimplemented, "GetTree is not supported")
	}
	var page re.GetTreeResponse
	next := []*re.Digest{r.RootDigest}
	for len(next) > 0 {
		var level []*re.Digest
		for _, d := range next {
			var dir re.Directory
			if proto.Unmarshal(b.blobs[d.Hash], &dir) != nil {
				continue
			}
			page.Directories = append(page.Directories, &dir)
			for _, child := range dir.Directories {
				level = append(level, child.Digest)
			}
		}
		next = level
	}
	return s.Send(&page)
}

func (b *blobStore) put(data []byte) *re.Digest {
	h := sha256.Sum256(data)
	d := &re.Digest{Hash: hex.EncodeToString(h[:]), SizeBytes: int64(len(data))}
	b.blobs[d.Hash] = data
	return d
}

func (b *blobStore) message(m proto.Message) *re.Digest {
	data, _ := proto.Marshal(m)
	return b.put(data)
}

func (b *blobStore) BatchReadBlobs(ctx context.Context, r *re.BatchReadBlobsRequest) (*re.BatchReadBlobsResponse, error) {
	if b.reads.Add(1) <= b.unavailable {
		return nil, status.Error(codes.Unavailable, "cache busy")
	}
	select {
	case <-ctx.Done():
		return nil, status.FromContextError(ctx.Err()).Err()
	case <-time.After(b.delay):
	}
	if b.fail {
		return nil, status.Error(codes.Internal, "cache failure")
	}
	md, _ := metadata.FromIncomingContext(ctx)
	b.auth.Store(append(md.Get("authorization"), md.Get("x-tuist-account-handle")...))
	response := &re.BatchReadBlobsResponse{}
	for _, d := range r.Digests {
		item := &re.BatchReadBlobsResponse_Response{Digest: d, Status: &rpc.Status{}}
		if data, ok := b.blobs[d.Hash]; ok {
			item.Data = data
		} else {
			item.Status.Code = int32(codes.NotFound)
		}
		response.Responses = append(response.Responses, item)
	}
	if b.inputs && len(r.Digests) == 1 && len(md.Get(actionInputsHeader)) == 1 {
		response.Responses = append(response.Responses, b.actionInputs(r.Digests[0])...)
	}
	return response, nil
}

// actionInputs returns the blobs an action needs in the order Kura sends them:
// the command and input root, then each level's files and directories.
func (b *blobStore) actionInputs(action *re.Digest) []*re.BatchReadBlobsResponse_Response {
	var a re.Action
	if proto.Unmarshal(b.blobs[action.Hash], &a) != nil {
		return nil
	}
	var out []*re.BatchReadBlobsResponse_Response
	directories := map[string]bool{a.InputRootDigest.GetHash(): true}
	for next := []*re.Digest{a.CommandDigest, a.InputRootDigest}; len(next) > 0; {
		var level []*re.Digest
		for _, d := range next {
			data, ok := b.blobs[d.GetHash()]
			if !ok || d.GetHash() == b.leaveOut {
				continue
			}
			out = append(out, &re.BatchReadBlobsResponse_Response{Digest: d, Data: data, Status: &rpc.Status{}})
			var dir re.Directory
			if !directories[d.Hash] || proto.Unmarshal(data, &dir) != nil {
				continue
			}
			for _, f := range dir.Files {
				level = append(level, f.Digest)
			}
			for _, child := range dir.Directories {
				directories[child.Digest.Hash] = true
				level = append(level, child.Digest)
			}
		}
		next = level
	}
	if b.tamper && len(out) > 0 {
		last := out[len(out)-1]
		last.Data = append([]byte("tampered "), last.Data...)
	}
	return out
}

func TestExecuteSendsPrefetchedInputs(t *testing.T) {
	store := &blobStore{blobs: map[string][]byte{}}
	file := store.put([]byte("input"))
	leaf := store.message(&re.Directory{Files: []*re.FileNode{{Name: "input", Digest: file}}})
	root := store.message(&re.Directory{Directories: []*re.DirectoryNode{{Name: "out", Digest: leaf}}})
	command := store.message(&re.Command{Arguments: []string{"true"}})
	action := store.message(&re.Action{CommandDigest: command, InputRootDigest: root})
	l := bufconn.Listen(1 << 20)
	s := grpc.NewServer()
	re.RegisterContentAddressableStorageServer(s, store)
	go s.Serve(l)
	t.Cleanup(s.Stop)
	g := New("https://control.example")
	g.Dial = func(string) (*grpc.ClientConn, error) {
		return grpc.NewClient("passthrough:///cache", grpc.WithTransportCredentials(insecure.NewCredentials()), grpc.WithContextDialer(func(context.Context, string) (net.Conn, error) { return l.Dial() }))
	}
	bodies := make(chan map[string]any, 2)
	var capabilityChecks atomic.Int32
	client, _ := gatewayWith(t, g, func(r *http.Request) (*http.Response, error) {
		if strings.HasSuffix(r.URL.Path, "/capabilities") {
			capabilityChecks.Add(1)
			return response(200, `{"image":"sha-x","cas_endpoint":"grpcs://cache.example"}`), nil
		}
		var body map[string]any
		_ = json.NewDecoder(r.Body).Decode(&body)
		bodies <- body
		return response(202, `{"id":"`+id+`","state":"completed","done":true}`), nil
	})
	execute := func() map[string]any {
		stream, err := client.Execute(authenticated(), &re.ExecuteRequest{InstanceName: "app", ActionDigest: action})
		if err != nil {
			t.Fatal(err)
		}
		if result, err := stream.Recv(); err != nil || !result.Done {
			t.Fatalf("result: %v %v", result, err)
		}
		return <-bodies
	}
	// The client's capability check is not needed: a build can outlive the
	// gateway's memory of it, so Execute asks the control plane itself.
	execute()
	if capabilityChecks.Load() != 1 {
		t.Fatalf("capability checks %d; want one to learn the cache endpoint", capabilityChecks.Load())
	}
	encoded, _ := execute()["inputs"].(string)
	if capabilityChecks.Load() != 1 {
		t.Fatal("asked for the cache endpoint again while it was remembered")
	}
	b, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		t.Fatal(err)
	}
	var seed re.BatchUpdateBlobsRequest
	if err := proto.Unmarshal(b, &seed); err != nil {
		t.Fatal(err)
	}
	got := map[string]bool{}
	for _, r := range seed.Requests {
		got[r.Digest.Hash] = string(r.Data) == string(store.blobs[r.Digest.Hash])
	}
	for _, d := range []*re.Digest{action, command, root, leaf, file} {
		if !got[d.Hash] {
			t.Fatalf("missing prefetched blob %s: %v", d.Hash, got)
		}
	}
	if auth, _ := store.auth.Load().([]string); len(auth) != 2 || auth[0] != "Bearer secret" || auth[1] != "tuist" {
		t.Fatalf("credentials: %v", auth)
	}
}

// A cache too busy to answer the prefetch and the first size read must delay
// a larger action, not fail it: Bazel would fail the build.
func TestExecuteRetriesTheActionReadForItsSize(t *testing.T) {
	store := &blobStore{blobs: map[string][]byte{}, unavailable: 2}
	command := store.message(&re.Command{Arguments: []string{"true"}})
	root := store.message(&re.Directory{})
	platform := &re.Platform{Properties: []*re.Platform_Property{{Name: worker.MemoryProperty, Value: "8"}}}
	action := store.message(&re.Action{CommandDigest: command, InputRootDigest: root, Platform: platform})
	l := bufconn.Listen(1 << 20)
	s := grpc.NewServer()
	re.RegisterContentAddressableStorageServer(s, store)
	go s.Serve(l)
	t.Cleanup(s.Stop)
	g := New("https://control.example")
	g.Dial = func(string) (*grpc.ClientConn, error) {
		return grpc.NewClient("passthrough:///cache", grpc.WithTransportCredentials(insecure.NewCredentials()), grpc.WithContextDialer(func(context.Context, string) (net.Conn, error) { return l.Dial() }))
	}
	bodies := make(chan map[string]any, 1)
	client, _ := gatewayWith(t, g, func(r *http.Request) (*http.Response, error) {
		if strings.HasSuffix(r.URL.Path, "/capabilities") {
			return response(200, `{"image":"sha-x","cas_endpoint":"grpcs://cache.example"}`), nil
		}
		var body map[string]any
		_ = json.NewDecoder(r.Body).Decode(&body)
		bodies <- body
		return response(202, `{"id":"`+id+`","state":"completed","done":true}`), nil
	})
	stream, err := client.Execute(authenticated(), &re.ExecuteRequest{InstanceName: "app", ActionDigest: action})
	if err != nil {
		t.Fatal(err)
	}
	if result, err := stream.Recv(); err != nil || !result.Done {
		t.Fatalf("result: %v %v", result, err)
	}
	if body := <-bodies; body["memory_gb"] != float64(8) {
		t.Fatalf("memory_gb %v; want 8", body["memory_gb"])
	}
	if reads := store.reads.Load(); reads != 3 {
		t.Fatalf("cache reads %d; want the prefetch, a refused size read and its retry", reads)
	}
}

// prefetchLab serves a three-level input tree from one store and returns the
// gateway's encoded seeds for successive executions of the same action.
func prefetchLab(t *testing.T, store *blobStore) (func() *re.BatchUpdateBlobsRequest, []*re.Digest, *Gateway) {
	t.Helper()
	file := store.put([]byte("input"))
	leaf := store.message(&re.Directory{Files: []*re.FileNode{{Name: "input", Digest: file}}})
	middle := store.message(&re.Directory{Directories: []*re.DirectoryNode{{Name: "leaf", Digest: leaf}}})
	root := store.message(&re.Directory{Directories: []*re.DirectoryNode{{Name: "middle", Digest: middle}}})
	command := store.message(&re.Command{Arguments: []string{"true"}})
	action := store.message(&re.Action{CommandDigest: command, InputRootDigest: root})
	l := bufconn.Listen(1 << 20)
	s := grpc.NewServer()
	re.RegisterContentAddressableStorageServer(s, store)
	go s.Serve(l)
	t.Cleanup(s.Stop)
	g := New("https://control.example")
	g.Dial = func(string) (*grpc.ClientConn, error) {
		return grpc.NewClient("passthrough:///cache", grpc.WithTransportCredentials(insecure.NewCredentials()), grpc.WithContextDialer(func(context.Context, string) (net.Conn, error) { return l.Dial() }))
	}
	g.remember("tuist", "app", "grpcs://cache.example", false)
	prefetch := func() *re.BatchUpdateBlobsRequest {
		encoded, _ := g.prefetch(authenticated(), "tuist", "app", "Bearer secret", action)
		b, err := base64.StdEncoding.DecodeString(encoded)
		if err != nil {
			t.Fatal(err)
		}
		var seed re.BatchUpdateBlobsRequest
		if err := proto.Unmarshal(b, &seed); err != nil {
			t.Fatal(err)
		}
		return &seed
	}
	return prefetch, []*re.Digest{action, command, root, middle, leaf, file}, g
}

func seeded(seed *re.BatchUpdateBlobsRequest) map[string]bool {
	got := map[string]bool{}
	for _, r := range seed.Requests {
		got[r.Digest.Hash] = true
	}
	return got
}

func TestPrefetchReadsTheInputTreeWithGetTree(t *testing.T) {
	store := &blobStore{blobs: map[string][]byte{}, tree: true}
	prefetch, digests, _ := prefetchLab(t, store)
	got := seeded(prefetch())
	for _, d := range digests {
		if !got[d.Hash] {
			t.Fatalf("missing prefetched blob %s", d.Hash)
		}
	}
	if store.treeCalls.Load() != 1 || store.reads.Load() != 3 {
		t.Fatalf("GetTree calls %d, batch reads %d; want one tree and three reads", store.treeCalls.Load(), store.reads.Load())
	}
}

func TestPrefetchWalksTheTreeWhereGetTreeIsUnsupported(t *testing.T) {
	store := &blobStore{blobs: map[string][]byte{}}
	prefetch, digests, _ := prefetchLab(t, store)
	for range 2 {
		got := seeded(prefetch())
		for _, d := range digests {
			if !got[d.Hash] {
				t.Fatalf("missing prefetched blob %s", d.Hash)
			}
		}
	}
	if store.treeCalls.Load() != 1 {
		t.Fatalf("GetTree calls %d; an unsupported endpoint is asked once", store.treeCalls.Load())
	}
}

func TestPrefetchReadsTheActionWithItsInputsInOneCall(t *testing.T) {
	store := &blobStore{blobs: map[string][]byte{}, tree: true, inputs: true}
	prefetch, digests, _ := prefetchLab(t, store)
	got := seeded(prefetch())
	for _, d := range digests {
		if !got[d.Hash] {
			t.Fatalf("missing prefetched blob %s", d.Hash)
		}
	}
	if store.reads.Load() != 1 || store.treeCalls.Load() != 0 {
		t.Fatalf("batch reads %d, GetTree calls %d; want one read and no tree", store.reads.Load(), store.treeCalls.Load())
	}
}

// A macOS VM keeps its project's files but no directories, and Kura spends the
// budget on files first, so a macOS action is seeded with its directories even
// where its files do not fit.
func TestPrefetchSeedsAMacOSActionsDirectoriesBeforeItsFiles(t *testing.T) {
	for _, tc := range []struct {
		name, os string
		// leftOut: Kura's own budget left the leaf out of its answer.
		leftOut, tree, leaf bool
	}{
		{"left out by Kura", "Darwin", true, true, true},
		{"past the gateway's budget", "Darwin", false, true, true},
		{"left out and no GetTree", "Darwin", true, false, false},
		{"Linux", "Linux", false, true, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			store := &blobStore{blobs: map[string][]byte{}, tree: tc.tree, inputs: true}
			wide := &re.Directory{}
			for i := range 40 {
				name := strconv.Itoa(i)
				wide.Files = append(wide.Files, &re.FileNode{Name: name, Digest: store.put([]byte(name))})
			}
			leaf := store.message(wide)
			root := &re.Directory{Directories: []*re.DirectoryNode{{Name: "leaf", Digest: leaf}}}
			// The root's 300 files of 1 KiB leave the leaf no room in the budget
			// unless it goes first.
			for i := range 300 {
				data := bytes.Repeat([]byte(strconv.Itoa(1000+i)), 256)
				root.Files = append(root.Files, &re.FileNode{Name: strconv.Itoa(i), Digest: store.put(data)})
			}
			_, _, g := prefetchLab(t, store)
			command := store.message(&re.Command{Arguments: []string{"true"}})
			action := store.message(&re.Action{
				CommandDigest:   command,
				InputRootDigest: store.message(root),
				Platform:        &re.Platform{Properties: []*re.Platform_Property{{Name: "Arch", Value: "arm64"}, {Name: "OSFamily", Value: tc.os}}},
			})
			if tc.leftOut {
				store.leaveOut = leaf.Hash
			}
			encoded, _ := g.prefetch(authenticated(), "tuist", "app", "Bearer secret", action)
			b, err := base64.StdEncoding.DecodeString(encoded)
			if err != nil || len(b) == 0 {
				t.Fatalf("no seed: %v", err)
			}
			var seed re.BatchUpdateBlobsRequest
			if err := proto.Unmarshal(b, &seed); err != nil {
				t.Fatal(err)
			}
			got := seeded(&seed)
			if got[leaf.Hash] != tc.leaf {
				t.Fatalf("leaf directory seeded: %v; want %v", got[leaf.Hash], tc.leaf)
			}
			// The files still fill the rest of the budget.
			if !got[command.Hash] || len(got) < 200 {
				t.Fatalf("command seeded: %v, %d blobs; want the command and the files that fit", got[command.Hash], len(got))
			}
			if len(encoded) > prefetchEncoded {
				t.Fatalf("seed of %d bytes exceeds the budget", len(encoded))
			}
		})
	}
}

func TestPrefetchSeedsOnlyInputsThatMatchTheirDigests(t *testing.T) {
	store := &blobStore{blobs: map[string][]byte{}, inputs: true, tamper: true}
	prefetch, digests, _ := prefetchLab(t, store)
	got := seeded(prefetch())
	file := digests[len(digests)-1]
	for _, d := range digests[:len(digests)-1] {
		if !got[d.Hash] {
			t.Fatalf("missing prefetched blob %s", d.Hash)
		}
	}
	if got[file.Hash] {
		t.Fatal("seeded an input whose bytes do not match its digest")
	}
}
