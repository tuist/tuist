package guestimage

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/binary"
	"io"
	"os"
	"path/filepath"
	"testing"
)

// The fixtures are 1 GB images macOS 27 made: one as formatted, and one of each
// format after a mount wrote 200 small files and an 8 MB one of a repeated line
// and deleted 11. These are the bytes `diskutil apfs list` reports for them.
const (
	formattedBytes = 3_309_568
	writtenBytes   = 12_189_696
)

func fixture(t *testing.T, name string) []byte {
	t.Helper()
	file, err := os.Open(filepath.Join("testdata", name+".gz"))
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	reader, err := gzip.NewReader(file)
	if err != nil {
		t.Fatal(err)
	}
	data, err := io.ReadAll(reader)
	if err != nil {
		t.Fatal(err)
	}
	return data
}

func write(t *testing.T, data []byte) *os.File {
	t.Helper()
	file, err := os.Create(filepath.Join(t.TempDir(), "image"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { file.Close() })
	if _, err := file.Write(data); err != nil {
		t.Fatal(err)
	}
	return file
}

func copyMetadata(t *testing.T, data []byte, format Format) (int64, []byte, error) {
	t.Helper()
	image, err := Open(write(t, data), format)
	if err != nil {
		return 0, nil, err
	}
	scratch := write(t, nil)
	held, err := image.CopyMetadata(context.Background(), scratch)
	if err != nil {
		return 0, nil, err
	}
	copied, err := os.ReadFile(scratch.Name())
	if err != nil {
		t.Fatal(err)
	}
	return held, copied, nil
}

func TestCopyMetadataMeasuresTheContainerAndLeavesFileContentsOut(t *testing.T) {
	for name, test := range map[string]struct {
		format Format
		held   int64
	}{
		"formatted.sparseimage": {Sparse, formattedBytes},
		"written.sparseimage":   {Sparse, writtenBytes},
		"written.asif":          {ASIF, writtenBytes},
	} {
		held, copied, err := copyMetadata(t, fixture(t, name), test.format)
		if err != nil || held != test.held {
			t.Errorf("%s holds %d bytes, want %d: %v", name, held, test.held, err)
		}
		if bytes.Contains(copied, []byte("GUEST-FILE-CONTENTS")) {
			t.Errorf("%s: file contents were copied", name)
		}
	}
}

// On 2026-10-21 an image reached the host with every data band but the metadata
// of the freshly formatted volume, and the next job restored it empty.
func TestCopyMetadataMeasuresWhatAMountWouldRestore(t *testing.T) {
	formatted, written := fixture(t, "formatted.sparseimage"), fixture(t, "written.sparseimage")
	copy(written[sparseNode:], formatted[sparseNode:])

	if held, _, err := copyMetadata(t, written, Sparse); err != nil || held != formattedBytes {
		t.Fatalf("holds %d bytes, want the formatted volume's %d: %v", held, formattedBytes, err)
	}
}

// fsck_apfs and mounts fall back to an older checkpoint when the latest is
// missing blocks, so the copy must not offer one.
func TestCopyMetadataKeepsOnlyTheLatestCheckpoint(t *testing.T) {
	_, copied, err := copyMetadata(t, fixture(t, "written.sparseimage"), Sparse)
	if err != nil {
		t.Fatal(err)
	}
	superblocks := 0
	for at := blockSize; at+blockSize <= len(copied); at += blockSize {
		if string(copied[at+32:at+36]) == "NXSB" {
			superblocks++
		}
	}
	if superblocks != 1 {
		t.Fatalf("copied %d checkpoint superblocks, want the latest one", superblocks)
	}
}

func TestOpenAndCopyMetadataRefuseMalformedImages(t *testing.T) {
	sparse, asif := fixture(t, "written.sparseimage"), fixture(t, "written.asif")
	const gpt, container = sparseNode + sector, sparseNode + 40*sector
	big := func(size int, value uint64) []byte {
		return binary.BigEndian.AppendUint64(nil, value)[8-size:]
	}
	for name, test := range map[string]struct {
		format Format
		at     int
		bytes  []byte
	}{
		"another format":                {Sparse, 0, []byte("koly")},
		"no sectors":                    {Sparse, 16, big(4, 0)},
		"more sectors than a host has":  {Sparse, 16, big(4, 0xffffffff)},
		"another band size":             {Sparse, 8, big(4, 1)},
		"a band past the disk":          {Sparse, sparseHeaderSkip, big(4, 0xffffffff)},
		"a band held twice":             {Sparse, sparseHeaderSkip + 4, big(4, 1)},
		"more bands than the file":      {Sparse, sparseHeaderSkip + 4*100, big(4, 900)},
		"an index that loops":           {Sparse, 20, big(8, 4096)},
		"an index past the file":        {Sparse, 20, big(8, sparseNode+1008*sparseBand)},
		"a corrupt partition header":    {Sparse, gpt + 40, []byte{0xff}},
		"a corrupt partition":           {Sparse, gpt + sector + 32, []byte{0xff}},
		"a corrupt container":           {Sparse, container + 40, []byte{0xff}},
		"a sparse image as ASIF":        {ASIF, 0, sparse[:sparseNode]},
		"an ASIF image as sparse":       {Sparse, 0, asif[:sparseNode]},
		"no ASIF sectors":               {ASIF, 48, big(8, 0)},
		"more ASIF sectors than a host": {ASIF, 48, big(8, 1<<63)},
		"an ASIF directory outside":     {ASIF, 16, big(8, 1<<63)},
		"an ASIF table outside":         {ASIF, 0x200 + 8, big(8, 1<<54)},
		"an ASIF chunk outside":         {ASIF, 4 * asifChunk, big(8, 1<<62|1<<54)},
	} {
		data := bytes.Clone(sparse)
		if test.format == ASIF {
			data = bytes.Clone(asif)
		}
		copy(data[test.at:], test.bytes)
		if held, _, err := copyMetadata(t, data, test.format); err == nil {
			t.Errorf("%s: accepted, holding %d bytes", name, held)
		}
	}
}

// seal gives an edited APFS object a valid checksum, as a guest can.
func seal(object []byte) {
	le := binary.LittleEndian
	var low, high uint64
	for at := 8; at < len(object); at += 4 {
		low = (low + uint64(le.Uint32(object[at:]))) % 0xffffffff
		high = (high + low) % 0xffffffff
	}
	first := 0xffffffff - (low+high)%0xffffffff
	le.PutUint64(object, (0xffffffff-(low+first)%0xffffffff)<<32|first)
}

// A guest can seal any size into an image of a few megabytes.
func TestCopyMetadataRefusesSizesNoVolumeHas(t *testing.T) {
	le := binary.LittleEndian
	const container = sparseNode + 40*sector
	// edit changes every checkpoint object of a type in the container's first MB.
	edit := func(data []byte, kind uint32, change func(block []byte)) {
		for at := container; at < sparseNode+sparseBand; at += blockSize {
			block := data[at:][:blockSize]
			if le.Uint32(block[24:])&0xffff == kind && valid(block) {
				change(block)
				seal(block)
			}
		}
	}
	resize := func(data []byte, size uint32) {
		edit(data, typeCheckpointMap, func(block []byte) {
			for mapping := block[40:]; len(mapping) >= 40; mapping = mapping[40:] {
				if le.Uint32(mapping)&0xffff == typeSpaceManager {
					le.PutUint32(mapping[8:], size)
				}
			}
		})
	}
	for name, change := range map[string]func(data []byte){
		"checkpoint area": func(data []byte) {
			edit(data, typeSuperblock, func(block []byte) { le.PutUint32(block[104:], maxDescriptors+1) })
		},
		"space manager": func(data []byte) {
			edit(data, typeSuperblock, func(block []byte) { le.PutUint32(block[108:], 200_000) })
			resize(data, maxSpaceManager+blockSize)
		},
		"empty space manager": func(data []byte) { resize(data, 0) },
		"chunk list": func(data []byte) {
			edit(data, typeSpaceManager, func(block []byte) { le.PutUint32(block[80:], 0xfffffff0) })
		},
		"checkpoint older than block zero": func(data []byte) {
			block := data[container:][:blockSize]
			le.PutUint64(block[16:], le.Uint64(block[16:])+1)
			seal(block)
		},
	} {
		data := fixture(t, "written.sparseimage")
		change(data)
		if held, _, err := copyMetadata(t, data, Sparse); err == nil {
			t.Errorf("%s: accepted, holding %d bytes", name, held)
		}
	}
}

func TestSparseIndexContinuesPastItsHeader(t *testing.T) {
	const second = sparseNode + 1008*sparseBand
	file := write(t, nil)
	if err := file.Truncate(second + sparseNode + sparseBand); err != nil {
		t.Fatal(err)
	}
	be := binary.BigEndian
	header := make([]byte, sparseNode)
	copy(header, "sprs")
	be.PutUint32(header[4:], 3)
	be.PutUint32(header[8:], 2048)
	be.PutUint32(header[16:], 1100*2048)
	be.PutUint64(header[20:], second)
	for n := range 1008 {
		be.PutUint32(header[sparseHeaderSkip+4*n:], uint32(n+1))
	}
	node := make([]byte, sparseNode)
	copy(node, "sprs")
	be.PutUint32(node[sparseNodeSkip:], 1051)
	for at, data := range map[int64][]byte{0: header, second: node, second + sparseNode + 7: []byte("held")} {
		if _, err := file.WriteAt(data, at); err != nil {
			t.Fatal(err)
		}
	}
	image, err := Open(file, Sparse)
	if err != nil {
		t.Fatal(err)
	}
	got := make([]byte, 4)
	if _, err := image.ReadAt(got, 1050*sparseBand+7); err != nil || string(got) != "held" {
		t.Fatalf("read %q: %v", got, err)
	}
}

func TestGrowMovesThePartitionTableAndKeepsTheContainer(t *testing.T) {
	for name, format := range map[string]Format{"written.sparseimage": Sparse, "written.asif": ASIF} {
		file := write(t, fixture(t, name))
		image, err := Open(file, format)
		if err != nil {
			t.Fatal(err)
		}
		if err := image.Grow(3_000_000_000); err != nil {
			t.Fatal(name, err)
		}

		image, err = Open(file, format)
		if err != nil {
			t.Fatal(name, err)
		}
		if size := image.Size(); size < 3_000_000_000 || size > 3_000_000_000+blockSize {
			t.Errorf("%s grew to %d bytes", name, size)
		}
		primary, err := image.table()
		if err != nil {
			t.Fatal(name, err)
		}
		last := image.Size()/sector - 1
		backup, entries := make([]byte, sector), make([]byte, len(primary.entries))
		if _, err := image.ReadAt(backup, last*sector); err != nil {
			t.Fatal(err)
		}
		if _, err := image.ReadAt(entries, (last-gptSectors)*sector); err != nil {
			t.Fatal(err)
		}
		le := binary.LittleEndian
		if le.Uint64(primary.header[32:]) != uint64(last) || le.Uint64(backup[24:]) != uint64(last) ||
			le.Uint32(backup[16:]) != headerSum(backup) || !bytes.Equal(entries, primary.entries) {
			t.Errorf("%s: the backup partition table is not at the new end", name)
		}
		mbr := make([]byte, sector)
		if _, err := image.ReadAt(mbr, 0); err != nil {
			t.Fatal(err)
		}
		if usable := le.Uint64(primary.header[48:]); usable != uint64(last)-gptSectors-1 || le.Uint32(mbr[458:]) != uint32(last) {
			t.Errorf("%s: the partition table leaves the new space out", name)
		}
		if held, err := image.CopyMetadata(context.Background(), write(t, nil)); err != nil || held != writtenBytes {
			t.Errorf("%s holds %d bytes after growing: %v", name, held, err)
		}
	}
}

func TestGrowAddsAnIndexNodeOnceTheLastIsFull(t *testing.T) {
	file := write(t, fixture(t, "written.sparseimage"))
	image, err := Open(file, Sparse)
	if err != nil {
		t.Fatal(err)
	}
	if err := image.Grow(3_000_000_000); err != nil {
		t.Fatal(err)
	}
	held := 0
	for _, at := range image.units {
		if at != 0 {
			held++
		}
	}
	for unit := int64(100); held < 1008; unit++ {
		if image.units[unit] == 0 {
			if err := image.addUnit(unit); err != nil {
				t.Fatal(err)
			}
			held++
		}
	}
	if err := image.Grow(4_000_000_000); err != nil {
		t.Fatal(err)
	}

	if image, err = Open(file, Sparse); err != nil {
		t.Fatal(err)
	}
	if image.Size() != 4_000_000_000 || image.end <= sparseNode+1008*sparseBand {
		t.Fatalf("the image is %d bytes and its index did not continue", image.Size())
	}
	if held, err := image.CopyMetadata(context.Background(), write(t, nil)); err != nil || held != writtenBytes {
		t.Fatalf("holds %d bytes after growing: %v", held, err)
	}
}

// APFS leaves what it frees in place, so a busy volume holds many times the
// metadata it uses.
func TestCopyMetadataLeavesOutFreedBlocks(t *testing.T) {
	file := write(t, fixture(t, "written.sparseimage"))
	image, err := Open(file, Sparse)
	if err != nil {
		t.Fatal(err)
	}
	container, err := image.container()
	if err != nil {
		t.Fatal(err)
	}
	state, err := newest(container)
	if err != nil {
		t.Fatal(err)
	}
	_, partition, _ := container.Outer()
	freed := state.blocks - 1
	for state.used[freed/8]>>(freed%8)&1 == 1 {
		freed--
	}
	block := bytes.Repeat([]byte{7}, blockSize)
	binary.LittleEndian.PutUint32(block[24:], 2)
	seal(block)
	if err := image.writeAt(block, partition+int64(freed)*blockSize); err != nil {
		t.Fatal(err)
	}

	scratch := write(t, nil)
	if held, err := image.CopyMetadata(context.Background(), scratch); err != nil || held != writtenBytes {
		t.Fatal(held, err)
	}
	if _, err := scratch.ReadAt(block, int64(freed)*blockSize); err != nil || !zero(block) {
		t.Fatal("copied a block the container has freed:", err)
	}
}

// A file can declare exabytes without holding them.
func TestSparseIndexHasNoMoreNodesThanBands(t *testing.T) {
	file := write(t, nil)
	be := binary.BigEndian
	header := make([]byte, sparseNode)
	copy(header, "sprs")
	be.PutUint32(header[4:], 3)
	be.PutUint32(header[8:], 2048)
	be.PutUint32(header[16:], 3*2048)
	at := int64(0)
	for node := range 4 {
		data, link, next := make([]byte, sparseNode), 12, at+sparseNode+1010*sparseBand
		copy(data, "sprs")
		if node == 0 {
			data, link, next = header, 20, sparseNode+1008*sparseBand
		}
		if node < 3 {
			be.PutUint64(data[link:], uint64(next))
		}
		if _, err := file.WriteAt(data, at); err != nil {
			t.Fatal(err)
		}
		at = next
	}
	if _, err := Open(file, Sparse); err == nil {
		t.Fatal("accepted four index nodes for three bands")
	}
}

// Data can reach an ASIF file without the bitmap that makes it part of the disk.
func TestASIFReadsOnlySectorsItsBitmapMarks(t *testing.T) {
	data := fixture(t, "written.asif")
	image, err := Open(write(t, data), ASIF)
	if err != nil {
		t.Fatal(err)
	}
	if len(image.partial) == 0 {
		t.Fatal("the fixture has no partly written chunk")
	}
	for _, at := range image.partial {
		clear(data[at:][:asifBitmap])
	}
	if held, _, err := copyMetadata(t, data, ASIF); err == nil {
		t.Fatalf("accepted an image without its bitmaps, holding %d bytes", held)
	}
}

func TestASIFReadsTheNewerDirectory(t *testing.T) {
	be := binary.BigEndian
	for _, swapped := range []bool{false, true} {
		data := fixture(t, "written.asif")
		older, newer := be.Uint64(data[16:]), be.Uint64(data[24:])
		if be.Uint64(data[older:]) > be.Uint64(data[newer:]) {
			older, newer = newer, older
		}
		clear(data[older+8:][:8]) // it lists no table
		first, second := older, newer
		if swapped {
			first, second = newer, older
		}
		be.PutUint64(data[16:], first)
		be.PutUint64(data[24:], second)
		if held, _, err := copyMetadata(t, data, ASIF); err != nil || held != writtenBytes {
			t.Errorf("newer directory first %v: holds %d bytes: %v", swapped, held, err)
		}
	}
}

func TestGrowMarksTheSectorsItWritesIntoAPartlyWrittenChunk(t *testing.T) {
	file := write(t, fixture(t, "written.asif"))
	image, err := Open(file, ASIF)
	if err != nil {
		t.Fatal(err)
	}
	unit := image.size / image.unit
	if _, ok := image.partial[unit]; !ok {
		t.Fatal("the fixture's last chunk is not partly written")
	}
	if err := image.Grow(image.size + 65536); err != nil {
		t.Fatal(err)
	}
	if image.size/image.unit != unit {
		t.Fatal("the image grew past its last chunk")
	}
	if image, err = Open(file, ASIF); err != nil {
		t.Fatal(err)
	}
	backup := make([]byte, sector)
	if _, err := image.ReadAt(backup, image.size-sector); err != nil || string(backup[:8]) != "EFI PART" {
		t.Fatalf("the backup partition table reads %q: %v", backup[:8], err)
	}
}
