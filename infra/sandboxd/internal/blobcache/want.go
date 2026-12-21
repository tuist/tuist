package blobcache

import (
	"bufio"
	"errors"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// The guest reads its small inputs from the CAS in batches, which is faster
// than a vsock round trip per file but never reaches the node cache, so an
// incremental build's thousands of small inputs never made its inputs image
// and every action read them again. Before it seals, the guest lists them in a
// want request: each counts as a request for the scope's inputs image, and the
// node downloads the ones it lacks in the background, while the action runs,
// with the action's own credential.
const (
	// MaxWantBytes bounds a want request's list (about 50,000 blobs).
	MaxWantBytes = 4 << 20
	// maxWantBlob bounds the blobs a want downloads: the guest batches only
	// small inputs, and larger ones already go through Open.
	maxWantBlob = 4 << 20
	// maxWantDownloadBytes bounds what one want downloads.
	maxWantDownloadBytes = 2 << 30
	// wantConcurrency bounds the downloads all wants run at once, so a large
	// build's first actions cannot flood its Kura with small reads.
	wantConcurrency = 4
)

var errWantExpired = errors.New("wanted blob waited too long to download")

// Want counts each listed blob, "<sha256> <size>" per line, as one request for
// the scope's inputs image, and downloads in the background the ones the
// scope does not hold. A line "dir <sha256> <size>" names a Directory message
// of the action's input tree, which the image also materializes (see
// writeTrees). It returns how many it started downloading. Invalid
// lines are skipped: the list only warms the cache.
func (c *Cache) Want(s Scope, list string) int {
	ns := s.Key()
	started := 0
	var bytes int64
	scanner := bufio.NewScanner(strings.NewReader(list))
	for scanner.Scan() {
		line, dir := strings.CutPrefix(scanner.Text(), "dir ")
		hash, sizeText, ok := strings.Cut(line, " ")
		size, err := strconv.ParseInt(sizeText, 10, 64)
		if !ok || err != nil || !validHash(hash) || size <= 0 || size > maxWantBlob {
			continue
		}
		key := ns + "/" + hash + "-" + strconv.FormatInt(size, 10)
		c.mu.Lock()
		if e, ok := c.entries[key]; ok {
			e.hits++
			// A download still running records the flag when it finishes.
			newDir := dir && !e.dir && e.elem != nil
			e.dir = e.dir || dir
			if e.elem != nil {
				c.lru.MoveToBack(e.elem)
			}
			c.mu.Unlock()
			if newDir {
				markDir(e.path)
			}
			continue
		}
		if bytes+size > maxWantDownloadBytes {
			c.mu.Unlock()
			continue
		}
		e, err := c.reserve(key, filepath.Join(c.dir, ns, hash+"-"+strconv.FormatInt(size, 10)), size)
		if err != nil {
			c.mu.Unlock()
			c.count("full")
			break
		}
		e.hits = 1
		e.dir = dir
		c.mu.Unlock()
		bytes += size
		started++
		c.count("want")
		go func() {
			// The credential is held no longer than a download may take.
			timer := time.NewTimer(fillTimeout)
			defer timer.Stop()
			select {
			case c.wantSlots <- struct{}{}:
			case <-timer.C:
				c.finish(e, errWantExpired)
				return
			}
			defer func() { <-c.wantSlots }()
			c.fill(e, s, hash)
		}()
	}
	return started
}
