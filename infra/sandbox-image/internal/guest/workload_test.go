package guest

import (
	"os"
	"path/filepath"
	"testing"
)

func TestWorkloadLimit(t *testing.T) {
	const gib = uint64(1) << 30
	for _, tc := range []struct {
		name  string
		total uint64
		want  uint64
	}{
		{"small guests keep the 256 MiB floor", 2 * gib, 2*gib - 256<<20},
		{"a sixteenth in between", 8 * gib, 8*gib - 512<<20},
		{"large guests keep at most 1 GiB", 45056 << 20, 45056<<20 - gib},
		{"too small to spare the floor", 512 << 20, 0},
	} {
		if got := WorkloadLimit(tc.total); got != tc.want {
			t.Errorf("%s: WorkloadLimit(%d) = %d, want %d", tc.name, tc.total, got, tc.want)
		}
	}
}

func TestMemTotal(t *testing.T) {
	path := filepath.Join(t.TempDir(), "meminfo")
	if err := os.WriteFile(path, []byte("MemFree:  100 kB\nMemTotal:        4034560 kB\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	got, err := memTotal(path)
	if err != nil || got != 4034560<<10 {
		t.Fatalf("memTotal = %d, %v", got, err)
	}
}
