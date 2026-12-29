// Package archive writes and reads the object a paused sandbox's disks are
// archived to, and moves it to and from object storage through presigned
// URLs, so the daemon never holds storage credentials.
//
// The object is one zstd stream of:
//
//	magic "SBXARC1\n"
//	uvarint length, JSON Header
//	per file:   'F' uvarint name length, name, uvarint size
//	            per data block: 'D' uvarint offset, uvarint length, bytes
//	            'E'
//	'Z'
//
// Holes and all-zero runs are left out (package sparse, shared with runner
// cache masters), so a sparse workspace image costs only the blocks the guest
// wrote. A data record never exceeds blockSize. Extraction recreates each
// file at its full size, sparse.
package archive

import (
	"bufio"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/netip"
	"os"
	"path/filepath"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/klauspost/compress/zstd"
	"github.com/tuist/tuist/infra/runner-cache/sparse"
)

const (
	magic     = "SBXARC1\n"
	blockSize = 1 << 20

	recordFile  = 'F'
	recordData  = 'D'
	recordEnd   = 'E'
	recordFinal = 'Z'

	maxHeaderBytes = 64 << 10
	maxNameBytes   = 255
)

var ErrInvalid = errors.New("invalid sandbox archive")

// DecoderConcurrency is how many goroutines decompress an archive being
// extracted; 0 is one per CPU. A daemon with memory to spare raises it
// before its first extraction: on a rack Mac one decoded 409 MB/s of
// compressed input and one per CPU 643 MB/s (measured 2026-12-01).
var DecoderConcurrency = 1

// writeAhead is how many decoded blocks wait for a file's writer, so the
// disk writes overlap the decoding instead of following each block.
const writeAhead = 16

// Header describes the sandbox the disks belong to.
type Header struct {
	Template      string    `json:"template"`
	Tag           string    `json:"tag"`
	WorkspaceGB   int       `json:"workspace_gb"`
	SourceSandbox string    `json:"source_sandbox"`
	CreatedAt     time.Time `json:"created_at"`
	DisksSynced   bool      `json:"disks_synced"`
	// Memory is set when the object holds the VM's memory image ahead of
	// this stream (see memory.go) and the stream holds its VM state.
	Memory *MemoryHeader `json:"memory,omitempty"`
	// CachePlaceholder: the VM state has the template's empty cache drive,
	// which the archive does not hold; a warm restore recreates it.
	CachePlaceholder bool `json:"cache_placeholder,omitempty"`
	// RootfsWorkingSet lists the rootfs chunks the guest faulted on while
	// its last restore from an archive attached, in the order it asked for
	// them, which a lazy-disk restore fetches first. It is a hint: older
	// writers leave it out and readers skip what lies outside the image.
	RootfsWorkingSet []int `json:"rootfs_working_set,omitempty"`
}

// MemoryHeader describes an archived memory image. Its VM state restores
// only where Compat, the writing node's snapshot compatibility, matches.
type MemoryHeader struct {
	Size   int64  `json:"size"`
	Compat string `json:"compat"`
	// WorkingSet lists memory chunks in the order the guest first touched
	// them on its last served resume, which a warm restore fetches ahead of
	// the rest. It is a hint: older writers leave it out and readers skip
	// what it names outside the image.
	WorkingSet []int `json:"working_set,omitempty"`
	// EgressResolved are the addresses the guest's egress policy admitted
	// at its pause, by the name it resolved each from, which the guest still
	// holds. Older writers leave it out.
	EgressResolved map[netip.Addr]string `json:"egress_resolved,omitempty"`
}

// Source is one file to archive under Name.
type Source struct {
	Name string
	File *os.File
}

