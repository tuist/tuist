package podagent

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/hostdisk"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
)

func TestIsNoSpaceError(t *testing.T) {
	cases := []struct {
		name string
		err  error
		want bool
	}{
		{"nil", nil, false},
		{"unrelated", errors.New("connection refused"), false},
		// Foundation uses a curly apostrophe; the Sqlite layer Tart's
		// pull pipeline goes through speaks straight ENOSPC.
		{
			"curly-apostrophe",
			errors.New("Error: The file couldn’t be saved because there isn’t enough space."),
			true,
		},
		{
			"straight-apostrophe",
			errors.New("Error: The file couldn't be saved because there isn't enough space."),
			true,
		},
		{
			"sqlite",
			errors.New("ERROR: NSURLStorageURLCacheDB: database or disk is full"),
			true,
		},
		{
			"posix-enospc",
			errors.New("write /tmp/x: No space left on device"),
			true,
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := IsNoSpaceError(tc.err); got != tc.want {
				t.Fatalf("got %v, want %v", got, tc.want)
			}
		})
	}
}

// A golden base with no backing Pod and past its retention window is a
// reap candidate — but only if it isn't currently running. On the staging
// host-Kura mini a golden was booted directly (launchd, serving
// benchmarks); with no liveness guard the GC killed it mid-session. These
// cases pin that the reap consults IsRunning before deleting.
func TestRunOnceSparesRunningVMs(t *testing.T) {
	const golden = goldenBaseVMPrefix + "deadbeef"
	const node = "mini-1"
	const retention = time.Hour
	now := time.Date(2026, 7, 9, 12, 0, 0, 0, time.UTC)

	newCollector := func(t *testing.T, isRunning func(context.Context, string) (bool, error)) (*Collector, string) {
		t.Helper()
		dir := t.TempDir()
		deletes := filepath.Join(dir, "deletes.txt")
		bin := filepath.Join(dir, "faketart")
		// `list` reports one stopped local golden; `delete` records the
		// name so the test can assert whether the reap fired.
		body := fmt.Sprintf("#!/bin/sh\n"+
			"if [ \"$1\" = \"list\" ]; then\n"+
			"  printf '%%s' '[{\"Name\":\"%s\",\"Source\":\"local\",\"State\":\"stopped\",\"CPU\":4,\"Memory\":8192,\"Size\":72}]'\n"+
			"elif [ \"$1\" = \"delete\" ]; then\n"+
			"  printf '%%s\\n' \"$2\" >> %q\n"+
			"fi\n", golden, deletes)
		if err := os.WriteFile(bin, []byte(body), 0o755); err != nil {
			t.Fatal(err)
		}

		scheme := runtime.NewScheme()
		if err := corev1.AddToScheme(scheme); err != nil {
			t.Fatalf("add core scheme: %v", err)
		}
		// No Pods scheduled here, so the golden is unreferenced.
		k := fake.NewClientBuilder().WithScheme(scheme).
			WithIndex(&corev1.Pod{}, "spec.nodeName", func(o client.Object) []string {
				return []string{o.(*corev1.Pod).Spec.NodeName}
			}).Build()

		c := &Collector{
			K8s:             k,
			Tart:            &tart.Client{Binary: bin},
			NodeName:        node,
			GoldenRetention: retention,
			Now:             func() time.Time { return now },
			IsRunning:       isRunning,
			// Last seen unreferenced 2h ago (retention 1h): absent the
			// liveness guard, this golden reaps.
			goldenSeen: map[string]time.Time{golden: now.Add(-2 * retention)},
		}
		return c, deletes
	}

	deleted := func(t *testing.T, deletes string) bool {
		t.Helper()
		b, err := os.ReadFile(deletes)
		if errors.Is(err, os.ErrNotExist) {
			return false
		}
		if err != nil {
			t.Fatal(err)
		}
		return strings.Contains(string(b), golden)
	}

	t.Run("running golden past retention is spared", func(t *testing.T) {
		c, deletes := newCollector(t, func(context.Context, string) (bool, error) { return true, nil })
		c.RunOnce(context.Background())
		if deleted(t, deletes) {
			t.Fatal("running golden past retention was deleted")
		}
	})

	t.Run("stopped golden past retention is reaped", func(t *testing.T) {
		c, deletes := newCollector(t, func(context.Context, string) (bool, error) { return false, nil })
		c.RunOnce(context.Background())
		if !deleted(t, deletes) {
			t.Fatal("stopped golden past retention was not reaped")
		}
	})

	t.Run("unreadable liveness signal spares the VM (fail-safe)", func(t *testing.T) {
		c, deletes := newCollector(t, func(context.Context, string) (bool, error) {
			return false, errors.New("pgrep boom")
		})
		c.RunOnce(context.Background())
		if deleted(t, deletes) {
			t.Fatal("golden was reaped despite an unreadable liveness signal")
		}
	})
}

