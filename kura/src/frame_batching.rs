//! The socket under Kura's plaintext Linux HTTP/2 connections. The HTTP/2
//! library hands the socket one DATA frame per write and flushes after each;
//! this holds what one poll of the connection queues and writes it together.
//!
//! Bytes of a mapped segment pass through here without being looked at: a page
//! that cannot be read from disk kills the process that touches it, while the
//! kernel, touching it for a socket write, only fails the write. [`Payload`]
//! keeps the library from looking at them, and the failed write ends this one
//! connection.

use std::{
    collections::{BTreeMap, VecDeque},
    io::{self, IoSlice},
    pin::Pin,
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, Ordering},
    },
    task::{Context, Poll, ready},
};

use bytes::{Buf, Bytes, BytesMut};
use hyper::body::{Body, Frame, SizeHint};
use kura_core::segment::mapping::{MappedSource, is_resident, mapped_source};
use tokio::{
    io::{AsyncRead, AsyncWrite, ReadBuf},
    net::TcpStream,
};

/// Shorter slices are cheaper to copy than to write on their own.
const MIN_SHARED_BYTES: usize = 2048;
/// The most parts one write gathers.
const MAX_VECTORS: usize = 64;
/// The most bytes that may wait for the end of a poll before the socket has
/// to take some.
const QUEUE_BYTES: usize = 256 * 1024;
/// What [`Payload::chunk`] offers of a mapped slice at a time. The HTTP/2
/// library copies at most this many bytes of a DATA frame into the buffer
/// holding the frame's header, and a payload shorter than that whole.
const EDGE_BYTES: usize = 256;

/// Bytes to write by reference.
#[derive(Clone)]
struct Part {
    bytes: Bytes,
    mapped: bool,
}

#[derive(Default)]
struct ChunkIndex {
    /// By address, and a number that tells apart chunks at the same one: two
    /// streams may be sending the same mapped blob.
    chunks: BTreeMap<(usize, u64), Part>,
    next: u64,
    /// The longest chunk so far, which bounds how far before a slice the
    /// chunk it was cut from can start.
    longest: usize,
}

/// The response chunks the library is holding, so that a slice it writes can
/// be found again as the shared bytes it was cut from.
#[derive(Clone, Default)]
pub struct LiveChunks {
    index: Arc<Mutex<ChunkIndex>>,
    /// Set once bytes the library asked for could not be read. They hold
    /// zeros in their place, so nothing more may be written.
    failed: Arc<AtomicBool>,
}

impl LiveChunks {
    fn track(&self, bytes: Bytes) -> Payload {
        let source = mapped_source(&bytes);
        let mapped = source.is_some();
        let tracked = (mapped || bytes.len() >= MIN_SHARED_BYTES).then(|| {
            let mut index = self.index.lock().unwrap();
            let key = (bytes.as_ptr() as usize, index.next);
            index.next += 1;
            index.longest = index.longest.max(bytes.len());
            let bytes = bytes.clone();
            index.chunks.insert(key, Part { bytes, mapped });
            Tracked {
                index: self.index.clone(),
                key,
            }
        });
        Payload {
            bytes,
            mapped: source.map(|source| MappedPayload {
                source,
                edge: OnceLock::new(),
                failed: self.failed.clone(),
            }),
            _tracked: tracked,
        }
    }

    /// The shared bytes `slice` was cut from, unless copying it is both
    /// allowed and cheaper.
    fn find(&self, slice: &[u8]) -> Option<Part> {
        let start = slice.as_ptr() as usize;
        let index = self.index.lock().unwrap();
        index
            .chunks
            .range((start.saturating_sub(index.longest), 0)..=(start, u64::MAX))
            .rev()
            .map(|(_, chunk)| chunk)
            .find(|chunk| slice.as_ptr_range().end <= chunk.bytes.as_ptr_range().end)
            .filter(|chunk| chunk.mapped || slice.len() >= MIN_SHARED_BYTES)
            .map(|chunk| Part {
                bytes: chunk.bytes.slice_ref(slice),
                mapped: chunk.mapped,
            })
    }
}

