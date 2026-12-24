package reapi

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	re "github.com/bazelbuild/remote-apis/build/bazel/remote/execution/v2"
	"golang.org/x/sys/unix"
	rpc "google.golang.org/genproto/googleapis/rpc/status"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"
)

type Worker struct {
	CAS   *CAS
	Root  string
	Image string
	// RootfsImage is the rootfs identity of the VM's template (its
	// metadata.json's rootfs_source), which setup pins actions to: it moves
	// only when the build environment does, not with every guest binary.
	// Actions pinned to Image, from older setups, still run. Empty from a
	// control plane that predates it.
	RootfsImage string
	// Darwin selects the macOS platform contract (OSFamily=Darwin,
	// Arch=arm64, XcodeProperty) instead of Linux's; see validate.
	Darwin bool
	// Xcode is the Xcode version the VM was chosen for, which an action's
	// XcodeProperty must name; empty when the action names none.
	Xcode string
	// MemoryGB is the guest memory of the VM; zero means DefaultMemoryGB.
	MemoryGB int
	// OOMKills reads the kernel's OOM kill counter; nil reads /proc/vmstat.
	OOMKills func() (int64, bool)
	// Production always drops to the unprivileged build user. Tests run as
	// their invoking user, against a temporary directory and an in-memory CAS.
	Credential *syscall.Credential
	// Start launches the action's command; nil uses exec.Cmd.Start.
	Start func(*exec.Cmd) error
	// Inputs, when set, is a directory of verified blobs named <hash>-<size>
	// on the input root's filesystem (the node's inputs image); see
	// linkInputs.
	Inputs string
	// Dirs, when set, is a directory of materialized input trees named
	// <hash>-<size> after their Directory digest, on the input root's
	// filesystem (the node's inputs image); see takeTree.
	Dirs string
	// Keep, when set, is told about each input file the worker downloaded and
	// each output file it collected: its path below the input root, its
	// digest and whether it is executable. It may be called concurrently.
	Keep func(p string, d *re.Digest, executable bool)
	// SharedInputs marks Inputs as shared by actions running at once (a
	// macOS VM's blob store): an input whose blob there has the other mode is
	// copied instead of changing the blob's mode under another action.
	SharedInputs bool
	// Meter measures the command's usage, reported in the result's
	// auxiliary metadata (UsageKind); nil measures nothing.
	Meter   Meter
	entries int
	// Streamed inputs by digest: the first path downloads a blob, later paths
	// with the same digest copy that file instead of reading it again.
	streamedMu sync.Mutex
	streamed   map[string]*streamedInput
	// wanted lists the small inputs, read in batches or linked from the
	// inputs image, for the host's want request (see CAS.WantHost).
	wanted []*re.Digest
	// wantedDirs lists the Directory digests below the input root, walked
	// or taken from Dirs, for the host's want request.
	wantedDirs []*re.Digest
	dirSeen    map[string]bool
	taken      map[string]bool
}

type streamedInput struct {
	done       chan struct{}
	path       string
	executable bool
	err        error
}

// Execute reports whether the result may be published to the action cache.
// Publication is the caller's job (see CAS.PublishResult). It never looks the
// action up: clients check the action cache before Execute.
func (w *Worker) Execute(ctx context.Context, digest *re.Digest) (*re.ExecuteResponse, bool) {
	result, cacheable, err := w.execute(ctx, digest)
	response := &re.ExecuteResponse{Result: result, Status: &rpc.Status{}}
	if err != nil {
		code := status.Code(err)
		if errors.Is(err, context.DeadlineExceeded) {
			code = codes.DeadlineExceeded
		}
		if errors.Is(err, context.Canceled) {
			code = codes.Canceled
		}
		if code == codes.Unknown {
			code = codes.Internal
		}
		// Paths and command output belong in CAS, not in control-plane errors.
		// A status error made here or by the CAS carries a fixed message, such
		// as which limit refused the action, so Bazel shows it; anything else,
		// a wrapped error included, reports only its code.
		response.Status = status.Convert(err).Proto()
		response.Status.Code = int32(code)
		if s, ok := err.(interface{ GRPCStatus() *status.Status }); !ok || s.GRPCStatus().Message() == "" {
			response.Status.Message = code.String()
		}
	}
	if proto.Size(response) > MaxResponse {
		return &re.ExecuteResponse{Status: &rpc.Status{Code: int32(codes.ResourceExhausted), Message: "action result too large"}}, false
	}
	return response, err == nil && cacheable
}