// End-to-end regression for the substring liveness bug at the orphan
// branch, exercising the real Tart.IsRunning (no override). A stopped
// orphan `X` must be reaped even while a differently-named `X-2` runs —
// before IsRunning anchored the name, pgrep's substring match reported `X`
// live off the `X-2` process and the GC skipped it every pass. Both names
// are valid VMNameForPod outputs.
func TestRunOnceReapsOrphanDespiteSimilarlyNamedRunningVM(t *testing.T) {
	if _, err := exec.LookPath("pgrep"); err != nil {
		t.Skip("pgrep not available on this host")
	}

	const orphan = "tuist-runners-runner-team-job"
	const running = orphan + "-2"
	const node = "mini-1"

	dir := t.TempDir()
	deletes := filepath.Join(dir, "deletes.txt")
	bin := filepath.Join(dir, "faketart")
	body := fmt.Sprintf("#!/bin/sh\n"+
		"if [ \"$1\" = \"list\" ]; then\n"+
		"  printf '%%s' '[{\"Name\":\"%s\",\"Source\":\"local\",\"State\":\"running\",\"CPU\":4,\"Memory\":8192,\"Size\":72}]'\n"+
		"elif [ \"$1\" = \"delete\" ]; then\n"+
		"  printf '%%s\\n' \"$2\" >> %q\n"+
		"fi\n", orphan, deletes)
	if err := os.WriteFile(bin, []byte(body), 0o755); err != nil {
		t.Fatal(err)
	}

	// A live `tart run <orphan>-2` decoy. The compound `-c` body keeps sh
	// from exec-replacing itself, so the argv survives for pgrep to read.
	decoyCtx, cancel := context.WithCancel(context.Background())
	defer cancel()
	decoy := exec.CommandContext(decoyCtx, "/bin/sh", "-c", "sleep 30; :", "tart", "run", running)
	if err := decoy.Start(); err != nil {
		t.Fatalf("start decoy: %v", err)
	}
	defer func() {
		cancel()
		_ = decoy.Wait()
	}()

	tartClient := &tart.Client{Binary: bin, UserDataDir: dir}
	// Wait until the decoy is visible so the test can't pass just because
	// pgrep hasn't caught up to the process yet.
	deadline := time.Now().Add(3 * time.Second)
	for {
		isUp, err := tartClient.IsRunning(context.Background(), running)
		if err != nil {
			t.Fatalf("IsRunning(%q): %v", running, err)
		}
		if isUp {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("decoy never became visible to pgrep")
		}
		time.Sleep(20 * time.Millisecond)
	}

	scheme := runtime.NewScheme()
	if err := corev1.AddToScheme(scheme); err != nil {
		t.Fatalf("add core scheme: %v", err)
	}
	// No Pods scheduled here, so the orphan is unreferenced.
	k := fake.NewClientBuilder().WithScheme(scheme).
		WithIndex(&corev1.Pod{}, "spec.nodeName", func(o client.Object) []string {
			return []string{o.(*corev1.Pod).Spec.NodeName}
		}).Build()

	// IsRunning left nil so live() uses the real Tart.IsRunning.
	c := &Collector{K8s: k, Tart: tartClient, NodeName: node}
	c.RunOnce(context.Background())

	b, err := os.ReadFile(deletes)
	if err != nil {
		t.Fatalf("read deletes: %v", err)
	}
	if !strings.Contains(string(b), orphan) {
		t.Fatalf("orphan %q was not reaped despite only %q running", orphan, running)
	}
}

