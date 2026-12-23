package cachevolumes

import (
	"bufio"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha1"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"io"
	"os"

	"github.com/klauspost/compress/zstd"
	"github.com/tuist/tuist/infra/runner-cache/sparse"
)

// An archive is a zstd stream holding the image's logical size followed by its
// non-zero extents, each as offset, length and bytes, and a zero-length
// terminator. Images have a fixed 20 GB logical length but hold little data, so
// both directions skip holes and zero chunks instead of streaming the full
// length. Masters published before this format are single gzip streams of the
// full image; restoration still accepts them.
const sparseArchiveMagic = "TCVSPRS1"

const (
	archiveBuffer    = 4 << 20
	archiveMaxWindow = 64 << 20
)

var (
	zstdFrameMagic = []byte{0x28, 0xb5, 0x2f, 0xfd}
	errArchive     = errors.New("invalid cache image archive")
)

// CompressImage writes an image's publishable archive and returns its inventory
// and archive digests. The shared object protocol verifies the archive bytes, not
// the image bytes.
func CompressImage(src, dst string) (string, string, error) {
	in, err := os.Open(src)
	if err != nil {
		return "", "", err
	}
	defer in.Close()
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0600)
	if err != nil {
		return "", "", err
	}
	defer out.Close()
	inventory, content := sha1.New(), sha256.New()
	if err := WriteImage(io.MultiWriter(newWritebackWriter(out), inventory, content), in); err != nil {
		return "", "", err
	}
	if err = out.Sync(); err != nil {
		return "", "", err
	}
	return hex.EncodeToString(inventory.Sum(nil)), hex.EncodeToString(content.Sum(nil)), nil
}

// WriteImage streams an image as a sparse archive, the format CompressImage
// stores and RestoreImage and ReceiveImage read.
func WriteImage(w io.Writer, in *os.File) error {
	zw, err := zstd.NewWriter(w, zstd.WithEncoderLevel(zstd.SpeedDefault))
	if err != nil {
		return err
	}
	defer zw.Close()
	if err = WriteUncompressedImage(zw, in); err != nil {
		return err
	}
	return zw.Close()
}

// WriteUncompressedImage streams the sparse archive without the zstd frame, for
// a reader on the same host, where compressing costs more than the bytes it
// saves. Only ReceiveImage reads it; published archives stay compressed.
func WriteUncompressedImage(w io.Writer, in *os.File) error {
	info, err := in.Stat()
	if err != nil {
		return err
	}
	header := make([]byte, 16)
	copy(header, sparseArchiveMagic)
	binary.BigEndian.PutUint64(header[8:], uint64(info.Size()))
	if _, err = w.Write(header); err != nil {
		return err
	}
	buf := make([]byte, archiveBuffer)
	err = sparse.Extents(in, info.Size(), func(offset, length int64) error {
		return writeExtents(w, in, offset, length, buf)
	})
	if err != nil {
		return err
	}
	_, err = w.Write(make([]byte, 16))
	return err
}

// ReceiveImage writes a sparse archive streamed by WriteImage or
// WriteUncompressedImage to dst, which must not exist, and keeps it sparse.
// There is no published digest to check: the terminator and the absence of
// trailing bytes show the stream is complete. Only the zstd frame carries
// checksums of the bytes themselves. A failure removes dst.
func ReceiveImage(ctx context.Context, src io.Reader, dst string, maxBytes int64) (err error) {
	bounded := &io.LimitedReader{R: src, N: maxBytes + maxBytes/100 + (1 << 20) + 1}
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	defer func() {
		if closeErr := out.Close(); err == nil {
			err = closeErr
		}
		if err != nil {
			os.Remove(dst)
		}
	}()
	in := bufio.NewReaderSize(bounded, 64*1024)
	magic, err := in.Peek(len(sparseArchiveMagic))
	if err != nil {
		return err
	}
	restore := restoreSparse
	if string(magic) == sparseArchiveMagic {
		restore = restoreExtents
	}
	total, err := restore(ctx, in, out, maxBytes)
	if err != nil {
		return err
	}
	if n, err := io.Copy(io.Discard, in); err != nil || n > 0 || bounded.N <= 0 {
		return errors.Join(errArchive, err)
	}
	if err = out.Truncate(total); err != nil {
		return err
	}
	return out.Sync()
}

// writeExtents records the non-zero runs of one data extent. Allocated zero
// blocks are left out so the restored image stays sparse.
func writeExtents(w io.Writer, in *os.File, offset, length int64, buf []byte) error {
	record := make([]byte, 16)
	for length > 0 {
		n := int(min(int64(len(buf)), length))
		if _, err := in.ReadAt(buf[:n], offset); err != nil {
			return err
		}
		err := sparse.NonZeroRuns(buf[:n], func(start, end int) error {
			binary.BigEndian.PutUint64(record, uint64(offset)+uint64(start))
			binary.BigEndian.PutUint64(record[8:], uint64(end-start))
			if _, err := w.Write(record); err != nil {
				return err
			}
			_, err := w.Write(buf[start:end])
			return err
		})
		if err != nil {
			return err
		}
		offset += int64(n)
		length -= int64(n)
	}
	return nil
}

