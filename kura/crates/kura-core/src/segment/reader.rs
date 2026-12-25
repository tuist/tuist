use std::{
    pin::Pin,
    sync::Arc,
    task::{Context, Poll},
};

use tokio::{
    io::{self, AsyncRead, ReadBuf},
    task::JoinHandle,
};

use crate::io::PersistentFile;

const READ_CHUNK_BYTES: usize = 512 * 1024;

/// Bytes one task copies out of the page cache between two returns to the
/// scheduler. A cold chunk leaves the runtime worker for a blocking read, but
/// a cached one is copied on the worker itself, so a task that loops over
/// resident bytes without another await would otherwise hold that worker for
/// as long as the loop runs.
const CACHED_READ_YIELD_BYTES: usize = 2 * READ_CHUNK_BYTES;

/// What the task running on a thread has copied out of the page cache in its
/// current turn, a stretch of copying that ends with the task yielding.
#[derive(Clone, Copy)]
struct CachedReadTurn {
    task: Option<tokio::task::Id>,
    /// Bytes admitted in this turn.
    spent: usize,
    /// Set once the turn has refused a read: the ticket its refused readers
    /// wait on. Zero while the turn still admits reads.
    closed: u64,
    /// The ticket whose first waiter to resume began this turn.
    began_after: u64,
}

thread_local! {
    static CACHED_READ_TURN: std::cell::Cell<CachedReadTurn> = const {
        std::cell::Cell::new(CachedReadTurn {
            task: None,
            spent: 0,
            closed: 0,
            began_after: 0,
        })
    };
}

/// Tickets are unique in the process, so a waiter that resumes on another
/// thread never mistakes that thread's turn for the one it waited on.
static NEXT_CACHED_READ_TICKET: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);

/// Waits until the running task may copy `bytes` more out of the page cache
/// on this thread. A task copies [`CACHED_READ_YIELD_BYTES`] per turn; the
/// read that would exceed that yields to the scheduler first.
///
/// The budget belongs to the task, not to a reader or to the thread:
///
/// - A chunked blob is read through one short reader per chunk, and a budget
///   each of them started afresh would never be spent.
/// - A task that reads through several futures at once (`buffered`, `join`)
///   polls them all before it returns to the scheduler. Once the turn is
///   spent every one of them is refused, and when the task runs again only
///   the first to resume begins the next turn, so together they copy one
///   budget per turn and not one each.
/// - Another task charging the thread means the worker has been back to the
///   scheduler, so that task starts a turn of its own. Counting every task's
///   bytes together made a request yield in the middle of its reads for what
///   the requests before it had copied.
async fn admit_cached_read(bytes: usize) {
    loop {
        let task = tokio::task::try_id();
        let ticket = CACHED_READ_TURN.with(|cell| {
            let mut turn = cell.get();
            if turn.task != task {
                turn = CachedReadTurn {
                    task,
                    spent: 0,
                    closed: 0,
                    began_after: 0,
                };
            }
            // A turn always admits its first read, whatever its size.
            let admitted = turn.closed == 0
                && (turn.spent == 0 || turn.spent.saturating_add(bytes) <= CACHED_READ_YIELD_BYTES);
            if admitted {
                turn.spent = turn.spent.saturating_add(bytes);
            } else if turn.closed == 0 {
                turn.closed =
                    NEXT_CACHED_READ_TICKET.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            }
            cell.set(turn);
            (!admitted).then_some(turn.closed)
        });
        let Some(ticket) = ticket else {
            return;
        };
        tokio::task::yield_now().await;
        CACHED_READ_TURN.with(|cell| {
            let turn = cell.get();
            // The first refused reader to resume begins the next turn. One
            // that resumes after it, with the same ticket or an older one,
            // reads on in that turn. Tickets only grow, so this also replaces
            // what an earlier visit of the task left on a thread it has since
            // moved back to.
            if turn.task != task || ticket > turn.began_after {
                cell.set(CachedReadTurn {
                    task,
                    spent: 0,
                    closed: 0,
                    began_after: ticket,
                });
            }
        });
    }
}

pub struct SegmentReader {
    handle: Arc<PersistentFile>,
    offset: u64,
    remaining: u64,
    pending_read: Option<JoinHandle<Result<Vec<u8>, String>>>,
    buffered: Option<Vec<u8>>,
    buffered_offset: usize,
}

impl SegmentReader {
    pub fn new(handle: Arc<PersistentFile>, offset: u64, remaining: u64) -> Self {
        Self {
            handle,
            offset,
            remaining,
            pending_read: None,
            buffered: None,
            buffered_offset: 0,
        }
    }

    pub async fn read_chunk_owned(&mut self, max_bytes: usize) -> io::Result<Vec<u8>> {
        if max_bytes == 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "segment read chunk size must be non-zero",
            ));
        }
        if self.pending_read.is_some() || self.buffered.is_some() {
            return Err(io::Error::other(
                "owned segment reads cannot follow a pending buffered read",
            ));
        }
        if self.remaining == 0 {
            return Ok(Vec::new());
        }

        let len = self
            .remaining
            .min(max_bytes as u64)
            .min(READ_CHUNK_BYTES as u64) as usize;
        let offset = self.offset;
        // Admitted before the read, so that of several readers one task polls
        // together the refused ones have copied nothing yet. Dropping this
        // future at the yield leaves the reader where it was.
        admit_cached_read(len).await;
        // A chunk that is already in the page cache is copied out on this
        // worker: the kernel refuses that read rather than wait for disk, so
        // only a cold chunk pays the hand-off below. Both reads fill the same
        // allocation, which becomes the caller's chunk.
        let bytes = match read_cached_chunk(&self.handle, offset, len) {
            Ok(bytes) => bytes,
            Err(buffer) => {
                let read = || read_chunk_into(self.handle.as_std(), offset, len, buffer);
                match tokio::runtime::Handle::current().runtime_flavor() {
                    tokio::runtime::RuntimeFlavor::MultiThread => tokio::task::block_in_place(read),
                    _ => read(),
                }
                .map_err(io::Error::other)?
            }
        };
        if bytes.is_empty() {
            return Err(truncated_segment_error(self.remaining));
        }
        self.offset = self.offset.saturating_add(bytes.len() as u64);
        self.remaining = self.remaining.saturating_sub(bytes.len() as u64);
        Ok(bytes)
    }

    /// Hands out the next chunk of the range without reading it, for a
    /// caller that reads it into its own buffer ([`FileChunk::read_into`]).
    /// That read may run on a runtime worker, so the chunk is charged to the
    /// task's cached-read budget here, where the reader can still yield.
    pub async fn next_file_chunk(&mut self, max_bytes: usize) -> io::Result<Option<FileChunk>> {
        if max_bytes == 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "segment read chunk size must be non-zero",
            ));
        }
        if self.pending_read.is_some() || self.buffered.is_some() {
            return Err(io::Error::other(
                "owned segment reads cannot follow a pending buffered read",
            ));
        }
        if self.remaining == 0 {
            return Ok(None);
        }
        let len = self
            .remaining
            .min(max_bytes as u64)
            .min(READ_CHUNK_BYTES as u64) as usize;
        // Yield before the range advances, so a caller that drops this
        // future at the yield and asks again is handed the same chunk.
        admit_cached_read(len).await;
        let chunk = FileChunk {
            handle: self.handle.clone(),
            offset: self.offset,
            len,
        };
        self.offset = self.offset.saturating_add(len as u64);
        self.remaining -= len as u64;
        Ok(Some(chunk))
    }
}