// Golden bases stay "referenced" forever when a warm Pod per Xcode pool
// pins each one (keepGolden never reaps a referenced golden), so retention
// alone can't stop the disk filling. reclaimGoldensUnderDiskPressure is the
// bound that does: below the host free-space floor it reaps referenced
// goldens too — least-valuable first, sparing the golden that backs a live
// clone and keeping at least MinGoldensKept.
func TestReclaimGoldensUnderDiskPressure(t *testing.T) {
	const node = "mini-1"

	pod := func(name, image string) *corev1.Pod {
		return &corev1.Pod{
			ObjectMeta: metav1.ObjectMeta{Namespace: "default", Name: name},
			Spec: corev1.PodSpec{
				NodeName:   node,
				Containers: []corev1.Container{{Name: "c", Image: image}},
			},
		}
	}

	// newCollector builds a Collector over a *stateful* fake tart: `list`
	// enumerates a VM directory and `delete` removes from it, so a golden the
	// aggressive main loop reaps is gone from the reclaim pass's re-list.
	// A static list would let reclaim count already-deleted goldens toward the
	// keep floor and over-delete the last real base.
	newCollector := func(t *testing.T, vms map[string]string, hostFree func() (float64, error), running func(string) bool, pods ...*corev1.Pod) (*Collector, func(t *testing.T) []string) {
		t.Helper()
		dir := t.TempDir()
		vmdir := filepath.Join(dir, "vms")
		if err := os.MkdirAll(vmdir, 0o755); err != nil {
			t.Fatal(err)
		}
		for name, src := range vms {
			if err := os.WriteFile(filepath.Join(vmdir, name), []byte(src), 0o644); err != nil {
				t.Fatal(err)
			}
		}
		deletes := filepath.Join(dir, "deletes.txt")
		bin := filepath.Join(dir, "faketart")
		body := fmt.Sprintf(`#!/bin/sh
VMDIR=%q
DELETES=%q
if [ "$1" = "list" ]; then
  printf '['
  first=1
  for f in "$VMDIR"/*; do
    [ -e "$f" ] || continue
    name=$(basename "$f")
    src=$(cat "$f")
    if [ "$first" -eq 0 ]; then printf ','; fi
    printf '{"Name":"%%s","Source":"%%s","State":"stopped","CPU":4,"Memory":8192,"Size":68}' "$name" "$src"
    first=0
  done
  printf ']'
elif [ "$1" = "delete" ]; then
  rm -f "$VMDIR/$2"
  printf '%%s\n' "$2" >> "$DELETES"
elif [ "$1" = "prune" ] && [ "$2" = "--gc" ]; then
  printf 'gc\n' >> "$(dirname "$0")/content-gc.txt"
fi
`, vmdir, deletes)
		if err := os.WriteFile(bin, []byte(body), 0o755); err != nil {
			t.Fatal(err)
		}
		scheme := runtime.NewScheme()
		if err := corev1.AddToScheme(scheme); err != nil {
			t.Fatalf("add core scheme: %v", err)
		}
		objs := make([]client.Object, 0, len(pods))
		for _, p := range pods {
			objs = append(objs, p)
		}
		k := fake.NewClientBuilder().WithScheme(scheme).
			WithObjects(objs...).
			WithIndex(&corev1.Pod{}, "spec.nodeName", func(o client.Object) []string {
				return []string{o.(*corev1.Pod).Spec.NodeName}
			}).Build()
		c := &Collector{
			K8s:       k,
			Tart:      &tart.Client{Binary: bin},
			NodeName:  node,
			HostDisk:  func() (hostdisk.Stats, error) { f, err := hostFree(); return diskAt(f), err },
			IsRunning: func(_ context.Context, name string) (bool, error) { return running(name), nil },
		}
		read := func(t *testing.T) []string {
			t.Helper()
			b, err := os.ReadFile(deletes)
			if errors.Is(err, os.ErrNotExist) {
				return nil
			}
			if err != nil {
				t.Fatal(err)
			}
			return strings.Fields(string(b))
		}
		return c, read
	}

	contains := func(xs []string, want string) bool {
		for _, x := range xs {
			if x == want {
				return true
			}
		}
		return false
	}

	t.Run("reaps referenced+unreferenced under pressure, spares live-backed", func(t *testing.T) {
		imgA := "reg/runner@sha256:aaa" // podA live  -> golden live-backed (spare)
		imgB := "reg/runner@sha256:bbb" // podB idle  -> golden idle-referenced (reap)
		imgC := "reg/runner@sha256:ccc" // no pod     -> golden unreferenced (reap first)
		gA, gB, gC := goldenVMName(imgA), goldenVMName(imgB), goldenVMName(imgC)
		// gC is unreferenced, so the aggressive main loop reaps it; gB is
		// referenced-but-idle, so only the disk-pressure reclaim reaps it;
		// gA backs podA's live clone, so it must survive both.
		c, read := newCollector(t, map[string]string{gA: "local", gB: "local", gC: "local"},
			func() (float64, error) { return 5, nil },
			func(name string) bool { return name == "default-pod-a" },
			pod("pod-a", imgA), pod("pod-b", imgB))
		c.RunOnce(context.Background())
		got := read(t)
		if !contains(got, gC) {
			t.Errorf("unreferenced golden %q not reaped under disk pressure; deletes=%v", gC, got)
		}
		if !contains(got, gB) {
			t.Errorf("idle referenced golden %q not reaped under disk pressure; deletes=%v", gB, got)
		}
		if contains(got, gA) {
			t.Errorf("live-backed golden %q was reaped; deletes=%v", gA, got)
		}
	})

	t.Run("stops reaping once free recovers", func(t *testing.T) {
		imgB1, imgB2 := "reg/runner@sha256:b11", "reg/runner@sha256:b22"
		gB1, gB2 := goldenVMName(imgB1), goldenVMName(imgB2)
		calls := 0
		hostFree := func() (float64, error) {
			calls++
			// runOnce probe (1) + reclaim's post-main-loop probe (2) are
			// both under the floor; the probe after the first reap (3+)
			// shows recovery, so exactly one golden is reaped.
			if calls <= 2 {
				return 5, nil
			}
			return 50, nil
		}
		// Both goldens are referenced by idle pods, so the aggressive main
		// loop keeps both and only the reclaim pass reaps — isolating the
		// "stop as soon as free recovers" behaviour to one deletion.
		c, read := newCollector(t, map[string]string{gB1: "local", gB2: "local"}, hostFree,
			func(string) bool { return false },
			pod("pod-b1", imgB1), pod("pod-b2", imgB2))
		c.RunOnce(context.Background())
		if got := read(t); len(got) != 1 {
			t.Fatalf("expected exactly one reap once free recovered, got %v", got)
		}
	})

	// Stacked goldens share one base in Tart's content store, and `tart
	// delete` of a local VM leaves the store alone, so a reaped golden frees
	// space only once the store is collected. Measuring before that would
	// read every reap as freeing nothing and reap every golden.
	t.Run("collects shared content before re-measuring", func(t *testing.T) {
		imgB1, imgB2, imgB3 := "reg/runner@sha256:b11", "reg/runner@sha256:b22", "reg/runner@sha256:b33"
		gB1, gB2, gB3 := goldenVMName(imgB1), goldenVMName(imgB2), goldenVMName(imgB3)
		var c *Collector
		calls := 0
		hostFree := func() (float64, error) {
			calls++
			if calls <= 2 {
				return 5, nil
			}
			if _, err := os.Stat(filepath.Join(filepath.Dir(c.Tart.Binary), "content-gc.txt")); err == nil {
				return 50, nil
			}
			return 5, nil
		}
		var read func(t *testing.T) []string
		c, read = newCollector(t, map[string]string{gB1: "local", gB2: "local", gB3: "local"}, hostFree,
			func(string) bool { return false },
			pod("pod-b1", imgB1), pod("pod-b2", imgB2), pod("pod-b3", imgB3))
		c.RunOnce(context.Background())
		if got := read(t); len(got) != 1 {
			t.Fatalf("expected one reap once the reaped golden's content was collected, got %v", got)
		}
	})

	t.Run("collects content after reaping a stale golden", func(t *testing.T) {
		imgC := "reg/runner@sha256:ccc"
		gC := goldenVMName(imgC)
		now := time.Date(2026, 10, 20, 12, 0, 0, 0, time.UTC)
		c, read := newCollector(t, map[string]string{gC: "local"},
			func() (float64, error) { return 50, nil },
			func(string) bool { return false })
		c.Now = func() time.Time { return now }
		c.GoldenRetention = time.Hour
		c.goldenSeen = map[string]time.Time{gC: now.Add(-2 * time.Hour)}
		c.RunOnce(context.Background())
		if got := read(t); !contains(got, gC) {
			t.Fatalf("stale golden %q not reaped; deletes=%v", gC, got)
		}
		if _, err := os.Stat(filepath.Join(filepath.Dir(c.Tart.Binary), "content-gc.txt")); err != nil {
			t.Fatalf("content store not collected after reaping a golden: %v", err)
		}
	})

	t.Run("no-op when above floor", func(t *testing.T) {
		imgA, imgB, imgC := "reg/runner@sha256:aaa", "reg/runner@sha256:bbb", "reg/runner@sha256:ccc"
		gA, gB, gC := goldenVMName(imgA), goldenVMName(imgB), goldenVMName(imgC)
		c, read := newCollector(t, map[string]string{gA: "local", gB: "local", gC: "local"},
			func() (float64, error) { return 50, nil },
			func(string) bool { return false },
			pod("pod-a", imgA), pod("pod-b", imgB))
		c.RunOnce(context.Background())
		if got := read(t); len(got) != 0 {
			t.Fatalf("reaped goldens despite ample free space; deletes=%v", got)
		}
	})
}

