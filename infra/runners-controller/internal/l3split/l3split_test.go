package l3split

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"k8s.io/utils/cpuset"
)

func mustParse(t *testing.T, s string) cpuset.CPUSet {
	t.Helper()
	set, err := cpuset.Parse(s)
	if err != nil {
		t.Fatal(err)
	}
	return set
}

// A 9950X: two L3 halves of 8 cores and 16 ways each.
func ryzen9950X(t *testing.T) *Allocator {
	return &Allocator{
		Topology: Topology{
			Domains: map[int]cpuset.CPUSet{
				0: mustParse(t, "0-7,16-23"),
				1: mustParse(t, "8-15,24-31"),
			},
			ThreadsPerCore: 2,
		},
		Full:        0xffff,
		WaysPerCore: 1,
		MinShared:   8,
	}
}

func TestPlan_RunnersOwnWaysAndShareTheRest(t *testing.T) {
	allocator := ryzen9950X(t)
	plan := allocator.Plan([]VM{
		{Key: "a", CPUs: mustParse(t, "8-11,24-27")},
		{Key: "b", CPUs: mustParse(t, "12-15,28-31")},
		// Spans both halves: stays in the default group.
		{Key: "c", CPUs: mustParse(t, "6-9")},
	})
	want := Plan{
		Groups: map[string]Group{
			"tuist-a": {CPUs: mustParse(t, "8-11,24-27"), L3: map[int]uint64{0: 0xffff, 1: 0xf0ff}},
			"tuist-b": {CPUs: mustParse(t, "12-15,28-31"), L3: map[int]uint64{0: 0xffff, 1: 0x0fff}},
		},
		Default: map[int]uint64{0: 0xffff, 1: 0x00ff},
	}
	if !reflect.DeepEqual(plan, want) {
		t.Fatalf("plan = %+v, want %+v", plan, want)
	}

	// Runners in the other half take ways there, from the top.
	plan = allocator.Plan([]VM{
		{Key: "a", CPUs: mustParse(t, "8-11,24-27")},
		{Key: "b", CPUs: mustParse(t, "12-15,28-31")},
		{Key: "d", CPUs: mustParse(t, "1,17")},
		{Key: "e", CPUs: mustParse(t, "2,18")},
	})
	if got := plan.Default[0]; got != 0x3fff {
		t.Errorf("default half 0 = %x, want 3fff after d and e own one way each", got)
	}
	if got := plan.Groups["tuist-e"].L3; got[0] != 0x7fff || got[1] != 0x00ff {
		t.Errorf("e = %v, want half 0 7fff and half 1's shared 00ff", FormatL3(got))
	}
}

func TestPlan_KeepsARunnersWaysWhenANeighbourArrives(t *testing.T) {
	allocator := ryzen9950X(t)
	allocator.Plan([]VM{{Key: "b", CPUs: mustParse(t, "12-15,28-31")}})
	plan := allocator.Plan([]VM{
		{Key: "a", CPUs: mustParse(t, "8-11,24-27")},
		{Key: "b", CPUs: mustParse(t, "12-15,28-31")},
	})
	if got := plan.Groups["tuist-b"].L3[1]; got != 0xf0ff {
		t.Errorf("b = %x, want its first ways f000 plus shared 00ff", got)
	}
	if got := plan.Groups["tuist-a"].L3[1]; got != 0x0fff {
		t.Errorf("a = %x, want the next free ways 0f00 plus shared 00ff", got)
	}

	// A third 4-core runner cannot fit while a and b hold 8 ways; it gets
	// b's ways once b stops.
	allocator.Plan([]VM{
		{Key: "a", CPUs: mustParse(t, "8-11,24-27")},
		{Key: "b", CPUs: mustParse(t, "12-15,28-31")},
		{Key: "x", CPUs: mustParse(t, "8-9,24-25")},
	})
	plan = allocator.Plan([]VM{
		{Key: "a", CPUs: mustParse(t, "8-11,24-27")},
		{Key: "x", CPUs: mustParse(t, "12-15,28-31")},
	})
	if got := plan.Groups["tuist-a"].L3[1]; got != 0x0fff {
		t.Errorf("a = %x, want its ways unchanged at 0f00 plus shared 00ff", got)
	}
	if got := plan.Groups["tuist-x"].L3[1]; got != 0xf0ff {
		t.Errorf("x = %x, want b's freed ways f000 plus shared 00ff", got)
	}
}

