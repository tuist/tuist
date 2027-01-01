package egressproxy

import (
	"os"
	"path/filepath"
	"testing"
)

func TestMemoryUsedLeavesOutThePageCache(t *testing.T) {
	dir := t.TempDir()
	for name, content := range map[string]string{
		"memory.current": "1000\n",
		"memory.stat":    "anon 90\nfile 950\nsock 7\ninactive_file 600\nactive_file 300\n",
	} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if used := memoryUsed(dir); used != 100 {
		t.Fatalf("used %d, want 100", used)
	}
}
