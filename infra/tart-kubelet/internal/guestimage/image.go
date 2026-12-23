// Package guestimage reads and grows the disk images macOS guests write their
// cache volumes to, with plain bounds-checked file access. Attaching such an
// image, even unmounted, makes the host's kernel and root daemons parse the
// guest's bytes, so nothing here does, and nothing here runs another program.
package guestimage

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"hash/crc32"
	"io"
	"os"
)

// Format is the image format the host created a volume in. An image is only
// ever read as that format: a guest cannot choose another.
type Format int

const (
	Sparse Format = iota // hdiutil's SPARSE, whose file the guest writes
	ASIF                 // diskutil's ASIF, whose blocks the guest writes
)

const (
	sector = 512
	// maxBytes bounds what a header can make the host allocate and read. Hosts
	// allow volumes of 100 GB.
	maxBytes = 256 << 30
)

// Image is a virtual disk stored as equally sized units in a file.
type Image struct {
	file   *os.File
	format Format
	size   int64 // of the virtual disk
	unit   int64
	units  []int64 // file offset of each unit of the disk, 0 when it holds none
	end    int64   // file offset the next unit is added at
	// partial maps an ASIF unit that is not written throughout to the file
	// offset of its bitmap, two bits a sector.
	partial map[int64]int64
	// slot is the file offset of the index entry that maps a unit added at end.
	// It may first add to the index, which moves end.
	slot func(unit int64) (int64, error)
}

// Open reads the image's index. The file must stay unchanged while it is used.
func Open(file *os.File, format Format) (*Image, error) {
	info, err := file.Stat()
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, errors.New("image is not a regular file")
	}
	image := &Image{file: file, format: format}
	if format == ASIF {
		err = image.openASIF(info.Size())
	} else {
		err = image.openSparse(info.Size())
	}
	if err != nil {
		return nil, err
	}
	return image, nil
}

// Size is the capacity of the virtual disk.
func (i *Image) Size() int64 { return i.size }

func (i *Image) setSize(sectors uint64, unit int64) error {
	if sectors == 0 || sectors > maxBytes/sector {
		return fmt.Errorf("image has %d sectors", sectors)
	}
	i.size, i.unit = int64(sectors)*sector, unit
	i.units = make([]int64, (i.size+unit-1)/unit)
	return nil
}

func (i *Image) mapUnit(unit, offset, fileSize int64) error {
	if unit >= int64(len(i.units)) || i.units[unit] != 0 {
		return fmt.Errorf("image maps unit %d twice or past its end", unit)
	}
	// The file can end within its last unit, whose rest reads as zero, as it does
	// to macOS.
	if offset <= 0 || offset >= fileSize {
		return fmt.Errorf("image unit %d is outside its file", unit)
	}
	i.units[unit] = offset
	return nil
}

// A sparse image is a 4 KB header, whose entries number the band of the disk
// each following band of the file holds, then further index nodes and their
// bands. Numbers are one-based and big-endian; zero is an unused band.
const (
	sparseNode       = 4096
	sparseBand       = 2048 * sector
	sparseHeaderSkip = 64
	sparseNodeSkip   = 56
)

func (i *Image) openSparse(fileSize int64) error {
	node := make([]byte, sparseNode)
	if _, err := i.file.ReadAt(node, 0); err != nil {
		return fmt.Errorf("read sparse image header: %w", err)
	}
	be := binary.BigEndian
	if string(node[:4]) != "sprs" || be.Uint32(node[4:]) != 3 || be.Uint32(node[8:])*sector != sparseBand {
		return errors.New("not a sparse image")
	}
	if err := i.setSize(uint64(be.Uint32(node[16:])), sparseBand); err != nil {
		return err
	}
	at, skip, link, next := int64(0), sparseHeaderSkip, int64(20), be.Uint64(node[20:])
	for nodes := 1; ; nodes++ {
		// Nodes can be empty, and a file can declare any size without holding it.
		if nodes > len(i.units) {
			return errors.New("sparse image has more index nodes than bands")
		}
		last := int64(-1)
		for n, entry := 0, node[skip:]; len(entry) > 0; n, entry = n+1, entry[4:] {
			band := int64(be.Uint32(entry))
			if band == 0 {
				continue
			}
			if err := i.mapUnit(band-1, at+sparseNode+int64(n)*sparseBand, fileSize); err != nil {
				return err
			}
			last = int64(n)
		}
		capacity := int64(sparseNode-skip) / 4
		if next == 0 {
			i.end = at + sparseNode + (last+1)*sparseBand
			i.slot = i.sparseSlot(at, link, at+int64(skip)+(last+1)*4)
			return nil
		}
		// Every node follows the bands of the one before it, so a chain only
		// moves forward and ends with the file.
		at += sparseNode + capacity*sparseBand
		if next != uint64(at) {
			return errors.New("sparse image index node is out of place")
		}
		if _, err := i.file.ReadAt(node, at); err != nil {
			return fmt.Errorf("read sparse image index: %w", err)
		}
		if string(node[:4]) != "sprs" {
			return errors.New("sparse image index node has no signature")
		}
		skip, link, next = sparseNodeSkip, at+12, be.Uint64(node[12:])
	}
}