func (w *Worker) execute(ctx context.Context, digest *re.Digest) (*re.ActionResult, bool, error) {
	name := "firecracker-linux-amd64"
	if w.Darwin {
		name = "tart-darwin-arm64"
	}
	metadata := &re.ExecutedActionMetadata{Worker: name, WorkerStartTimestamp: timestamppb.Now()}
	metadata.InputFetchStartTimestamp = timestamppb.Now()
	var action re.Action
	if err := w.CAS.Message(ctx, digest, &action); err != nil {
		return nil, false, err
	}
	var command re.Command
	var input re.Directory
	if err := w.CAS.Messages(ctx, []*re.Digest{action.CommandDigest, action.InputRootDigest}, []proto.Message{&command, &input}); err != nil {
		return nil, false, err
	}
	if err := w.validate(&action, &command); err != nil {
		return nil, false, err
	}
	if err := os.Mkdir(w.Root, 0755); err != nil && !(os.IsExist(err) && emptyDirectory(w.Root)) {
		return nil, false, err
	}
	root, err := os.OpenRoot(w.Root)
	if err != nil {
		return nil, false, err
	}
	defer root.Close()
	if err = w.own(root, "."); err != nil {
		return nil, false, err
	}
	w.streamed, w.wanted, w.wantedDirs, w.dirSeen, w.taken = nil, nil, nil, nil, nil
	if err = w.materialize(ctx, root, &input); err != nil {
		return nil, false, err
	}
	w.CAS.WantHost(ctx, w.wanted, w.wantedDirs)
	// Never start the command with the host's blob channel open.
	if err = w.CAS.SealHost(ctx); err != nil {
		return nil, false, status.Error(codes.Unavailable, "sealing host blob access")
	}
	metadata.InputFetchCompletedTimestamp = timestamppb.Now()
	outputs := command.OutputPaths
	if len(outputs) == 0 {
		outputs = append(append([]string{}, command.OutputFiles...), command.OutputDirectories...)
	}
	for _, p := range outputs {
		if !relative(p, false) {
			return nil, false, status.Error(codes.InvalidArgument, "invalid output path")
		}
		if err = w.mkdir(root, path.Dir(path.Join(command.WorkingDirectory, p))); err != nil {
			return nil, false, err
		}
	}
	if !relative(command.WorkingDirectory, true) {
		return nil, false, status.Error(codes.InvalidArgument, "invalid working directory")
	}
	working := command.WorkingDirectory
	if working == "" {
		working = "."
	}
	info, err := root.Stat(working)
	if err != nil || !info.IsDir() {
		return nil, false, status.Error(codes.InvalidArgument, "missing working directory")
	}
	// Logs are outside the unprivileged build user's writable workspace.
	stdout, err := os.CreateTemp("", "rbe-stdout-")
	if err != nil {
		return nil, false, err
	}
	defer os.Remove(stdout.Name())
	defer stdout.Close()
	stderr, err := os.CreateTemp("", "rbe-stderr-")
	if err != nil {
		return nil, false, err
	}
	defer os.Remove(stderr.Name())
	defer stderr.Close()
	// Bazel gives every test its size's timeout, up to an hour for
	// "eternal" tests that finish in seconds, so a longer request runs
	// with the VM's ceiling instead of failing before it starts.
	limit := MaxTimeout
	if action.Timeout != nil && action.Timeout.AsDuration() < limit {
		limit = action.Timeout.AsDuration()
	}
	runCtx, cancel := context.WithTimeout(ctx, limit)
	defer cancel()
	// The guest's /tmp is a tmpfs in VM memory, half its size. Temporary files
	// go next to the input root instead, on the workspace disk, unless the
	// action chooses its own directory.
	tmp, err := os.MkdirTemp(filepath.Dir(w.Root), filepath.Base(w.Root)+".tmp-")
	if err != nil {
		return nil, false, err
	}
	defer os.RemoveAll(tmp)
	if w.Credential != nil {
		if err = os.Chown(tmp, int(w.Credential.Uid), int(w.Credential.Gid)); err != nil {
			return nil, false, err
		}
	}
	env := make([]string, 0, len(command.EnvironmentVariables)+1)
	ownTmp := false
	for _, v := range command.EnvironmentVariables {
		env = append(env, v.Name+"="+v.Value)
		ownTmp = ownTmp || v.Name == "TMPDIR"
	}
	if !ownTmp {
		env = append(env, "TMPDIR="+tmp)
	}
	program, err := commandPath(command.Arguments[0], env, filepath.Join(w.Root, working))
	if err != nil {
		return nil, false, err
	}
	errLog := &limitedLog{file: stderr}
	cmd := &exec.Cmd{Path: program, Args: command.Arguments, Dir: filepath.Join(w.Root, working), Env: env,
		Stdout: &limitedLog{file: stdout}, Stderr: errLog,
		SysProcAttr: &syscall.SysProcAttr{Setpgid: true, Credential: w.Credential}, WaitDelay: time.Second}
	oomBefore, oomKnown := w.oomKills()
	// A guest that cannot meter the command still runs it, unmeasured.
	meter := w.Meter
	if meter != nil && meter.Prepare(cmd) != nil {
		meter = nil
	}
	started := time.Now()
	if err = w.start(cmd); err != nil {
		return nil, false, err
	}
	if meter != nil {
		meter.Start()
	}
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	timedOut := false
	select {
	case err = <-done:
	case <-runCtx.Done():
		timedOut = true
		_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
		err = <-done
	}
	// Descendants may have closed stdout already; kill the whole group before
	// collecting outputs. The controller destroys the VM before releasing it.
	_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
	if err != nil {
		var exit *exec.ExitError
		if !errors.As(err, &exit) {
			return nil, false, err
		}
	}
	exitCode := cmd.ProcessState.ExitCode()
	if exitCode < 0 {
		exitCode = 128
	}
	metadata.ExecutionStartTimestamp = timestamppb.New(started)
	metadata.ExecutionCompletedTimestamp = timestamppb.Now()
	if meter != nil {
		if usage, ok := meter.Stop(); ok {
			usage.MemoryGB = w.memoryGB()
			if a, err := usageMetadata(usage); err == nil {
				metadata.AuxiliaryMetadata = append(metadata.AuxiliaryMetadata, a)
			}
		}
	}
	metadata.OutputUploadStartTimestamp = timestamppb.Now()
	result := &re.ActionResult{ExitCode: int32(exitCode), ExecutionMetadata: metadata}
	if timedOut {
		result.ExitCode = 124
	} else if result.ExitCode != 0 {
		oomAfter, ok := w.oomKills()
		killed := int64(0)
		if oomKnown && ok {
			killed = oomAfter - oomBefore
		}
		// Neither the OOM killer nor a signal leaves a message of its own, and
		// wrappers such as rules_rust's process_wrapper exit 1 without one.
		_, _ = errLog.Write([]byte(w.failureNote(cmd.ProcessState, killed)))
	}
	uploads := w.newOutputUploads()
	if result.StdoutDigest, err = uploads.log(stdout); err != nil {
		return nil, false, err
	}
	if result.StderrDigest, err = uploads.log(stderr); err != nil {
		return nil, false, err
	}
	for _, p := range outputs {
		if err = w.collect(root, path.Join(working, p), p, result, uploads); err != nil {
			return nil, false, err
		}
		if proto.Size(result) > MaxResponse {
			return nil, false, status.Error(codes.ResourceExhausted, "action result too large")
		}
	}
	if err = uploads.send(ctx); err != nil {
		return nil, false, err
	}
	if timedOut {
		metadata.OutputUploadCompletedTimestamp = timestamppb.Now()
		metadata.WorkerCompletedTimestamp = timestamppb.Now()
		return result, false, context.DeadlineExceeded
	}
	// These timestamps describe the worker, excluding controller VM creation
	// and cleanup. Cached results deliberately retain the original execution.
	metadata.OutputUploadCompletedTimestamp = timestamppb.Now()
	metadata.WorkerCompletedTimestamp = timestamppb.Now()
	return result, result.ExitCode == 0 && !action.DoNotCache, nil
}

