package guestimage

import (
	"bytes"
	"encoding/binary"
	"hash/crc32"
)

// Grow extends the disk to at least size bytes and moves its partition table's
// end there, as hdiutil and diskutil do, never shrinking it. The guest grows
// the APFS container into the new space. A failure can leave the file
// unusable, so grow a copy.
func (i *Image) Grow(size int64) error {
	round := int64(sector)
	if i.format == ASIF {
		round = blockSize // as diskutil does
	}
	size = (size + round - 1) / round * round
	if size <= i.size {
		return nil
	}
	t, err := i.table()
	if err != nil {
		return err
	}
	mbr := make([]byte, sector)
	if _, err := i.ReadAt(mbr, 0); err != nil {
		return err
	}
	units := i.units
	if err := i.setSize(uint64(size/sector), i.unit); err != nil {
		return err
	}
	copy(i.units, units)

	le, last := binary.LittleEndian, uint64(size/sector-1)
	if mbr[450] == 0xee { // the protective partition spans the disk
		le.PutUint32(mbr[458:], uint32(min(last, 0xffffffff)))
	}
	le.PutUint64(t.header[32:], last)              // the backup header's sector
	le.PutUint64(t.header[48:], last-gptSectors-1) // the last usable sector
	le.PutUint32(t.header[16:], headerSum(t.header))
	backup := bytes.Clone(t.header)
	le.PutUint64(backup[24:], last)
	le.PutUint64(backup[32:], 1)
	le.PutUint64(backup[72:], last-gptSectors)
	le.PutUint32(backup[88:], crc32.ChecksumIEEE(t.entries))
	le.PutUint32(backup[16:], headerSum(backup))
	for _, write := range []struct {
		data []byte
		at   uint64
	}{{t.entries, last - gptSectors}, {backup, last}, {mbr, 0}, {t.header, 1}} {
		if err := i.writeAt(write.data, int64(write.at)*sector); err != nil {
			return err
		}
	}
	if err := i.writeSize(); err != nil {
		return err
	}
	return i.file.Sync()
}

func (i *Image) writeSize() error {
	if i.format == ASIF {
		_, err := i.file.WriteAt(binary.BigEndian.AppendUint64(nil, uint64(i.size/sector)), 48)
		return err
	}
	sectors := binary.BigEndian.AppendUint32(nil, uint32(i.size/sector))
	for _, at := range []int64{16, 32} {
		if _, err := i.file.WriteAt(sectors, at); err != nil {
			return err
		}
	}
	return nil
}

// writeAt writes whole sectors of the virtual disk, adding the units the image does not hold.
func (i *Image) writeAt(p []byte, off int64) error {
	for unit := off / i.unit; unit <= (off+int64(len(p))-1)/i.unit; unit++ {
		if i.units[unit] != 0 {
			continue
		}
		if err := i.addUnit(unit); err != nil {
			return err
		}
	}
	_, err := i.access(p, off, func(part []byte, unit, within int64) error {
		if _, err := i.file.WriteAt(part, i.units[unit]+within); err != nil {
			return err
		}
		bitmap, err := i.bitmap(unit)
		if err != nil || bitmap == nil {
			return err
		}
		for n := within / sector; n < (within+int64(len(part)))/sector; n++ {
			bitmap[n/4] = bitmap[n/4]&^(3<<(2*(n%4))) | 1<<(2*(n%4))
		}
		_, err = i.file.WriteAt(bitmap, i.partial[unit])
		return err
	})
	return err
}

func (i *Image) addUnit(unit int64) error {
	slot, err := i.slot(unit)
	if err != nil {
		return err
	}
	// The unit reads as zero wherever nothing is written to it.
	if err := i.file.Truncate(i.end); err != nil {
		return err
	}
	if err := i.file.Truncate(i.end + i.unit); err != nil {
		return err
	}
	var entry []byte
	if i.format == ASIF {
		entry = binary.BigEndian.AppendUint64(nil, asifMapped|uint64(i.end/i.unit))
	} else {
		entry = binary.BigEndian.AppendUint32(nil, uint32(unit+1))
	}
	if _, err := i.file.WriteAt(entry, slot); err != nil {
		return err
	}
	i.units[unit], i.end = i.end, i.end+i.unit
	return nil
}