/// Longest range [`read_resident`] copies on the calling thread.
///
/// Below it the hand-off to the blocking pool (waking and parking a thread)
/// costs more than the copy it moves off the worker. Above it the hand-off is
/// small next to the copy, and a worker cannot be preempted in the middle of
/// one the way a blocking thread can, so requests queued behind it wait
/// longer.
const RESIDENT_READ_MAX_BYTES: usize = 64 * 1024;

/// Reads `len` bytes at `offset` on the calling thread when they are all in
/// the page cache, and `None` when the caller's blocking read has to: for a
/// range that is cold, partly cold or past the end of the file, and for one
/// longer than [`RESIDENT_READ_MAX_BYTES`].
pub(crate) async fn read_resident(file: &PersistentFile, offset: u64, len: u64) -> Option<Vec<u8>> {
    if len > RESIDENT_READ_MAX_BYTES as u64 {
        return None;
    }
    let len = len as usize;
    admit_cached_read(len).await;
    read_cached_chunk(file, offset, len).ok()
}

/// One chunk of a file-backed range that has not been read yet. Whoever
/// frames the response reads it straight into the frame, so resident bytes
/// are copied once out of the page cache rather than into a vector and from
/// there into the frame.
pub struct FileChunk {
    handle: Arc<PersistentFile>,
    offset: u64,
    len: usize,
}

impl FileChunk {
    pub fn len(&self) -> usize {
        self.len
    }

    pub fn is_empty(&self) -> bool {
        self.len == 0
    }

    /// Appends the chunk's bytes to `dst`, all of them or an error. A
    /// resident chunk is copied where this runs; anything else takes the
    /// blocking read, like [`SegmentReader::read_chunk_owned`].
    pub fn read_into(&self, dst: &mut impl bytes::BufMut) -> io::Result<()> {
        let spare = dst.chunk_mut();
        // SAFETY: `spare` is at least `self.len` writable bytes that `dst`
        // owns, and nothing reads them before `advance_mut` below.
        if spare.len() >= self.len
            && unsafe { read_cached(&self.handle, self.offset, spare.as_mut_ptr(), self.len) }
        {
            // SAFETY: the kernel initialized `self.len` bytes of `spare`.
            unsafe { dst.advance_mut(self.len) };
            return Ok(());
        }

        let (mut offset, mut remaining) = (self.offset, self.len);
        while remaining > 0 {
            let read = || read_chunk_into(self.handle.as_std(), offset, remaining, Vec::new());
            let bytes = match tokio::runtime::Handle::try_current()
                .map(|handle| handle.runtime_flavor())
            {
                Ok(tokio::runtime::RuntimeFlavor::MultiThread) => tokio::task::block_in_place(read),
                _ => read(),
            }
            .map_err(io::Error::other)?;
            if bytes.is_empty() {
                return Err(truncated_segment_error(remaining as u64));
            }
            dst.put_slice(&bytes);
            offset = offset.saturating_add(bytes.len() as u64);
            remaining -= bytes.len();
        }
        Ok(())
    }
}

impl AsyncRead for SegmentReader {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        loop {
            if self.remaining == 0 {
                return Poll::Ready(Ok(()));
            }

            if let Some(buffered) = self.buffered.take() {
                let remaining_buffer = &buffered[self.buffered_offset..];
                let copy_len = remaining_buffer.len().min(buf.remaining());
                buf.put_slice(&remaining_buffer[..copy_len]);
                self.buffered_offset += copy_len;
                self.offset += copy_len as u64;
                self.remaining = self.remaining.saturating_sub(copy_len as u64);

                if self.buffered_offset < buffered.len() {
                    self.buffered = Some(buffered);
                } else {
                    self.buffered_offset = 0;
                }

                return Poll::Ready(Ok(()));
            }

            if let Some(read) = &mut self.pending_read {
                match Pin::new(read).poll(cx) {
                    Poll::Pending => return Poll::Pending,
                    Poll::Ready(Ok(Ok(bytes))) => {
                        self.pending_read = None;
                        if bytes.is_empty() {
                            // EOF before `remaining` bytes: the backing file is
                            // shorter than the artifact's manifested length (the
                            // never-truncated invariant was violated). Fail loudly
                            // instead of streaming a short body as if complete —
                            // a silent short body reads as a corrupt/undecodable
                            // response to peers. The pre-serve length guard in
                            // `Store::open_manifest_reader_with_range` normally
                            // 404s these before any bytes are sent; this catches a
                            // file truncated mid-stream.
                            return Poll::Ready(Err(truncated_segment_error(self.remaining)));
                        }
                        self.buffered = Some(bytes);
                        self.buffered_offset = 0;
                    }
                    Poll::Ready(Ok(Err(error))) => {
                        self.pending_read = None;
                        return Poll::Ready(Err(io::Error::other(error)));
                    }
                    Poll::Ready(Err(error)) => {
                        self.pending_read = None;
                        return Poll::Ready(Err(io::Error::other(format!(
                            "segment read task failed: {error}"
                        ))));
                    }
                }
                continue;
            }