func (w *Worker) start(cmd *exec.Cmd) error {
	if w.Start != nil {
		return w.Start(cmd)
	}
	return cmd.Start()
}

func (w *Worker) validate(a *re.Action, c *re.Command) error {
	if len(c.Arguments) == 0 || c.Arguments[0] == "" || len(c.Arguments) > 4096 {
		return status.Error(codes.InvalidArgument, "invalid argv")
	}
	if a.Timeout != nil && (a.Timeout.CheckValid() != nil || a.Timeout.AsDuration() <= 0) {
		return status.Error(codes.InvalidArgument, "invalid timeout")
	}
	platform := a.Platform
	if platform == nil {
		platform = c.Platform
	}
	properties := map[string]string{}
	for _, p := range platform.GetProperties() {
		if _, ok := properties[p.Name]; ok {
			return status.Error(codes.InvalidArgument, "duplicate platform property")
		}
		properties[p.Name] = p.Value
	}
	memory, explicit, err := MemoryGB(platform)
	if err != nil {
		return err
	}
	required := 3
	if _, ok := properties[MemoryProperty]; ok {
		required++
	}
	if v, ok := properties[SizingProperty]; ok {
		if v != "off" && v != "auto" {
			return status.Error(codes.InvalidArgument, SizingProperty+" must be off or auto")
		}
		required++
	}
	if w.Darwin {
		// A macOS VM serves the Xcode bundle it booted rather than an image
		// tag: the action picks its Xcode, or the VM's default without one.
		required--
		if _, ok := properties[XcodeProperty]; ok {
			required++
		}
		if len(properties) != required || properties["OSFamily"] != "Darwin" || properties["Arch"] != "arm64" || properties[XcodeProperty] != w.Xcode {
			return status.Error(codes.FailedPrecondition, "unsupported execution platform")
		}
	} else if len(properties) != required || properties["OSFamily"] != "Linux" || properties["Arch"] != "amd64" || properties["tuist-image"] == "" || w.Image == "" {
		return status.Error(codes.FailedPrecondition, "unsupported execution platform")
	} else if image := properties["tuist-image"]; image != w.Image && (image != w.RootfsImage || w.RootfsImage == "") {
		current := w.RootfsImage
		if current == "" {
			current = w.Image
		}
		return status.Errorf(codes.FailedPrecondition, "this build is pinned to execution image %q but the executor runs %q; rerun `tuist bazel setup --remote-execution` to update .bazelrc.tuist", image, current)
	}
	// Without the property the control plane picks the size, which can be
	// below DefaultMemoryGB.
	if explicit && memory > w.memoryGB() {
		return status.Error(codes.FailedPrecondition, "the action needs a larger VM")
	}
	seen := map[string]bool{}
	for _, v := range c.EnvironmentVariables {
		if v.Name == "" || strings.ContainsAny(v.Name, "=\x00") || strings.ContainsRune(v.Value, 0) || seen[v.Name] {
			return status.Error(codes.InvalidArgument, "invalid environment")
		}
		seen[v.Name] = true
	}
	if len(c.OutputPaths) > 0 && (len(c.OutputFiles) > 0 || len(c.OutputDirectories) > 0) {
		return status.Error(codes.InvalidArgument, "mixed output declarations")
	}
	return nil
}

// MemoryProperty sizes the VM an action runs in: the guest memory in GB, with
// one vCPU per 2 GB. Actions without it run in the size the control plane
// picks: DefaultMemoryGB, or less for an account with automatic task sizing.
const MemoryProperty = "tuist-memory-gb"

const DefaultMemoryGB = 4

// XcodeProperty selects the Xcode a macOS action runs with, such as "27.2".
const XcodeProperty = "tuist-xcode-version"

// DarwinPlatform reports whether a platform asks for macOS, and the Xcode it
// names. The worker validates the rest.
func DarwinPlatform(p *re.Platform) (bool, string) {
	darwin, xcode := false, ""
	for _, property := range p.GetProperties() {
		switch property.Name {
		case "OSFamily":
			darwin = property.Value == "Darwin"
		case XcodeProperty:
			xcode = property.Value
		}
	}
	return darwin, xcode
}

// MaxTimeout is the longest an action's command runs, within the server's
// 13-minute execution lease.
const MaxTimeout = 10 * time.Minute

// MemorySizesGB are the VM sizes workers offer, smallest first.
var MemorySizesGB = []int{2, 4, 8, 16}

