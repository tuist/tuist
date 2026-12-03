package toolsdrive

import (
	"fmt"
	"io"
)

// Initramfs layout: sbx-boot as /init, the directories it mounts on,
// /dev/console, which the kernel opens as init's stdio before running it, and
// PmemMarker.
const (
	modeDir  = 0o040000
	modeFile = 0o100000
	modeChar = 0o020000
)

type cpioEntry struct {
	name       string
	mode       uint32
	rmaj, rmin uint32
	data       []byte
}

// WriteInitrd writes an uncompressed newc cpio archive holding init as
// /init. Every entry is owned by root with a zero mtime, so the same init
// gives the same bytes.
func WriteInitrd(w io.Writer, init []byte) error {
	entries := []cpioEntry{
		{name: "dev", mode: modeDir | 0o755},
		{name: "dev/console", mode: modeChar | 0o600, rmaj: 5, rmin: 1},
		{name: "proc", mode: modeDir | 0o755},
		{name: "sys", mode: modeDir | 0o755},
		{name: "newroot", mode: modeDir | 0o755},
		{name: "init", mode: modeFile | 0o755, data: init},
		{name: PmemMarker, mode: modeFile | 0o644},
		{name: "TRAILER!!!"},
	}
	for i, e := range entries {
		nlink := 1
		if e.mode&modeDir != 0 {
			nlink = 2
		}
		header := fmt.Sprintf("070701%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X%08X",
			i+1, e.mode, 0, 0, nlink, 0, len(e.data), 0, 0, e.rmaj, e.rmin, len(e.name)+1, 0)
		if _, err := io.WriteString(w, header+e.name+"\x00"+pad(len(header)+len(e.name)+1)); err != nil {
			return err
		}
		if _, err := w.Write(e.data); err != nil {
			return err
		}
		if _, err := io.WriteString(w, pad(len(e.data))); err != nil {
			return err
		}
	}
	return nil
}

func pad(n int) string {
	return "\x00\x00\x00"[:(4-n%4)%4]
}
