package archive

import (
	"bufio"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hkdf"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
)

// A sealed archive is encrypted on the node before any byte leaves it, so
// the store that holds it (in-rack, account storage or a customer's bucket)
// only ever sees ciphertext. The server derives one 32-byte key per archive
// and sends it with the command; nothing in the object can recover it.
//
// Both parts keep the layout of an unsealed archive, so restores still fetch
// memory and lazy disk chunks by range and stream the disk section:
//
//	each chunk (memory or lazy disk): its zstd frame sealed with AES-256-GCM
//	    under the chunk key, nonce = 4 zero bytes || uint64 big-endian object
//	    offset of the sealed frame, AAD = the archive ID; the index's length
//	    and SHA-256 are the sealed frame's
//	the disk stream: magic "SBXSEAL1", then the zstd stream cut into
//	    sealSegment-byte segments, each sealed under the stream key with
//	    nonce = 88-bit big-endian segment number || 1 if it is the last
//	    segment, else 0, AAD = the archive ID (the STREAM construction, so a
//	    truncated, reordered or extended stream fails to open)
//
// The chunk and stream keys are HKDF-SHA256 expansions of the archive key, so
// the offset nonces of one never meet the counter nonces of the other.
const (
	sealMagic   = "SBXSEAL1"
	sealSegment = 1 << 20
	sealKeySize = 32
)

// Seal encrypts and decrypts one archive.
type Seal struct {
	chunks cipher.AEAD
	stream cipher.AEAD
	aad    []byte
}

// NewSeal answers the Seal of the archive archiveID under key, the 32 bytes
// the server derived for it. archiveID must outlive the object's key: an
// offload to account storage copies the bytes to a new key, so it is the
// archive's own ID (account and upload), never its object key.
func NewSeal(key []byte, archiveID string) (*Seal, error) {
	if len(key) != sealKeySize {
		return nil, fmt.Errorf("an archive key has %d bytes, not %d", sealKeySize, len(key))
	}
	if archiveID == "" {
		return nil, errors.New("a sealed archive needs its ID")
	}
	chunks, err := sealAEAD(key, "tuist-sandbox-archive/v1 chunks")
	if err != nil {
		return nil, err
	}
	stream, err := sealAEAD(key, "tuist-sandbox-archive/v1 stream")
	if err != nil {
		return nil, err
	}
	return &Seal{chunks: chunks, stream: stream, aad: []byte(archiveID)}, nil
}

func sealAEAD(key []byte, info string) (cipher.AEAD, error) {
	sub, err := hkdf.Key(sha256.New, key, nil, info, sealKeySize)
	if err != nil {
		return nil, err
	}
	block, err := aes.NewCipher(sub)
	if err != nil {
		return nil, err
	}
	return cipher.NewGCM(block)
}

func chunkNonce(offset int64) []byte {
	nonce := make([]byte, 12)
	binary.BigEndian.PutUint64(nonce[4:], uint64(offset))
	return nonce
}

// sealChunk appends frame, sealed for the object offset it will start at,
// to dst.
func (s *Seal) sealChunk(dst []byte, offset int64, frame []byte) []byte {
	return s.chunks.Seal(dst, chunkNonce(offset), frame, s.aad)
}

// openChunk answers the zstd frame a sealed chunk read at offset holds.
func (s *Seal) openChunk(offset int64, sealed []byte) ([]byte, error) {
	frame, err := s.chunks.Open(sealed[:0], chunkNonce(offset), sealed, s.aad)
	if err != nil {
		return nil, fmt.Errorf("%w: chunk at %d does not open with this archive's key", ErrInvalid, offset)
	}
	return frame, nil
}

func segmentNonce(n uint64, last bool) []byte {
	nonce := make([]byte, 12)
	binary.BigEndian.PutUint64(nonce[3:11], n)
	if last {
		nonce[11] = 1
	}
	return nonce
}