// MemoryGB returns the VM memory a platform asks for, and whether it asks
// for one with MemoryProperty rather than taking DefaultMemoryGB.
func MemoryGB(p *re.Platform) (int, bool, error) {
	value, found := "", false
	for _, property := range p.GetProperties() {
		if property.Name != MemoryProperty {
			continue
		}
		if found {
			return 0, false, status.Error(codes.InvalidArgument, "duplicate platform property")
		}
		value, found = property.Value, true
	}
	if !found {
		return DefaultMemoryGB, false, nil
	}
	gb, err := strconv.Atoi(value)
	if err != nil || strconv.Itoa(gb) != value || !slices.Contains(MemorySizesGB, gb) {
		return 0, false, status.Error(codes.InvalidArgument, MemoryProperty+" must be 2, 4, 8 or 16")
	}
	return gb, true, nil
}

func (w *Worker) memoryGB() int {
	if w.MemoryGB == 0 {
		return DefaultMemoryGB
	}
	return w.MemoryGB
}

func (w *Worker) oomKills() (int64, bool) {
	if w.OOMKills != nil {
		return w.OOMKills()
	}
	b, err := os.ReadFile("/proc/vmstat")
	if err != nil {
		return 0, false
	}
	for _, line := range strings.Split(string(b), "\n") {
		if v, ok := strings.CutPrefix(line, "oom_kill "); ok {
			n, err := strconv.ParseInt(v, 10, 64)
			return n, err == nil
		}
	}
	return 0, false
}

// failureNote explains a failed command that the OOM killer or a signal
// ended, for the client to print with the action's stderr.
func (w *Worker) failureNote(state *os.ProcessState, oomKilled int64) string {
	memory := w.memoryGB()
	if oomKilled > 0 {
		note := fmt.Sprintf("\ntuist: this action ran out of memory: the kernel's OOM killer ended %d of its processes in a remote execution VM with %d GB.", oomKilled, memory)
		if i := slices.Index(MemorySizesGB, memory); i >= 0 && i+1 < len(MemorySizesGB) {
			larger := MemorySizesGB[i+1]
			note += fmt.Sprintf(" Where automatic task sizing is on, its next run gets a larger VM; otherwise run it in one by adding exec_properties = {%q: %q} to its target.", MemoryProperty, strconv.Itoa(larger))
		} else {
			note += " That is the largest VM size."
		}
		return note + "\n"
	}
	if ws, ok := state.Sys().(syscall.WaitStatus); ok && ws.Signaled() {
		return fmt.Sprintf("\ntuist: the action's command was killed by signal %d (%s).\n", int(ws.Signal()), ws.Signal())
	}
	return ""
}

func relative(p string, empty bool) bool {
	return (empty && p == "") || (p != "" && p != "." && !strings.ContainsAny(p, "\\\x00") && !path.IsAbs(p) && path.Clean(p) == p && p != ".." && !strings.HasPrefix(p, "../"))
}
func name(p string) bool { return relative(p, false) && !strings.Contains(p, "/") }
func safeLink(p, target string) bool {
	return target != "" && !path.IsAbs(target) && !strings.ContainsAny(target, "\\\x00") && relative(path.Clean(path.Join(path.Dir(p), target)), true)
}
func (w *Worker) count() error {
	w.entries++
	if w.entries > MaxEntries {
		return status.Error(codes.ResourceExhausted, "too many filesystem entries")
	}
	return nil
}
func (w *Worker) own(root *os.Root, p string) error {
	if w.Credential == nil {
		return nil
	}
	return root.Chown(p, int(w.Credential.Uid), int(w.Credential.Gid))
}
func (w *Worker) mkdir(root *os.Root, p string) error {
	if p == "." || p == "" {
		return nil
	}
	if !relative(p, false) {
		return status.Error(codes.InvalidArgument, "invalid directory")
	}
	current := ""
	for _, part := range strings.Split(p, "/") {
		current = path.Join(current, part)
		if err := root.Mkdir(current, 0755); err != nil && !os.IsExist(err) {
			return err
		}
		if err := w.own(root, current); err != nil {
			return err
		}
	}
	return nil
}

// inputFile is one file of the input tree at its path below the input root.
type inputFile struct {
	path string
	node *re.FileNode
}

type inputDirectory struct {
	path string
	dir  *re.Directory
}

// materialize lays out the input tree in two passes. The walk reads the tree a
// level at a time, the level's distinct directories in parallel batches, so a
// tree costs one round trip per level rather than one per directory. Then the
// files of every directory download together (see materializeFiles). Symlinks
// come last, once nothing is written below the root any more.
func (w *Worker) materialize(ctx context.Context, root *os.Root, input *re.Directory) error {
	var files []inputFile
	var links [][2]string
	trees, started := 0, time.Now()
	level := []inputDirectory{{path: ".", dir: input}}
	for depth := 0; len(level) > 0; depth++ {
		if depth > 128 {
			return status.Error(codes.ResourceExhausted, "input tree too deep")
		}
		var children []inputDirectory
		var digests []*re.Digest
		unique := map[string]int{}
		var childDigest []int
		for _, n := range level {
			if err := w.count(); err != nil {
				return err
			}
			seen := map[string]bool{}
			check := func(n string) error {
				if !name(n) || seen[n] {
					return status.Error(codes.InvalidArgument, "invalid or duplicate directory entry")
				}
				seen[n] = true
				return w.count()
			}
			for _, f := range n.dir.Files {
				if err := check(f.Name); err != nil {
					return err
				}
				files = append(files, inputFile{path: path.Join(n.path, f.Name), node: f})
			}
			for _, d := range n.dir.Directories {
				if err := check(d.Name); err != nil {
					return err
				}
				child := path.Join(n.path, d.Name)
				w.wantDir(d.Digest)
				took, err := w.takeTree(root, child, d.Digest)
				if err != nil {
					return err
				}
				if took {
					trees++
					continue
				}
				if err := w.mkdir(root, child); err != nil {
					return err
				}
				key := d.Digest.GetHash() + "/" + strconv.FormatInt(d.Digest.GetSizeBytes(), 10)
				i, ok := unique[key]
				if !ok {
					i = len(digests)
					unique[key] = i
					digests = append(digests, d.Digest)
				}
				children = append(children, inputDirectory{path: child})
				childDigest = append(childDigest, i)
			}
			for _, s := range n.dir.Symlinks {
				if err := check(s.Name); err != nil {
					return err
				}
				link := path.Join(n.path, s.Name)
				if !safeLink(link, s.Target) {
					return status.Error(codes.InvalidArgument, "escaping symlink")
				}
				links = append(links, [2]string{link, s.Target})
			}
		}
		dirs, err := w.readDirectories(ctx, digests)
		if err != nil {
			return err
		}
		for i := range children {
			children[i].dir = dirs[childDigest[i]]
		}
		level = children
	}
	if trees > 0 {
		w.CAS.observeRead(casRead{rpc: "tree", blobs: trees, took: time.Since(started), peer: "image"})
	}
	if err := w.materializeFiles(ctx, root, files); err != nil {
		return err
	}
	for _, link := range links {
		if err := root.Symlink(link[1], link[0]); err != nil {
			return err
		}
	}
	return nil
}

