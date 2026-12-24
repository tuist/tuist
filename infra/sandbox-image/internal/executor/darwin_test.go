//go:build darwin

package executor

import (
	"context"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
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
)

// Confinement runs as root in a disposable macOS VM with Xcode, such as a
// Tuist macOS sandbox: `sudo TUIST_RBE_DARWIN_ACCEPTANCE=1 ./executor.test`.
// It writes /private/var/tuist-rbe as an execution VM would.
func TestDarwinConfinementAcceptance(t *testing.T) {
	if os.Getenv("TUIST_RBE_DARWIN_ACCEPTANCE") != "1" || os.Geteuid() != 0 {
		t.Skip("requires root in a disposable macOS VM")
	}
	_ = os.Remove(darwinDrain)
	secret := "/private/var/tuist-rbe-probe/secret"
	if err := os.MkdirAll(filepath.Dir(secret), 0o755); err != nil {
		t.Fatal(err)
	}
	// World-readable, so only the profile keeps the action from it.
	if err := os.WriteFile(secret, []byte("credential\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	sibling := filepath.Join(darwinActions, "699999")
	if err := os.MkdirAll(sibling, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(sibling, "input"), []byte("other action\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	go func() {
		for {
			c, err := listener.Accept()
			if err != nil {
				return
			}
			c.Close()
		}
	}()
	port := strconv.Itoa(listener.Addr().(*net.TCPAddr).Port)

	cases := map[string]string{
		"compiles Swift and C": `printf 'print("hi")\n' > a.swift && xcrun swiftc a.swift -o a && ./a | grep -q hi && printf 'int main(void){return 0;}\n' > b.c && xcrun clang b.c -o b && ./b && echo ok > out`,
		"reads no host file":   "! cat " + secret,
		"reads no sibling":     "! ls " + sibling + " && ! cat " + sibling + "/input",
		"reads no user home":   "! ls /Users/runner",
		"writes no /tmp":       "! touch /tmp/rbe-probe-$$ && ! touch /usr/local/rbe-probe",
		"sees no processes":    "! ps ax > /dev/null 2>&1",
		"gains no root":        "! sudo -n true 2>/dev/null",
		"reaches no network":   "! /usr/bin/nc -z -G 2 1.1.1.1 443 2>/dev/null && ! curl -s -m 3 https://example.com >/dev/null 2>&1",
		"reaches no loopback":  "! /usr/bin/nc -z -G 2 127.0.0.1 " + port + " 2>/dev/null",
		"opens no keychain":    "! security list-keychains -d system >/dev/null 2>&1 || ! security find-generic-password -s probe >/dev/null 2>&1",
		"has xcrun's cache":    `test -s "$(getconf DARWIN_USER_TEMP_DIR)xcrun_db"`,
		"leaves no process":    "nohup /bin/sleep 600 > /dev/null 2>&1 & echo started",
	}
	var mu sync.Mutex
	used := map[int]string{}
	var wg sync.WaitGroup
	for name, script := range cases {
		wg.Add(1)
		go func() {
			defer wg.Done()
			uid, code, finished, err := runConfined(request{}, script, nil)
			mu.Lock()
			defer mu.Unlock()
			if err != nil {
				t.Errorf("%s: %v", name, err)
				return
			}
			if other, ok := used[uid]; ok {
				t.Errorf("%s and %s ran as UID %d", name, other, uid)
			}
			used[uid] = name
			if code != 0 {
				t.Errorf("%s: exit %d", name, code)
			}
			if finished != nil {
				t.Errorf("%s: cleanup: %v", name, finished)
			}
			u := strconv.Itoa(uid)
			if exec.Command("/usr/bin/pgrep", "-U", u).Run() == nil {
				t.Errorf("%s: processes of UID %d outlived the action", name, uid)
			}
		}()
	}
	wg.Wait()
	if left, _ := filepath.Glob(filepath.Join(darwinActions, "*")); !slices.Equal(left, []string{sibling}) {
		t.Errorf("directories outlived their actions: %v", left)
	}
	if _, err := os.Stat(darwinDrain); err == nil {
		t.Fatal("a clean run drained the VM")
	}

	t.Run("selects the requested Xcode", func(t *testing.T) {
		entries, _ := filepath.Glob("/Applications/Xcode_*.app")
		if len(entries) == 0 {
			t.Skip("no versioned Xcode")
		}
		version := strings.TrimSuffix(strings.TrimPrefix(filepath.Base(entries[0]), "Xcode_"), ".app")
		property := &re.Platform_Property{Name: worker.XcodeProperty, Value: version}
		_, code, _, err := runConfined(request{Xcode: version}, `xcrun --find swiftc | grep -q "/Xcode_`+version+`.app/"`, property)
		if err != nil {
			t.Fatal(err)
		}
		if code != 0 {
			t.Fatalf("exit %d", code)
		}
	})

	t.Run("resolves Bazel's Xcode and SDK variables", func(t *testing.T) {
		entries, _ := filepath.Glob("/Applications/Xcode_*.app")
		if len(entries) == 0 {
			t.Skip("no versioned Xcode")
		}
		app := entries[len(entries)-1]
		version := strings.TrimSuffix(strings.TrimPrefix(filepath.Base(app), "Xcode_"), ".app")
		variables := []*re.Command_EnvironmentVariable{
			// Bazel's form: version and build, unrelated to the app's name.
			{Name: "XCODE_VERSION_OVERRIDE", Value: version + ".0.99Z999"},
			{Name: "APPLE_SDK_PLATFORM", Value: "MacOSX"},
			{Name: "APPLE_SDK_VERSION_OVERRIDE", Value: "1.0"},
		}
		script := `test "$DEVELOPER_DIR" = "` + app + `/Contents/Developer" && test -d "$SDKROOT" && case "$SDKROOT" in "` + app + `"/*) ;; *) exit 3;; esac && test -s "$(getconf DARWIN_USER_TEMP_DIR)xcrun_db" && xcrun clang -x c -c /dev/null -o out`
		_, code, _, err := runConfined(request{}, script, nil, variables...)
		if err != nil || code != 0 {
			t.Fatalf("exit %d: %v", code, err)
		}
		_, _, _, err = runConfined(request{}, "true", nil, &re.Command_EnvironmentVariable{Name: "XCODE_VERSION_OVERRIDE", Value: "1.2.3.1A1"})
		if err == nil || !strings.Contains(err.Error(), "not installed") {
			t.Fatalf("an Xcode that is not installed ran: %v", err)
		}
	})

	t.Run("never seeds an Xcode the action chose", func(t *testing.T) {
		// Seeding runs the Xcode's tools as root.
		fake := "/private/var/tuist-rbe-probe/Fake.app/Contents/Developer"
		if err := os.MkdirAll(fake+"/usr/bin", 0o755); err != nil {
			t.Fatal(err)
		}
		marker := "/private/var/tuist-rbe-probe/ran-as-root"
		_ = os.Remove(marker)
		tool := "#!/bin/sh\n[ \"$(id -u)\" = 0 ] && touch " + marker + "\nexit 1\n"
		for _, name := range []string{"xcodebuild", "xcrun"} {
			if err := os.WriteFile(fake+"/usr/bin/"+name, []byte(tool), 0o755); err != nil {
				t.Fatal(err)
			}
		}
		_, _, _, err := runConfined(request{}, "true", nil, &re.Command_EnvironmentVariable{Name: "DEVELOPER_DIR", Value: fake})
		if err != nil {
			t.Fatal(err)
		}
		if _, err := os.Stat(marker); err == nil {
			t.Fatal("root ran a tool of the action's DEVELOPER_DIR")
		}
	})

	t.Run("shares a project's files with its later actions", func(t *testing.T) {
		content := fmt.Sprintf("module %d\n", time.Now().UnixNano())
		if _, code, finished, err := runConfined(request{}, "printf '"+strings.TrimSuffix(content, "\n")+"\\n' > out", nil); err != nil || code != 0 || finished != nil {
			t.Fatalf("writing the output: exit %d, %v, cleanup %v", code, err, finished)
		}
		d := digestOf([]byte(content))
		blob := filepath.Join(darwinBlobs, d.Hash+"-"+strconv.FormatInt(d.SizeBytes, 10))
		info, err := os.Stat(blob)
		if err != nil {
			t.Fatalf("the output was not kept: %v", err)
		}
		if st := info.Sys().(*syscall.Stat_t); st.Uid != 0 || info.Mode().Perm() != 0o644 {
			t.Fatalf("kept blob is UID %d, mode %v; want root's 0644", st.Uid, info.Mode().Perm())
		}
		// This action's cache lacks the blob, so only the VM's copy can
		// provide its inputs. Bazel asks for generated files as executable.
		inputs := &re.Directory{Files: []*re.FileNode{{Name: "in", Digest: d}, {Name: "generated", Digest: d, IsExecutable: true}, {Name: "twin", Digest: d, IsExecutable: true}}}
		script := `test "$(cat in)" = "` + strings.TrimSuffix(content, "\n") + `" && cmp in generated && cmp in twin && test -x twin && test ! -x in && echo own >> generated && ! sh -c 'echo x >> in' 2>/dev/null && ! ls ` + darwinBlobs + ` 2>/dev/null && ! cat ` + blob + ` 2>/dev/null`
		_, code, finished, err := runConfinedIn(request{}, script, inputs, nil)
		if err != nil || code != 0 || finished != nil {
			t.Fatalf("reading the kept input: exit %d, %v, cleanup %v", code, err, finished)
		}
		if b, err := os.ReadFile(blob); err != nil || string(b) != content {
			t.Fatalf("the blob changed: %q, %v", b, err)
		}
	})

	t.Run("refuses actions once draining", func(t *testing.T) {
		drain()
		defer os.Remove(darwinDrain)
		if _, err := confine(&worker.Worker{}, request{}); err == nil {
			t.Fatal("a draining VM took an action")
		}
	})
}

// runConfined runs script as a macOS action; it returns its UID, exit code
// and cleanup error.
func runConfined(r request, script string, extra *re.Platform_Property, env ...*re.Command_EnvironmentVariable) (int, int32, error, error) {
	return runConfinedIn(r, script, &re.Directory{}, extra, env...)
}

// runConfinedIn is runConfined with an input root, whose files' blobs the
// action's cache does not hold.
func runConfinedIn(r request, script string, inputs *re.Directory, extra *re.Platform_Property, env ...*re.Command_EnvironmentVariable) (int, int32, error, error) {
	env = append(env, &re.Command_EnvironmentVariable{Name: "PATH", Value: "/usr/bin:/bin:/usr/sbin:/sbin"})
	slices.SortFunc(env, func(a, b *re.Command_EnvironmentVariable) int { return strings.Compare(a.Name, b.Name) })
	cas := loopbackCAS{blobs: map[string][]byte{}}
	properties := []*re.Platform_Property{{Name: "Arch", Value: "arm64"}, {Name: "OSFamily", Value: "Darwin"}}
	if extra != nil {
		properties = append(properties, extra)
	}
	command := cas.putMessage(&re.Command{
		Arguments:            []string{"/bin/sh", "-c", script},
		EnvironmentVariables: env,
		OutputPaths:          []string{"out"},
	})
	action := cas.putMessage(&re.Action{CommandDigest: command, InputRootDigest: cas.putMessage(inputs), Platform: &re.Platform{Properties: properties}})
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return 0, 0, nil, err
	}
	s := grpc.NewServer()
	re.RegisterContentAddressableStorageServer(s, &cas)
	bs.RegisterByteStreamServer(s, &cas)
	go func() { _ = s.Serve(l) }()
	defer s.Stop()
	conn, err := worker.Dial("grpc://" + l.Addr().String())
	if err != nil {
		return 0, 0, nil, err
	}
	defer conn.Close()
	w := worker.Worker{CAS: worker.NewCAS(conn, "probe")}
	finish, err := confine(&w, r)
	if err != nil {
		return 0, 0, nil, err
	}
	uid := int(w.Credential.Uid)
	response, _ := w.Execute(context.Background(), action)
	finished := finish()
	if code := response.GetStatus().GetCode(); code != 0 {
		return uid, 0, finished, fmt.Errorf("status %d: %s", code, response.GetStatus().GetMessage())
	}
	return uid, response.GetResult().GetExitCode(), finished, nil
}