/// Takes the chunk out of the index once the library is done with it.
struct Tracked {
    index: Arc<Mutex<ChunkIndex>>,
    key: (usize, u64),
}

impl Drop for Tracked {
    fn drop(&mut self) {
        // The bytes may be the last of a mapping, so they go unlocked.
        let _chunk = self.index.lock().unwrap().chunks.remove(&self.key);
    }
}

/// Runs `io` where it may wait for disk. The kernel can take a mapped page
/// back after it was found in the page cache, and reading it again must not
/// hold up the other connections of this worker.
fn wait_for_disk<T>(resident: bool, io: impl FnOnce() -> T) -> T {
    let multi_thread = || {
        tokio::runtime::Handle::try_current().is_ok_and(|runtime| {
            runtime.runtime_flavor() == tokio::runtime::RuntimeFlavor::MultiThread
        })
    };
    if !resident && multi_thread() {
        tokio::task::block_in_place(io)
    } else {
        io()
    }
}

/// A response chunk as the library holds it.
pub struct Payload {
    bytes: Bytes,
    mapped: Option<MappedPayload>,
    _tracked: Option<Tracked>,
}

struct MappedPayload {
    source: MappedSource,
    /// The next bytes, once something has asked to look at them.
    edge: OnceLock<Vec<u8>>,
    failed: Arc<AtomicBool>,
}

impl Buf for Payload {
    fn remaining(&self) -> usize {
        self.bytes.len()
    }

    /// For a reader. A mapped chunk's next bytes are read from the file.
    fn chunk(&self) -> &[u8] {
        let Some(mapped) = &self.mapped else {
            return &self.bytes;
        };
        mapped.edge.get_or_init(|| {
            let mut edge = vec![0; self.bytes.len().min(EDGE_BYTES)];
            let resident = is_resident(&self.bytes[..edge.len()]);
            if let Err(error) =
                wait_for_disk(resident, || mapped.source.read(&self.bytes, &mut edge))
            {
                tracing::error!("failed to read a mapped segment for a response: {error}");
                edge.fill(0);
                mapped.failed.store(true, Ordering::Release);
            }
            edge
        })
    }

    /// For the socket, which is always a [`BatchingStream`].
    fn chunks_vectored<'a>(&'a self, dst: &mut [IoSlice<'a>]) -> usize {
        if self.bytes.is_empty() || dst.is_empty() {
            return 0;
        }
        dst[0] = IoSlice::new(&self.bytes);
        1
    }

    fn advance(&mut self, count: usize) {
        self.bytes.advance(count);
        if let Some(mapped) = &mut self.mapped {
            mapped.edge.take();
        }
    }
}

/// A response body whose chunks are recorded as the library takes them.
pub struct TrackedBody {
    pub body: axum::body::Body,
    /// The chunks of a connection that writes in batches. `None` when it does
    /// not: it may then look at what it writes, as TLS does, so it gets an
    /// ordinary copy of any mapped bytes.
    pub chunks: Option<LiveChunks>,
}

impl Body for TrackedBody {
    type Data = Payload;
    type Error = axum::Error;

    fn poll_frame(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
    ) -> Poll<Option<Result<Frame<Payload>, axum::Error>>> {
        let Some(frame) = ready!(Pin::new(&mut self.body).poll_frame(cx)?) else {
            return Poll::Ready(None);
        };
        let frame = match frame.into_data() {
            Err(trailers) => trailers.map_data(|_| unreachable!("not a data frame")),
            Ok(bytes) => Frame::data(match &self.chunks {
                Some(chunks) => chunks.track(bytes),
                None => Payload {
                    bytes: unmapped(bytes).map_err(axum::Error::new)?,
                    mapped: None,
                    _tracked: None,
                },
            }),
        };
        Poll::Ready(Some(Ok(frame)))
    }

