// Package executor runs one authenticated action as an unprivileged command.
package executor

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"runtime/debug"
	"time"

	re "github.com/bazelbuild/remote-apis/build/bazel/remote/execution/v2"
	worker "github.com/tuist/tuist/infra/sandbox-image/internal/reapi"
	"google.golang.org/grpc"
	"google.golang.org/grpc/metadata"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/anypb"
	"google.golang.org/protobuf/types/known/structpb"
)

type request struct {
	Endpoint string `json:"endpoint"`
	Account  string `json:"account"`
	Instance string `json:"instance"`
	Hash     string `json:"hash"`
	Size     int64  `json:"size"`
	Image    string `json:"image"`
	// The rootfs identity of Image's template, which actions may name as
	// their tuist-image instead (reapi.Worker.RootfsImage).
	RootfsImage string `json:"rootfs_image"`
	Inputs      string `json:"inputs"`
	// The VM's memory; leases and older control planes omit it for the default.
	MemoryGB int `json:"memory_gb"`
	// The Xcode a macOS action asked for (reapi.XcodeProperty); macOS only.
	Xcode string `json:"xcode_version"`
}

const actionMemoryLimit = 256 << 20

// actionUID is the template's `builder` account, which runs REAPI commands.
// It is not `user` (UID 1000), which has passwordless sudo.
const actionUID = 2000

// ConfigureRuntime prepares an agent that will run one action and then be
// destroyed with its VM: collecting garbage would only add pauses, so the Go
// runtime collects only near the limit. It runs once, before the template
// snapshot, so restored VMs pay nothing per action.
func ConfigureRuntime() {
	debug.SetGCPercent(-1)
	debug.SetMemoryLimit(actionMemoryLimit)
}

type result struct {
	Response  string `json:"response"`
	Cacheable bool   `json:"cacheable"`
	// Drain asks the control plane to retire a VM that runs many actions,
	// because this action's cleanup could not be verified (darwin.go).
	Drain bool `json:"drain,omitempty"`
	// DrainReason says which check failed, for the control plane's log. It is
	// one of the executor's own messages and never names an action's files.
	DrainReason string `json:"drain_reason,omitempty"`
	// UID is the unprivileged user the action ran as. A shared macOS VM
	// hands each action its own UID (darwin.go), so the control plane logs
	// it per action to attribute anything a later action finds left behind
	// in the VM. Zero when confinement set no credential.
	UID int `json:"uid,omitempty"`
}

// Run executes one action. Only its command runs under no_new_privs; see
// startWithoutNewPrivileges.
func Run(ctx context.Context, requestJSON, token string) (string, error) {
	return (&Session{}).Run(ctx, requestJSON, token)
}

func (s *Session) Run(parent context.Context, requestJSON, token string) (string, error) {
	var r request
	if err := json.Unmarshal([]byte(requestJSON), &r); err != nil {
		return "", err
	}
	if token == "" {
		return "", fmt.Errorf("missing execution credential")
	}
	conn, err := s.takeClient(r.Endpoint)
	if err != nil {
		return "", err
	}
	defer conn.Close()
	// An action whose inputs all came with the request reads nothing before it
	// uploads, so connect while it runs instead of making the upload wait.
	conn.Connect()
	ctx, cancel := context.WithTimeout(parent, 12*time.Minute)
	defer cancel()
	ctx = metadata.NewOutgoingContext(ctx, metadata.Pairs("authorization", "Bearer "+token, "x-tuist-account-handle", r.Account))
	w := worker.Worker{CAS: worker.NewCAS(conn, r.Instance), Image: r.Image, RootfsImage: r.RootfsImage, MemoryGB: r.MemoryGB}
	finish, err := confine(&w, r)
	if err != nil {
		return "", err
	}
	uid := 0
	if w.Credential != nil {
		uid = int(w.Credential.Uid)
	}
	var unclean error
	defer func() {
		if finish != nil {
			finish()
		}
	}()
	// A missing input is read once more on a new connection to the endpoint,
	// which reaches the cache's current primary (see worker.CAS.Reconnect).
	var fresh *grpc.ClientConn
	defer func() {
		if fresh != nil {
			fresh.Close()
		}
	}()
	w.CAS.Reconnect = func() (grpc.ClientConnInterface, error) {
		conn, err := worker.Dial(r.Endpoint)
		if err != nil {
			return nil, err
		}
		fresh = conn
		return conn, nil
	}
	w.CAS.Seed(r.Inputs)
	digest := &re.Digest{Hash: r.Hash, SizeBytes: r.Size}
	response, cacheable := w.Execute(ctx, digest)
	// The action's processes and files are gone before its result is
	// reported, so the next action on a shared VM never meets them.
	if finish != nil {
		unclean = finish()
		finish = nil
	}
	// A client may read the action cache as soon as Execute answers, so the
	// entry is stored before answering. The gateway publishes only a result
	// stored here failed for, after answering.
	if cacheable && w.CAS.PublishResult(ctx, digest, response.Result) == nil {
		cacheable = false
	}
	if md := response.GetResult().GetExecutionMetadata(); md != nil {
		if timings, err := casReadTimings(w.CAS, r.Endpoint, s.reused); err == nil {
			md.AuxiliaryMetadata = append(md.AuxiliaryMetadata, timings)
		}
	}
	b, err := proto.Marshal(response)
	if err != nil {
		return "", err
	}
	answer := result{Response: base64.StdEncoding.EncodeToString(b), Cacheable: cacheable, UID: uid}
	if unclean != nil {
		answer.Drain, answer.DrainReason = true, unclean.Error()
	}
	out, err := json.Marshal(answer)
	if err != nil {
		return "", err
	}
	return string(out) + "\n", nil
}

// casReadTimingsKind marks the auxiliary metadata executiongateway logs with an
// action's phases, to attribute slow input fetches to individual CAS reads.
const casReadTimingsKind = "tuist.cas_reads"

func casReadTimings(cas *worker.CAS, endpoint string, reused bool) (*anypb.Any, error) {
	fields := cas.ReadTimings()
	fields["kind"] = casReadTimingsKind
	fields["endpoint"] = endpoint
	fields["prepared_connection"] = reused
	s, err := structpb.NewStruct(fields)
	if err != nil {
		return nil, err
	}
	return anypb.New(s)
}
