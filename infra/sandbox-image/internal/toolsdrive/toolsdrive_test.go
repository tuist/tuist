package toolsdrive

import (
	"bytes"
	"encoding/binary"
	"os"
	"path/filepath"
	"strconv"
	"testing"
)

// disk writes a file holding an ext4 superblock with label, or zeros.
func disk(t *testing.T, path string, ext4 bool, label string) {
	t.Helper()
	b := make([]byte, 4096)
	if ext4 {
		binary.LittleEndian.PutUint16(b[1024+0x38:], 0xEF53)
		copy(b[1024+0x78:1024+0x78+16], label)
	}
	if err := os.WriteFile(path, b, 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestExt4Label(t *testing.T) {
	dir := t.TempDir()
	cases := []struct {
		name, label string
		ext4, ok    bool
	}{
		{"tools", "sbx-tools", true, true},
		{"full", "abcdefghijklmnop", true, true},
		{"unlabelled", "", true, true},
		{"blank", "", false, false},
	}
	for _, c := range cases {
		path := filepath.Join(dir, c.name)
		disk(t, path, c.ext4, c.label)
		label, ok, err := Ext4Label(path)
		if err != nil || ok != c.ok || label != c.label {
			t.Errorf("%s: got %q %v %v, want %q %v", c.name, label, ok, err, c.label, c.ok)
		}
	}
	short := filepath.Join(dir, "short")
	if err := os.WriteFile(short, make([]byte, 512), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, ok, err := Ext4Label(short); ok || err != nil {
		t.Errorf("a disk smaller than a superblock: %v %v", ok, err)
	}
}

func TestFindSkipsOtherDisks(t *testing.T) {
	sys, dev := t.TempDir(), t.TempDir()
	// The cache placeholder is blank, the workspace is ext4 under another
	// label, and loop0 is not a virtio disk even though it carries the label.
	for name, label := range map[string]string{"vda": "rootfs", "vdb": "workspace", "vdd": Label, "loop0": Label} {
		if err := os.Mkdir(filepath.Join(sys, name), 0o755); err != nil {
			t.Fatal(err)
		}
		disk(t, filepath.Join(dev, name), true, label)
	}
	if err := os.Mkdir(filepath.Join(sys, "vdc"), 0o755); err != nil {
		t.Fatal(err)
	}
	disk(t, filepath.Join(dev, "vdc"), false, "")
	got, err := Find(sys, dev)
	if err != nil || got != filepath.Join(dev, "vdd") {
		t.Fatalf("Find = %q, %v", got, err)
	}
	if err := os.Remove(filepath.Join(dev, "vdd")); err != nil {
		t.Fatal(err)
	}
	if got, err := Find(sys, dev); err == nil {
		t.Fatalf("Find without the drive = %q", got)
	}
	// Attached as virtio-pmem, the drive is a pmem device; another pmem
	// device without the label is not it.
	for name, label := range map[string]string{"pmem0": "other", "pmem1": Label} {
		if err := os.Mkdir(filepath.Join(sys, name), 0o755); err != nil {
			t.Fatal(err)
		}
		disk(t, filepath.Join(dev, name), true, label)
	}
	got, err = Find(sys, dev)
	if err != nil || got != filepath.Join(dev, "pmem1") || !IsPmem(got) {
		t.Fatalf("Find with a pmem drive = %q, %v", got, err)
	}
}

// TestInitrdLayout reads the archive back by the newc layout: 110-byte
// headers, names and data each padded to four bytes.
func TestInitrdLayout(t *testing.T) {
	var buf bytes.Buffer
	init := []byte("12345")
	if err := WriteInitrd(&buf, init); err != nil {
		t.Fatal(err)
	}
	b := buf.Bytes()
	field := func(h []byte, i int) uint64 {
		v, err := strconv.ParseUint(string(h[6+8*i:14+8*i]), 16, 32)
		if err != nil {
			t.Fatal(err)
		}
		return v
	}
	type entry struct {
		mode, rmaj, rmin uint64
		data             string
	}
	got := map[string]entry{}
	var order []string
	for off := 0; ; {
		if off%4 != 0 || string(b[off:off+6]) != "070701" {
			t.Fatalf("no header at %d", off)
		}
		h := b[off : off+110]
		nameLen, size := int(field(h, 11)), int(field(h, 6))
		name := string(b[off+110 : off+110+nameLen-1])
		off = (off + 110 + nameLen + 3) &^ 3
		data := string(b[off : off+size])
		off = (off + size + 3) &^ 3
		if name == "TRAILER!!!" {
			if off != len(b) {
				t.Fatalf("%d bytes after the trailer", len(b)-off)
			}
			break
		}
		order = append(order, name)
		got[name] = entry{field(h, 1), field(h, 9), field(h, 10), data}
	}
	if e := got["init"]; e.mode != 0o100755 || e.data != string(init) {
		t.Errorf("init = %+v", e)
	}
	if e, ok := got[PmemMarker]; !ok || e.mode != 0o100644 || e.data != "" {
		t.Errorf("%s = %+v, %v", PmemMarker, e, ok)
	}
	if e := got["dev/console"]; e.mode != 0o020600 || e.rmaj != 5 || e.rmin != 1 {
		t.Errorf("dev/console = %+v", e)
	}
	for _, dir := range []string{"dev", "proc", "sys", "newroot"} {
		if got[dir].mode != 0o040755 {
			t.Errorf("%s = %+v", dir, got[dir])
		}
	}
	if order[0] != "dev" || order[1] != "dev/console" {
		t.Errorf("/dev must precede its console: %v", order)
	}
}