    fn is_end_stream(&self) -> bool {
        self.body.is_end_stream()
    }

    fn size_hint(&self) -> SizeHint {
        self.body.size_hint()
    }
}

/// `bytes` as ordinary memory.
fn unmapped(bytes: Bytes) -> io::Result<Bytes> {
    let Some(source) = mapped_source(&bytes) else {
        return Ok(bytes);
    };
    let mut copy = vec![0; bytes.len()];
    source.read(&bytes, &mut copy)?;
    Ok(copy.into())
}

struct Inner {
    stream: TcpStream,
    /// Whether the connection's writes are held back. Off until an HTTP/2
    /// request arrives, so that HTTP/1 reaches the socket as it always did.
    batching: bool,
    parts: VecDeque<Part>,
    /// Bytes after the last part, still growing.
    tail: BytesMut,
    queued: usize,
}

#[derive(Clone)]
pub struct BatchingStream {
    inner: Arc<Mutex<Inner>>,
    pub chunks: LiveChunks,
}

impl BatchingStream {
    pub fn new(stream: TcpStream) -> Self {
        Self {
            inner: Arc::new(Mutex::new(Inner {
                stream,
                batching: false,
                parts: VecDeque::new(),
                tail: BytesMut::new(),
                queued: 0,
            })),
            chunks: LiveChunks::default(),
        }
    }

    /// Starts holding this connection's writes back.
    pub fn enable(&self) {
        self.inner.lock().unwrap().batching = true;
    }

    /// Writes what the connection queued while it was polled. When the socket
    /// is full, `cx` is woken once it takes more. A write that failed is
    /// reported until the connection is dropped, and nothing more is written.
    pub fn end_turn(&self, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        self.drain(&mut self.inner.lock().unwrap(), cx)
    }

    fn drain(&self, inner: &mut Inner, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        if self.chunks.failed.load(Ordering::Acquire) {
            inner.discard();
            return Poll::Ready(Err(io::ErrorKind::BrokenPipe.into()));
        }
        let drained = ready!(inner.drain(cx));
        if let Err(error) = &drained {
            // What the kernel answers when it cannot read a page it was given.
            // Any other error is the peer's or the network's.
            #[cfg(unix)]
            if error.raw_os_error() == Some(libc::EFAULT) {
                tracing::error!("failed to read a mapped segment for a socket write: {error}");
            }
            #[cfg(not(unix))]
            let _ = error;
            // The bytes that failed are owed to the peer, so nothing can
            // follow them.
            self.chunks.failed.store(true, Ordering::Release);
            inner.discard();
        }
        Poll::Ready(drained)
    }
}

impl Inner {
    /// Lets go of what was queued.
    fn discard(&mut self) {
        self.parts.clear();
        self.tail.clear();
        self.queued = 0;
    }

    fn close_tail(&mut self) {
        if !self.tail.is_empty() {
            let bytes = self.tail.split().freeze();
            self.parts.push_back(Part {
                bytes,
                mapped: false,
            });
        }
    }

    fn drain(&mut self, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        self.close_tail();
        while !self.parts.is_empty() {
            let mut vectors = [IoSlice::new(&[]); MAX_VECTORS];
            let mut used = 0;
            let mut resident = true;
            for (vector, part) in vectors.iter_mut().zip(&self.parts) {
                *vector = IoSlice::new(&part.bytes);
                resident = resident && (!part.mapped || is_resident(&part.bytes));
                used += 1;
            }
            let stream = Pin::new(&mut self.stream);
            let mut written = ready!(wait_for_disk(resident, || {
                stream.poll_write_vectored(cx, &vectors[..used])
            }))?;
            if written == 0 {
                return Poll::Ready(Err(io::ErrorKind::WriteZero.into()));
            }
            self.queued -= written;
            while written > 0 {
                let part = &mut self
                    .parts
                    .front_mut()
                    .expect("written bytes were queued")
                    .bytes;
                if written < part.len() {
                    part.advance(written);
                    break;
                }
                written -= part.len();
                self.parts.pop_front();
            }
        }
        Poll::Ready(Ok(()))
    }
}

