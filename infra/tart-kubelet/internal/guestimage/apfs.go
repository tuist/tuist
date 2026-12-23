package guestimage

import (
	"context"
	"encoding/binary"
	"errors"
	"io"
)

// blockSize is the only APFS block size macOS formats these volumes with.
const blockSize = 4096

// Limits on what a guest's sizes can make the host read, allocate and write.
// Volumes macOS formats at up to 1 TB stay far below the first two.
const (
	maxDescriptors  = 1 << 14 // blocks
	maxSpaceManager = 1 << 20
	// maxMetadata is what some 12 million small files need. A guest can make any
	// block look like metadata, so without it the copy could be as large as the
	// volume.
	maxMetadata = 16 << 30
)

// APFS object types, the low half of an object's type field.
const (
	typeSuperblock    = 0x1
	typeSpaceManager  = 0x5
	typeChunkInfo     = 0x7
	typeCheckpointMap = 0xc
	typeLast          = 0x30 // above every type Apple documents
)

// checkpoint is the state a mount of the container starts from.
type checkpoint struct {
	id           uint64
	blocks, free uint64
	// plain are the block ranges whose contents carry no checksum of their own:
	// the checkpoint areas, and the space manager's bitmaps.
	plain [][2]uint64
	// used has a bit for each allocated block.
	used []byte
}

// newest reads the container's latest valid checkpoint. Its superblock at block
// zero may be older: writes that never reached the image leave an older
// checkpoint as the latest one, which is what the volume would restore.
func newest(container *io.SectionReader) (checkpoint, error) {
	le := binary.LittleEndian
	first := make([]byte, blockSize)
	if _, err := container.ReadAt(first, 0); err != nil {
		return checkpoint{}, err
	}
	if !isSuperblock(first) {
		return checkpoint{}, errors.New("image has no APFS container")
	}
	total := uint64(container.Size() / blockSize)
	inside := func(base, count uint64) bool { return base < total && count <= total-base }
	descriptors, descriptorBase := uint64(le.Uint32(first[104:])), le.Uint64(first[112:])
	data, dataBase := uint64(le.Uint32(first[108:])), le.Uint64(first[120:])
	// The top bit marks an area scattered over a tree, which only a container
	// shrunk by a repartition has.
	if descriptors == 0 || descriptors > maxDescriptors || data == 0 || !inside(descriptorBase, descriptors) || !inside(dataBase, data) {
		return checkpoint{}, errors.New("APFS checkpoint areas are outside the container")
	}

	block, latest := make([]byte, blockSize), []byte(nil)
	for n := range descriptors {
		if _, err := container.ReadAt(block, int64(descriptorBase+n)*blockSize); err != nil {
			return checkpoint{}, err
		}
		if isSuperblock(block) && (latest == nil || le.Uint64(block[16:]) > le.Uint64(latest[16:])) {
			latest = append([]byte(nil), block...)
		}
	}
	if latest == nil {
		return checkpoint{}, errors.New("APFS container has no valid checkpoint")
	}
	// Block zero is written after the checkpoint it copies.
	if le.Uint64(first[16:]) > le.Uint64(latest[16:]) {
		return checkpoint{}, errors.New("APFS container is missing its latest checkpoint")
	}
	result := checkpoint{id: le.Uint64(latest[16:]), blocks: le.Uint64(latest[40:]), plain: [][2]uint64{{descriptorBase, descriptors}, {dataBase, data}}}
	if result.blocks == 0 || result.blocks > total {
		return checkpoint{}, errors.New("APFS container is larger than its partition")
	}

	manager, err := spaceManager(container, latest, descriptorBase, descriptors, dataBase, data)
	if err != nil {
		return checkpoint{}, err
	}
	// Blocks queued to be freed are free to the kernel, and so to statfs.
	free, queued := le.Uint64(manager[72:]), le.Uint64(manager[240:])
	result.free = free + queued
	if le.Uint64(manager[48:]) != result.blocks || free > result.blocks || queued > result.blocks-free {
		return checkpoint{}, errors.New("APFS space manager disagrees with its container")
	}
	for _, area := range [][2]uint64{
		{le.Uint64(manager[168:]), uint64(le.Uint32(manager[164:]))}, // the internal pool's own bitmaps
		{le.Uint64(manager[176:]), le.Uint64(manager[152:])},         // the pool, which holds every other bitmap
	} {
		if !inside(area[0], area[1]) {
			return checkpoint{}, errors.New("APFS space manager is outside the container")
		}
		result.plain = append(result.plain, area)
	}
	result.used, err = allocation(container, manager, result.blocks)
	return result, err
}