// wantDir lists a Directory digest for the host's want request, once.
func (w *Worker) wantDir(d *re.Digest) {
	if w.CAS.Host == nil || !ValidDigest(d) || d.SizeBytes == 0 {
		return
	}
	key := d.Hash + "-" + strconv.FormatInt(d.SizeBytes, 10)
	if w.dirSeen[key] {
		return
	}
	if w.dirSeen == nil {
		w.dirSeen = map[string]bool{}
	}
	w.dirSeen[key] = true
	w.wantedDirs = append(w.wantedDirs, d)
}

// takeTree moves the inputs image's materialized tree of directory d to p,
// when the image holds one, and reports whether it did. sandboxd builds a tree
// only from its scope's verified Directory messages and blobs, so the subtree
// needs no CAS read: an incremental action reads only the directories on the
// path to what changed. Its files are root's links to the image's blobs, as
// linkInputs makes them; its directories become the action user's, as mkdir
// makes them. Each VM's image is its own clone and serves one action, so the
// tree can be consumed. A digest that recurs in one input tree is taken once;
// its other paths are built as usual.
func (w *Worker) takeTree(root *os.Root, p string, d *re.Digest) (bool, error) {
	if w.Dirs == "" || !ValidDigest(d) {
		return false, nil
	}
	name := d.Hash + "-" + strconv.FormatInt(d.SizeBytes, 10)
	if w.taken[name] {
		return false, nil
	}
	// Directories made so far are real and no symlink exists yet
	// (materialize makes them last), so the joined path stays in the root.
	if os.Rename(filepath.Join(w.Dirs, name), filepath.Join(w.Root, p)) != nil {
		return false, nil
	}
	if w.taken == nil {
		w.taken = map[string]bool{}
	}
	w.taken[name] = true
	if n, ok := w.treeEntries(filepath.Join(w.Root, p)); ok {
		w.entries += n - 1
		return true, w.count()
	}
	return true, fs.WalkDir(root.FS(), p, func(q string, e fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if err := w.count(); err != nil {
			return err
		}
		if e.IsDir() {
			return w.own(root, q)
		}
		return nil
	})
}

// treeEntries returns the entry count sandboxd recorded on a taken tree
// (treeEntriesXattr) and removes it, when the tree's directories are already
// the action user's. Without both, takeTree walks the tree to count and own it.
func (w *Worker) treeEntries(p string) (int, bool) {
	buf := make([]byte, 16)
	n, err := unix.Getxattr(p, treeEntriesXattr, buf)
	if err != nil {
		return 0, false
	}
	entries, err := strconv.Atoi(string(buf[:n]))
	if err != nil || entries < 1 || unix.Removexattr(p, treeEntriesXattr) != nil {
		return 0, false
	}
	var st unix.Stat_t
	if unix.Lstat(p, &st) != nil || (w.Credential != nil && (st.Uid != w.Credential.Uid || st.Gid != w.Credential.Gid)) {
		return 0, false
	}
	return entries, true
}

// treeEntriesXattr is sandboxd's blobcache.TreeEntriesXattr.
const treeEntriesXattr = "user.sbx.entries"

// readDirectories reads directory messages in bounded batches, several at once.
func (w *Worker) readDirectories(ctx context.Context, digests []*re.Digest) ([]*re.Directory, error) {
	dirs := make([]*re.Directory, len(digests))
	for i := range dirs {
		dirs[i] = &re.Directory{}
	}
	runs := inputBatches(len(digests), func(i int) int64 { return digests[i].GetSizeBytes() })
	err := inParallel(ctx, len(runs), inputDownloadConcurrency, func(ctx context.Context, r int) error {
		messages := make([]proto.Message, 0, len(runs[r]))
		batch := make([]*re.Digest, 0, len(runs[r]))
		for _, i := range runs[r] {
			batch = append(batch, digests[i])
			messages = append(messages, dirs[i])
		}
		return w.CAS.Messages(ctx, batch, messages)
	})
	return dirs, err
}

// inputBatches groups inputs into runs that one BatchReadBlobs carries: at
// most inputBatchEntries inputs and inputBatchBytes, in input order. An input
// over inputBatchFileBytes gets a run of its own.
func inputBatches(n int, size func(int) int64) [][]int {
	var runs [][]int
	var run []int
	var total int64
	for i := range n {
		s := size(i)
		if s > inputBatchFileBytes {
			runs = append(runs, []int{i})
			continue
		}
		if len(run) == inputBatchEntries || total+s > inputBatchBytes {
			runs = append(runs, run)
			run, total = nil, 0
		}
		run = append(run, i)
		total += s
	}
	if len(run) > 0 {
		runs = append(runs, run)
	}
	return runs
}