// Runner images are released several times a day and every catalog pool
// names its image by digest in one repository, so a host collected goldens
// and OCI entries of superseded digests for a day each. These cases pin
// that an image no pool of the fleet runs and no Pod here references goes
// on the next pass, while everything a pool or Pod still names stays, and
// that the old retention behaviour holds whenever the pools are unknown.
func TestRunOnceReapsImagesNoPoolRuns(t *testing.T) {
	const node = "mini-1"
	const fleet = "tuist-tuist-rack-fleet"
	const repo = "ghcr.io/tuist/tuist-runner"
	current := repo + "@sha256:current"
	running := repo + "@sha256:running"
	superseded := repo + "@sha256:superseded"
	now := time.Date(2026, 10, 20, 12, 0, 0, 0, time.UTC)

	type entry struct {
		Name   string
		Source string
	}
	newCollector := func(t *testing.T, entries []entry, pools *poolLister, collectorFleet string, objs ...client.Object) (*Collector, func(t *testing.T) []string) {
		t.Helper()
		dir := t.TempDir()
		listing := "["
		for i, e := range entries {
			if i > 0 {
				listing += ","
			}
			listing += fmt.Sprintf(`{"Name":"%s","Source":"%s","State":"stopped","CPU":4,"Memory":8192,"Size":68}`, e.Name, e.Source)
		}
		listing += "]"
		deletes := filepath.Join(dir, "deletes.txt")
		bin := filepath.Join(dir, "faketart")
		body := fmt.Sprintf("#!/bin/sh\n"+
			"if [ \"$1\" = \"list\" ]; then\n"+
			"  printf '%%s' '%s'\n"+
			"elif [ \"$1\" = \"delete\" ]; then\n"+
			"  printf '%%s\\n' \"$2\" >> %q\n"+
			"fi\n", listing, deletes)
		if err := os.WriteFile(bin, []byte(body), 0o755); err != nil {
			t.Fatal(err)
		}
		scheme := runtime.NewScheme()
		if err := corev1.AddToScheme(scheme); err != nil {
			t.Fatalf("add core scheme: %v", err)
		}
		k := fake.NewClientBuilder().WithScheme(scheme).
			WithObjects(objs...).
			WithIndex(&corev1.Pod{}, "spec.nodeName", func(o client.Object) []string {
				return []string{o.(*corev1.Pod).Spec.NodeName}
			}).Build()
		c := &Collector{
			K8s:             &gcReader{Reader: k, pools: pools},
			Tart:            &tart.Client{Binary: bin},
			NodeName:        node,
			Fleet:           collectorFleet,
			GoldenRetention: 24 * time.Hour,
			Now:             func() time.Time { return now },
			HostDisk:        func() (hostdisk.Stats, error) { return diskAt(50), nil },
			IsRunning:       func(context.Context, string) (bool, error) { return false, nil },
		}
		read := func(t *testing.T) []string {
			t.Helper()
			b, err := os.ReadFile(deletes)
			if errors.Is(err, os.ErrNotExist) {
				return nil
			}
			if err != nil {
				t.Fatal(err)
			}
			return strings.Fields(string(b))
		}
		return c, read
	}
	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Namespace: "tuist-runners", Name: "runner"},
		Spec: corev1.PodSpec{
			NodeName:   node,
			Containers: []corev1.Container{{Name: "runner", Image: running}},
		},
	}
	catalog := func() *poolLister {
		return &poolLister{pools: []unstructured.Unstructured{
			runnerPool("macos-27-0", current, fleet, 0, 0),
			runnerPool("macos-26-6", running, fleet, 1, 1),
		}}
	}
	entries := []entry{
		{goldenVMName(current), "local"},
		{goldenVMName(running), "local"},
		{goldenVMName(superseded), "local"},
		{current, "OCI"},
		{running, "OCI"},
		{superseded, "OCI"},
	}

	t.Run("reaps the golden and OCI entry of an image no pool runs", func(t *testing.T) {
		c, read := newCollector(t, entries, catalog(), fleet, pod)
		c.RunOnce(context.Background())
		got := read(t)
		if want := []string{goldenVMName(superseded), superseded}; !reflect.DeepEqual(got, want) {
			t.Fatalf("deletes = %v, want only the superseded golden and its OCI entry %v", got, want)
		}
	})

	t.Run("keeps every digest of a repository a Pod names by tag", func(t *testing.T) {
		tagged := &corev1.Pod{
			ObjectMeta: metav1.ObjectMeta{Namespace: "tuist-runners", Name: "tagged"},
			Spec: corev1.PodSpec{
				NodeName:   node,
				Containers: []corev1.Container{{Name: "runner", Image: repo + ":macos-26-6"}},
			},
		}
		c, read := newCollector(t, entries, catalog(), fleet, pod, tagged)
		c.RunOnce(context.Background())
		if got := read(t); !reflect.DeepEqual(got, []string{goldenVMName(superseded)}) {
			t.Fatalf("deletes = %v, want only the superseded golden: a tag-named Pod may run any digest Tart lists", got)
		}
	})

	t.Run("keeps the golden and OCI entry of the image a pool moves to next", func(t *testing.T) {
		staged := repo + "@sha256:staged"
		pools := &poolLister{pools: []unstructured.Unstructured{
			catalogPool("macos-27-0", current, "27.0", "stacked", 0, 0),
			runnerPool("macos-26-6", running, fleet, 1, 1),
		}}
		upcoming := &corev1.ConfigMap{
			ObjectMeta: metav1.ObjectMeta{Namespace: "tuist-runners", Name: "tuist-upcoming-runner-images", Labels: map[string]string{upcomingImagesLabel: "true"}},
			Data:       map[string]string{"27.0.stacked": staged},
		}
		withStaged := append([]entry{{goldenVMName(staged), "local"}, {staged, "OCI"}}, entries...)
		c, read := newCollector(t, withStaged, pools, fleet, pod, upcoming)
		c.RunOnce(context.Background())
		if got, want := read(t), []string{goldenVMName(superseded), superseded}; !reflect.DeepEqual(got, want) {
			t.Fatalf("deletes = %v, want only the superseded golden and its OCI entry %v", got, want)
		}
	})

	t.Run("prewarmed bases follow budget, supersession, mirrors and disk pressure", func(t *testing.T) {
		base, old, other := repo+"@sha256:base", repo+"@sha256:oldbase", repo+"@sha256:otherbase"
		mirror, err := ParseImageMirror("ghcr.io=http://rack-cache:5000")
		if err != nil {
			t.Fatal(err)
		}
		mirrored := "rack-cache:5000/tuist/tuist-runner@sha256:base"
		for _, tc := range []struct {
			name     string
			budget   string
			next     string
			pressure bool
			want     []string
		}{
			{"retains only selected base records before overlays publish", "1", base, false, []string{old, other}},
			{"zero budget", "0", base, false, []string{base, mirrored, old, other}},
			{"superseded base is released", "1", old, false, []string{base, mirrored, other}},
			{"disk pressure overrides speculative retention", "1", base, true, []string{base, mirrored, old, other}},
		} {
			t.Run(tc.name, func(t *testing.T) {
				pools := &poolLister{pools: []unstructured.Unstructured{
					bundlePool("warm", running, "bundle-26", "stacked", 1, 1),
					bundlePool("cold", current, "bundle-27", "stacked", 0, 0),
				}}
				bases := &corev1.ConfigMap{
					ObjectMeta: metav1.ObjectMeta{Name: "tuist-upcoming-runner-bases", Labels: map[string]string{upcomingBasesLabel: "true"}},
					Data:       map[string]string{"bundle-26.stacked": tc.next, "bundle-27.stacked": other},
				}
				budget := &corev1.ConfigMap{
					ObjectMeta: metav1.ObjectMeta{Name: "budget", Labels: map[string]string{goldenBudgetsLabel: "true"}},
					Data:       map[string]string{fleet: tc.budget},
				}
				c, read := newCollector(t, []entry{{base, "OCI"}, {mirrored, "OCI"}, {old, "OCI"}, {other, "OCI"}}, pools, fleet, bases, budget)
				c.Images = &ImageSources{Mirrors: []ImageMirror{mirror}}
				if tc.pressure {
					c.HostDisk = func() (hostdisk.Stats, error) { return diskAt(10), nil }
				}
				c.RunOnce(context.Background())
				if got := read(t); !reflect.DeepEqual(got, tc.want) {
					t.Fatalf("deleted %v, want %v", got, tc.want)
				}
			})
		}
	})

	t.Run("reaps the golden and OCI entry of a catalog image beyond the golden budget", func(t *testing.T) {
		pools := &poolLister{pools: []unstructured.Unstructured{
			catalogPool("macos-27-0", current, "27.0", "stacked", 0, 0),
			catalogPool("macos-26-6", running, "26.6", "stacked", 1, 1),
		}}
		budgets := func(budget string) *corev1.ConfigMap {
			return &corev1.ConfigMap{
				ObjectMeta: metav1.ObjectMeta{Namespace: "tuist-runners", Name: "tuist-runner-golden-budgets", Labels: map[string]string{goldenBudgetsLabel: "true"}},
				Data:       map[string]string{fleet: budget},
			}
		}
		c, read := newCollector(t, entries, pools, fleet, budgets("1"))
		c.RunOnce(context.Background())
		if got, want := read(t), []string{goldenVMName(current), goldenVMName(superseded), current, superseded}; !reflect.DeepEqual(got, want) {
			t.Fatalf("deletes = %v, want the over-budget and superseded goldens and their OCI entries %v", got, want)
		}

		c, read = newCollector(t, entries, pools, fleet, budgets("2"))
		c.goldenSeen = map[string]time.Time{goldenVMName(current): now.Add(-48 * time.Hour), goldenVMName(running): now.Add(-48 * time.Hour)}
		c.RunOnce(context.Background())
		if got, want := read(t), []string{goldenVMName(superseded), superseded}; !reflect.DeepEqual(got, want) {
			t.Fatalf("deletes = %v, want only the superseded golden and its OCI entry %v: the budget keeps both images past the retention window", got, want)
		}
	})

	t.Run("keeps superseded images when the pools cannot be listed", func(t *testing.T) {
		c, read := newCollector(t, entries, &poolLister{err: errors.New("no matches for kind RunnerPool")}, fleet, pod)
		c.RunOnce(context.Background())
		if got := read(t); len(got) != 0 {
			t.Fatalf("deletes = %v, want none without the pools to compare against", got)
		}
	})

	t.Run("keeps superseded images when no pool runs on the fleet", func(t *testing.T) {
		c, read := newCollector(t, entries, catalog(), "tuist-tuist-builders-fleet", pod)
		c.RunOnce(context.Background())
		if got := read(t); len(got) != 0 {
			t.Fatalf("deletes = %v, want none on a fleet without pools", got)
		}
	})

	t.Run("keeps superseded images without a fleet", func(t *testing.T) {
		c, read := newCollector(t, entries, catalog(), "", pod)
		c.RunOnce(context.Background())
		if got := read(t); len(got) != 0 {
			t.Fatalf("deletes = %v, want none without a fleet", got)
		}
	})
}

// gcReader answers Pod lists from a fake client and RunnerPool lists from a
// poolLister, which the fake client cannot serve without the CRD's scheme.
type gcReader struct {
	client.Reader
	pools *poolLister
}

func (r *gcReader) List(ctx context.Context, list client.ObjectList, opts ...client.ListOption) error {
	if _, ok := list.(*unstructured.UnstructuredList); ok {
		return r.pools.List(ctx, list, opts...)
	}
	return r.Reader.List(ctx, list, opts...)
}