// Write archives the sources to w and returns how many bytes of file data
// it stored, before compression.
func Write(w io.Writer, header Header, sources []Source) (int64, error) {
	enc, err := zstd.NewWriter(w, zstd.WithEncoderLevel(zstd.SpeedFastest))
	if err != nil {
		return 0, err
	}
	out := bufio.NewWriterSize(enc, 256<<10)
	data, err := json.Marshal(header)
	if err != nil {
		return 0, err
	}
	var scratch []byte
	scratch = append(scratch, magic...)
	scratch = binary.AppendUvarint(scratch, uint64(len(data)))
	scratch = append(scratch, data...)
	if _, err := out.Write(scratch); err != nil {
		enc.Close()
		return 0, err
	}
	var stored int64
	buf := make([]byte, blockSize)
	for _, src := range sources {
		n, err := writeFile(out, src, buf)
		stored += n
		if err != nil {
			enc.Close()
			return stored, fmt.Errorf("archiving %s: %w", src.Name, err)
		}
	}
	if err := out.WriteByte(recordFinal); err != nil {
		enc.Close()
		return stored, err
	}
	if err := out.Flush(); err != nil {
		enc.Close()
		return stored, err
	}
	return stored, enc.Close()
}

func writeFile(out *bufio.Writer, src Source, buf []byte) (int64, error) {
	if len(src.Name) == 0 || len(src.Name) > maxNameBytes {
		return 0, fmt.Errorf("file name %q", src.Name)
	}
	info, err := src.File.Stat()
	if err != nil {
		return 0, err
	}
	size := info.Size()
	record := []byte{recordFile}
	record = binary.AppendUvarint(record, uint64(len(src.Name)))
	record = append(record, src.Name...)
	record = binary.AppendUvarint(record, uint64(size))
	if _, err := out.Write(record); err != nil {
		return 0, err
	}
	var stored int64
	err = sparse.Extents(src.File, size, func(start, length int64) error {
		for pos, end := start, start+length; pos < end; {
			n := min(int64(len(buf)), end-pos)
			if _, err := src.File.ReadAt(buf[:n], pos); err != nil {
				return err
			}
			err := sparse.NonZeroRuns(buf[:n], func(from, to int) error {
				header := []byte{recordData}
				header = binary.AppendUvarint(header, uint64(pos)+uint64(from))
				header = binary.AppendUvarint(header, uint64(to-from))
				if _, err := out.Write(header); err != nil {
					return err
				}
				if _, err := out.Write(buf[from:to]); err != nil {
					return err
				}
				stored += int64(to - from)
				return nil
			})
			if err != nil {
				return err
			}
			pos += n
		}
		return nil
	})
	if err != nil {
		return stored, err
	}
	return stored, out.WriteByte(recordEnd)
}

// Extract recreates the archived files in dir, which must not hold them
// yet. limits names the files the archive must contain and the largest size
// each may declare; anything else is refused.
func Extract(r io.Reader, dir string, limits map[string]int64) (Header, error) {
	return ExtractOptional(r, dir, limits, nil)
}

// ExtractOptional is Extract that also accepts the files optional names, up
// to their sizes, without requiring them.
func ExtractOptional(r io.Reader, dir string, limits, optional map[string]int64) (Header, error) {
	required := limits
	if len(optional) > 0 {
		limits = make(map[string]int64, len(required)+len(optional))
		for name, size := range optional {
			limits[name] = size
		}
		for name, size := range required {
			limits[name] = size
		}
	}
	var header Header
	dec, err := zstd.NewReader(r, zstd.WithDecoderConcurrency(DecoderConcurrency))
	if err != nil {
		return header, err
	}
	defer dec.Close()
	in := bufio.NewReaderSize(dec, 256<<10)
	got := make([]byte, len(magic))
	if _, err := io.ReadFull(in, got); err != nil || string(got) != magic {
		return header, fmt.Errorf("%w: bad magic", ErrInvalid)
	}
	length, err := binary.ReadUvarint(in)
	if err != nil || length > maxHeaderBytes {
		return header, fmt.Errorf("%w: header length", ErrInvalid)
	}
	data := make([]byte, length)
	if _, err := io.ReadFull(in, data); err != nil {
		return header, fmt.Errorf("%w: header: %v", ErrInvalid, err)
	}
	if err := json.Unmarshal(data, &header); err != nil {
		return header, fmt.Errorf("%w: header: %v", ErrInvalid, err)
	}
	seen := map[string]bool{}
	for {
		kind, err := in.ReadByte()
		if err != nil {
			return header, fmt.Errorf("%w: truncated: %v", ErrInvalid, err)
		}
		switch kind {
		case recordFinal:
			for name := range required {
				if !seen[name] {
					return header, fmt.Errorf("%w: missing %s", ErrInvalid, name)
				}
			}
			// The stream must end here: trailing data means the object is not
			// what was written.
			if _, err := in.ReadByte(); !errors.Is(err, io.EOF) {
				return header, fmt.Errorf("%w: data after the end", ErrInvalid)
			}
			return header, nil
		case recordFile:
			name, err := extractFile(in, dir, limits, seen)
			if err != nil {
				return header, fmt.Errorf("extracting %s: %w", name, err)
			}
			seen[name] = true
		default:
			return header, fmt.Errorf("%w: record %q", ErrInvalid, kind)
		}
	}
}

