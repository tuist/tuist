package reapi

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	re "github.com/bazelbuild/remote-apis/build/bazel/remote/execution/v2"
	bs "google.golang.org/genproto/googleapis/bytestream"
	"google.golang.org/genproto/googleapis/rpc/errdetails"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/status"
	"google.golang.org/grpc/test/bufconn"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/durationpb"
	"google.golang.org/protobuf/types/known/timestamppb"
)

type memoryCAS struct {
	bs.UnimplementedByteStreamServer
	re.UnimplementedActionCacheServer
	re.UnimplementedContentAddressableStorageServer
	mu      sync.Mutex
	blobs   map[string][]byte
	actions map[string]*re.ActionResult
	writes  atomic.Int32
	// Set before issuing requests; only tests needing a read barrier use it.
	beforeRead   func(context.Context, string) error
	batchRead    func(context.Context, *re.BatchReadBlobsRequest) (*re.BatchReadBlobsResponse, error)
	beforeUpdate func()
	beforeWrite  func() error
	lookups      atomic.Int32
}

func (m *memoryCAS) BatchReadBlobs(ctx context.Context, request *re.BatchReadBlobsRequest) (*re.BatchReadBlobsResponse, error) {
	if m.batchRead == nil {
		return nil, status.Error(codes.Unimplemented, "streaming only")
	}
	return m.batchRead(ctx, request)
}