const inputDownloadConcurrency = 8

// inputLinkConcurrency bounds the hard links made from the inputs image at
// once. One at a time, a link cost 88 to 731 µs on the guest's ext4 under
// load (2026-12-14), so a 6,000-file tree spent up to a second linking.
const inputLinkConcurrency = 8

// materializeFiles downloads the input files of the whole tree. Small files
// share batches across directories; large files, and every file when the CAS
// has no BatchReadBlobs, stream one blob per call. Batches and streams share
// one bound, so at most inputDownloadConcurrency batch responses are live.
// It returns only after every download stopped, before any command starts.
func (w *Worker) materializeFiles(ctx context.Context, root *os.Root, files []inputFile) error {
	for _, f := range files {
		if !ValidDigest(f.node.Digest) {
			return status.Error(codes.InvalidArgument, "invalid input digest")
		}
	}
	batchable := w.CAS.Blobs != nil && !w.CAS.noBatch.Load()
	if batchable && w.CAS.Host != nil {
		seen := map[string]bool{}
		for _, f := range files {
			d := f.node.Digest
			if d.SizeBytes > 0 && d.SizeBytes <= inputBatchFileBytes && !seen[d.Hash] {
				seen[d.Hash] = true
				w.wanted = append(w.wanted, d)
			}
		}
	}
	files = w.linkInputs(files)
	var small, streamed []inputFile
	for _, f := range files {
		if batchable && f.node.Digest.SizeBytes <= inputBatchFileBytes {
			small = append(small, f)
		} else {
			streamed = append(streamed, f)
		}
	}
	runs := inputBatches(len(small), func(i int) int64 { return small[i].node.Digest.SizeBytes })
	return inParallel(ctx, len(runs)+len(streamed), inputDownloadConcurrency, func(ctx context.Context, i int) error {
		if i >= len(runs) {
			f := streamed[i-len(runs)]
			return w.materializeFile(ctx, root, f.path, f.node)
		}
		batch := make([]inputFile, len(runs[i]))
		for j, k := range runs[i] {
			batch[j] = small[k]
		}
		return w.materializeBatch(ctx, root, batch)
	})
}

func (w *Worker) materializeBatch(ctx context.Context, root *os.Root, files []inputFile) error {
	digests := make([]*re.Digest, len(files))
	for i, f := range files {
		digests[i] = f.node.Digest
	}
	data, err := w.CAS.ReadBatch(ctx, digests)
	if errors.Is(err, errBatchUnsupported) {
		for _, f := range files {
			if err := w.materializeFile(ctx, root, f.path, f.node); err != nil {
				return err
			}
		}
		return nil
	}
	if err != nil {
		return err
	}
	for i, f := range files {
		if err := ctx.Err(); err != nil {
			return err
		}
		if err := w.materializeContent(root, f.path, f.node, func(out io.Writer) error {
			_, err := io.Copy(out, bytes.NewReader(data[i]))
			return err
		}); err != nil {
			return err
		}
	}
	return nil
}