            let len = self.remaining.min(READ_CHUNK_BYTES as u64) as usize;
            let offset = self.offset;
            let handle = self.handle.clone();
            self.pending_read = Some(tokio::task::spawn_blocking(move || {
                read_chunk(handle, offset, len)
            }));
        }
    }
}

fn read_chunk(handle: Arc<PersistentFile>, offset: u64, len: usize) -> Result<Vec<u8>, String> {
    read_chunk_from_file(handle.as_std(), offset, len)
}

fn read_chunk_from_file(file: &std::fs::File, offset: u64, len: usize) -> Result<Vec<u8>, String> {
    read_chunk_into(file, offset, len, Vec::new())
}

/// Reads up to `len` bytes at `offset` into `bytes`, which must be empty, and
/// returns it holding what was read.
#[cfg(unix)]
fn read_chunk_into(
    file: &std::fs::File,
    offset: u64,
    len: usize,
    mut bytes: Vec<u8>,
) -> Result<Vec<u8>, String> {
    bytes.reserve_exact(len);
    rustix::io::pread(file, rustix::buffer::spare_capacity(&mut bytes), offset)
        .map_err(|error| format!("failed to read segment at offset {offset}: {error}"))?;
    bytes.truncate(len);
    Ok(bytes)
}

#[cfg(windows)]
fn read_chunk_into(
    file: &std::fs::File,
    offset: u64,
    len: usize,
    mut bytes: Vec<u8>,
) -> Result<Vec<u8>, String> {
    bytes.resize(len, 0);
    let read = read_at(file, &mut bytes, offset)
        .map_err(|error| format!("failed to read segment at offset {offset}: {error}"))?;
    bytes.truncate(read);
    Ok(bytes)
}

/// Set once the kernel refuses `RWF_NOWAIT` outright, so later chunks of
/// every file skip a system call that cannot succeed.
#[cfg(target_os = "linux")]
static CACHED_READS_UNSUPPORTED: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

/// Reads `len` bytes at `offset` only when every one of them is already in
/// the page cache, without waiting for disk (`RWF_NOWAIT`). Anything else
/// (a cold or partly cold range, end of file, an error, a kernel or file
/// system without the flag) returns the unused allocation, and the caller's
/// blocking read decides what the chunk is and reports any failure.
///
/// A kernel without the flag is remembered for the process and a file system
/// without it for the file, since one node can keep its segments and its
/// spool on different file systems.
fn read_cached_chunk(file: &PersistentFile, offset: u64, len: usize) -> Result<Vec<u8>, Vec<u8>> {
    let mut bytes = Vec::<u8>::with_capacity(len);
    // SAFETY: the vector owns `len` bytes of capacity and nothing else
    // aliases them.
    if unsafe { read_cached(file, offset, bytes.as_mut_ptr(), len) } {
        // SAFETY: `read_cached` reported that all `len` bytes are initialized.
        unsafe { bytes.set_len(len) };
        Ok(bytes)
    } else {
        Err(bytes)
    }
}

/// Fills `len` bytes at `dst` from the page cache and returns whether it did;
/// on `false` those bytes are in an unspecified state.
///
/// # Safety
///
/// `dst` must be valid for writes of `len` bytes that nothing else reads or
/// writes during the call.
#[cfg(target_os = "linux")]
unsafe fn read_cached(file: &PersistentFile, offset: u64, dst: *mut u8, len: usize) -> bool {
    let iov = libc::iovec {
        iov_base: dst.cast(),
        iov_len: len,
    };
    // SAFETY: the caller vouches for the `len` bytes `iov` describes.
    unsafe { read_cached_vectored(file, offset, &[iov], len) }
}

/// The longest range [`range_is_cached`] answers for.
#[cfg(target_os = "linux")]
pub const CACHED_RANGE_PROBE_MAX_BYTES: u64 = (PROBE_SCRATCH_BYTES * PROBE_MAX_VECTORS) as u64;
#[cfg(target_os = "linux")]
const PROBE_SCRATCH_BYTES: usize = 4096;
#[cfg(target_os = "linux")]
const PROBE_MAX_VECTORS: usize = 64;

/// Whether every byte of the range is in the page cache right now, so an
/// in-kernel copy such as `sendfile` can run on an async worker without
/// waiting for disk. `false` also covers a range that is too long and a kernel
/// or file system without `RWF_NOWAIT`.
///
/// One system call reads the whole range over the same scratch page, so the
/// answer is exact and needs no buffer of the range's size. Like the `mincore`
/// gate in `mmap`, it is point-in-time: a page evicted before the copy costs
/// one blocking read, never wrong bytes.
#[cfg(target_os = "linux")]
pub fn range_is_cached(file: &PersistentFile, offset: u64, len: u64) -> bool {
    if len > CACHED_RANGE_PROBE_MAX_BYTES {
        return false;
    }
    let len = len as usize;
    let mut scratch = std::mem::MaybeUninit::<[u8; PROBE_SCRATCH_BYTES]>::uninit();
    let vectors: [libc::iovec; PROBE_MAX_VECTORS] = std::array::from_fn(|index| libc::iovec {
        iov_base: scratch.as_mut_ptr().cast(),
        iov_len: len
            .saturating_sub(index * PROBE_SCRATCH_BYTES)
            .min(PROBE_SCRATCH_BYTES),
    });
    let used = len.div_ceil(PROBE_SCRATCH_BYTES);
    // SAFETY: every vector lies within `scratch`, which outlives the call and
    // is never read.
    unsafe { read_cached_vectored(file, offset, &vectors[..used], len) }
}