func (m *memoryCAS) put(b []byte) *re.Digest {
	m.mu.Lock()
	defer m.mu.Unlock()
	h := sha256.Sum256(b)
	d := &re.Digest{Hash: hex.EncodeToString(h[:]), SizeBytes: int64(len(b))}
	m.blobs[d.Hash] = b
	return d
}
func (m *memoryCAS) message(t *testing.T, v proto.Message) *re.Digest {
	t.Helper()
	b, err := proto.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	return m.put(b)
}
func (m *memoryCAS) Read(r *bs.ReadRequest, s bs.ByteStream_ReadServer) error {
	parts := strings.Split(r.ResourceName, "/")
	m.mu.Lock()
	b, ok := m.blobs[parts[len(parts)-2]]
	m.mu.Unlock()
	if m.beforeRead != nil {
		if err := m.beforeRead(s.Context(), parts[len(parts)-2]); err != nil {
			return err
		}
	}
	if !ok {
		return status.Error(codes.NotFound, "missing input")
	}
	return s.Send(&bs.ReadResponse{Data: b})
}
func (m *memoryCAS) Write(s bs.ByteStream_WriteServer) error {
	m.writes.Add(1)
	if m.beforeWrite != nil {
		if err := m.beforeWrite(); err != nil {
			return err
		}
	}
	var data []byte
	var resource string
	for {
		r, err := s.Recv()
		if err != nil {
			return err
		}
		if r.ResourceName != "" {
			resource = r.ResourceName
		}
		if int64(len(data)) != r.WriteOffset {
			return status.Error(codes.InvalidArgument, "offset")
		}
		data = append(data, r.Data...)
		if r.FinishWrite {
			break
		}
	}
	parts := strings.Split(resource, "/")
	h := sha256.Sum256(data)
	if hex.EncodeToString(h[:]) != parts[len(parts)-2] {
		return status.Error(codes.InvalidArgument, "digest")
	}
	m.put(data)
	return s.SendAndClose(&bs.WriteResponse{CommittedSize: int64(len(data))})
}
func (m *memoryCAS) GetActionResult(_ context.Context, r *re.GetActionResultRequest) (*re.ActionResult, error) {
	m.lookups.Add(1)
	m.mu.Lock()
	defer m.mu.Unlock()
	if result, ok := m.actions[r.ActionDigest.Hash]; ok {
		return proto.Clone(result).(*re.ActionResult), nil
	}
	return nil, status.Error(codes.NotFound, "miss")
}
func (m *memoryCAS) UpdateActionResult(_ context.Context, r *re.UpdateActionResultRequest) (*re.ActionResult, error) {
	if m.beforeUpdate != nil {
		m.beforeUpdate()
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	m.actions[r.ActionDigest.Hash] = proto.Clone(r.ActionResult).(*re.ActionResult)
	return r.ActionResult, nil
}

func TestWorkerLeavesCachePublicationToCaller(t *testing.T) {
	w, m := harness(t)
	m.beforeUpdate = func() { t.Fatal("worker published to the action cache") }
	for _, test := range []struct {
		cmd        string
		doNotCache bool
		cacheable  bool
	}{{"true", false, true}, {"exit 3", false, false}, {"true", true, false}} {
		d := action(t, m, test.cmd, &re.Directory{}, nil)
		if test.doNotCache {
			var a re.Action
			proto.Unmarshal(m.blobs[d.Hash], &a)
			a.DoNotCache = true
			d = m.message(t, &a)
		}
		w.Root = filepath.Join(t.TempDir(), "action")
		response, cacheable := w.Execute(context.Background(), d)
		if response.Status.Code != 0 || cacheable != test.cacheable {
			t.Fatalf("%s: cacheable %v, response %v", test.cmd, cacheable, response)
		}
	}
}

func TestPublishedResultLeavesOutTheExecutorsUsage(t *testing.T) {
	w, m := harness(t)
	d := action(t, m, "true", &re.Directory{}, nil)
	response, cacheable := w.Execute(context.Background(), d)
	if !cacheable {
		t.Fatalf("not cacheable: %v", response)
	}
	usage, err := usageMetadata(Usage{CPUMs: 7, VCPUs: 2, MemoryGB: 4})
	if err != nil {
		t.Fatal(err)
	}
	response.Result.ExecutionMetadata.AuxiliaryMetadata = append(response.Result.ExecutionMetadata.AuxiliaryMetadata, usage)
	if err := w.CAS.PublishResult(context.Background(), d, response.Result); err != nil {
		t.Fatal(err)
	}
	stored, err := m.GetActionResult(context.Background(), &re.GetActionResultRequest{ActionDigest: d})
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := ReadUsage(stored.ExecutionMetadata); ok || stored.ExitCode != 0 || stored.ExecutionMetadata.GetWorker() == "" {
		t.Fatalf("stored result: %v", stored)
	}
	if _, ok := ReadUsage(response.Result.ExecutionMetadata); !ok {
		t.Fatal("publishing changed the response the gateway still needs")
	}
}

// publish stands in for the gateway, which stores cacheable results.
func publish(t *testing.T, m *memoryCAS, d *re.Digest, response *re.ExecuteResponse, cacheable bool) {
	t.Helper()
	if !cacheable {
		t.Fatal("successful result is not cacheable")
	}
	if _, err := m.UpdateActionResult(context.Background(), &re.UpdateActionResultRequest{ActionDigest: d, ActionResult: response.Result}); err != nil {
		t.Fatal(err)
	}
}

func harness(t *testing.T) (*Worker, *memoryCAS) {
	t.Helper()
	memory := &memoryCAS{blobs: map[string][]byte{}, actions: map[string]*re.ActionResult{}}
	listener := bufconn.Listen(1 << 20)
	server := grpc.NewServer()
	bs.RegisterByteStreamServer(server, memory)
	re.RegisterActionCacheServer(server, memory)
	re.RegisterContentAddressableStorageServer(server, memory)
	go server.Serve(listener)
	t.Cleanup(server.Stop)
	conn, err := grpc.NewClient("passthrough:///cas", grpc.WithTransportCredentials(insecure.NewCredentials()), grpc.WithContextDialer(func(context.Context, string) (net.Conn, error) { return listener.Dial() }))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	return &Worker{CAS: NewCAS(conn, "project"), Root: filepath.Join(t.TempDir(), "action"), Image: "sha-test"}, memory
}

func action(t *testing.T, m *memoryCAS, command string, inputs *re.Directory, outputs []string) *re.Digest {
	c := &re.Command{Arguments: []string{"/bin/sh", "-c", command}, OutputPaths: outputs, EnvironmentVariables: []*re.Command_EnvironmentVariable{{Name: "PATH", Value: "/usr/bin:/bin"}}}
	return m.message(t, &re.Action{CommandDigest: m.message(t, c), InputRootDigest: m.message(t, inputs), Platform: &re.Platform{Properties: []*re.Platform_Property{{Name: "OSFamily", Value: "Linux"}, {Name: "Arch", Value: "amd64"}, {Name: "tuist-image", Value: "sha-test"}}}})
}

func TestMissingInputRetainsBazelRetryDetails(t *testing.T) {
	w, m := harness(t)
	missing := &re.Digest{Hash: strings.Repeat("a", 64), SizeBytes: 5}
	d := action(t, m, "true", &re.Directory{Files: []*re.FileNode{{Name: "missing", Digest: missing}}}, nil)
	response, _ := w.Execute(context.Background(), d)
	s := status.FromProto(response.Status)
	if s.Code() != codes.FailedPrecondition || len(s.Details()) != 1 {
		t.Fatalf("missing input status: %v", response)
	}
	detail, ok := s.Details()[0].(*errdetails.PreconditionFailure)
	if !ok || len(detail.Violations) != 1 || detail.Violations[0].Type != "MISSING" || detail.Violations[0].Subject != "blobs/"+missing.Hash+"/5" {
		t.Fatalf("missing input details: %v", s.Details())
	}
}

// The first connection reaches a cache that lacks an input the client
// uploaded to another (a primary that moved); the worker reads it again on a
// new connection and uploads its outputs there.
func TestMissingInputIsReadAgainOnANewConnection(t *testing.T) {
	for _, batched := range []bool{false, true} {
		t.Run(fmt.Sprintf("batched=%v", batched), func(t *testing.T) {
			w, stale := harness(t)
			current := &memoryCAS{blobs: map[string][]byte{}, actions: map[string]*re.ActionResult{}}
			if batched {
				stale.batchRead = func(_ context.Context, r *re.BatchReadBlobsRequest) (*re.BatchReadBlobsResponse, error) {
					return batchResponse(stale, r), nil
				}
				current.batchRead = func(_ context.Context, r *re.BatchReadBlobsRequest) (*re.BatchReadBlobsResponse, error) {
					return batchResponse(current, r), nil
				}
			}
			d := action(t, stale, "cat input > output", &re.Directory{Files: []*re.FileNode{{Name: "input", Digest: current.put([]byte("uploaded after the move\n"))}}}, []string{"output"})
			for hash, b := range stale.blobs {
				current.blobs[hash] = b
			}
			var reconnects atomic.Int32
			w.CAS.Reconnect = func() (grpc.ClientConnInterface, error) {
				reconnects.Add(1)
				return serveMemory(t, current), nil
			}
			response, _ := w.Execute(context.Background(), d)
			if response.Status.GetCode() != 0 || response.Result.GetExitCode() != 0 || len(response.Result.GetOutputFiles()) != 1 {
				t.Fatalf("execute: %v", response)
			}
			if reconnects.Load() != 1 {
				t.Fatalf("%d reconnects; want one", reconnects.Load())
			}
			if string(current.blobs[response.Result.OutputFiles[0].Digest.Hash]) != "uploaded after the move\n" {
				t.Fatal("outputs were not uploaded on the new connection")
			}
		})
	}
	// An input the new primary receives from its replica after the reconnect
	// is waited for.
	t.Run("replicated later", func(t *testing.T) {
		w, stale := harness(t)
		current := &memoryCAS{blobs: map[string][]byte{}, actions: map[string]*re.ActionResult{}}
		late := []byte("replicated after the move\n")
		h := sha256.Sum256(late)
		digest := &re.Digest{Hash: hex.EncodeToString(h[:]), SizeBytes: int64(len(late))}
		d := action(t, stale, "cat input > output", &re.Directory{Files: []*re.FileNode{{Name: "input", Digest: digest}}}, []string{"output"})
		for hash, b := range stale.blobs {
			current.blobs[hash] = b
		}
		w.CAS.Reconnect = func() (grpc.ClientConnInterface, error) {
			time.AfterFunc(400*time.Millisecond, func() { current.put(late) })
			return serveMemory(t, current), nil
		}
		response, _ := w.Execute(context.Background(), d)
		if response.Status.GetCode() != 0 || response.Result.GetExitCode() != 0 {
			t.Fatalf("execute: %v", response)
		}
	})
	// An input missing everywhere still fails the action, after one reconnect
	// and at most the wait budget.
	w, m := harness(t)
	missing := &re.Digest{Hash: strings.Repeat("b", 64), SizeBytes: 5}
	d := action(t, m, "true", &re.Directory{Files: []*re.FileNode{{Name: "missing", Digest: missing}}}, nil)
	var reconnects atomic.Int32
	w.CAS.Reconnect = func() (grpc.ClientConnInterface, error) {
		reconnects.Add(1)
		return serveMemory(t, m), nil
	}
	started := time.Now()
	response, _ := w.Execute(context.Background(), d)
	if status.FromProto(response.Status).Code() != codes.FailedPrecondition || reconnects.Load() != 1 {
		t.Fatalf("input missing everywhere: %v after %d reconnects", response, reconnects.Load())
	}
	if took := time.Since(started); took > missingWaitBudget+time.Second {
		t.Fatalf("input missing everywhere failed after %s", took)
	}
}

func serveMemory(t *testing.T, m *memoryCAS) *grpc.ClientConn {
	t.Helper()
	listener := bufconn.Listen(1 << 20)
	server := grpc.NewServer()
	bs.RegisterByteStreamServer(server, m)
	re.RegisterActionCacheServer(server, m)
	re.RegisterContentAddressableStorageServer(server, m)
	go server.Serve(listener)
	t.Cleanup(server.Stop)
	conn, err := grpc.NewClient("passthrough:///cas", grpc.WithTransportCredentials(insecure.NewCredentials()), grpc.WithContextDialer(func(context.Context, string) (net.Conn, error) { return listener.Dial() }))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	return conn
}

func TestWorkerCompilesAndRunsCProgram(t *testing.T) {
	if _, err := os.Stat("/usr/bin/cc"); os.IsNotExist(err) {
		t.Skip("requires a C compiler (run on the native Linux CI runner)")
	}
	w, m := harness(t)
	source := m.put([]byte("#include <stdio.h>\nint main(void) { puts(\"remote compilation\"); return 0; }\n"))
	d := action(t, m, "/usr/bin/cc hello.c -o hello && ./hello", &re.Directory{Files: []*re.FileNode{{Name: "hello.c", Digest: source}}}, []string{"hello"})
	response, _ := w.Execute(context.Background(), d)
	if response.Status.Code != 0 || response.Result.GetExitCode() != 0 || len(response.Result.GetOutputFiles()) != 1 {
		t.Fatalf("compile and run: %v", response)
	}
	if !response.Result.OutputFiles[0].IsExecutable || string(m.blobs[response.Result.StdoutDigest.Hash]) != "remote compilation\n" {
		t.Fatalf("compiled output: %v", response.Result)
	}
}

func TestWorkerRoundTripAndCache(t *testing.T) {
	w, m := harness(t)
	d := action(t, m, "cat input > output; chmod +x output; mkdir -p tree/nested; cp input tree/nested/copy; printf 'compiler log'; printf 'warning' >&2", &re.Directory{Files: []*re.FileNode{{Name: "input", Digest: m.put([]byte("hello\n"))}}}, []string{"output", "tree"})
	response, cacheable := w.Execute(context.Background(), d)
	if response.Status.Code != 0 || response.Result.GetExitCode() != 0 {
		t.Fatalf("execute: %v", response)
	}
	result := response.Result
	timing := result.ExecutionMetadata
	timestamps := []*timestamppb.Timestamp{timing.WorkerStartTimestamp, timing.InputFetchStartTimestamp,
		timing.InputFetchCompletedTimestamp, timing.ExecutionStartTimestamp, timing.ExecutionCompletedTimestamp,
		timing.OutputUploadStartTimestamp, timing.OutputUploadCompletedTimestamp, timing.WorkerCompletedTimestamp}
	for i, timestamp := range timestamps {
		if timestamp == nil || timestamp.CheckValid() != nil || (i > 0 && timestamp.AsTime().Before(timestamps[i-1].AsTime())) {
			t.Fatalf("invalid worker phase chronology: %v", timing)
		}
	}
	if len(result.OutputFiles) != 1 || !result.OutputFiles[0].IsExecutable {
		t.Fatalf("outputs: %v", result)
	}
	if string(m.blobs[result.StdoutDigest.Hash]) != "compiler log" || string(m.blobs[result.StderrDigest.Hash]) != "warning" {
		t.Fatal("logs not uploaded")
	}
	if string(m.blobs[result.OutputFiles[0].Digest.Hash]) != "hello\n" {
		t.Fatal("wrong output")
	}
	var tree re.Tree
	if err := proto.Unmarshal(m.blobs[result.OutputDirectories[0].TreeDigest.Hash], &tree); err != nil {
		t.Fatal(err)
	}
	if len(tree.Root.Directories) != 1 || len(tree.Children) != 1 || tree.Children[0].Files[0].Name != "copy" {
		t.Fatalf("tree: %v", &tree)
	}
	// Clients check the action cache before Execute; the worker never does.
	publish(t, m, d, response, cacheable)
	w.Root = filepath.Join(t.TempDir(), "again")
	response, _ = w.Execute(context.Background(), d)
	if response.CachedResult || response.Status.Code != 0 || response.Result.GetExitCode() != 0 {
		t.Fatalf("second execution: %v", response)
	}
	if _, err := os.Stat(w.Root); err != nil {
		t.Fatal("second execution did not run the action")
	}
	if m.lookups.Load() != 0 {
		t.Fatal("worker looked the action up in the action cache")
	}
}

func TestWorkerFailureAndTimeout(t *testing.T) {
	for _, test := range []struct {
		name, cmd string
		timeout   time.Duration
		code      codes.Code
		exit      int32
	}{
		{"failure", "printf failed >&2; exit 7", 0, codes.OK, 7},
		{"timeout", "sleep 30", 30 * time.Millisecond, codes.DeadlineExceeded, 124},
		// Bazel's "eternal" test timeout: runs, under the worker's ceiling.
		{"timeout above the ceiling", "exit 0", time.Hour, codes.OK, 0},
	} {
		t.Run(test.name, func(t *testing.T) {
			w, m := harness(t)
			d := action(t, m, test.cmd, &re.Directory{}, nil)
			if test.timeout > 0 {
				var a re.Action
				proto.Unmarshal(m.blobs[d.Hash], &a)
				a.Timeout = durationpb.New(test.timeout)
				d = m.message(t, &a)
			}
			r, _ := w.Execute(context.Background(), d)
			if r.Status.Code != int32(test.code) || r.Result.GetExitCode() != test.exit {
				t.Fatalf("response: %v", r)
			}
			if len(m.actions) != 0 {
				t.Fatal("failed action was cached")
			}
		})
	}
}

func TestWorkerRejectsUntrustedInput(t *testing.T) {
	for _, test := range []struct {
		name  string
		input func(*memoryCAS) *re.Directory
		code  codes.Code
	}{
		{"traversal", func(m *memoryCAS) *re.Directory {
			return &re.Directory{Files: []*re.FileNode{{Name: "../escape", Digest: m.put(nil)}}}
		}, codes.InvalidArgument},
		{"duplicate", func(m *memoryCAS) *re.Directory {
			return &re.Directory{Files: []*re.FileNode{{Name: "x", Digest: m.put(nil)}, {Name: "x", Digest: m.put(nil)}}}
		}, codes.InvalidArgument},
		{"symlink", func(m *memoryCAS) *re.Directory {
			return &re.Directory{Symlinks: []*re.SymlinkNode{{Name: "escape", Target: "/etc/passwd"}}}
		}, codes.InvalidArgument},
		{"corrupt", func(m *memoryCAS) *re.Directory {
			d := m.put([]byte("right"))
			m.blobs[d.Hash] = []byte("wrong")
			return &re.Directory{Files: []*re.FileNode{{Name: "x", Digest: d}}}
		}, codes.DataLoss},
	} {
		t.Run(test.name, func(t *testing.T) {
			w, m := harness(t)
			d := action(t, m, "touch executed", test.input(m), nil)
			r, _ := w.Execute(context.Background(), d)
			if r.Status.Code != int32(test.code) {
				t.Fatalf("response: %v", r)
			}
			if _, err := os.Stat(filepath.Join(w.Root, "executed")); !os.IsNotExist(err) {
				t.Fatal("invalid input executed")
			}
		})
	}
}

func TestWorkerRequiresImageAndExplicitEnvironment(t *testing.T) {
	w, m := harness(t)
	d := action(t, m, "printf '%s' \"${SBX_EXECUTION_TOKEN-unset}\"", &re.Directory{}, nil)
	r, _ := w.Execute(context.Background(), d)
	if r.Status.Code != 0 || string(m.blobs[r.Result.StdoutDigest.Hash]) != "unset" {
		t.Fatalf("environment: %v", r)
	}
	// An action pinned to the template's rootfs identity runs on a VM of a
	// newer tag built from the same rootfs.
	w.Image, w.RootfsImage = "other", "sha-test"
	if r, _ = w.Execute(context.Background(), d); r.Status.Code != 0 {
		t.Fatalf("rootfs pin: %v", r)
	}
	// Any other pin fails and says how to fix it.
	w.RootfsImage = "sha-rootfs"
	r, _ = w.Execute(context.Background(), d)
	if r.Status.Code != int32(codes.FailedPrecondition) || !strings.Contains(r.Status.Message, `pinned to execution image "sha-test"`) || !strings.Contains(r.Status.Message, `runs "sha-rootfs"`) || !strings.Contains(r.Status.Message, "tuist bazel setup --remote-execution") {
		t.Fatalf("stale pin: %v", r)
	}
	// A control plane that sends no rootfs identity keeps the exact tag.
	w.RootfsImage = ""
	if r, _ = w.Execute(context.Background(), d); r.Status.Code != int32(codes.FailedPrecondition) {
		t.Fatalf("image: %v", r)
	}
}

// A macOS worker runs only macOS actions for the Xcode its VM was chosen
// for, and a Linux worker none of them.
func TestWorkerRunsOnlyItsOwnPlatform(t *testing.T) {
	darwin := func(m *memoryCAS, properties ...*re.Platform_Property) *re.Digest {
		c := &re.Command{Arguments: []string{"/bin/sh", "-c", "true"}, EnvironmentVariables: []*re.Command_EnvironmentVariable{{Name: "PATH", Value: "/usr/bin:/bin"}}}
		properties = append([]*re.Platform_Property{{Name: "OSFamily", Value: "Darwin"}, {Name: "Arch", Value: "arm64"}}, properties...)
		return m.message(t, &re.Action{CommandDigest: m.message(t, c), InputRootDigest: m.message(t, &re.Directory{}), Platform: &re.Platform{Properties: properties}})
	}
	xcode := &re.Platform_Property{Name: XcodeProperty, Value: "27.2"}
	for _, tc := range []struct {
		name   string
		darwin bool
		xcode  string
		action func(*memoryCAS) *re.Digest
		code   codes.Code
	}{
		{"macOS action on macOS", true, "", func(m *memoryCAS) *re.Digest { return darwin(m) }, codes.OK},
		{"its Xcode", true, "27.2", func(m *memoryCAS) *re.Digest { return darwin(m, xcode) }, codes.OK},
		{"another Xcode", true, "27.3", func(m *memoryCAS) *re.Digest { return darwin(m, xcode) }, codes.FailedPrecondition},
		{"no Xcode on a VM chosen for one", true, "27.2", func(m *memoryCAS) *re.Digest { return darwin(m) }, codes.FailedPrecondition},
		{"Linux action on macOS", true, "", func(m *memoryCAS) *re.Digest { return action(t, m, "true", &re.Directory{}, nil) }, codes.FailedPrecondition},
		{"macOS action on Linux", false, "", func(m *memoryCAS) *re.Digest { return darwin(m) }, codes.FailedPrecondition},
	} {
		t.Run(tc.name, func(t *testing.T) {
			w, m := harness(t)
			w.Darwin, w.Xcode = tc.darwin, tc.xcode
			if r, _ := w.Execute(context.Background(), tc.action(m)); r.Status.Code != int32(tc.code) {
				t.Fatalf("status %v; want %v", r.Status, tc.code)
			}
		})
	}
}

func TestWorkerKeepsTemporaryFilesOnTheWorkspaceDisk(t *testing.T) {
	w, m := harness(t)
	d := action(t, m, `printf x > "$TMPDIR/scratch" && printf '%s' "$TMPDIR"`, &re.Directory{}, nil)
	r, _ := w.Execute(context.Background(), d)
	if r.Status.Code != 0 || r.Result.ExitCode != 0 {
		t.Fatalf("execution: %v", r)
	}
	tmp := string(m.blobs[r.Result.StdoutDigest.Hash])
	// Beside the input root, so on its disk, but never collected as an output.
	if filepath.Dir(tmp) != filepath.Dir(w.Root) || tmp == w.Root {
		t.Fatalf("TMPDIR %q; want a directory beside %q", tmp, w.Root)
	}
	if _, err := os.Stat(tmp); !os.IsNotExist(err) {
		t.Fatalf("TMPDIR %q outlived the action: %v", tmp, err)
	}

	w, m = harness(t)
	c := &re.Command{Arguments: []string{"/bin/sh", "-c", `printf '%s' "$TMPDIR"`}, EnvironmentVariables: []*re.Command_EnvironmentVariable{{Name: "PATH", Value: "/usr/bin:/bin"}, {Name: "TMPDIR", Value: "/chosen"}}}
	d = m.message(t, &re.Action{CommandDigest: m.message(t, c), InputRootDigest: m.message(t, &re.Directory{}), Platform: &re.Platform{Properties: []*re.Platform_Property{{Name: "OSFamily", Value: "Linux"}, {Name: "Arch", Value: "amd64"}, {Name: "tuist-image", Value: "sha-test"}}}})
	if r, _ = w.Execute(context.Background(), d); r.Status.Code != 0 || string(m.blobs[r.Result.StdoutDigest.Hash]) != "/chosen" {
		t.Fatalf("an action's own TMPDIR must win: %v", r)
	}
}

func withProperty(t *testing.T, m *memoryCAS, d *re.Digest, name, value string) *re.Digest {
	t.Helper()
	var a re.Action
	if err := proto.Unmarshal(m.blobs[d.Hash], &a); err != nil {
		t.Fatal(err)
	}
	a.Platform.Properties = append(a.Platform.Properties, &re.Platform_Property{Name: name, Value: value})
	return m.message(t, &a)
}

func TestWorkerRunsOnlyInAVMOfTheRequestedSize(t *testing.T) {
	for _, test := range []struct {
		name, value string
		vm          int
		code        codes.Code
	}{
		{"default VM is the smallest size", "4", 0, codes.OK},
		{"larger VM", "8", 8, codes.OK},
		{"smaller VM than requested", "8", 4, codes.FailedPrecondition},
		{"default VM for a larger request", "16", 0, codes.FailedPrecondition},
		{"unoffered size", "6", 16, codes.InvalidArgument},
		{"non-canonical size", "08", 16, codes.InvalidArgument},
	} {
		t.Run(test.name, func(t *testing.T) {
			w, m := harness(t)
			w.MemoryGB = test.vm
			d := withProperty(t, m, action(t, m, "touch executed", &re.Directory{}, nil), MemoryProperty, test.value)
			r, _ := w.Execute(context.Background(), d)
			if r.Status.Code != int32(test.code) {
				t.Fatalf("response: %v", r)
			}
			if _, err := os.Stat(filepath.Join(w.Root, "executed")); (err == nil) != (test.code == codes.OK) {
				t.Fatalf("executed: %v", err)
			}
		})
	}
	// Without the property the control plane picked the size, even one
	// smaller than DefaultMemoryGB.
	w, m := harness(t)
	w.MemoryGB = 2
	if r, _ := w.Execute(context.Background(), action(t, m, "touch executed", &re.Directory{}, nil)); r.Status.Code != int32(codes.OK) {
		t.Fatalf("no size in a 2 GB VM: %v", r)
	}
	if r, _ := w.Execute(context.Background(), withProperty(t, m, action(t, m, "true", &re.Directory{}, nil), MemoryProperty, "4")); r.Status.Code != int32(codes.FailedPrecondition) {
		t.Fatalf("4 GB asked in a 2 GB VM: %v", r)
	}
	w, m = harness(t)
	d := withProperty(t, m, action(t, m, "true", &re.Directory{}, nil), "other", "x")
	if r, _ := w.Execute(context.Background(), d); r.Status.Code != int32(codes.FailedPrecondition) {
		t.Fatalf("unknown property: %v", r)
	}
}

func TestWorkerExplainsOOMKillsAndSignals(t *testing.T) {
	for _, test := range []struct {
		name, cmd string
		vm        int
		kills     int64
		exit      int32
		stderr    string
	}{
		// A wrapper whose child the OOM killer ended, like rules_rust's process_wrapper.
		{"oom kill behind a wrapper", "printf partial >&2; exit 1", 0, 2, 1, "partial\ntuist: this action ran out of memory: the kernel's OOM killer ended 2 of its processes in a remote execution VM with 4 GB. Where automatic task sizing is on, its next run gets a larger VM; otherwise run it in one by adding exec_properties = {\"tuist-memory-gb\": \"8\"} to its target.\n"},
		{"oom kill in the largest VM", "exit 1", 16, 1, 1, "\ntuist: this action ran out of memory: the kernel's OOM killer ended 1 of its processes in a remote execution VM with 16 GB. That is the largest VM size.\n"},
		{"oom kill without failure", "printf ok >&2", 0, 1, 0, "ok"},
		{"signal", "kill -TERM $$", 0, 0, 128, "\ntuist: the action's command was killed by signal 15 (terminated).\n"},
		{"plain failure", "printf failed >&2; exit 3", 0, 0, 3, "failed"},
	} {
		t.Run(test.name, func(t *testing.T) {
			w, m := harness(t)
			w.MemoryGB = test.vm
			reads := int64(40)
			w.OOMKills = func() (int64, bool) {
				n := reads
				reads += test.kills
				return n, true
			}
			r, _ := w.Execute(context.Background(), action(t, m, test.cmd, &re.Directory{}, nil))
			if r.Status.Code != 0 || r.Result.GetExitCode() != test.exit {
				t.Fatalf("response: %v", r)
			}
			if got := string(m.blobs[r.Result.GetStderrDigest().GetHash()]); got != test.stderr {
				t.Fatalf("stderr: %q, want %q", got, test.stderr)
			}
		})
	}
}

func TestCASReadsOutputFromStart(t *testing.T) {
	w, m := harness(t)
	f, err := os.CreateTemp(t.TempDir(), "log")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	io.WriteString(f, "all log bytes")
	d, err := w.CAS.Write(context.Background(), f)
	if err != nil {
		t.Fatal(err)
	}
	if string(m.blobs[d.Hash]) != "all log bytes" {
		t.Fatal("seek was not reset")
	}
}

func TestEmptyLogsDoNotUploadBlobs(t *testing.T) {
	w, m := harness(t)
	d := action(t, m, "true", &re.Directory{}, nil)
	result, cacheable := w.Execute(context.Background(), d)
	if result.Status.Code != 0 || result.Result.ExitCode != 0 {
		t.Fatalf("execution: %v", result)
	}
	if result.Result.StdoutDigest != nil || result.Result.StderrDigest != nil {
		t.Fatalf("empty logs have digests: %v", result.Result)
	}
	if m.writes.Load() != 0 {
		t.Fatal("silent action uploaded empty log blobs")
	}
	if !cacheable {
		t.Fatal("a successful silent action is cacheable")
	}
}

func TestInputDownloadsAreBoundedAndCompleteBeforeExecution(t *testing.T) {
	w, m := harness(t)
	dir := &re.Directory{}
	inputs := map[string]bool{}
	for i := range 32 {
		digest := m.put([]byte(fmt.Sprintf("input %d\n", i)))
		inputs[digest.Hash] = true
		dir.Files = append(dir.Files, &re.FileNode{Name: fmt.Sprintf("input-%02d", i), Digest: digest, IsExecutable: i%2 == 0})
	}
	barrier := make(chan struct{})
	var arrivals, active, peak atomic.Int32
	m.beforeRead = func(ctx context.Context, hash string) error {
		if !inputs[hash] {
			return nil
		}
		n := active.Add(1)
		defer active.Add(-1)
		for old := peak.Load(); n > old && !peak.CompareAndSwap(old, n); old = peak.Load() {
		}
		if arrivals.Add(1) == inputDownloadConcurrency {
			close(barrier)
		}
		select {
		case <-barrier:
			return nil
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	digest := action(t, m, "cat input-* > output", dir, []string{"output"})
	response, _ := w.Execute(ctx, digest)
	if response.Status.Code != 0 || response.Result.GetExitCode() != 0 {
		t.Fatalf("parallel materialization: %v", response)
	}
	if peak.Load() != inputDownloadConcurrency || arrivals.Load() != 32 {
		t.Fatalf("parallelism peak=%d, completed=%d", peak.Load(), arrivals.Load())
	}
	var expected strings.Builder
	for i, input := range dir.Files {
		fmt.Fprintf(&expected, "input %d\n", i)
		info, err := os.Stat(filepath.Join(w.Root, input.Name))
		if err != nil || (info.Mode()&0111 != 0) != input.IsExecutable {
			t.Fatalf("materialized mode for %s: %v %v", input.Name, info, err)
		}
	}
	if string(m.blobs[response.Result.OutputFiles[0].Digest.Hash]) != expected.String() {
		t.Fatal("command ran before inputs were completely materialized")
	}
}

func TestRepeatedInputBlobIsReadOnce(t *testing.T) {
	w, m := harness(t)
	shared := m.put(bytes.Repeat([]byte("libLLVM"), 100_000))
	other := m.put([]byte("other\n"))
	tool := m.put(bytes.Repeat([]byte("llvm"), 100_000))
	var reads sync.Map
	m.beforeRead = func(_ context.Context, hash string) error {
		n, _ := reads.LoadOrStore(hash, new(atomic.Int32))
		n.(*atomic.Int32).Add(1)
		return nil
	}
	lib := &re.Directory{Files: []*re.FileNode{{Name: "lib.so", Digest: shared, IsExecutable: true}}}
	libDigest := m.message(t, lib)
	// Two copies beside each other download concurrently; two more sit in sibling directories.
	inputs := &re.Directory{
		Files: []*re.FileNode{
			{Name: "a.so", Digest: shared}, {Name: "b.so", Digest: shared, IsExecutable: true},
			{Name: "clang", Digest: tool, IsExecutable: true}, {Name: "clang++", Digest: tool, IsExecutable: true}, {Name: "ld.lld", Digest: tool, IsExecutable: true},
			{Name: "other", Digest: other},
		},
		Directories: []*re.DirectoryNode{{Name: "exec", Digest: libDigest}, {Name: "target", Digest: libDigest}},
	}
	response, _ := w.Execute(context.Background(), action(t, m, "cat a.so b.so exec/lib.so target/lib.so other > output", inputs, []string{"output"}))
	if response.Status.Code != 0 || response.Result.GetExitCode() != 0 {
		t.Fatalf("execution: %v", response)
	}
	if n, _ := reads.Load(shared.Hash); n.(*atomic.Int32).Load() != 1 {
		t.Fatalf("shared blob read %d times, want 1", n.(*atomic.Int32).Load())
	}
	want := strings.Repeat(string(m.blobs[shared.Hash]), 4) + "other\n"
	if string(m.blobs[response.Result.OutputFiles[0].Digest.Hash]) != want {
		t.Fatal("copied inputs differ from the blob")
	}
	for p, executable := range map[string]bool{"a.so": false, "b.so": true, "exec/lib.so": true, "target/lib.so": true} {
		info, err := os.Stat(filepath.Join(w.Root, p))
		if err != nil || (info.Mode()&0111 != 0) != executable {
			t.Fatalf("mode of %s: %v %v", p, info, err)
		}
	}
	// Copies of one mode are links to one file, so a multi-call toolchain
	// binary takes its size once in the workspace, not once per name.
	var inode uint64
	for _, p := range []string{"clang", "clang++", "ld.lld"} {
		info, err := os.Stat(filepath.Join(w.Root, p))
		if err != nil {
			t.Fatal(err)
		}
		if ino := info.Sys().(*syscall.Stat_t).Ino; inode == 0 {
			inode = ino
		} else if ino != inode {
			t.Fatalf("%s is a separate copy", p)
		}
	}
}

func TestInputDownloadFailureCancelsPeersAndDoesNotExecute(t *testing.T) {
	w, m := harness(t)
	dir := &re.Directory{}
	inputs := map[string]bool{}
	for i := range inputDownloadConcurrency {
		digest := m.put([]byte(fmt.Sprintf("input %d", i)))
		inputs[digest.Hash] = true
		dir.Files = append(dir.Files, &re.FileNode{Name: fmt.Sprintf("input-%d", i), Digest: digest})
	}
	missing := dir.Files[0].Digest
	delete(m.blobs, missing.Hash)
	barrier := make(chan struct{})
	stopped := make(chan struct{}, inputDownloadConcurrency-1)
	var arrivals atomic.Int32
	m.beforeRead = func(ctx context.Context, hash string) error {
		if !inputs[hash] {
			return nil
		}
		if arrivals.Add(1) == inputDownloadConcurrency {
			close(barrier)
		}
		select {
		case <-barrier:
		case <-ctx.Done():
			return ctx.Err()
		}
		if hash == missing.Hash {
			return nil
		}
		<-ctx.Done()
		stopped <- struct{}{}
		return ctx.Err()
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	digest := action(t, m, "touch executed", dir, nil)
	response, _ := w.Execute(ctx, digest)
	if response.Status.Code != int32(codes.FailedPrecondition) {
		t.Fatalf("lost the original missing-input error: %v", response)
	}
	for range inputDownloadConcurrency - 1 {
		select {
		case <-stopped:
		case <-ctx.Done():
			t.Fatal("peer download did not cancel")
		}
	}
	if _, err := os.Stat(filepath.Join(w.Root, "executed")); !os.IsNotExist(err) {
		t.Fatal("command ran after input download failed")
	}
}

// Bazel prints only the status message, so a refusal has to say which limit.
func TestTransferBudgetRefusalNamesTheLimit(t *testing.T) {
	w, m := harness(t)
	input := m.put(bytes.Repeat([]byte("x"), 4096))
	d := action(t, m, "true", &re.Directory{Files: []*re.FileNode{{Name: "input", Digest: input}}}, nil)
	w.CAS.transferred = MaxTransfer - 2048
	response, _ := w.Execute(context.Background(), d)
	if response.Status.Code != int32(codes.ResourceExhausted) || response.Status.Message != "action transfer budget exceeded" {
		t.Fatalf("budget refusal: %v", response.Status)
	}
}

func TestConcurrentTransfersCannotExceedActionBudget(t *testing.T) {
	cas := &CAS{}
	var successes atomic.Int32
	var workers sync.WaitGroup
	for range 32 {
		workers.Go(func() {
			err := cas.reserve(MaxBlob)
			if err == nil {
				successes.Add(1)
			} else if status.Code(err) != codes.ResourceExhausted {
				t.Errorf("unexpected reservation error: %v", err)
			}
		})
	}
	workers.Wait()
	if int64(successes.Load()) != MaxTransfer/MaxBlob || cas.transferred != MaxTransfer {
		t.Fatalf("transfer limit escaped: successes=%d bytes=%d", successes.Load(), cas.transferred)
	}
}

// Each new blob costs the CAS a durable write; concurrent uploads share it.
func TestOutputsUploadConcurrently(t *testing.T) {
	w, m := harness(t)
	var inFlight atomic.Int32
	all := make(chan struct{})
	m.beforeWrite = func() error {
		if inFlight.Add(1) == 3 {
			close(all)
		}
		select {
		case <-all:
			return nil
		case <-time.After(2 * time.Second):
			return status.Error(codes.DeadlineExceeded, "outputs were uploaded one at a time")
		}
	}
	d := action(t, m, "printf a > a; printf b > b; printf c > c", &re.Directory{}, []string{"a", "b", "c"})
	result, _ := w.Execute(context.Background(), d)
	if result.Status.Code != 0 || len(result.Result.OutputFiles) != 3 {
		t.Fatalf("execution: %v", result)
	}
	for _, f := range result.Result.OutputFiles {
		if _, ok := m.blobs[f.Digest.Hash]; !ok {
			t.Fatalf("output %s missing from CAS", f.Path)
		}
	}
}

func TestIdenticalOutputsUploadOnce(t *testing.T) {
	w, m := harness(t)
	d := action(t, m, "printf same > a; printf same > b; mkdir c; printf same > c/d", &re.Directory{}, []string{"a", "b", "c"})
	result, _ := w.Execute(context.Background(), d)
	if result.Status.Code != 0 || len(result.Result.OutputFiles) != 2 || len(result.Result.OutputDirectories) != 1 {
		t.Fatalf("execution: %v", result)
	}
	// One file blob and one tree.
	if got := m.writes.Load(); got != 2 {
		t.Fatalf("uploaded %d blobs, want 2", got)
	}
}

// A macOS worker reads outputs as root in a VM later actions share, so it
// uploads only the action user's files and the inputs it linked itself.
func TestDarwinOutputsOfAnotherUserAreRefused(t *testing.T) {
	content := []byte("linked input")
	for _, tc := range []struct {
		name    string
		command string
		// foreign makes the command's files another user's: the test cannot
		// change users, so the worker is told the action ran as someone else.
		foreign bool
		darwin  bool
		code    codes.Code
	}{
		{"own files, linked to each other", "printf own > out; ln out twin; mkdir dir; ln out dir/f", false, true, codes.OK},
		{"another user's file", "printf secret > out", true, true, codes.InvalidArgument},
		{"another user's file in a directory", "mkdir dir; printf secret > dir/f", true, true, codes.InvalidArgument},
		{"a linked input", "ln in out; mkdir dir; ln in dir/f", true, true, codes.OK},
		{"a copy that is not the linked input", "cp in out", true, true, codes.InvalidArgument},
		{"a Linux VM, which runs one action", "printf own > out", true, false, codes.OK},
	} {
		t.Run(tc.name, func(t *testing.T) {
			w, m := harness(t)
			sum := sha256.Sum256(content)
			d := &re.Digest{Hash: hex.EncodeToString(sum[:]), SizeBytes: int64(len(content))}
			w.Inputs = filepath.Join(filepath.Dir(w.Root), "blobs")
			if err := os.Mkdir(w.Inputs, 0o700); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(w.Inputs, d.Hash+"-"+strconv.FormatInt(d.SizeBytes, 10)), content, 0o644); err != nil {
				t.Fatal(err)
			}
			w.Darwin = tc.darwin
			w.Credential = &syscall.Credential{Uid: uint32(os.Getuid()), Gid: uint32(os.Getgid())}
			w.Start = func(cmd *exec.Cmd) error {
				cmd.SysProcAttr.Credential = nil
				if tc.foreign {
					w.Credential = &syscall.Credential{Uid: uint32(os.Getuid()) + 1, Gid: uint32(os.Getgid())}
				}
				return cmd.Start()
			}
			platform := []*re.Platform_Property{{Name: "OSFamily", Value: "Darwin"}, {Name: "Arch", Value: "arm64"}}
			if !tc.darwin {
				platform = []*re.Platform_Property{{Name: "OSFamily", Value: "Linux"}, {Name: "Arch", Value: "amd64"}, {Name: "tuist-image", Value: "sha-test"}}
			}
			command := m.message(t, &re.Command{Arguments: []string{"/bin/sh", "-c", tc.command}, OutputPaths: []string{"out", "twin", "dir"}, EnvironmentVariables: []*re.Command_EnvironmentVariable{{Name: "PATH", Value: "/usr/bin:/bin"}}})
			inputs := m.message(t, &re.Directory{Files: []*re.FileNode{{Name: "in", Digest: d}}})
			response, _ := w.Execute(context.Background(), m.message(t, &re.Action{CommandDigest: command, InputRootDigest: inputs, Platform: &re.Platform{Properties: platform}}))
			if response.Status.Code != int32(tc.code) {
				t.Fatalf("status %v; want %v", response.Status, tc.code)
			}
			if tc.code != codes.OK && m.writes.Load() != 0 {
				t.Fatalf("a refused action uploaded %d blobs", m.writes.Load())
			}
		})
	}
}

func TestPreparedEmptyRootIsUsed(t *testing.T) {
	w, m := harness(t)
	if err := os.Mkdir(w.Root, 0o755); err != nil {
		t.Fatal(err)
	}
	d := action(t, m, "printf a > a", &re.Directory{}, []string{"a"})
	if response, _ := w.Execute(context.Background(), d); response.Status.Code != 0 {
		t.Fatalf("execution: %v", response)
	}
}

func TestOccupiedRootIsRefused(t *testing.T) {
	for _, prepare := range []func(root string) error{
		func(root string) error {
			if err := os.Mkdir(root, 0o755); err != nil {
				return err
			}
			return os.WriteFile(filepath.Join(root, "left-behind"), nil, 0o644)
		},
		func(root string) error { return os.Symlink(t.TempDir(), root) },
	} {
		w, m := harness(t)
		if err := prepare(w.Root); err != nil {
			t.Fatal(err)
		}
		d := action(t, m, "printf a > a", &re.Directory{}, []string{"a"})
		if response, _ := w.Execute(context.Background(), d); response.Status.Code == 0 {
			t.Fatalf("an occupied root was used: %v", response)
		}
	}
}
