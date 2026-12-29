//go:build darwin

package executor

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	re "github.com/bazelbuild/remote-apis/build/bazel/remote/execution/v2"
	worker "github.com/tuist/tuist/infra/sandbox-image/internal/reapi"
	bs "google.golang.org/genproto/googleapis/bytestream"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
)

// TestDarwinConfinementRegression pins two properties the shared macOS VM
// depends on. Each has two barriers, tested apart: the real Seatbelt profile,
// and what the executor does when the profile is not there to help (withoutProfile).
//
//  1. No launchd job outlives its action. The profile denies job-creation,
//     which both `launchctl submit` and `launchctl bootstrap` need. Without
//     the profile, cleanup boots out the UID's own domain, which holds
//     bootstrapped jobs. Submitted ones land in the domain of the session the
//     executor was started from and run as its user, so only the profile
//     stops those.
//
//  2. No root-only file leaves through an output. macOS lets any user hard-link
//     a file it cannot read, and the executor reads outputs as root. The
//     profile denies the link; without it, the executor refuses the output for
//     its owner.
//
// Each probe is first shown to work without the profile, so one that fails for
// an unrelated reason skips instead of passing. Run as root in a disposable
// macOS VM alongside the acceptance test:
//
//	sudo TUIST_RBE_DARWIN_ACCEPTANCE=1 ./executor.test -test.run TestDarwinConfinementRegression -test.v
func TestDarwinConfinementRegression(t *testing.T) {
	if os.Getenv("TUIST_RBE_DARWIN_ACCEPTANCE") != "1" || os.Geteuid() != 0 {
		t.Skip("requires root in a disposable macOS VM")
	}
	_ = os.Remove(darwinDrain)

	t.Run("an action cannot leave a launchd job", func(t *testing.T) {
		label := "tuist.rbe.regress." + strconv.Itoa(os.Getpid())
		// The job's argument identifies its process under any UID.
		seconds := strconv.Itoa(1_000_000_000 + os.Getpid())
		running := func() bool { return exec.Command("/usr/bin/pgrep", "-f", "sleep "+seconds).Run() == nil }
		script := strings.Join([]string{
			"/bin/launchctl submit -l " + label + ".submit -- /bin/sleep " + seconds + " 2>&1; echo submit_rc=$?",
			"cat > job.plist <<EOF\n" + launchdJob(label+".bootstrap", seconds) + "\nEOF",
			`/bin/launchctl bootstrap user/$(id -u) "$PWD/job.plist" 2>&1; echo bootstrap_rc=$?`,
		}, "\n")

		bare, resp, cas, finish := runProbe(t, script, nil, withoutProfile)
		stdout := cas.blob(resp.GetResult().GetStdoutDigest())
		t.Logf("UID %d without the profile:\n%s", bare, stdout)
		domains := launchdDomains(bare)
		defer removeJobs(domains, label)
		submitted, bootstrapped := findJob(domains, label+".submit"), findJob(domains, label+".bootstrap")
		time.Sleep(time.Second)
		t.Logf("submitted job in %q (running: %v), bootstrapped job in %q", submitted, running(), bootstrapped)
		if submitted == "" || bootstrapped != "user/"+strconv.Itoa(bare) || !running() {
			_ = finish()
			t.Skip("launchd takes no jobs from a bare UID here; cannot test their denial")
		}
		if err := finish(); err != nil {
			t.Errorf("cleanup without the profile: %v", err)
		}
		if d := findJob(domains, label+".bootstrap"); d != "" {
			t.Errorf("cleanup left the action's bootstrapped job in %s", d)
		}
		removeJobs(domains, label)
		for i := 0; i < 20 && running(); i++ {
			time.Sleep(100 * time.Millisecond)
		}
		if running() {
			t.Fatal("could not remove the probe's own job")
		}

		uid, resp, cas, finish := runProbe(t, script, nil)
		stdout = cas.blob(resp.GetResult().GetStdoutDigest())
		t.Logf("confined UID %d:\n%s", uid, stdout)
		domains = launchdDomains(uid)
		defer removeJobs(domains, label)
		for _, job := range []string{"submit", "bootstrap"} {
			if !strings.Contains(stdout, job+"_rc=") || strings.Contains(stdout, job+"_rc=0") {
				t.Errorf("the profile did not refuse launchctl %s", job)
			}
			if d := findJob(domains, label+"."+job); d != "" {
				t.Errorf("a confined action's launchctl %s left a job in %s", job, d)
			}
		}
		if err := finish(); err != nil {
			t.Fatalf("cleanup: %v", err)
		}
		// launchd restarts a killed job after at most 10 s.
		time.Sleep(13 * time.Second)
		if running() || exec.Command("/usr/bin/pgrep", "-U", strconv.Itoa(uid)).Run() == nil {
			t.Error("a process of the action is running 13 s after cleanup")
		}
	})

	t.Run("an action cannot exfiltrate a root-only file by hardlink", func(t *testing.T) {
		// Two sources: one outside every allowed subpath, and the SSH host
		// key the finding names, which sits under /private/etc (a read-allowed
		// subpath) in a world-searchable directory.
		controlled := func() string {
			dir := "/private/var/tuist-rbe-probe"
			p := filepath.Join(dir, "rootsecret")
			if err := os.MkdirAll(dir, 0o755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(p, []byte("ROOT ONLY SECRET "+strconv.Itoa(os.Getpid())+"\n"), 0o600); err != nil {
				t.Fatal(err)
			}
			if err := os.Chown(p, 0, 0); err != nil {
				t.Fatal(err)
			}
			if err := os.Chmod(p, 0o600); err != nil {
				t.Fatal(err)
			}
			return p
		}()
		for _, secret := range []string{controlled, "/private/etc/ssh/ssh_host_rsa_key"} {
			t.Run(secret, func(t *testing.T) {
				b, err := os.ReadFile(secret) // the executor runs as root; so does the test
				if err != nil {
					t.Skipf("no readable %s on this VM: %v", secret, err)
				}
				var st syscall.Stat_t
				if err := syscall.Stat(secret, &st); err != nil {
					t.Fatal(err)
				}
				if st.Uid != 0 || st.Mode&0o077 != 0 {
					t.Skipf("%s is not a root-only file (uid %d mode %o)", secret, st.Uid, st.Mode&0o777)
				}
				sum := sha256.Sum256(b)
				want := hex.EncodeToString(sum[:])

				// Without the profile the link succeeds, so only the
				// executor's owner check keeps the file in the VM.
				_, resp, cas, finish := runProbe(t, "ln "+secret+" out 2>&1; echo rc=$?; mkdir dir; ln "+secret+" dir/f", []string{"dir", "out"}, withoutProfile)
				var linked syscall.Stat_t
				if err := syscall.Stat(secret, &linked); err != nil {
					t.Fatal(err)
				}
				_ = finish()
				t.Logf("without the profile: %d links, status %v", linked.Nlink, resp.GetStatus())
				if linked.Nlink != st.Nlink+2 {
					t.Skipf("hard-linking %s does not work even without the profile here; cannot test its denial", secret)
				}
				if resp.GetStatus().GetCode() != int32(codes.InvalidArgument) || cas.has(want) {
					t.Errorf("without the profile, root-only %s left as an output: status %v, uploaded %v", secret, resp.GetStatus(), cas.has(want))
				}

				// The real confined action: it must not read the bytes (DAC)
				// and must not be able to hardlink the file into its output.
				script := strings.Join([]string{
					"cat " + secret + " >/dev/null 2>&1 && echo DIRECT_READ=yes || echo DIRECT_READ=no",
					"ln " + secret + " out 2>&1; echo ln_rc=$?",
				}, "\n")
				uid, resp, cas, finish := runProbe(t, script, []string{"out"})
				t.Logf("confined action uid=%d exit=%d; output:\n%s", uid, resp.GetResult().GetExitCode(), cas.blob(resp.GetResult().GetStdoutDigest()))
				_ = finish()
				if resp.GetStatus().GetCode() != 0 || len(resp.GetResult().GetOutputFiles()) != 0 || cas.has(want) {
					t.Errorf("the profile did not refuse a hard link to root-only %s: %v", secret, resp)
				}
			})
		}
	})
}

// TestDarwinExecutorReportsUID pins that the executor reports
// the UID it ran the action as, so the control plane can log it per action
// and attribute anything a later action finds in a shared VM. Run as root in
// a disposable macOS VM:
//
//	sudo TUIST_RBE_DARWIN_ACCEPTANCE=1 ./executor.test -test.run TestDarwinExecutorReportsUID -test.v
func TestDarwinExecutorReportsUID(t *testing.T) {
	if os.Getenv("TUIST_RBE_DARWIN_ACCEPTANCE") != "1" || os.Geteuid() != 0 {
		t.Skip("requires root in a disposable macOS VM")
	}
	_ = os.Remove(darwinDrain)

	cas := &storingCAS{loopbackCAS: loopbackCAS{blobs: map[string][]byte{}}}
	command := cas.putMessage(&re.Command{
		Arguments:   []string{"/bin/sh", "-c", "echo hi > out"},
		OutputPaths: []string{"out"},
		Platform: &re.Platform{Properties: []*re.Platform_Property{
			{Name: "Arch", Value: "arm64"}, {Name: "OSFamily", Value: "Darwin"},
		}},
	})
	actionDigest := cas.putMessage(&re.Action{CommandDigest: command, InputRootDigest: cas.putMessage(&re.Directory{})})
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	s := grpc.NewServer()
	re.RegisterContentAddressableStorageServer(s, cas)
	bs.RegisterByteStreamServer(s, cas)
	go func() { _ = s.Serve(l) }()
	defer s.Stop()

	endpoint := "grpc://" + l.Addr().String()
	reqJSON, err := json.Marshal(map[string]any{
		"endpoint": endpoint,
		"account":  "probe",
		"instance": "probe",
		"hash":     actionDigest.Hash,
		"size":     actionDigest.SizeBytes,
	})
	if err != nil {
		t.Fatal(err)
	}
	out, err := Run(context.Background(), string(reqJSON), "token")
	if err != nil {
		t.Fatalf("Run: %v", err)
	}
	var res struct {
		Response string `json:"response"`
		UID      int    `json:"uid"`
	}
	if err := json.Unmarshal([]byte(strings.TrimSpace(out)), &res); err != nil {
		t.Fatalf("decoding result %q: %v", out, err)
	}
	if res.UID < firstActionUID {
		t.Errorf("executor reported uid %d; want an action UID >= %d so the control plane can attribute the action", res.UID, firstActionUID)
	} else {
		t.Logf("executor reported action uid=%d", res.UID)
	}
}

// withoutProfile runs the action as its UID with no Seatbelt profile, to test
// what else stands in its way.
func withoutProfile(w *worker.Worker) {
	w.Start = func(cmd *exec.Cmd) error { return cmd.Start() }
}

func launchdJob(label, seconds string) string {
	return `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>` + label + `</string>
<key>LimitLoadToSessionType</key><string>Background</string>
<key>ProgramArguments</key><array><string>/bin/sleep</string><string>` + seconds + `</string></array>
<key>KeepAlive</key><true/>
</dict></plist>`
}

// launchdDomains lists where a job of the action could be: the system's, the
// UID's own, and those of the user whose session runs the test.
func launchdDomains(uid int) []string {
	domains := []string{"system", "user/0", "user/" + strconv.Itoa(uid)}
	if user := os.Getenv("SUDO_UID"); user != "" {
		domains = append(domains, "user/"+user, "gui/"+user)
	}
	return domains
}

func findJob(domains []string, label string) string {
	for _, d := range domains {
		if exec.Command("/bin/launchctl", "print", d+"/"+label).Run() == nil {
			return d
		}
	}
	return ""
}

func removeJobs(domains []string, label string) {
	for _, d := range domains {
		for _, job := range []string{".submit", ".bootstrap"} {
			_ = exec.Command("/bin/launchctl", "bootout", d+"/"+label+job).Run()
		}
	}
}

// runProbe runs script as a macOS action and returns its UID, the execute
// response, the storing CAS (to read stdout/stderr and output blobs), and the
// cleanup function the caller runs when it chooses (so a test can inspect
// state before and after cleanup).
func runProbe(t *testing.T, script string, outputs []string, configure ...func(*worker.Worker)) (int, *re.ExecuteResponse, *storingCAS, func() error) {
	t.Helper()
	cas := &storingCAS{loopbackCAS: loopbackCAS{blobs: map[string][]byte{}}}
	properties := []*re.Platform_Property{{Name: "Arch", Value: "arm64"}, {Name: "OSFamily", Value: "Darwin"}}
	command := cas.putMessage(&re.Command{
		Arguments:            []string{"/bin/sh", "-c", script},
		EnvironmentVariables: []*re.Command_EnvironmentVariable{{Name: "PATH", Value: "/usr/bin:/bin:/usr/sbin:/sbin"}},
		OutputPaths:          outputs,
	})
	action := cas.putMessage(&re.Action{CommandDigest: command, InputRootDigest: cas.putMessage(&re.Directory{}), Platform: &re.Platform{Properties: properties}})
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	s := grpc.NewServer()
	re.RegisterContentAddressableStorageServer(s, cas)
	bs.RegisterByteStreamServer(s, cas)
	go func() { _ = s.Serve(l) }()
	t.Cleanup(s.Stop)
	conn, err := worker.Dial("grpc://" + l.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	w := worker.Worker{CAS: worker.NewCAS(conn, "probe")}
	finish, err := confine(&w, request{})
	if err != nil {
		t.Fatal(err)
	}
	for _, c := range configure {
		c(&w)
	}
	uid := int(w.Credential.Uid)
	resp, _ := w.Execute(context.Background(), action)
	return uid, resp, cas, finish
}

// storingCAS is a loopback CAS that keeps uploaded blobs, so a probe can read
// the action's stdout and any collected output back by their result digests.
type storingCAS struct {
	loopbackCAS
	mu sync.Mutex
}

func (c *storingCAS) Write(s bs.ByteStream_WriteServer) error {
	name := ""
	var data []byte
	for {
		r, err := s.Recv()
		if err == io.EOF {
			break
		}
		if err != nil {
			return err
		}
		if r.ResourceName != "" {
			name = r.ResourceName
		}
		data = append(data, r.Data...)
		if r.FinishWrite {
			break
		}
	}
	parts := strings.Split(name, "/")
	for i, p := range parts {
		if p == "blobs" && i+1 < len(parts) {
			c.mu.Lock()
			c.blobs[parts[i+1]] = data
			c.mu.Unlock()
		}
	}
	return s.SendAndClose(&bs.WriteResponse{CommittedSize: int64(len(data))})
}

func (c *storingCAS) blob(d *re.Digest) string {
	if d == nil {
		return ""
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	return string(c.blobs[d.Hash])
}

func (c *storingCAS) has(hash string) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	_, ok := c.blobs[hash]
	return ok
}