// Writer seals what is written to it into w as a disk stream. Close seals
// the last segment and must be called; it does not close w.
func (s *Seal) Writer(w io.Writer) io.WriteCloser {
	return &sealWriter{seal: s, w: w, buf: make([]byte, 0, sealSegment)}
}

type sealWriter struct {
	seal    *Seal
	w       io.Writer
	buf     []byte
	out     []byte
	segment uint64
	started bool
	err     error
}

func (sw *sealWriter) Write(p []byte) (int, error) {
	if sw.err != nil {
		return 0, sw.err
	}
	written := 0
	for len(p) > 0 {
		// A full segment is sealed only once more data follows it, so the
		// last one is always the one Close seals.
		if len(sw.buf) == sealSegment {
			if sw.err = sw.flush(false); sw.err != nil {
				return written, sw.err
			}
		}
		n := copy(sw.buf[len(sw.buf):sealSegment], p)
		sw.buf = sw.buf[:len(sw.buf)+n]
		p = p[n:]
		written += n
	}
	return written, nil
}

func (sw *sealWriter) flush(last bool) error {
	if !sw.started {
		if _, err := io.WriteString(sw.w, sealMagic); err != nil {
			return err
		}
		sw.started = true
	}
	sw.out = sw.seal.stream.Seal(sw.out[:0], segmentNonce(sw.segment, last), sw.buf, sw.seal.aad)
	sw.segment++
	sw.buf = sw.buf[:0]
	_, err := sw.w.Write(sw.out)
	return err
}

func (sw *sealWriter) Close() error {
	if sw.err != nil {
		return sw.err
	}
	sw.err = sw.flush(true)
	if sw.err == nil {
		sw.err = errors.New("sealed stream already closed")
		return nil
	}
	return sw.err
}

// Reader opens a disk stream Writer sealed. It answers ErrInvalid for a
// stream that is not sealed, was sealed with another key or archive ID, or
// was truncated, reordered or extended.
func (s *Seal) Reader(r io.Reader) io.Reader {
	return &sealReader{seal: s, r: bufio.NewReaderSize(r, 64<<10), in: make([]byte, sealSegment+s.stream.Overhead())}
}

type sealReader struct {
	seal    *Seal
	r       *bufio.Reader
	in      []byte
	plain   []byte
	segment uint64
	started bool
	done    bool
	err     error
}

func (sr *sealReader) Read(p []byte) (int, error) {
	for len(sr.plain) == 0 {
		if sr.err != nil {
			return 0, sr.err
		}
		if sr.done {
			return 0, io.EOF
		}
		sr.err = sr.next()
	}
	n := copy(p, sr.plain)
	sr.plain = sr.plain[n:]
	return n, nil
}

func (sr *sealReader) next() error {
	if !sr.started {
		got := make([]byte, len(sealMagic))
		if _, err := io.ReadFull(sr.r, got); err != nil || string(got) != sealMagic {
			return fmt.Errorf("%w: not a sealed archive stream", ErrInvalid)
		}
		sr.started = true
	}
	n, err := io.ReadFull(sr.r, sr.in)
	switch {
	case err == nil:
	case errors.Is(err, io.ErrUnexpectedEOF), errors.Is(err, io.EOF):
		err = nil
	default:
		return err
	}
	// Only the last segment is shorter than a full one, and a full one is
	// the last when nothing follows it.
	last := n < len(sr.in)
	if !last {
		if _, peek := sr.r.Peek(1); errors.Is(peek, io.EOF) {
			last = true
		} else if peek != nil {
			return peek
		}
	}
	plain, err := sr.seal.stream.Open(sr.in[:0], segmentNonce(sr.segment, last), sr.in[:n], sr.seal.aad)
	if err != nil {
		return fmt.Errorf("%w: sealed segment %d does not open (wrong key, or a truncated or altered stream)", ErrInvalid, sr.segment)
	}
	sr.segment++
	sr.plain = plain
	sr.done = last
	return nil
}