func write(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestScanVMsAndApply(t *testing.T) {
	proc := t.TempDir()
	write(t, filepath.Join(proc, "self", "status"), "Name:\tl3\nCpus_allowed_list:\t0-7,16-23\n")
	uid := "0a1b2c3d-1111-2222-3333-444455556666"
	cgroup := "0::/../../kubepods-pod" + strings.ReplaceAll(uid, "-", "_") + ".slice/cri-containerd-abc.scope\n"
	for pid, process := range map[string]struct{ comm, cpus string }{
		"100": {"qemu-system-x86", "8-11,24-27"}, // exclusive runner VM
		"101": {"qemu-system-x86", "0-7,16-23"},  // VM on the shared pool
		"102": {"bash", "12-15"},                 // exclusive, not a VM
	} {
		write(t, filepath.Join(proc, pid, "comm"), process.comm+"\n")
		write(t, filepath.Join(proc, pid, "status"), "Cpus_allowed_list:\t"+process.cpus+"\n")
		write(t, filepath.Join(proc, pid, "cgroup"), cgroup)
	}
	vms, err := ScanVMs(proc)
	if err != nil {
		t.Fatal(err)
	}
	if len(vms) != 1 || vms[0].Key != uid || vms[0].CPUs.String() != "8-11,24-27" {
		t.Fatalf("vms = %v, want only %s on 8-11,24-27", vms, uid)
	}

	resctrl := t.TempDir()
	write(t, filepath.Join(resctrl, "schemata"), "    L3:0=ffff;1=ffff\n    MB:0=100;1=100\n")
	if err := os.Mkdir(filepath.Join(resctrl, "tuist-stale"), 0o755); err != nil {
		t.Fatal(err)
	}
	plan := ryzen9950X(t).Plan(vms)
	changed, err := Apply(resctrl, plan, 0xffff)
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{"-tuist-stale", "tuist-" + uid, "default"}; !reflect.DeepEqual(changed, want) {
		t.Errorf("changed = %v, want %v", changed, want)
	}
	for path, want := range map[string]string{
		"schemata":                    "L3:0=ffff;1=fff\n",
		"tuist-" + uid + "/cpus_list": "8-11,24-27\n",
		"tuist-" + uid + "/schemata":  "L3:0=ffff;1=ffff\n",
	} {
		got, err := os.ReadFile(filepath.Join(resctrl, path))
		if err != nil || string(got) != want {
			t.Errorf("%s = %q (%v), want %q", path, got, err, want)
		}
	}
	if changed, err := Apply(resctrl, plan, 0xffff); err != nil || len(changed) != 0 {
		t.Errorf("second apply changed %v (%v), want nothing", changed, err)
	}

	// Capping the shared pool leaves the runner VMs' groups uncapped.
	write(t, filepath.Join(resctrl, "tuist-"+uid, "schemata"), "L3:0=ffff;1=ffff\nMB:0=2048;1=2048\n")
	uncapped := map[int]uint64{0: 2048, 1: 2048}
	if changed, err := ApplyMB(resctrl, uncapped, 64, 2048); err != nil || !reflect.DeepEqual(changed, []string{"default"}) {
		t.Errorf("ApplyMB changed %v (%v), want only the default group", changed, err)
	}
	if got, _ := ReadMB(resctrl); !reflect.DeepEqual(got, map[int]uint64{0: 64, 1: 64}) {
		t.Errorf("default MB = %v, want 64 in both domains", got)
	}
	if got, _ := ReadMB(filepath.Join(resctrl, "tuist-"+uid)); !reflect.DeepEqual(got, uncapped) {
		t.Errorf("runner MB = %v, want uncapped", got)
	}
	// resctrl pads small limits when it prints them; that is no change.
	write(t, filepath.Join(resctrl, "schemata"), "L3:0=ffff;1=fff\nMB:0=  64;1=  64\n")
	if changed, err := ApplyMB(resctrl, uncapped, 64, 2048); err != nil || len(changed) != 0 {
		t.Errorf("ApplyMB over padded limits changed %v (%v), want nothing", changed, err)
	}

	// A group resctrl refuses leaves its VM in the default group, which then
	// keeps the whole cache.
	failing := ryzen9950X(t).Plan(append(vms, VM{Key: "bad/name", CPUs: mustParse(t, "0-1")}))
	if _, err := Apply(resctrl, failing, 0xffff); err == nil {
		t.Fatal("apply with an uncreatable group succeeded")
	}
	if got, _ := os.ReadFile(filepath.Join(resctrl, "schemata")); string(got) != "L3:0=ffff;1=ffff\n" {
		t.Errorf("default after a failed group = %q, want the whole cache", got)
	}

	// resctrl removes a group's files with it; a test directory does not.
	for _, file := range []string{"cpus_list", "schemata"} {
		if err := os.Remove(filepath.Join(resctrl, "tuist-"+uid, file)); err != nil {
			t.Fatal(err)
		}
	}
	if err := Reset(resctrl, 0xffff, ryzen9950X(t).Topology.Domains); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(resctrl, "tuist-"+uid)); !os.IsNotExist(err) {
		t.Errorf("group survived Reset: %v", err)
	}
	if got, _ := os.ReadFile(filepath.Join(resctrl, "schemata")); string(got) != "L3:0=ffff;1=ffff\n" {
		t.Errorf("default after Reset = %q", got)
	}
}

func TestPinPlan_GivesEachOnlineVCPUItsOwnCore(t *testing.T) {
	// A 9900X host: CPU n and n+12 are one core. The VM has cores 6, 7, 8, 9.
	siblings := map[int]cpuset.CPUSet{}
	for cpu := 0; cpu < 12; cpu++ {
		siblings[cpu] = cpuset.New(cpu, cpu+12)
		siblings[cpu+12] = cpuset.New(cpu, cpu+12)
	}
	threads := map[int]string{
		10: "CPU 0/KVM", 11: "CPU 1/KVM", 12: "CPU 2/KVM", 13: "CPU 3/KVM",
		14: "CPU 4/KVM", // offline in the guest
		20: "IO tuist-blk", 21: "vhost-1",
	}
	plan := PinPlan(mustParse(t, "6-9,18-21"), siblings, threads)
	want := map[int]string{10: "6", 11: "7", 12: "8", 13: "9", 14: "18-21", 20: "18-21", 21: "18-21"}
	for tid, cpus := range want {
		if got := plan[tid].String(); got != cpus {
			t.Errorf("thread %d (%s) on %s, want %s", tid, threads[tid], got, cpus)
		}
	}
}