impl AsyncRead for BatchingStream {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        Pin::new(&mut self.inner.lock().unwrap().stream).poll_read(cx, buf)
    }
}

impl AsyncWrite for BatchingStream {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        self.poll_write_vectored(cx, &[IoSlice::new(buf)])
    }

    /// Takes the bytes into the queue, sharing a response chunk rather than
    /// copying it. As much as the queue has room for is taken; the rest is
    /// taken by a later call.
    fn poll_write_vectored(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        bufs: &[IoSlice<'_>],
    ) -> Poll<io::Result<usize>> {
        let mut inner = self.inner.lock().unwrap();
        if !inner.batching {
            return Pin::new(&mut inner.stream).poll_write_vectored(cx, bufs);
        }
        // Taken bytes are owed to the peer, so a full queue has to empty
        // before more are taken.
        if inner.queued >= QUEUE_BYTES
            || inner.parts.len() >= MAX_VECTORS
            || self.chunks.failed.load(Ordering::Acquire)
        {
            ready!(self.drain(&mut inner, cx))?;
        }
        let mut accepted = 0;
        for buf in bufs {
            let room = QUEUE_BYTES - inner.queued - accepted;
            if room == 0 || inner.parts.len() >= MAX_VECTORS {
                break;
            }
            let buf = &buf[..buf.len().min(room)];
            if buf.is_empty() {
                continue;
            }
            match self.chunks.find(buf) {
                Some(part) => {
                    inner.close_tail();
                    inner.parts.push_back(part);
                }
                None => inner.tail.extend_from_slice(buf),
            }
            accepted += buf.len();
        }
        inner.queued += accepted;
        Poll::Ready(Ok(accepted))
    }

    fn is_write_vectored(&self) -> bool {
        true
    }

    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        let mut inner = self.inner.lock().unwrap();
        if !inner.batching {
            return Pin::new(&mut inner.stream).poll_flush(cx);
        }
        // The library flushes after every DATA frame; `end_turn` writes.
        Poll::Ready(Ok(()))
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        let mut inner = self.inner.lock().unwrap();
        ready!(self.drain(&mut inner, cx))?;
        Pin::new(&mut inner.stream).poll_shutdown(cx)
    }
}

#[cfg(all(test, target_os = "linux"))]
mod tests {
    use std::{
        task::{Context, Poll, Waker},
        vec,
    };

    use tokio::{
        io::{AsyncReadExt, AsyncWriteExt},
        net::{TcpListener, TcpStream},
    };

    use super::*;

