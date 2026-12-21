package executiongateway

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	re "github.com/bazelbuild/remote-apis/build/bazel/remote/execution/v2"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/proto"

	worker "github.com/tuist/tuist/infra/sandbox-image/internal/reapi"
)

func jwt(exp time.Time) string {
	payload := base64.RawURLEncoding.EncodeToString(fmt.Appendf(nil, `{"exp":%d}`, exp.Unix()))
	return "Bearer e30." + payload + ".signature"
}

type directLab struct {
	t          *testing.T
	gateway    *Gateway
	client     re.ExecutionClient
	operations atomic.Int32
	claims     chan map[string]any
	claimCode  int
	store      *blobStore
	// The last operation the control plane received.
	submitted atomic.Value
	// The size keys capabilities list.
	sizedKeys []string
	// The leased VM's memory_gb, unset as from an older control plane.
	leaseMemory int
}

func newDirectLab(t *testing.T, claimCode int) *directLab {
	lab := &directLab{t: t, claims: make(chan map[string]any, 4), claimCode: claimCode, store: &blobStore{blobs: map[string][]byte{}}}
	g := New("https://control.example")
	serveCache(t, g, lab.store)
	var leased atomic.Bool
	g.Direct.Transport = transport(func(r *http.Request) (*http.Response, error) {
		var body map[string]any
		_ = json.NewDecoder(r.Body).Decode(&body)
		lab.claims <- body
		if r.URL.String() != "http://node.test/v1/claims" || lab.claimCode != http.StatusOK {
			return response(http.StatusNotFound, "no such claim"), nil
		}
		b, _ := proto.Marshal(&re.ExecuteResponse{Result: &re.ActionResult{ExitCode: 7}})
		stdout, _ := json.Marshal(map[string]any{"response": base64.StdEncoding.EncodeToString(b), "cacheable": false})
		out, _ := json.Marshal(map[string]any{"exit_code": 0, "stdout": stdout})
		return response(http.StatusOK, string(out)), nil
	})
	lab.gateway = g
	lab.client, _ = gatewayWith(t, g, func(r *http.Request) (*http.Response, error) {
		switch {
		case strings.HasSuffix(r.URL.Path, "/capabilities"):
			// The server lists sized keys only to a caller that asks for them.
			if r.URL.Query().Get("sized_keys") != "1" {
				return response(200, `{"cas_endpoint":"grpcs://cache.example","leases":true}`), nil
			}
			keys, _ := json.Marshal(lab.sizedKeys)
			return response(200, `{"cas_endpoint":"grpcs://cache.example","leases":true,"sized_keys":`+string(keys)+`}`), nil
		case strings.HasSuffix(r.URL.Path, "/leases"):
			if leased.Swap(true) {
				time.Sleep(50 * time.Millisecond)
				return response(http.StatusNoContent, ""), nil
			}
			nonce := base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{9}, 32))
			l := map[string]any{"sandbox_id": "vm-1", "endpoint": "http://node.test", "nonce": nonce, "image": "sha-x", "cas_endpoint": "grpcs://cache.example", "expires_in_ms": 25000}
			if lab.leaseMemory != 0 {
				l["memory_gb"] = lab.leaseMemory
			}
			out, _ := json.Marshal(l)
			return response(200, string(out)), nil
		default:
			lab.operations.Add(1)
			var body map[string]any
			_ = json.NewDecoder(r.Body).Decode(&body)
			lab.submitted.Store(body)
			b, _ := proto.Marshal(&re.ExecuteResponse{Result: &re.ActionResult{ExitCode: 3}})
			return response(202, `{"id":"`+id+`","state":"completed","done":true,"response":"`+base64.StdEncoding.EncodeToString(b)+`"}`), nil
		}
	})
	return lab
}

func (lab *directLab) execute(auth string) int32 {
	lab.t.Helper()
	return lab.executeAction(auth, &re.Digest{Hash: strings.Repeat("a", 64), SizeBytes: 5})
}