// sparseSlot hands out the entries after slot in the index node at the given
// offset, and starts another node, linked from link, once those run out.
func (i *Image) sparseSlot(at, link, slot int64) func(int64) (int64, error) {
	number := uint32(0)
	if at > 0 {
		number = uint32((at-sparseNode-1008*sparseBand)/(sparseNode+1010*sparseBand)) + 1
	}
	return func(int64) (int64, error) {
		if slot == at+sparseNode {
			at = i.end
			node := make([]byte, sparseNode)
			copy(node, "sprs")
			binary.BigEndian.PutUint32(node[4:], number)
			binary.BigEndian.PutUint32(node[8:], 1)
			if err := i.file.Truncate(at); err != nil {
				return 0, err
			}
			if _, err := i.file.WriteAt(node, at); err != nil {
				return 0, err
			}
			if _, err := i.file.WriteAt(binary.BigEndian.AppendUint64(nil, uint64(at)), link); err != nil {
				return 0, err
			}
			link, slot, i.end = at+12, at+sparseNodeSkip, at+sparseNode
			number++
		}
		slot += 4
		return slot - 4, nil
	}
}

// An ASIF image has two directories, of which the higher version is current.
// A directory lists tables by chunk, and a table the chunk holding each 1 MB of
// the disk. The top two bits of a table entry say whether its chunk holds data
// throughout, in the sectors its bitmap marks, or not at all. After every 2048
// entries comes one for the chunk of their bitmaps.
const (
	asifChunk     = 1 << 20
	asifGroup     = asifChunk / sector
	asifTable     = asifChunk / 8 / (asifGroup + 1) * asifGroup // data entries
	asifChunkMask = 1<<55 - 1
	asifMapped    = 1 << 62 // set for full and partly written chunks
	asifPartial   = 1 << 63 // with asifMapped, only partly written
	asifBitmap    = asifGroup / 4
	asifWritten   = 0x55 // four sectors that hold data
)

func (i *Image) openASIF(fileSize int64) error {
	header := make([]byte, 80)
	if _, err := i.file.ReadAt(header, 0); err != nil {
		return fmt.Errorf("read ASIF header: %w", err)
	}
	be := binary.BigEndian
	if string(header[:4]) != "shdw" || be.Uint32(header[4:]) != 1 || be.Uint32(header[64:]) != asifChunk || be.Uint16(header[68:]) != sector {
		return errors.New("not an ASIF image")
	}
	if err := i.setSize(be.Uint64(header[48:]), asifChunk); err != nil {
		return err
	}
	tables := (len(i.units) + asifTable - 1) / asifTable
	var directory []byte
	for _, at := range []uint64{be.Uint64(header[16:]), be.Uint64(header[24:])} {
		candidate := make([]byte, 8+8*tables)
		if at > uint64(fileSize) {
			return errors.New("ASIF directory is outside its file")
		}
		if _, err := i.file.ReadAt(candidate, int64(at)); err != nil {
			return fmt.Errorf("read ASIF directory: %w", err)
		}
		if directory == nil || be.Uint64(candidate) > be.Uint64(directory) {
			directory = candidate
		}
	}
	i.partial = map[int64]int64{}
	offsets := make([]int64, tables)
	entries := make([]byte, asifChunk)
	for t := range offsets {
		chunk := be.Uint64(directory[8+8*t:]) & asifChunkMask
		if chunk == 0 {
			continue
		}
		if chunk > uint64(fileSize/asifChunk) {
			return errors.New("ASIF table is outside its file")
		}
		offsets[t] = int64(chunk) * asifChunk
		if _, err := i.file.ReadAt(entries, offsets[t]); err != nil {
			return fmt.Errorf("read ASIF table: %w", err)
		}
		for n := range min(asifTable, len(i.units)-t*asifTable) {
			entry := be.Uint64(entries[8*(n+n/asifGroup):])
			if entry&asifMapped == 0 {
				continue
			}
			chunk := entry & asifChunkMask
			if chunk > uint64(fileSize/asifChunk) {
				return errors.New("ASIF chunk is outside its file")
			}
			if err := i.mapUnit(int64(t*asifTable+n), int64(chunk)*asifChunk, fileSize); err != nil {
				return err
			}
			if entry&asifPartial == 0 {
				continue
			}
			bitmaps := be.Uint64(entries[8*(n/asifGroup*(asifGroup+1)+asifGroup):]) & asifChunkMask
			if bitmaps == 0 || bitmaps > uint64(fileSize/asifChunk) {
				return errors.New("ASIF bitmap is outside its file")
			}
			i.partial[int64(t*asifTable+n)] = int64(bitmaps)*asifChunk + int64(n%asifGroup)*asifBitmap
		}
	}
	i.end = (fileSize + asifChunk - 1) / asifChunk * asifChunk
	i.slot = func(unit int64) (int64, error) {
		table, n := unit/asifTable, unit%asifTable
		if table >= int64(len(offsets)) || offsets[table] == 0 {
			return 0, errors.New("ASIF image has no table for its new end")
		}
		return offsets[table] + 8*(n+n/asifGroup), nil
	}
	return nil
}