// inParallel calls fn for 0 to n-1, at most limit at a time. The first error
// cancels the calls still running and skips the rest; it is returned once
// every started call has returned.
func inParallel(ctx context.Context, n, limit int, fn func(context.Context, int) error) error {
	if n == 0 {
		return ctx.Err()
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	next := make(chan int)
	var workers sync.WaitGroup
	var once sync.Once
	var firstErr error
	for range min(limit, n) {
		workers.Go(func() {
			for i := range next {
				if ctx.Err() != nil {
					continue
				}
				if err := fn(ctx, i); err != nil {
					once.Do(func() {
						firstErr = err
						cancel()
					})
				}
			}
		})
	}
enqueue:
	for i := range n {
		select {
		case next <- i:
		case <-ctx.Done():
			break enqueue
		}
	}
	close(next)
	workers.Wait()
	if firstErr != nil {
		return firstErr
	}
	return ctx.Err()
}

// An input tree can hold one large blob at several paths, such as a
// toolchain's shared libraries, so each digest is read from the CAS once per
// action and copied locally for its other paths.
func (w *Worker) materializeFile(ctx context.Context, root *os.Root, p string, f *re.FileNode) error {
	key := f.Digest.Hash + "/" + strconv.FormatInt(f.Digest.SizeBytes, 10)
	w.streamedMu.Lock()
	if w.streamed == nil {
		w.streamed = map[string]*streamedInput{}
	}
	first, ok := w.streamed[key]
	if !ok {
		first = &streamedInput{done: make(chan struct{}), path: p, executable: f.IsExecutable}
		w.streamed[key] = first
	}
	w.streamedMu.Unlock()
	if !ok {
		first.err = w.materializeContent(root, p, f, func(out io.Writer) error { return w.CAS.Read(ctx, f.Digest, out) })
		close(first.done)
		return first.err
	}
	select {
	case <-first.done:
	case <-ctx.Done():
		return ctx.Err()
	}
	if first.err != nil {
		return first.err
	}
	// A link shares the first copy's mode, so only an equal one links; a
	// toolchain's multi-call binary otherwise fills the workspace with copies.
	if first.executable == f.IsExecutable && root.Link(first.path, p) == nil {
		return nil
	}
	return w.materializeContent(root, p, f, func(out io.Writer) error {
		in, err := root.Open(first.path)
		if err != nil {
			return err
		}
		defer in.Close()
		n, err := io.Copy(out, in)
		if err == nil && n != f.Digest.SizeBytes {
			err = status.Error(codes.DataLoss, "local input copy size mismatch")
		}
		return err
	})
}

func (w *Worker) materializeContent(root *os.Root, p string, f *re.FileNode, read func(io.Writer) error) error {
	mode := os.FileMode(0644)
	if f.IsExecutable {
		mode = 0755
	}
	h, err := root.OpenFile(p, os.O_CREATE|os.O_EXCL|os.O_WRONLY, mode)
	if err != nil {
		return err
	}
	err = read(h)
	closeErr := h.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if err = w.own(root, p); err == nil && w.Keep != nil {
		w.Keep(p, f.Digest, f.IsExecutable)
	}
	return err
}

func (w *Worker) collect(root *os.Root, p, output string, result *re.ActionResult, uploads *outputUploads) error {
	info, err := root.Lstat(p)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	if info.Mode()&os.ModeSymlink != 0 {
		target, err := root.Readlink(p)
		if err != nil {
			return err
		}
		if !safeLink(p, target) {
			return status.Error(codes.InvalidArgument, "escaping output symlink")
		}
		result.OutputSymlinks = append(result.OutputSymlinks, &re.OutputSymlink{Path: output, Target: target})
		return nil
	}
	if info.IsDir() {
		tree := &re.Tree{}
		dir, err := w.outputDirectory(root, p, tree, 0, uploads)
		if err != nil {
			return err
		}
		tree.Root = dir
		digest, err := uploads.message(tree)
		if err != nil {
			return err
		}
		result.OutputDirectories = append(result.OutputDirectories, &re.OutputDirectory{Path: output, TreeDigest: digest})
		return nil
	}
	if !info.Mode().IsRegular() {
		return status.Error(codes.InvalidArgument, "unsupported output file type")
	}
	digest, err := uploads.file(root, p)
	if err != nil {
		return err
	}
	if w.Keep != nil {
		w.Keep(p, digest, info.Mode()&0111 != 0)
	}
	result.OutputFiles = append(result.OutputFiles, &re.OutputFile{Path: output, Digest: digest, IsExecutable: info.Mode()&0111 != 0})
	return nil
}

func (w *Worker) outputDirectory(root *os.Root, p string, tree *re.Tree, depth int, uploads *outputUploads) (*re.Directory, error) {
	if depth > 128 {
		return nil, status.Error(codes.ResourceExhausted, "output tree too deep")
	}
	f, err := root.Open(p)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	dir := &re.Directory{}
	for {
		entries, readErr := f.ReadDir(128)
		if readErr != nil && readErr != io.EOF {
			return nil, readErr
		}
		for _, e := range entries {
			if err = w.count(); err != nil {
				return nil, err
			}
			child := path.Join(p, e.Name())
			info, err := root.Lstat(child)
			if err != nil {
				return nil, err
			}
			switch {
			case info.Mode()&os.ModeSymlink != 0:
				target, err := root.Readlink(child)
				if err != nil {
					return nil, err
				}
				if !safeLink(child, target) {
					return nil, status.Error(codes.InvalidArgument, "escaping output symlink")
				}
				dir.Symlinks = append(dir.Symlinks, &re.SymlinkNode{Name: e.Name(), Target: target})
			case info.IsDir():
				sub, err := w.outputDirectory(root, child, tree, depth+1, uploads)
				if err != nil {
					return nil, err
				}
				digest, err := uploads.message(sub)
				if err != nil {
					return nil, err
				}
				tree.Children = append(tree.Children, sub)
				dir.Directories = append(dir.Directories, &re.DirectoryNode{Name: e.Name(), Digest: digest})
			case info.Mode().IsRegular():
				digest, err := uploads.file(root, child)
				if err != nil {
					return nil, err
				}
				if w.Keep != nil {
					w.Keep(child, digest, info.Mode()&0111 != 0)
				}
				dir.Files = append(dir.Files, &re.FileNode{Name: e.Name(), Digest: digest, IsExecutable: info.Mode()&0111 != 0})
			default:
				return nil, status.Error(codes.InvalidArgument, "unsupported output file type")
			}
		}
		if proto.Size(tree)+proto.Size(dir) > MaxMetadata {
			return nil, status.Error(codes.ResourceExhausted, "output tree too large")
		}
		if readErr == io.EOF {
			break
		}
	}
	sort.Slice(dir.Files, func(i, j int) bool { return dir.Files[i].Name < dir.Files[j].Name })
	sort.Slice(dir.Directories, func(i, j int) bool { return dir.Directories[i].Name < dir.Directories[j].Name })
	sort.Slice(dir.Symlinks, func(i, j int) bool { return dir.Symlinks[i].Name < dir.Symlinks[j].Name })
	return dir, nil
}

// A noisy compiler cannot fill the workspace disk with logs. Exceeding the
// limit fails execution rather than returning silently truncated log blobs.
type limitedLog struct {
	file    *os.File
	written int64
}

func (l *limitedLog) Write(p []byte) (int, error) {
	if l.written+int64(len(p)) > 64<<20 {
		return 0, status.Error(codes.ResourceExhausted, "action log too large")
	}
	n, err := l.file.Write(p)
	l.written += int64(n)
	return n, err
}

func commandPath(program string, env []string, cwd string) (string, error) {
	if strings.ContainsRune(program, 0) {
		return "", status.Error(codes.InvalidArgument, "invalid executable")
	}
	if strings.Contains(program, "/") {
		if filepath.IsAbs(program) {
			return program, nil
		}
		return filepath.Join(cwd, program), nil
	}
	for _, v := range env {
		if strings.HasPrefix(v, "PATH=") {
			for _, p := range filepath.SplitList(strings.TrimPrefix(v, "PATH=")) {
				if !filepath.IsAbs(p) {
					p = filepath.Join(cwd, p)
				}
				candidate := filepath.Join(p, program)
				if i, err := os.Stat(candidate); err == nil && i.Mode().IsRegular() && i.Mode()&0111 != 0 {
					return candidate, nil
				}
			}
		}
	}
	return "", status.Error(codes.InvalidArgument, fmt.Sprintf("executable %q is absent from action PATH", program))
}

// A prepared VM may already hold the action root, created empty so its
// filesystem metadata is warm. Anything else in its place is refused.
func emptyDirectory(p string) bool {
	info, err := os.Lstat(p)
	if err != nil || !info.IsDir() {
		return false
	}
	f, err := os.Open(p)
	if err != nil {
		return false
	}
	defer f.Close()
	_, err = f.Readdirnames(1)
	return err == io.EOF
}

// blobName is a blob's file name in Inputs.
func blobName(d *re.Digest) string { return d.Hash + "-" + strconv.FormatInt(d.SizeBytes, 10) }

// copyInput copies a blob of w.Inputs to p below the input root, as the
// action's own file, and returns the copy's path.
func (w *Worker) copyInput(blob, p string, mode os.FileMode) (string, error) {
	in, err := os.Open(blob)
	if err != nil {
		return "", err
	}
	defer in.Close()
	// Like a link's (see linkInputs), the joined path stays inside the root.
	target := filepath.Join(w.Root, p)
	out, err := os.OpenFile(target, os.O_CREATE|os.O_EXCL|os.O_WRONLY, mode)
	if err != nil {
		return "", err
	}
	_, err = io.Copy(out, in)
	if err == nil && w.Credential != nil {
		err = out.Chown(int(w.Credential.Uid), int(w.Credential.Gid))
	}
	if closeErr := out.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		_ = os.Remove(target)
		return "", err
	}
	return target, nil
}