/// # Safety
///
/// Every vector must be valid for writes that nothing else reads or writes
/// during the call, and their lengths must add up to `len`.
#[cfg(target_os = "linux")]
unsafe fn read_cached_vectored(
    file: &PersistentFile,
    offset: u64,
    vectors: &[libc::iovec],
    len: usize,
) -> bool {
    use std::{os::fd::AsRawFd as _, sync::atomic::Ordering};

    if CACHED_READS_UNSUPPORTED.load(Ordering::Relaxed) || file.cached_reads_unsupported() {
        return false;
    }
    // The range has to end within the largest file offset. The kernel answers
    // one that does not with `EINVAL`, which below would be taken for a kernel
    // without the flag and turn cached reads off for the whole process.
    let Ok(file_offset) = libc::off_t::try_from(offset) else {
        return false;
    };
    if libc::off_t::try_from(len)
        .ok()
        .and_then(|len| file_offset.checked_add(len))
        .is_none()
    {
        return false;
    }
    // SAFETY: the caller vouches for the bytes `vectors` describes; the
    // kernel writes at most that many.
    let read = unsafe {
        libc::preadv2(
            file.as_std().as_raw_fd(),
            vectors.as_ptr(),
            vectors.len() as libc::c_int,
            file_offset,
            libc::RWF_NOWAIT,
        )
    };
    if usize::try_from(read) == Ok(len) {
        return true;
    }
    if read < 0 {
        match io::Error::last_os_error().raw_os_error() {
            Some(libc::ENOSYS | libc::EINVAL) => {
                CACHED_READS_UNSUPPORTED.store(true, Ordering::Relaxed);
                warn_cached_reads_unsupported(file, true);
            }
            Some(libc::EOPNOTSUPP) => {
                file.mark_cached_reads_unsupported();
                warn_cached_reads_unsupported(file, false);
            }
            _ => {}
        }
    }
    false
}

/// Logs that resident chunks are taking the blocking read, once per process
/// for the kernel and once for the first file whose file system refuses:
/// nothing else distinguishes that node from one whose reads are cold.
#[cfg(target_os = "linux")]
fn warn_cached_reads_unsupported(file: &PersistentFile, refused_by_kernel: bool) {
    static KERNEL: std::sync::Once = std::sync::Once::new();
    static FILE_SYSTEM: std::sync::Once = std::sync::Once::new();
    let (once, refused_by) = if refused_by_kernel {
        (&KERNEL, "kernel")
    } else {
        (&FILE_SYSTEM, "file system")
    };
    once.call_once(|| {
        let path = std::fs::read_link(format!(
            "/proc/self/fd/{}",
            std::os::fd::AsRawFd::as_raw_fd(file.as_std())
        ))
        .ok();
        tracing::warn!(
            refused_by,
            path = ?path,
            "page-cache-only reads (RWF_NOWAIT) are not supported here; resident chunks of the files concerned use blocking reads"
        );
    });
}

/// # Safety
///
/// Never writes to `dst`; unsafe only to match the Linux signature.
#[cfg(not(target_os = "linux"))]
unsafe fn read_cached(_: &PersistentFile, _: u64, _: *mut u8, _: usize) -> bool {
    false
}

fn truncated_segment_error(remaining: u64) -> io::Error {
    io::Error::new(
        io::ErrorKind::UnexpectedEof,
        format!("segment truncated: {remaining} bytes short of the artifact's manifested length"),
    )
}

#[cfg(windows)]
fn read_at(file: &std::fs::File, bytes: &mut [u8], offset: u64) -> std::io::Result<usize> {
    use std::os::windows::fs::FileExt;

    file.seek_read(bytes, offset)
}

#[cfg(all(test, unix))]
mod tests {
    use std::{os::unix::fs::FileExt as _, sync::Arc, time::Duration};

    use super::*;

    async fn persistent_file(bytes: &[u8]) -> (tempfile::TempDir, Arc<PersistentFile>) {
        let directory = tempfile::tempdir().expect("create temp dir");
        let controller = crate::io::IoController::new(
            crate::metrics::Metrics::new("eu-west".into(), "acme".into()),
            1,
            Duration::from_secs(1),
            vec![directory.path().to_path_buf()],
        )
        .expect("controller should initialize");
        let path = directory.path().join("segment");
        std::fs::write(&path, bytes).expect("write segment");
        let file = controller
            .open_persistent_read_file(&path)
            .await
            .expect("segment should open");
        (directory, Arc::new(file))
    }

    fn patterned(len: usize) -> Vec<u8> {
        (0..len).map(|index| (index * 31 % 251) as u8).collect()
    }

    async fn read_to_end(reader: &mut SegmentReader, max_bytes: usize) -> io::Result<Vec<u8>> {
        let mut read = Vec::new();
        loop {
            let chunk = reader.read_chunk_owned(max_bytes).await?;
            if chunk.is_empty() {
                return Ok(read);
            }
            assert!(chunk.len() <= max_bytes.min(READ_CHUNK_BYTES));
            read.extend_from_slice(&chunk);
        }
    }

    // Long enough to cross the cached-read yield budget more than once, with
    // an unaligned start and a ragged final chunk.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn owned_reads_return_exactly_their_range_in_order() {
        let bytes = patterned(5 * READ_CHUNK_BYTES + 1_234);
        let (_directory, file) = persistent_file(&bytes).await;
        let (start, end) = (4_099, bytes.len() - 77);