    /// A gathering stream and the socket at its other end.
    async fn connected_pair() -> (BatchingStream, TcpStream) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let peer = tokio::spawn(async move { listener.accept().await.unwrap().0 });
        let stream = TcpStream::connect(address).await.unwrap();
        (BatchingStream::new(stream), peer.await.unwrap())
    }

    #[tokio::test]
    async fn writes_wait_for_the_end_of_the_turn_and_keep_their_order() {
        let (mut stream, mut peer) = connected_pair().await;

        // Until the connection gathers its frames, a write reaches the socket.
        stream.write_all(b"settings").await.unwrap();
        let mut direct = [0_u8; 8];
        peer.read_exact(&mut direct).await.unwrap();
        assert_eq!(&direct, b"settings");

        stream.enable();
        let mut chunk = stream
            .chunks
            .track(Bytes::from(vec![0x5A; MIN_SHARED_BYTES]));
        // What the library writes for one frame: the header and the first
        // bytes of the payload together, then the rest of the payload.
        let first = &chunk.chunk()[..300];
        let written = stream
            .write_vectored(&[IoSlice::new(b"header"), IoSlice::new(first)])
            .await
            .unwrap();
        assert_eq!(written, b"header".len() + 300);
        chunk.advance(300);
        let mut vectors = [IoSlice::new(&[]); 1];
        let count = chunk.chunks_vectored(&mut vectors);
        let written = stream.write_vectored(&vectors[..count]).await.unwrap();
        assert_eq!(written, MIN_SHARED_BYTES - 300);

        // Nothing has reached the socket, and it does when the turn ends.
        let mut nothing = [0_u8; 1];
        assert!(matches!(
            peer.try_read(&mut nothing),
            Err(error) if error.kind() == io::ErrorKind::WouldBlock
        ));
        std::future::poll_fn(|cx| stream.end_turn(cx))
            .await
            .unwrap();
        let mut expected = b"header".to_vec();
        expected.extend(vec![0x5A; MIN_SHARED_BYTES]);
        let mut received = vec![0_u8; expected.len()];
        peer.read_exact(&mut received).await.unwrap();
        assert_eq!(received, expected);
    }

    // Two streams may send overlapping ranges of one blob, and one may end
    // before the other: each slice is still found in a chunk that has it all.
    #[test]
    fn a_slice_is_found_in_any_chunk_that_holds_all_of_it() {
        let chunks = LiveChunks::default();
        let blob = Bytes::from(vec![7; 100_000]);
        let whole = chunks.track(blob.clone());
        let same = chunks.track(blob.clone());
        let inner = chunks.track(blob.slice(10_000..20_000));
        let found = |range: std::ops::Range<usize>| {
            let slice = &blob[range];
            let part = chunks.find(slice)?;
            assert_eq!(part.bytes.as_ptr_range(), slice.as_ptr_range());
            Some(())
        };
        assert!(found(12_000..15_000).is_some());
        // Starts inside the inner chunk and ends after it.
        assert!(found(12_000..90_000).is_some());
        assert!(found(95_000..100_000).is_some());
        drop(whole);
        assert!(found(12_000..90_000).is_some());
        drop(same);
        assert!(found(12_000..90_000).is_none());
        assert!(found(12_000..20_000).is_some());
        drop(inner);
        assert!(found(12_000..20_000).is_none());
        assert!(chunks.index.lock().unwrap().chunks.is_empty());
    }

    // A socket that takes nothing leaves at most `QUEUE_BYTES` waiting, which
    // is written in order once it does.
    #[tokio::test]
    async fn a_full_queue_takes_no_more_until_the_socket_does() {
        let (mut stream, mut peer) = connected_pair().await;
        stream.enable();
        // Neither the pattern nor the chunk divides the queue, so a write is
        // cut short and a misplaced part shows.
        let data: Vec<u8> = (0..100_003).map(|index| (index % 251) as u8).collect();
        let chunk = stream.chunks.track(Bytes::from(data));
        let mut expected = Vec::new();
        let mut position = 0;
        let mut cx = Context::from_waker(Waker::noop());
        loop {
            let rest = &chunk.chunk()[position..];
            let written = match Pin::new(&mut stream).poll_write(&mut cx, rest) {
                Poll::Ready(written) => written.unwrap(),
                Poll::Pending => break,
            };
            expected.extend_from_slice(&rest[..written]);
            position = (position + written) % chunk.remaining();
            // Far more than the socket buffers of both ends hold.
            assert!(
                expected.len() < 256 * QUEUE_BYTES,
                "the socket took everything"
            );
        }
        let waiting = stream.inner.lock().unwrap().queued;
        assert!(waiting > 0 && waiting <= QUEUE_BYTES, "waiting: {waiting}");

        let flusher = {
            let stream = stream.clone();
            tokio::spawn(async move {
                std::future::poll_fn(|cx| stream.end_turn(cx))
                    .await
                    .unwrap();
            })
        };
        let mut received = vec![0_u8; expected.len()];
        peer.read_exact(&mut received).await.unwrap();
        flusher.await.unwrap();
        assert!(received == expected, "the bytes arrived out of order");
    }
}
