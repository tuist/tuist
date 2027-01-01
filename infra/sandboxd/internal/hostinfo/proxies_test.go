package hostinfo

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"testing"
	"time"
)

func TestRelieveEndsTheProxyThatHoldsTheMost(t *testing.T) {
	const total = 384 << 20
	write := func(path string, n int) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(strconv.Itoa(n)+"\n"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	for name, test := range map[string]struct {
		used int
		held map[string]int
		file map[string]int
		want string
	}{
		"room left":                   {300 << 20, map[string]int{"a": 120 << 20, "b": 100 << 20}, nil, ""},
		"short":                       {350 << 20, map[string]int{"a": 90 << 20, "b": 120 << 20, "c": 100 << 20}, nil, "b"},
		"short, but for no proxy's":   {350 << 20, map[string]int{"a": 7 << 20, "b": 3 << 20}, nil, ""},
		"short, one's are file pages": {350 << 20, map[string]int{"a": 11 << 20, "b": 10 << 20}, map[string]int{"a": 6 << 20}, "b"},
	} {
		t.Run(name, func(t *testing.T) {
			p := &ProxyCgroups{dir: t.TempDir(), total: total}
			write(filepath.Join(p.dir, "memory.current"), test.used)
			ended := map[string]chan struct{}{}
			for leaf, held := range test.held {
				cmd := exec.Command("sleep", "60")
				if err := cmd.Start(); err != nil {
					t.Fatal(err)
				}
				t.Cleanup(func() { _ = cmd.Process.Kill() })
				done := make(chan struct{})
				ended[leaf] = done
				go func() { _ = cmd.Wait(); close(done) }()
				write(filepath.Join(p.dir, leaf, "memory.current"), held)
				stat := fmt.Sprintf("anon 1000\nfile_mapped %[1]d\ninactive_file %[1]d\nactive_file %[1]d\n", test.file[leaf]/2)
				if err := os.WriteFile(filepath.Join(p.dir, leaf, "memory.stat"), []byte(stat), 0o644); err != nil {
					t.Fatal(err)
				}
				write(filepath.Join(p.dir, leaf, "cgroup.procs"), cmd.Process.Pid)
			}
			if got, _ := p.Relieve(); got != test.want {
				t.Fatalf("ended %q, want %q", got, test.want)
			}
			if test.want != "" {
				<-ended[test.want]
			}
			for leaf, done := range ended {
				select {
				case <-done:
					if leaf != test.want {
						t.Errorf("ended %q, too", leaf)
					}
				default:
				}
			}
		})
	}
}

func TestProxiesShareTheirLimit(t *testing.T) {
	const total, most = 384 << 20, 128 << 20
	p := &ProxyCgroups{dir: t.TempDir(), total: total, most: most}
	limits := func() (sum, least uint64) {
		t.Helper()
		least = total
		for _, name := range p.leaves() {
			n, ok := ReadCgroupValue(filepath.Join(p.dir, name), "", "memory.max", false)
			if !ok {
				t.Fatalf("%s has no limit", name)
			}
			sum, least = sum+n, min(least, n)
		}
		return sum, least
	}
	for i := range 20 {
		dir, err := p.Open(strconv.Itoa(i))
		if err != nil {
			t.Fatal(err)
		}
		_ = dir.Close()
		if sum, least := limits(); sum > total || least < 16<<20 || i == 0 && least != most {
			t.Errorf("with %d proxies the limits add up to %d, the least %d", i+1, sum, least)
		}
	}
	// Those left get what one that ends had.
	_, before := limits()
	if err := os.RemoveAll(filepath.Join(p.dir, "7", "memory.max")); err != nil {
		t.Fatal(err)
	}
	if err := p.End("7"); err != nil {
		t.Fatal(err)
	}
	if _, after := limits(); after <= before {
		t.Errorf("each still has %d of %d", after, before)
	}
}

func TestAProxyGetsTimeToShrink(t *testing.T) {
	p := &ProxyCgroups{dir: t.TempDir(), total: 384 << 20, most: 128 << 20}
	open := func(name string) {
		t.Helper()
		dir, err := p.Open(name)
		if err != nil {
			t.Fatal(err)
		}
		_ = dir.Close()
	}
	limit := func() uint64 {
		n, _ := ReadCgroupValue(filepath.Join(p.dir, "busy"), "", "memory.max", false)
		return n
	}
	open("busy")
	held := func(n uint64) {
		t.Helper()
		if err := writeBytes(filepath.Join(p.dir, "busy", "memory.current"), n); err != nil {
			t.Fatal(err)
		}
	}
	held(60 << 20)
	for i := range 19 {
		open(strconv.Itoa(i))
	}
	if got := limit(); got != 90<<20 {
		t.Errorf("limited to %d while it holds 60 MiB", got)
	}
	held(20 << 20)
	if err := p.Settle(); err != nil || limit() != 30<<20 {
		t.Errorf("limited to %d while it holds 20 MiB, %v", limit(), err)
	}
	p.settle["busy"] = time.Now()
	if err := p.Settle(); err != nil || limit() >= 20<<20 {
		t.Errorf("limited to %d in the end, %v", limit(), err)
	}
}