// linkInputs hard-links the inputs found in w.Inputs into the input root
// and returns the files still to download. A linked input is root's, so the
// action's user cannot write it: every path of one digest shares the inode,
// so an action writing one would change the others. Its mode is the one a
// downloaded input gets (0644, 0755), not read-only: `cp` gives the copy the
// source's mode, and Kura's include_dir copies lz4.h twice into one
// directory, so a 0444 inode failed the second copy (2026-12-14). The first
// path's executable bit decides the
// inode's mode; paths of the other mode are copied from it like a repeated
// streamed blob. A blob the directory lacks, or any error, leaves the file
// to the usual download.
func (w *Worker) linkInputs(files []inputFile) []inputFile {
	if w.Inputs == "" {
		return files
	}
	started := time.Now()
	byDigest := map[string][]int{}
	var order []string
	for i, f := range files {
		k := blobName(f.node.Digest)
		if w.SharedInputs && f.node.IsExecutable {
			k += "+x" // each mode has its own file (see copyInput)
		}
		if _, ok := byDigest[k]; !ok {
			order = append(order, k)
		}
		byDigest[k] = append(byDigest[k], i)
	}
	// Each file belongs to one digest, so the workers write disjoint
	// entries of done and linked.
	done := make([]bool, len(files))
	linked := make([]string, len(order))
	_ = inParallel(context.Background(), len(order), inputLinkConcurrency, func(_ context.Context, j int) error {
		paths := byDigest[order[j]]
		first := files[paths[0]]
		src := filepath.Join(w.Inputs, blobName(first.node.Digest))
		info, err := os.Lstat(src)
		if err != nil || !info.Mode().IsRegular() || info.Size() != first.node.Digest.SizeBytes {
			return nil
		}
		mode := os.FileMode(0o644)
		if first.node.IsExecutable {
			mode = 0o755
		}
		if info.Mode().Perm() != mode && w.SharedInputs {
			// Bazel asks for every generated file as executable, whatever
			// mode the action that wrote it left, so this is the usual case
			// for one action's output as another's input.
			if src, err = w.copyInput(src, first.path, mode); err != nil {
				return nil
			}
			done[paths[0]] = true
			linked[j] = first.path
			paths = paths[1:]
		} else if info.Mode().Perm() != mode {
			// A materialized tree shares this inode (see takeTree), and
			// another mode would change its file; download instead.
			if st, ok := info.Sys().(*syscall.Stat_t); ok && st.Nlink > 1 {
				return nil
			}
			if os.Chmod(src, mode) != nil {
				return nil
			}
		}
		for _, i := range paths {
			f := files[i]
			if f.node.IsExecutable != first.node.IsExecutable {
				continue
			}
			// Directories exist and no symlink does yet (materialize makes
			// them last), so the joined path stays inside the root.
			if os.Link(src, filepath.Join(w.Root, f.path)) != nil {
				continue
			}
			done[i] = true
			linked[j] = f.path
		}
		return nil
	})
	var blobs int
	var bytes int64
	for j, k := range order {
		if linked[j] == "" {
			continue
		}
		first := files[byDigest[k][0]]
		blobs++
		bytes += first.node.Digest.SizeBytes
		// Paths of the other mode copy the linked file.
		ready := make(chan struct{})
		close(ready)
		w.streamedMu.Lock()
		if w.streamed == nil {
			w.streamed = map[string]*streamedInput{}
		}
		w.streamed[first.node.Digest.Hash+"/"+strconv.FormatInt(first.node.Digest.SizeBytes, 10)] = &streamedInput{done: ready, path: linked[j], executable: first.node.IsExecutable}
		w.streamedMu.Unlock()
	}
	rest := files[:0:0]
	for i, f := range files {
		if !done[i] {
			rest = append(rest, f)
		}
	}
	w.CAS.observeRead(casRead{rpc: "image", blobs: blobs, bytes: bytes, took: time.Since(started), peer: "image"})
	return rest
}