        let mut reader = SegmentReader::new(file.clone(), start as u64, (end - start) as u64);
        assert_eq!(
            read_to_end(&mut reader, READ_CHUNK_BYTES).await.unwrap(),
            bytes[start..end]
        );
        let mut reader = SegmentReader::new(file, start as u64, (end - start) as u64);
        assert_eq!(
            read_to_end(&mut reader, 10_007).await.unwrap(),
            bytes[start..end]
        );
    }

    /// Whether page-cache-only reads work where the test's files live. The
    /// file must be resident, which a file that was just written is. tmpfs
    /// on older kernels refuses the flag; a run there covers only the
    /// blocking read and says so, since it would otherwise pass without
    /// having run what it is named for. Point `TMPDIR` at a disk to cover it.
    #[cfg(target_os = "linux")]
    fn cached_reads_are_supported(file: &PersistentFile) -> bool {
        let supported = read_cached_chunk(file, 0, 1).is_ok();
        if !supported {
            eprintln!(
                "skipped: the temporary directory's file system refuses page-cache-only reads"
            );
        }
        supported
    }

    #[cfg(target_os = "linux")]
    fn drop_cached_pages(file: &PersistentFile, offset: usize, len: usize) {
        rustix::fs::fsync(file.as_std()).expect("sync segment");
        rustix::fs::fadvise(
            file.as_std(),
            offset as u64,
            std::num::NonZeroU64::new(len as u64),
            rustix::fs::Advice::DontNeed,
        )
        .expect("drop cached pages");
    }

    #[cfg(target_os = "linux")]
    #[tokio::test]
    async fn cached_reads_return_resident_chunks_and_nothing_else() {
        let bytes = patterned(2 * READ_CHUNK_BYTES);
        let (_directory, file) = persistent_file(&bytes).await;
        if !cached_reads_are_supported(&file) {
            return;
        }

        assert_eq!(
            read_cached_chunk(&file, 4_099, READ_CHUNK_BYTES),
            Ok(bytes[4_099..4_099 + READ_CHUNK_BYTES].to_vec()),
            "a resident chunk is read without the blocking fallback"
        );
        // A chunk that runs past the end of the file is the blocking read's
        // to report, not a short chunk.
        assert_eq!(
            read_cached_chunk(&file, READ_CHUNK_BYTES as u64 + 1, READ_CHUNK_BYTES)
                .map_err(|buffer| buffer.len()),
            Err(0)
        );

        // Drop a few pages from the middle of a chunk. The kernel may keep
        // pages it was asked to drop, so the chunk is either refused whole or
        // returned whole; a prefix of it is never passed off as the chunk.
        drop_cached_pages(&file, 64 * 4_096, 16 * 4_096);
        match read_cached_chunk(&file, 0, READ_CHUNK_BYTES) {
            Ok(chunk) => assert_eq!(chunk, bytes[..READ_CHUNK_BYTES]),
            Err(buffer) => assert!(buffer.is_empty()),
        }
        let mut reader = SegmentReader::new(file, 0, bytes.len() as u64);
        assert_eq!(
            read_to_end(&mut reader, READ_CHUNK_BYTES).await.unwrap(),
            bytes
        );
    }

    // The gate for sending a range from an async worker: it must never call a
    // partly cold range resident, wherever in the range the cold page is.
    #[cfg(target_os = "linux")]
    #[tokio::test]
    async fn only_fully_resident_ranges_count_as_cached() {
        let max = CACHED_RANGE_PROBE_MAX_BYTES as usize;
        let (_directory, file) = persistent_file(&patterned(2 * max)).await;
        if !cached_reads_are_supported(&file) {
            return;
        }

        for (offset, len) in [(0, 1), (4_099, 4_097), (4_099, max as u64), (max as u64, 0)] {
            assert!(range_is_cached(&file, offset, len), "{offset}+{len}");
        }
        assert!(!range_is_cached(&file, 0, max as u64 + 1));
        assert!(!range_is_cached(&file, 2 * max as u64 - 10, 11));

        // The kernel may keep a page it was asked to drop, and a refused probe
        // starts reading the page in, so the plain read has to come second.
        for page in [0, 31, 63] {
            drop_cached_pages(&file, page * 4_096, 4_096);
            if range_is_cached(&file, 0, max as u64) {
                assert!(read_cached_chunk(&file, 0, max).is_ok(), "page {page}");
            }
        }
    }

    // Pages the kernel has dropped take the blocking read, alternating with
    // chunks that are still resident.
    #[cfg(target_os = "linux")]
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn owned_reads_return_the_same_bytes_after_their_pages_are_dropped() {
        let bytes = patterned(3 * READ_CHUNK_BYTES + 5);
        let (_directory, file) = persistent_file(&bytes).await;
        let mut reader = SegmentReader::new(file.clone(), 0, bytes.len() as u64);
        assert_eq!(
            read_to_end(&mut reader, READ_CHUNK_BYTES).await.unwrap(),
            bytes
        );

        for chunk in [0, 2] {
            drop_cached_pages(&file, chunk * READ_CHUNK_BYTES, READ_CHUNK_BYTES);
        }
        let mut reader = SegmentReader::new(file, 0, bytes.len() as u64);
        assert_eq!(
            read_to_end(&mut reader, READ_CHUNK_BYTES).await.unwrap(),
            bytes
        );
    }

    // The framer's read: every byte of the chunk or an error, whether the
    // chunk is resident, dropped, or the destination has no room to read into.
    #[cfg(target_os = "linux")]
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn unread_chunks_are_read_whole_into_the_callers_buffer() {
        let bytes = patterned(2 * READ_CHUNK_BYTES + 300);
        let (_directory, file) = persistent_file(&bytes).await;
        let chunks = |file: Arc<PersistentFile>, range_len: usize| async move {
            let mut reader = SegmentReader::new(file, 100, range_len as u64);
            let mut chunks = Vec::new();
            while let Some(chunk) = reader.next_file_chunk(READ_CHUNK_BYTES).await.unwrap() {
                assert!(!chunk.is_empty() && chunk.len() <= READ_CHUNK_BYTES);
                chunks.push(chunk);
            }
            chunks
        };

        for drop_pages in [false, true] {
            if drop_pages {
                drop_cached_pages(&file, READ_CHUNK_BYTES, READ_CHUNK_BYTES);
            }
            let mut framed = bytes::BytesMut::from(&b"head"[..]);
            let mut unreserved = Vec::new();
            for chunk in chunks(file.clone(), bytes.len() - 100).await {
                framed.reserve(chunk.len());
                chunk.read_into(&mut framed).unwrap();
                chunk.read_into(&mut unreserved).unwrap();
            }
            assert_eq!(framed[..4], b"head"[..]);
            assert_eq!(framed[4..], bytes[100..]);
            assert_eq!(unreserved, bytes[100..]);
        }

        let past_the_end = chunks(file, bytes.len() + 4_096).await;
        let mut framed = Vec::new();
        let error = past_the_end
            .iter()
            .find_map(|chunk| chunk.read_into(&mut framed).err())
            .expect("a range past the end of the file is a truncated segment");
        assert_eq!(error.kind(), io::ErrorKind::UnexpectedEof);
    }

    // A chunked blob is read through one short reader per chunk with nothing
    // else to await in between, so the yield budget has to span readers. On
    // this single-threaded runtime the other task runs only when the reading
    // one yields.
    #[cfg(target_os = "linux")]
    #[tokio::test]
    async fn resident_reads_through_many_short_readers_yield_to_other_tasks() {
        const READER_BYTES: usize = 64 * 1_024;
        let bytes = patterned(8 * CACHED_READ_YIELD_BYTES);
        let (_directory, file) = persistent_file(&bytes).await;
        if !cached_reads_are_supported(&file) {
            return;
        }
        let polls = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let other_task = tokio::spawn({
            let polls = polls.clone();
            async move {
                loop {
                    polls.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                    tokio::task::yield_now().await;
                }
            }
        });

        let mut read = Vec::with_capacity(bytes.len());
        for offset in (0..bytes.len()).step_by(READER_BYTES) {
            let mut reader = SegmentReader::new(file.clone(), offset as u64, READER_BYTES as u64);
            read.extend(reader.read_chunk_owned(READER_BYTES).await.unwrap());
        }
        other_task.abort();

        assert_eq!(read, bytes);
        // One yield per budget of resident bytes, less the pages the kernel
        // may have dropped under the test.
        assert!(
            polls.load(std::sync::atomic::Ordering::Relaxed) >= 4,
            "reading {} resident bytes let the other task run only {} times",
            bytes.len(),
            polls.load(std::sync::atomic::Ordering::Relaxed)
        );
    }

    /// Counts the turns another task gets while `read` runs. On a
    /// single-threaded runtime that task runs only when the reading one
    /// yields.
    #[cfg(target_os = "linux")]
    async fn turns_of_another_task_during(read: impl Future<Output = ()>) -> usize {
        let turns = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let other_task = tokio::spawn({
            let turns = turns.clone();
            async move {
                loop {
                    turns.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                    tokio::task::yield_now().await;
                }
            }
        });
        read.await;
        other_task.abort();
        turns.load(std::sync::atomic::Ordering::Relaxed)
    }

    // The kernel may drop a page between the write and the read, so a range
    // that should be resident may still come back `None`; what is returned
    // is always the whole range.
    #[cfg(target_os = "linux")]
    #[tokio::test]
    async fn resident_reads_return_the_whole_range_or_nothing() {
        let bytes = patterned(2 * READ_CHUNK_BYTES + 1_234);
        let (_directory, file) = persistent_file(&bytes).await;
        if !cached_reads_are_supported(&file) {
            return;
        }

        let mut resident = 0;
        for (start, len) in [
            (0, 1),
            (4_099, 10_000),
            (777, RESIDENT_READ_MAX_BYTES),
            (17, 0),
        ] {
            if let Some(read) = read_resident(&file, start as u64, len as u64).await {
                assert_eq!(read, bytes[start..start + len]);
                resident += 1;
            }
        }
        assert!(resident > 0, "no range of a file just written was resident");

        // Longer than the limit, and past the end of the file: the blocking
        // read's to do and to report.
        assert_eq!(
            read_resident(&file, 0, RESIDENT_READ_MAX_BYTES as u64 + 1).await,
            None
        );
        assert_eq!(
            read_resident(&file, bytes.len() as u64 - 100, 4_096).await,
            None
        );

        drop_cached_pages(&file, 4 * 4_096, 4 * 4_096);
        if let Some(read) = read_resident(&file, 0, RESIDENT_READ_MAX_BYTES as u64).await {
            assert_eq!(read, bytes[..RESIDENT_READ_MAX_BYTES]);
        }
    }

    // A range that ends past the largest file offset is refused before the
    // kernel sees it. The kernel's own refusal reads as a kernel without
    // page-cache-only reads, which turns them off for the whole process.
    #[cfg(target_os = "linux")]
    #[tokio::test]
    async fn a_range_past_the_largest_offset_leaves_cached_reads_on() {
        let (_directory, file) = persistent_file(&patterned(4_096)).await;
        if !cached_reads_are_supported(&file) {
            return;
        }

        assert!(read_cached_chunk(&file, i64::MAX as u64 - 10, 100).is_err());
        assert!(read_cached_chunk(&file, u64::MAX - 10, 100).is_err());
        assert!(
            read_cached_chunk(&file, 0, 1).is_ok(),
            "a resident byte is still read from the page cache"
        );
    }

    // A batch read copies many small resident blobs with nothing else to
    // await in between.
    #[cfg(target_os = "linux")]
    #[tokio::test]
    async fn resident_reads_yield_to_other_tasks() {
        const BLOB_BYTES: usize = 4 * 1_024;
        let bytes = patterned(8 * CACHED_READ_YIELD_BYTES);
        let (_directory, file) = persistent_file(&bytes).await;
        if !cached_reads_are_supported(&file) {
            return;
        }

        let turns = turns_of_another_task_during(async {
            for offset in (0..bytes.len()).step_by(BLOB_BYTES) {
                if let Some(read) = read_resident(&file, offset as u64, BLOB_BYTES as u64).await {
                    assert_eq!(read, bytes[offset..offset + BLOB_BYTES]);
                }
            }
        })
        .await;

        // One turn per budget, less the one the last budget does not need.
        assert!(
            turns >= 7,
            "reading {} bytes let the other task run only {turns} times",
            bytes.len()
        );
    }

    // A request reads its blobs through several futures at once, and a task
    // polls all of them before it returns to the scheduler. They share the
    // task's budget: a budget each would let one poll copy sixteen of them.
    #[cfg(target_os = "linux")]
    #[tokio::test]
    async fn concurrent_reads_of_one_task_share_its_budget() {
        use futures_util::StreamExt as _;

        const CONCURRENCY: usize = 16;
        const BLOB_BYTES: usize = RESIDENT_READ_MAX_BYTES;
        const BLOBS: usize = 16 * CACHED_READ_YIELD_BYTES / BLOB_BYTES;
        let bytes = patterned(BLOBS * BLOB_BYTES);
        let (_directory, file) = persistent_file(&bytes).await;
        if !cached_reads_are_supported(&file) {
            return;
        }

        let turns = turns_of_another_task_during(async {
            let reads: Vec<_> = futures_util::stream::iter(0..BLOBS)
                .map(|blob| {
                    let file = file.clone();
                    async move {
                        let offset = blob * BLOB_BYTES;
                        read_resident(&file, offset as u64, BLOB_BYTES as u64)
                            .await
                            .map(|read| (offset, read))
                    }
                })
                .buffered(CONCURRENCY)
                .collect()
                .await;
            for (offset, read) in reads.into_iter().flatten() {
                assert_eq!(read, bytes[offset..offset + BLOB_BYTES]);
            }
        })
        .await;

        assert!(
            turns >= 15,
            "reading sixteen budgets let the other task run only {turns} times"
        );
    }

    /// Whether the read is admitted when first polled, which one that has to
    /// yield first is not.
    #[cfg(target_os = "linux")]
    async fn admitted_without_yielding(file: &PersistentFile, offset: usize) -> bool {
        let mut read = std::pin::pin!(read_resident(
            file,
            offset as u64,
            RESIDENT_READ_MAX_BYTES as u64
        ));
        std::future::poll_fn(|cx| Poll::Ready(read.as_mut().poll(cx).is_ready())).await
    }

    // The budget is a task's: what the task before it copied on the thread
    // does not count against it, and what its own readers copied does.
    #[cfg(target_os = "linux")]
    #[tokio::test]
    async fn a_task_yields_for_its_own_cached_bytes_only() {
        const READS_PER_TURN: usize = CACHED_READ_YIELD_BYTES / RESIDENT_READ_MAX_BYTES;
        let (_directory, file) = persistent_file(&patterned(RESIDENT_READ_MAX_BYTES)).await;
        if !cached_reads_are_supported(&file) {
            return;
        }

        for _ in 0..2 {
            let file = file.clone();
            let admitted = tokio::spawn(async move {
                let mut admitted = Vec::new();
                for _ in 0..READS_PER_TURN {
                    admitted.push(admitted_without_yielding(&file, 0).await);
                }
                admitted
            })
            .await
            .unwrap();
            assert_eq!(
                admitted, [true; READS_PER_TURN],
                "each task reads a budget of its own before it yields"
            );
        }

        let over_budget = tokio::spawn(async move {
            for _ in 0..READS_PER_TURN {
                admitted_without_yielding(&file, 0).await;
            }
            admitted_without_yielding(&file, 0).await
        })
        .await
        .unwrap();
        assert!(!over_budget, "the read past the task's budget yields first");
    }

    // On a multi-threaded runtime tasks move between workers in the middle
    // of a read. Whatever a task finds on the thread it resumes on, every
    // read is admitted in the end and returns its own range.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn concurrent_tasks_finish_their_reads_on_any_worker() {
        use futures_util::StreamExt as _;

        const BLOBS: usize = 32;
        let bytes = Arc::new(patterned(BLOBS * READ_CHUNK_BYTES));
        let (_directory, file) = persistent_file(&bytes).await;

        let mut tasks = tokio::task::JoinSet::new();
        for task in 0..16 {
            let (file, bytes) = (file.clone(), bytes.clone());
            tasks.spawn(async move {
                let reads: Vec<_> = futures_util::stream::iter(0..BLOBS)
                    .map(|blob| {
                        let file = file.clone();
                        async move {
                            let offset = (blob + task) % BLOBS * READ_CHUNK_BYTES;
                            let mut reader =
                                SegmentReader::new(file, offset as u64, READ_CHUNK_BYTES as u64);
                            (offset, reader.read_chunk_owned(READ_CHUNK_BYTES).await)
                        }
                    })
                    .buffered(8)
                    .collect()
                    .await;
                for (offset, read) in reads {
                    assert_eq!(read.unwrap(), bytes[offset..offset + READ_CHUNK_BYTES]);
                }
            });
        }
        tokio::time::timeout(std::time::Duration::from_secs(60), async {
            while let Some(task) = tasks.join_next().await {
                task.unwrap();
            }
        })
        .await
        .expect("every task finishes its reads");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn owned_reads_report_a_file_shorter_than_their_range() {
        let bytes = patterned(READ_CHUNK_BYTES + 100);
        let (_directory, file) = persistent_file(&bytes).await;
        let mut reader = SegmentReader::new(file, 0, bytes.len() as u64 + 4_096);

        let first = reader.read_chunk_owned(READ_CHUNK_BYTES).await.unwrap();
        assert_eq!(first, bytes[..READ_CHUNK_BYTES]);
        // The rest of the file is shorter than the chunk asked for: it comes
        // back as what the file holds, never padded to the requested length.
        let tail = reader.read_chunk_owned(READ_CHUNK_BYTES).await.unwrap();
        assert_eq!(tail, bytes[READ_CHUNK_BYTES..]);
        let error = reader
            .read_chunk_owned(READ_CHUNK_BYTES)
            .await
            .expect_err("a range past the end of the file is a truncated segment");
        assert_eq!(error.kind(), io::ErrorKind::UnexpectedEof);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 16)]
    #[ignore = "performance benchmark run manually"]
    async fn segment_reader_blocking_dispatch_benchmark() {
        const STREAM_COUNT: usize = 32;
        const CHUNKS_PER_STREAM: usize = 64;
        const CHUNK_BYTES: usize = 512 * 1_024;
        const WIRE_BYTES_PER_SECOND: u64 = 3_000_000_000 / 8;

        async fn measure_paced(
            file: Option<Arc<std::fs::File>>,
            start_at: tokio::time::Instant,
            stream_interval: Duration,
        ) -> Vec<Duration> {
            let mut tasks = Vec::with_capacity(STREAM_COUNT);
            for stream_index in 0..STREAM_COUNT {
                let file = file.clone();
                tasks.push(tokio::spawn(async move {
                    let phase = stream_interval.mul_f64(stream_index as f64 / STREAM_COUNT as f64);
                    let mut deadline = start_at + phase;
                    let mut samples = Vec::with_capacity(CHUNKS_PER_STREAM);
                    for chunk_index in 0..CHUNKS_PER_STREAM {
                        tokio::time::sleep_until(deadline).await;
                        let started_at = std::time::Instant::now();
                        if let Some(file) = file.as_ref() {
                            let file = file.clone();
                            let offset = (chunk_index * CHUNK_BYTES) as u64;
                            let bytes = tokio::task::spawn_blocking(move || {
                                read_chunk_from_file(file.as_ref(), offset, CHUNK_BYTES)
                            })
                            .await
                            .expect("join benchmark file read")
                            .expect("benchmark file read");
                            assert_eq!(bytes.len(), CHUNK_BYTES);
                            std::hint::black_box(bytes.as_ptr());
                        } else {
                            tokio::task::spawn_blocking(|| std::hint::black_box(()))
                                .await
                                .expect("join benchmark dispatch");
                        }
                        samples.push(started_at.elapsed());
                        deadline += stream_interval;
                    }
                    samples
                }));
            }

            let mut samples = Vec::with_capacity(STREAM_COUNT * CHUNKS_PER_STREAM);
            for task in tasks {
                samples.extend(task.await.expect("join benchmark stream"));
            }
            samples.sort_unstable();
            samples
        }

        fn percentile(samples: &[Duration], percentile: f64) -> Duration {
            let index = ((samples.len() - 1) as f64 * percentile).ceil() as usize;
            samples[index]
        }

        let stream_interval = Duration::from_secs_f64(
            (CHUNK_BYTES * STREAM_COUNT) as f64 / WIRE_BYTES_PER_SECOND as f64,
        );
        let wire_chunk_budget =
            Duration::from_secs_f64(CHUNK_BYTES as f64 / WIRE_BYTES_PER_SECOND as f64);

        let file = Arc::new(tempfile::tempfile().expect("create sparse benchmark file"));
        file.set_len((CHUNKS_PER_STREAM * CHUNK_BYTES) as u64)
            .expect("size sparse benchmark file");
        let warm =
            read_chunk_from_file(file.as_ref(), 0, CHUNK_BYTES).expect("warm benchmark file");
        assert_eq!(warm.len(), CHUNK_BYTES);
        let mut warm_tasks = Vec::with_capacity(STREAM_COUNT);
        for _ in 0..STREAM_COUNT {
            warm_tasks.push(tokio::task::spawn_blocking(|| ()));
        }
        for task in warm_tasks {
            task.await.expect("warm blocking pool");
        }

        let dispatch = measure_paced(
            None,
            tokio::time::Instant::now() + Duration::from_millis(100),
            stream_interval,
        )
        .await;
        let reads = measure_paced(
            Some(file),
            tokio::time::Instant::now() + Duration::from_millis(100),
            stream_interval,
        )
        .await;

        let dispatch_p50 = percentile(&dispatch, 0.50);
        let dispatch_p95 = percentile(&dispatch, 0.95);
        let dispatch_p99 = percentile(&dispatch, 0.99);
        let read_p50 = percentile(&reads, 0.50);
        let read_p95 = percentile(&reads, 0.95);
        let read_p99 = percentile(&reads, 0.99);
        let dispatch_share = dispatch_p95.as_secs_f64() / wire_chunk_budget.as_secs_f64() * 100.0;

        println!(
            "blocking dispatch benchmark: streams={STREAM_COUNT} chunks_per_stream={CHUNKS_PER_STREAM} chunk_bytes={CHUNK_BYTES} wire_chunk_budget_us={:.3} dispatch_p50_us={:.3} dispatch_p95_us={:.3} dispatch_p99_us={:.3} dispatch_p95_percent={dispatch_share:.3} read_p50_us={:.3} read_p95_us={:.3} read_p99_us={:.3}",
            wire_chunk_budget.as_secs_f64() * 1_000_000.0,
            dispatch_p50.as_secs_f64() * 1_000_000.0,
            dispatch_p95.as_secs_f64() * 1_000_000.0,
            dispatch_p99.as_secs_f64() * 1_000_000.0,
            read_p50.as_secs_f64() * 1_000_000.0,
            read_p95.as_secs_f64() * 1_000_000.0,
            read_p99.as_secs_f64() * 1_000_000.0,
        );
    }

    #[test]
    #[ignore = "performance benchmark run manually"]
    fn segment_reader_uninitialized_chunk_benchmark() {
        const SAMPLE_BYTES: u64 = 512 * 1_024 * 1_024;
        const CHUNK_BYTES: usize = 512 * 1_024;
        const SAMPLE_COUNT: usize = 10;

        fn initialized_read(
            file: &std::fs::File,
            offset: u64,
            len: usize,
        ) -> Result<Vec<u8>, String> {
            let mut bytes = vec![0; len];
            let read = file
                .read_at(&mut bytes, offset)
                .map_err(|error| format!("failed to read benchmark chunk: {error}"))?;
            bytes.truncate(read);
            Ok(bytes)
        }

        fn measure(file: &std::fs::File, uninitialized: bool) -> Duration {
            let started_at = std::time::Instant::now();
            let mut offset = 0_u64;
            while offset < SAMPLE_BYTES {
                let len = usize::try_from((SAMPLE_BYTES - offset).min(CHUNK_BYTES as u64))
                    .expect("benchmark chunk length fits usize");
                let bytes = if uninitialized {
                    read_chunk_from_file(file, offset, len)
                } else {
                    initialized_read(file, offset, len)
                }
                .expect("benchmark chunk read");
                assert_eq!(bytes.len(), len);
                std::hint::black_box(bytes.as_ptr());
                offset += bytes.len() as u64;
            }
            started_at.elapsed()
        }

        let file = tempfile::tempfile().expect("create sparse benchmark file");
        file.set_len(SAMPLE_BYTES)
            .expect("size sparse benchmark file");
        let mut speedups = Vec::with_capacity(SAMPLE_COUNT - 1);
        let mut baseline_throughputs = Vec::with_capacity(SAMPLE_COUNT - 1);
        let mut candidate_throughputs = Vec::with_capacity(SAMPLE_COUNT - 1);
        for sample in 0..SAMPLE_COUNT {
            let (baseline_elapsed, candidate_elapsed) = if sample % 2 == 0 {
                (measure(&file, false), measure(&file, true))
            } else {
                let candidate_elapsed = measure(&file, true);
                let baseline_elapsed = measure(&file, false);
                (baseline_elapsed, candidate_elapsed)
            };
            if sample > 0 {
                let mebibytes = SAMPLE_BYTES as f64 / (1_024.0 * 1_024.0);
                baseline_throughputs.push(mebibytes / baseline_elapsed.as_secs_f64());
                candidate_throughputs.push(mebibytes / candidate_elapsed.as_secs_f64());
                speedups.push(baseline_elapsed.as_secs_f64() / candidate_elapsed.as_secs_f64());
            }
        }
        speedups.sort_by(f64::total_cmp);
        baseline_throughputs.sort_by(f64::total_cmp);
        candidate_throughputs.sort_by(f64::total_cmp);
        println!(
            "METRIC segment_read_uninitialized_speedup_ratio={:.6}",
            speedups[speedups.len() / 2]
        );
        println!(
            "METRIC baseline_mebibytes_per_second={:.3}",
            baseline_throughputs[baseline_throughputs.len() / 2]
        );
        println!(
            "METRIC candidate_mebibytes_per_second={:.3}",
            candidate_throughputs[candidate_throughputs.len() / 2]
        );
    }
}