// allocation reads the space manager's bitmaps, one block for every 32768.
func allocation(container *io.SectionReader, manager []byte, blocks uint64) ([]byte, error) {
	const perBitmap, perInfo = blockSize * 8, (blockSize - 40) / 32
	le := binary.LittleEndian
	chunks := (blocks + perBitmap - 1) / perBitmap
	infos, at := uint64(le.Uint32(manager[64:])), uint64(le.Uint32(manager[80:]))
	// Containers of many terabytes list these blocks in further blocks.
	if le.Uint32(manager[68:]) != 0 || infos != (chunks+perInfo-1)/perInfo || at+8*infos > uint64(len(manager)) {
		return nil, errors.New("APFS space manager does not list its container's chunks")
	}
	used, info := make([]byte, chunks*blockSize), make([]byte, blockSize)
	for chunk := range chunks {
		if chunk%perInfo == 0 {
			block := le.Uint64(manager[at+8*(chunk/perInfo):])
			if block >= blocks {
				return nil, errors.New("APFS chunk info is outside the container")
			}
			if _, err := container.ReadAt(info, int64(block)*blockSize); err != nil {
				return nil, err
			}
			if !valid(info) || le.Uint32(info[24:])&0xffff != typeChunkInfo {
				return nil, errors.New("APFS chunk info is corrupt")
			}
		}
		entry := info[40+32*(chunk%perInfo):][:32]
		bitmap := le.Uint64(entry[24:])
		if le.Uint64(entry[8:]) != chunk*perBitmap || bitmap >= blocks {
			return nil, errors.New("APFS chunk info is out of place")
		}
		if bitmap == 0 { // nothing in the chunk is allocated
			continue
		}
		if _, err := container.ReadAt(used[chunk*blockSize:][:blockSize], int64(bitmap)*blockSize); err != nil {
			return nil, err
		}
	}
	return used, nil
}

// spaceManager returns the space manager the checkpoint's maps point to.
func spaceManager(container *io.SectionReader, superblock []byte, descriptorBase, descriptors, dataBase, data uint64) ([]byte, error) {
	le := binary.LittleEndian
	index, length := uint64(le.Uint32(superblock[136:])), uint64(le.Uint32(superblock[140:]))
	if length > descriptors {
		return nil, errors.New("APFS checkpoint is longer than its area")
	}
	want := le.Uint64(superblock[152:])
	block := make([]byte, blockSize)
	for n := range length {
		if _, err := container.ReadAt(block, int64(descriptorBase+(index+n)%descriptors)*blockSize); err != nil {
			return nil, err
		}
		if !valid(block) || le.Uint32(block[24:])&0xffff != typeCheckpointMap || le.Uint64(block[16:]) != le.Uint64(superblock[16:]) {
			continue
		}
		count := le.Uint32(block[36:])
		if count > (blockSize-40)/40 {
			return nil, errors.New("APFS checkpoint map is too long")
		}
		for m := range count {
			mapping := block[40+40*m:][:40]
			if le.Uint32(mapping)&0xffff != typeSpaceManager || le.Uint64(mapping[24:]) != want {
				continue
			}
			size, at := uint64(le.Uint32(mapping[8:])), le.Uint64(mapping[32:])
			if size < blockSize || size > maxSpaceManager || size%blockSize != 0 || size/blockSize > data || at < dataBase || at-dataBase > data-size/blockSize {
				return nil, errors.New("APFS space manager is outside its area")
			}
			manager := make([]byte, size)
			if _, err := container.ReadAt(manager, int64(at)*blockSize); err != nil {
				return nil, err
			}
			if !valid(manager) || le.Uint32(manager[24:])&0xffff != typeSpaceManager {
				return nil, errors.New("APFS space manager is corrupt")
			}
			return manager, nil
		}
	}
	return nil, errors.New("APFS checkpoint has no space manager")
}

