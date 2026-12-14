// Copyright 2026 Tuist GmbH
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

//! Caps concurrent HTTP connections on an [`axum::serve::Listener`] and bounds
//! how long a connection may sit idle without reading or writing.

use std::future::Future;
use std::io;
use std::pin::Pin;
use std::sync::Arc;
use std::task::{Context, Poll};
use std::time::Duration;

use axum::serve::Listener;
use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};
use tokio::sync::{OwnedSemaphorePermit, Semaphore};
use tokio::time::Sleep;

/// Maximum time a bounded HTTP connection may wait for the next read before
/// closing and releasing its permit. Prevents stalled pre-auth or idle
/// keep-alive sockets from pinning connection slots indefinitely.
pub(crate) const DEFAULT_IDLE_READ_TIMEOUT: Duration = Duration::from_secs(60);

/// An I/O stream holding a connection permit until the connection closes,
/// with an idle read deadline so stalled peers release their permits.
pub struct BoundedIo<T> {
    inner: T,
    _permit: OwnedSemaphorePermit,
    idle_timeout: Duration,
    idle_deadline: Option<Pin<Box<Sleep>>>,
}

impl<T> BoundedIo<T> {
    pub fn new(inner: T, permit: OwnedSemaphorePermit, idle_timeout: Duration) -> Self {
        Self {
            inner,
            _permit: permit,
            idle_timeout,
            idle_deadline: None,
        }
    }
}

impl<T: AsyncRead + Unpin> AsyncRead for BoundedIo<T> {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        let this = self.get_mut();
        match Pin::new(&mut this.inner).poll_read(cx, buf) {
            Poll::Ready(Ok(())) => {
                this.idle_deadline = None;
                Poll::Ready(Ok(()))
            }
            Poll::Ready(Err(e)) => Poll::Ready(Err(e)),
            Poll::Pending => {
                let sleep = this
                    .idle_deadline
                    .get_or_insert_with(|| Box::pin(tokio::time::sleep(this.idle_timeout)));
                if sleep.as_mut().poll(cx).is_ready() {
                    return Poll::Ready(Err(io::Error::new(
                        io::ErrorKind::TimedOut,
                        "HTTP connection idle timeout",
                    )));
                }
                Poll::Pending
            }
        }
    }
}

impl<T: AsyncWrite + Unpin> AsyncWrite for BoundedIo<T> {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        let this = self.get_mut();
        let res = Pin::new(&mut this.inner).poll_write(cx, buf);
        if matches!(res, Poll::Ready(Ok(n)) if n > 0) {
            this.idle_deadline = None;
        }
        res
    }

    fn poll_write_vectored(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        bufs: &[io::IoSlice<'_>],
    ) -> Poll<io::Result<usize>> {
        let this = self.get_mut();
        let res = Pin::new(&mut this.inner).poll_write_vectored(cx, bufs);
        if matches!(res, Poll::Ready(Ok(n)) if n > 0) {
            this.idle_deadline = None;
        }
        res
    }

    fn is_write_vectored(&self) -> bool {
        self.inner.is_write_vectored()
    }

    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.get_mut().inner).poll_flush(cx)
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.get_mut().inner).poll_shutdown(cx)
    }
}

/// Wraps a [`Listener`] so at most as many connections as permits in `semaphore`
/// are accepted and open at once.
pub struct BoundedListener<L> {
    inner: L,
    semaphore: Arc<Semaphore>,
    idle_timeout: Duration,
}

impl<L> BoundedListener<L> {
    pub fn new(inner: L, semaphore: Arc<Semaphore>) -> Self {
        Self::with_idle_timeout(inner, semaphore, DEFAULT_IDLE_READ_TIMEOUT)
    }

    pub fn with_idle_timeout(inner: L, semaphore: Arc<Semaphore>, idle_timeout: Duration) -> Self {
        Self {
            inner,
            semaphore,
            idle_timeout,
        }
    }
}

impl<L> Listener for BoundedListener<L>
where
    L: Listener,
    L::Io: Unpin,
{
    type Io = BoundedIo<L::Io>;
    type Addr = L::Addr;

    async fn accept(&mut self) -> (Self::Io, Self::Addr) {
        let permit = match self.semaphore.clone().acquire_owned().await {
            Ok(permit) => permit,
            Err(_) => return std::future::pending().await,
        };
        let (io, addr) = self.inner.accept().await;
        (BoundedIo::new(io, permit, self.idle_timeout), addr)
    }

    fn local_addr(&self) -> io::Result<Self::Addr> {
        self.inner.local_addr()
    }
}

#[cfg(test)]
mod tests {
    use tokio::io::AsyncReadExt;
    use tokio::net::{TcpListener, TcpStream};

    use super::*;

    #[tokio::test]
    async fn bounded_listener_blocks_accept_until_permit_released() {
        let tcp = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = tcp.local_addr().unwrap();
        let semaphore = Arc::new(Semaphore::new(1));
        let mut listener = BoundedListener::new(tcp, semaphore.clone());

        let _client1 = TcpStream::connect(addr).await.unwrap();
        let (conn1, _) = listener.accept().await;
        assert_eq!(semaphore.available_permits(), 0);

        let _client2 = TcpStream::connect(addr).await.unwrap();
        let blocked = tokio::time::timeout(Duration::from_millis(50), listener.accept()).await;
        assert!(
            blocked.is_err(),
            "accept must wait while at max_connections"
        );

        drop(conn1);
        assert_eq!(semaphore.available_permits(), 1);

        let (conn2, _) = tokio::time::timeout(Duration::from_millis(200), listener.accept())
            .await
            .expect("accept should resume once a connection drops");
        assert_eq!(semaphore.available_permits(), 0);
        drop(conn2);
        assert_eq!(semaphore.available_permits(), 1);
    }

    #[tokio::test]
    async fn bounded_io_times_out_stalled_reader() {
        let tcp = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = tcp.local_addr().unwrap();
        let semaphore = Arc::new(Semaphore::new(1));
        let mut listener =
            BoundedListener::with_idle_timeout(tcp, semaphore.clone(), Duration::from_millis(50));

        // Client connects and sends nothing (slowloris / stalled peer).
        let _client = TcpStream::connect(addr).await.unwrap();
        let (mut conn, _) = listener.accept().await;
        assert_eq!(semaphore.available_permits(), 0);

        let mut buf = [0u8; 16];
        let err = conn.read(&mut buf).await.unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::TimedOut);

        drop(conn);
        assert_eq!(semaphore.available_permits(), 1);
    }
}