func (lab *directLab) executeAction(auth string, action *re.Digest) int32 {
	lab.t.Helper()
	ctx := metadata.NewOutgoingContext(context.Background(), metadata.Pairs("authorization", auth, "x-tuist-account-handle", "tuist"))
	stream, err := lab.client.Execute(ctx, &re.ExecuteRequest{InstanceName: "app", ActionDigest: action})
	if err != nil {
		lab.t.Fatal(err)
	}
	op, err := stream.Recv()
	var result re.ExecuteResponse
	if err != nil || !op.Done || op.GetResponse().UnmarshalTo(&result) != nil {
		lab.t.Fatalf("result: %v %v", op, err)
	}
	// The gateway counts an execution after sending its result; the stream
	// ends only once it has.
	if _, err := stream.Recv(); err != io.EOF {
		lab.t.Fatalf("stream after the result: %v", err)
	}
	return result.Result.GetExitCode()
}

func (lab *directLab) awaitLease() {
	lab.t.Helper()
	for range 200 {
		lab.gateway.mu.Lock()
		p := lab.gateway.projects["tuist/app"]
		held := p != nil && p.lease != nil
		lab.gateway.mu.Unlock()
		if held {
			return
		}
		time.Sleep(5 * time.Millisecond)
	}
	lab.t.Fatal("no lease")
}

func (lab *directLab) capabilities(auth string) {
	lab.t.Helper()
	_, capabilities := gatewayWith(lab.t, lab.gateway, lab.gateway.Client.Transport.(transport))
	ctx := metadata.NewOutgoingContext(context.Background(), metadata.Pairs("authorization", auth, "x-tuist-account-handle", "tuist"))
	if _, err := capabilities.GetCapabilities(ctx, &re.GetCapabilitiesRequest{InstanceName: "app"}); err != nil {
		lab.t.Fatal(err)
	}
}

func TestLeasedVMRunsTheNextActionDirectly(t *testing.T) {
	lab := newDirectLab(t, http.StatusOK)
	auth := jwt(time.Now().Add(time.Hour))
	lab.capabilities(auth)

	if code := lab.execute(auth); code != 3 || lab.operations.Load() != 1 {
		t.Fatalf("the first action authorizes through the control plane: exit %d, operations %d", code, lab.operations.Load())
	}
	lab.awaitLease()
	if code := lab.execute(auth); code != 7 || lab.operations.Load() != 1 {
		t.Fatalf("the leased VM did not run the action: exit %d, operations %d", code, lab.operations.Load())
	}
	claim := <-lab.claims
	nonce, _ := base64.StdEncoding.DecodeString(claim["nonce"].(string))
	if claim["sandbox_id"] != "vm-1" || !bytes.Equal(nonce, bytes.Repeat([]byte{9}, 32)) {
		t.Fatalf("claim %v", claim)
	}
	var request map[string]any
	_ = json.Unmarshal([]byte(claim["value"].(string)), &request)
	if request["hash"] != strings.Repeat("a", 64) || request["size"] != float64(5) || request["account"] != "tuist" || request["instance"] != "app" ||
		request["image"] != "sha-x" || request["endpoint"] != "grpcs://cache.example" {
		t.Fatalf("request %v", request)
	}
}

func TestRefusedClaimFallsBackToTheControlPlane(t *testing.T) {
	lab := newDirectLab(t, http.StatusNotFound)
	auth := jwt(time.Now().Add(time.Hour))
	lab.capabilities(auth)
	lab.execute(auth)
	lab.awaitLease()

	if code := lab.execute(auth); code != 3 || lab.operations.Load() != 2 || len(lab.claims) != 1 {
		t.Fatalf("exit %d, operations %d, claims %d", code, lab.operations.Load(), len(lab.claims))
	}
}