// ReadAt reads the virtual disk; what the image does not hold is zero.
func (i *Image) ReadAt(p []byte, off int64) (int, error) {
	return i.access(p, off, func(part []byte, unit, within int64) error {
		at := i.units[unit]
		if at == 0 {
			clear(part)
			return nil
		}
		if err := readPadded(i.file, part, at+within); err != nil {
			return err
		}
		bitmap, err := i.bitmap(unit)
		if err != nil || bitmap == nil {
			return err
		}
		// Bytes the bitmap does not vouch for are not on the disk a mount sees.
		for done := int64(0); done < int64(len(part)); {
			n := (within + done) / sector
			next := min((n+1)*sector-within, int64(len(part)))
			if bitmap[n/4]>>(2*(n%4))&3 != 1 {
				clear(part[done:next])
			}
			done = next
		}
		return nil
	})
}

// bitmap is the sector bitmap of a partly written ASIF unit, nil for others.
func (i *Image) bitmap(unit int64) ([]byte, error) {
	at, ok := i.partial[unit]
	if !ok {
		return nil, nil
	}
	bitmap := make([]byte, asifBitmap)
	if err := readPadded(i.file, bitmap, at); err != nil {
		return nil, err
	}
	if bytes.Count(bitmap, []byte{asifWritten}) == len(bitmap) {
		return nil, nil
	}
	return bitmap, nil
}

// readPadded reads zeros past the end of the file.
func readPadded(file *os.File, p []byte, at int64) error {
	n, err := file.ReadAt(p, at)
	if err == io.EOF {
		clear(p[n:])
		return nil
	}
	return err
}

// access splits a range of the disk by unit.
func (i *Image) access(p []byte, off int64, each func(part []byte, unit, within int64) error) (int, error) {
	if off < 0 || off > i.size || int64(len(p)) > i.size-off {
		return 0, io.ErrUnexpectedEOF
	}
	done := 0
	for done < len(p) {
		at := off + int64(done)
		part := p[done:min(len(p), done+int(i.unit-at%i.unit))]
		if err := each(part, at/i.unit, at%i.unit); err != nil {
			return done, err
		}
		done += len(part)
	}
	return done, nil
}

// table is a verified GUID partition table.
type table struct {
	header  []byte // the primary header's sector
	entries []byte
}

const (
	gptEntries   = 128
	gptEntrySize = 128
	gptSectors   = gptEntries * gptEntrySize / sector
)

// apfsType is the APFS container's partition type, 7C3457EF-0000-11AA-AA11-00306543ECAC.
var apfsType = []byte{0xef, 0x57, 0x34, 0x7c, 0, 0, 0xaa, 0x11, 0xaa, 0x11, 0, 0x30, 0x65, 0x43, 0xec, 0xac}

func (i *Image) table() (table, error) {
	t := table{header: make([]byte, sector), entries: make([]byte, gptEntries*gptEntrySize)}
	if _, err := i.ReadAt(t.header, sector); err != nil {
		return t, err
	}
	le := binary.LittleEndian
	if string(t.header[:8]) != "EFI PART" || le.Uint32(t.header[12:]) != 92 || le.Uint64(t.header[24:]) != 1 ||
		le.Uint64(t.header[72:]) != 2 || le.Uint32(t.header[80:]) != gptEntries || le.Uint32(t.header[84:]) != gptEntrySize {
		return t, errors.New("image has no GUID partition table")
	}
	if le.Uint32(t.header[16:]) != headerSum(t.header) {
		return t, errors.New("partition table header is corrupt")
	}
	if _, err := i.ReadAt(t.entries, 2*sector); err != nil {
		return t, err
	}
	if le.Uint32(t.header[88:]) != crc32.ChecksumIEEE(t.entries) {
		return t, errors.New("partition table is corrupt")
	}
	return t, nil
}

func headerSum(header []byte) uint32 {
	sum := bytes.Clone(header[:92])
	clear(sum[16:20])
	return crc32.ChecksumIEEE(sum)
}

// container is the image's only APFS partition.
func (i *Image) container() (*io.SectionReader, error) {
	t, err := i.table()
	if err != nil {
		return nil, err
	}
	var found *io.SectionReader
	for entry := t.entries; len(entry) > 0; entry = entry[gptEntrySize:] {
		if !bytes.Equal(entry[:16], apfsType) {
			continue
		}
		first, last := binary.LittleEndian.Uint64(entry[32:]), binary.LittleEndian.Uint64(entry[40:])
		if found != nil || first > last || last >= uint64(i.size/sector) || first*sector%blockSize != 0 {
			return nil, errors.New("image has no single APFS partition")
		}
		found = io.NewSectionReader(i, int64(first)*sector, int64(last-first+1)*sector)
	}
	if found == nil {
		return nil, errors.New("image has no single APFS partition")
	}
	return found, nil
}