func isSuperblock(block []byte) bool {
	le := binary.LittleEndian
	return string(block[32:36]) == "NXSB" && le.Uint32(block[36:]) == blockSize &&
		le.Uint32(block[24:])&0xffff == typeSuperblock && valid(block)
}

// valid checks an object's Fletcher-64 checksum, which every APFS metadata
// object but the bitmaps starts with.
func valid(object []byte) bool {
	const mod = 0xffffffff
	le := binary.LittleEndian
	var low, high uint64
	for words := object[8:]; len(words) > 0; {
		// Sums of 1024 words cannot overflow, so they reduce once a block.
		n := min(len(words), blockSize)
		for ; n > 0; n -= 4 {
			low += uint64(le.Uint32(words))
			high += low
			words = words[4:]
		}
		low, high = low%mod, high%mod
	}
	first := mod - (low+high)%mod
	second := mod - (low+first)%mod
	return le.Uint64(object) == second<<32|first
}

// Scratch is an empty file for a copy, written from its start to its end.
type Scratch interface {
	io.WriterAt
	Truncate(size int64) error
}

// CopyMetadata writes the image's APFS container to scratch at the offsets
// fsck_apfs expects, leaving file contents out as holes, and returns the bytes
// the container holds: what the guest's statfs reports.
//
// The copy has no checkpoint but the latest. Given an older one, fsck_apfs falls
// back to it and succeeds when the latest is missing blocks it points to, and so
// does a mount: the volume would restore without the guest's last writes.
//
// It leaves out blocks the latest checkpoint has freed: APFS never overwrites
// metadata in place, so a busy volume holds many times what it uses. It reads
// each unit the file holds once, whatever sizes the guest declared.
func (i *Image) CopyMetadata(ctx context.Context, scratch Scratch) (int64, error) {
	container, err := i.container()
	if err != nil {
		return 0, err
	}
	state, err := newest(container)
	if err != nil {
		return 0, err
	}
	if err := scratch.Truncate(container.Size()); err != nil {
		return 0, err
	}
	wanted := func(block []byte, number uint64) bool {
		if number != 0 && string(block[32:36]) == "NXSB" && binary.LittleEndian.Uint64(block[16:]) != state.id {
			return false
		}
		for _, area := range state.plain {
			if number >= area[0] && number-area[0] < area[1] {
				return !zero(block)
			}
		}
		return number < state.blocks && state.used[number/8]>>(number%8)&1 == 1 && isMetadata(block)
	}
	_, partition, _ := container.Outer()
	size := container.Size() / blockSize * blockSize
	buffer, copied := make([]byte, i.unit), int64(0)
	for n, at := range i.units {
		from := max(int64(n)*i.unit-partition, 0)
		to := min(int64(n+1)*i.unit-partition, size)
		if at == 0 || from >= to {
			continue
		}
		if err := ctx.Err(); err != nil {
			return 0, err
		}
		chunk := buffer[:to-from]
		if _, err := container.ReadAt(chunk, from); err != nil {
			return 0, err
		}
		// Runs of wanted blocks go out in one write.
		for start := 0; start < len(chunk); {
			end := start
			for end < len(chunk) && wanted(chunk[end:end+blockSize], uint64(from+int64(end))/blockSize) {
				end += blockSize
			}
			if end > start {
				if copied += int64(end - start); copied > maxMetadata {
					return 0, errors.New("image holds more APFS metadata than a cache volume has")
				}
				if _, err := scratch.WriteAt(chunk[start:end], from+int64(start)); err != nil {
					return 0, err
				}
			}
			start = end + blockSize
		}
	}
	return int64(state.blocks-state.free) * blockSize, nil
}

func isMetadata(block []byte) bool {
	kind := binary.LittleEndian.Uint32(block[24:]) & 0xffff
	return kind != 0 && kind <= typeLast && valid(block)
}

func zero(block []byte) bool {
	for _, b := range block {
		if b != 0 {
			return false
		}
	}
	return true
}