func TestOnlyCredentialsTheControlPlaneAcceptedUseLeases(t *testing.T) {
	lab := newDirectLab(t, http.StatusOK)
	auth := jwt(time.Now().Add(time.Hour))
	lab.capabilities(auth)
	lab.execute(auth)
	lab.awaitLease()

	for _, other := range []string{jwt(time.Now().Add(2 * time.Hour)), "Bearer opaque", jwt(time.Now().Add(-time.Minute))} {
		if code := lab.execute(other); code != 3 {
			t.Fatalf("%s used a lease: exit %d", other, code)
		}
	}
	if len(lab.claims) != 0 || lab.operations.Load() != 4 {
		t.Fatalf("claims %d, operations %d", len(lab.claims), lab.operations.Load())
	}
}

func (lab *directLab) sizedAction(memory string) *re.Digest {
	command := lab.store.message(&re.Command{Arguments: []string{"true"}})
	return lab.store.message(&re.Action{CommandDigest: command, Platform: &re.Platform{Properties: []*re.Platform_Property{
		{Name: "OSFamily", Value: "Linux"}, {Name: "tuist-memory-gb", Value: memory},
	}}})
}

func TestLargerVMsAreRequestedFromTheControlPlaneInsteadOfLeased(t *testing.T) {
	lab := newDirectLab(t, http.StatusOK)
	auth := jwt(time.Now().Add(time.Hour))
	lab.capabilities(auth)
	lab.execute(auth)
	lab.awaitLease()
	if body, _ := lab.submitted.Load().(map[string]any); body != nil && (body["memory_gb"] != float64(4) || body["memory_explicit"] != false) {
		t.Fatalf("an action without the property asked for another size: %v", body)
	}

	if code := lab.executeAction(auth, lab.sizedAction("8")); code != 3 || lab.operations.Load() != 2 || len(lab.claims) != 0 {
		t.Fatalf("exit %d, operations %d, claims %d; want the control plane", code, lab.operations.Load(), len(lab.claims))
	}
	if body := lab.submitted.Load().(map[string]any); body["memory_gb"] != float64(8) || body["memory_explicit"] != true {
		t.Fatalf("submitted %v", body)
	}
	// The default size is the lease's, sent without the property.
	if code := lab.executeAction(auth, lab.sizedAction("4")); code != 7 || lab.operations.Load() != 2 {
		t.Fatalf("exit %d, operations %d; want the lease", code, lab.operations.Load())
	}
}

// A lease holds a Linux VM; a macOS action goes to the control plane with
// its Xcode even while one is ready.
func TestMacOSActionsGoToTheControlPlaneInsteadOfLeases(t *testing.T) {
	lab := newDirectLab(t, http.StatusOK)
	auth := jwt(time.Now().Add(time.Hour))
	lab.capabilities(auth)
	lab.execute(auth)
	lab.awaitLease()

	command := lab.store.message(&re.Command{Arguments: []string{"true"}})
	action := lab.store.message(&re.Action{CommandDigest: command, Platform: &re.Platform{Properties: []*re.Platform_Property{
		{Name: "Arch", Value: "arm64"}, {Name: "OSFamily", Value: "Darwin"}, {Name: "tuist-xcode-version", Value: "27.2"},
	}}})
	if code := lab.executeAction(auth, action); code != 3 || lab.operations.Load() != 2 || len(lab.claims) != 0 {
		t.Fatalf("exit %d, operations %d, claims %d; want the control plane", code, lab.operations.Load(), len(lab.claims))
	}
	if body := lab.submitted.Load().(map[string]any); body["platform"] != "darwin" || body["xcode_version"] != "27.2" {
		t.Fatalf("submitted %v", body)
	}
	if code := lab.execute(auth); code != 7 || lab.operations.Load() != 2 {
		t.Fatalf("exit %d, operations %d; the Linux action wants the lease", code, lab.operations.Load())
	}
}