// RestoreImage validates the transferred bytes before the caller installs the
// image as a master. Both compressed and expanded input are bounded.
func RestoreImage(ctx context.Context, src io.Reader, dst, digest string, maxBytes int64) error {
	h := sha256.New()
	// Incompressible payloads can grow slightly when compressed. Bound that
	// overhead separately while retaining the exact limit on image bytes.
	bounded := &io.LimitedReader{R: src, N: maxBytes + maxBytes/100 + (1 << 20) + 1}
	in := bufio.NewReaderSize(io.TeeReader(bounded, h), 64*1024)
	magic, err := in.Peek(len(zstdFrameMagic))
	if err != nil {
		if errors.Is(err, io.EOF) {
			return errors.New("empty cache image")
		}
		return err
	}
	sparse := bytes.Equal(magic, zstdFrameMagic)
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	defer out.Close()
	valid := false
	defer func() {
		if !valid {
			os.Remove(dst)
		}
	}()
	var total int64
	if sparse {
		total, err = restoreSparse(ctx, in, out, maxBytes)
	} else {
		total, err = restoreGzip(ctx, in, out, maxBytes)
	}
	if err != nil {
		return err
	}
	if _, err = io.Copy(io.Discard, in); err != nil {
		return err
	}
	if bounded.N <= 0 || hex.EncodeToString(h.Sum(nil)) != digest {
		return errors.New("cache image checksum mismatch")
	}
	if total == 0 {
		return errors.New("empty cache image")
	}
	if err = out.Truncate(total); err != nil {
		return err
	}
	if err = out.Sync(); err != nil {
		return err
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	valid = true
	return nil
}

func restoreSparse(ctx context.Context, src io.Reader, out *os.File, maxBytes int64) (int64, error) {
	zr, err := zstd.NewReader(src, zstd.WithDecoderMaxWindow(archiveMaxWindow))
	if err != nil {
		return 0, err
	}
	defer zr.Close()
	return restoreExtents(ctx, zr, out, maxBytes)
}

func restoreExtents(ctx context.Context, src io.Reader, out *os.File, maxBytes int64) (int64, error) {
	writer := newWritebackWriter(out)
	header := make([]byte, 16)
	if _, err := io.ReadFull(src, header); err != nil {
		return 0, err
	}
	if string(header[:8]) != sparseArchiveMagic {
		return 0, errArchive
	}
	size := binary.BigEndian.Uint64(header[8:])
	if size > uint64(maxBytes) {
		return 0, errors.New("cache image exceeds capacity")
	}
	buf := make([]byte, archiveBuffer)
	var next uint64
	for {
		if err := ctx.Err(); err != nil {
			return 0, err
		}
		if _, err := io.ReadFull(src, header); err != nil {
			return 0, err
		}
		offset, length := binary.BigEndian.Uint64(header), binary.BigEndian.Uint64(header[8:])
		if length == 0 {
			break
		}
		if offset < next || offset > size || length > size-offset {
			return 0, errArchive
		}
		next = offset + length
		if _, err := out.Seek(int64(offset), io.SeekStart); err != nil {
			return 0, err
		}
		for length > 0 {
			if err := ctx.Err(); err != nil {
				return 0, err
			}
			n := min(uint64(len(buf)), length)
			if _, err := io.ReadFull(src, buf[:n]); err != nil {
				return 0, err
			}
			if _, err := writer.Write(buf[:n]); err != nil {
				return 0, err
			}
			length -= n
		}
	}
	if n, err := src.Read(buf[:1]); n > 0 || (err != nil && !errors.Is(err, io.EOF)) {
		return 0, errors.Join(errArchive, err)
	}
	return int64(size), nil
}

func restoreGzip(ctx context.Context, src io.Reader, out *os.File, maxBytes int64) (int64, error) {
	writer := newWritebackWriter(out)
	gz, err := gzip.NewReader(src)
	if err != nil {
		return 0, err
	}
	defer gz.Close()
	buf := make([]byte, sparse.ZeroChunk)
	var total int64
	for {
		if err := ctx.Err(); err != nil {
			return 0, err
		}
		n, e := io.ReadFull(gz, buf)
		total += int64(n)
		if total > maxBytes {
			return 0, errors.New("cache image exceeds capacity")
		}
		if n > 0 {
			if sparse.IsZero(buf[:n]) {
				_, err = out.Seek(int64(n), io.SeekCurrent)
			} else {
				_, err = writer.Write(buf[:n])
			}
			if err != nil {
				return 0, err
			}
		}
		if e == io.EOF || e == io.ErrUnexpectedEOF {
			return total, nil
		}
		if e != nil {
			return 0, e
		}
	}
}