func extractFile(in *bufio.Reader, dir string, limits map[string]int64, seen map[string]bool) (string, error) {
	nameLen, err := binary.ReadUvarint(in)
	if err != nil || nameLen == 0 || nameLen > maxNameBytes {
		return "", fmt.Errorf("%w: name length", ErrInvalid)
	}
	raw := make([]byte, nameLen)
	if _, err := io.ReadFull(in, raw); err != nil {
		return "", fmt.Errorf("%w: name: %v", ErrInvalid, err)
	}
	name := string(raw)
	limit, allowed := limits[name]
	if !allowed || seen[name] {
		return name, fmt.Errorf("%w: unexpected file", ErrInvalid)
	}
	size64, err := binary.ReadUvarint(in)
	if err != nil || size64 > uint64(limit) {
		return name, fmt.Errorf("%w: size", ErrInvalid)
	}
	size := int64(size64)
	file, err := os.OpenFile(filepath.Join(dir, name), os.O_CREATE|os.O_EXCL|os.O_WRONLY|syscall.O_NOFOLLOW, 0o644)
	if err != nil {
		return name, err
	}
	defer file.Close()
	if err := file.Truncate(size); err != nil {
		return name, err
	}
	// The blocks are written by their own goroutine, which hands each buffer
	// back once written: the decoder reads ahead while the disk writes.
	type block struct {
		data   []byte
		offset int64
	}
	writes := make(chan block, writeAhead)
	free := make(chan []byte, writeAhead+1)
	for range writeAhead + 1 {
		free <- make([]byte, blockSize)
	}
	var writeErr atomic.Pointer[error]
	written := make(chan struct{})
	go func(writes <-chan block) {
		defer close(written)
		for b := range writes {
			if writeErr.Load() == nil {
				if _, err := file.WriteAt(b.data, b.offset); err != nil {
					writeErr.Store(&err)
				}
			}
			free <- b.data[:cap(b.data)]
		}
	}(writes)
	finish := func() error {
		if writes != nil {
			close(writes)
			writes = nil
			<-written
		}
		if err := writeErr.Load(); err != nil {
			return *err
		}
		return nil
	}
	defer finish()
	next := int64(0)
	for {
		if err := writeErr.Load(); err != nil {
			return name, *err
		}
		kind, err := in.ReadByte()
		if err != nil {
			return name, fmt.Errorf("%w: truncated: %v", ErrInvalid, err)
		}
		if kind == recordEnd {
			if err := finish(); err != nil {
				return name, err
			}
			return name, file.Sync()
		}
		if kind != recordData {
			return name, fmt.Errorf("%w: record %q", ErrInvalid, kind)
		}
		offset, err := binary.ReadUvarint(in)
		if err != nil {
			return name, fmt.Errorf("%w: offset", ErrInvalid)
		}
		length, err := binary.ReadUvarint(in)
		if err != nil || length == 0 || length > blockSize {
			return name, fmt.Errorf("%w: block length", ErrInvalid)
		}
		if int64(offset) < next || int64(offset) > size || int64(length) > size-int64(offset) {
			return name, fmt.Errorf("%w: block outside the file", ErrInvalid)
		}
		buf := <-free
		if _, err := io.ReadFull(in, buf[:length]); err != nil {
			free <- buf
			return name, fmt.Errorf("%w: block: %v", ErrInvalid, err)
		}
		writes <- block{data: buf[:length], offset: int64(offset)}
		next = int64(offset + length)
	}
}