// An account with task sizing leases smaller VMs than DefaultMemoryGB: an
// action without the property runs on one, told its size, and one that asks
// for the default size does not.
func TestSmallerLeasesRunOnlyActionsWithoutASize(t *testing.T) {
	lab := newDirectLab(t, http.StatusOK)
	lab.leaseMemory = 2
	auth := jwt(time.Now().Add(time.Hour))
	lab.capabilities(auth)
	lab.execute(auth)
	lab.awaitLease()

	if code := lab.executeAction(auth, lab.sizedAction("4")); code != 3 || lab.operations.Load() != 2 || len(lab.claims) != 0 {
		t.Fatalf("exit %d, operations %d, claims %d; want the control plane", code, lab.operations.Load(), len(lab.claims))
	}
	if code := lab.execute(auth); code != 7 || lab.operations.Load() != 2 {
		t.Fatalf("exit %d, operations %d; want the lease", code, lab.operations.Load())
	}
	var request map[string]any
	_ = json.Unmarshal([]byte((<-lab.claims)["value"].(string)), &request)
	if request["memory_gb"] != float64(2) {
		t.Fatalf("request %v; want the lease's memory_gb", request)
	}
}

func TestUnreadableOrInvalidVMSizesAreRefused(t *testing.T) {
	lab := newDirectLab(t, http.StatusOK)
	auth := jwt(time.Now().Add(time.Hour))
	lab.capabilities(auth)
	ctx := metadata.NewOutgoingContext(context.Background(), metadata.Pairs("authorization", auth, "x-tuist-account-handle", "tuist"))
	execute := func(action *re.Digest) codes.Code {
		stream, err := lab.client.Execute(ctx, &re.ExecuteRequest{InstanceName: "app", ActionDigest: action})
		if err == nil {
			_, err = stream.Recv()
		}
		return status.Code(err)
	}
	if code := execute(lab.sizedAction("6")); code != codes.InvalidArgument {
		t.Fatalf("unoffered size: %v", code)
	}
	action := lab.sizedAction("8")
	lab.store.fail = true
	lab.gateway.ActionReadBudget = time.Second
	if code := execute(action); code != codes.Unavailable {
		t.Fatalf("unreadable action: %v", code)
	}
	if lab.operations.Load() != 0 {
		t.Fatalf("operations %d; an action of unknown size must not run", lab.operations.Load())
	}
}

// An action the server sizes above a default VM goes to the control plane
// with its size key, even though it asks for no size; others keep the lease.
func TestActionsTheServerSizesUpAreNotLeased(t *testing.T) {
	lab := newDirectLab(t, http.StatusOK)
	action := func(output string, properties ...*re.Platform_Property) (*re.Digest, string) {
		command := &re.Command{Arguments: []string{"true"}, OutputPaths: []string{output}}
		platform := &re.Platform{Properties: append([]*re.Platform_Property{{Name: "OSFamily", Value: "Linux"}}, properties...)}
		return lab.store.message(&re.Action{CommandDigest: lab.store.message(command), Platform: platform}), worker.SizeKey(command, platform)
	}
	big, bigKey := action("bazel-out/k8-opt/bin/big")
	small, _ := action("bazel-out/k8-opt/bin/small")
	exact, exactKey := action("bazel-out/k8-opt/bin/exact", &re.Platform_Property{Name: worker.SizingProperty, Value: "off"})
	lab.sizedKeys = []string{bigKey, exactKey}
	auth := jwt(time.Now().Add(time.Hour))
	lab.capabilities(auth)
	lab.execute(auth)
	lab.awaitLease()
	before := lab.operations.Load()

	if code := lab.executeAction(auth, big); code != 3 || lab.operations.Load() != before+1 {
		t.Fatalf("exit %d, operations %d; want the control plane", code, lab.operations.Load())
	}
	if body := lab.submitted.Load().(map[string]any); body["size_key"] != bigKey || body["memory_gb"] != float64(4) || body["task_sizing"] != nil {
		t.Fatalf("submitted %v", body)
	}
	if code := lab.executeAction(auth, exact); code != 3 {
		t.Fatalf("exit %d; want the control plane", code)
	}
	if body := lab.submitted.Load().(map[string]any); body["task_sizing"] != false {
		t.Fatalf("tuist-task-sizing off was not sent: %v", body)
	}
	if code := lab.executeAction(auth, small); code != 7 || lab.operations.Load() != before+2 {
		t.Fatalf("exit %d, operations %d; want the lease", code, lab.operations.Load())
	}
}
