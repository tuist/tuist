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

//! TLS on the HTTP port (`[http.tls]`), beside plaintext or instead of it.
//!
//! Each connection is told apart by its first byte: a TLS ClientHello starts a
//! handshake record (0x16), an HTTP request starts with a method's letter. So
//! `prefer` serves both on one port, and clients move to `https://` one by one
//! with no new port, Service or policy; `require` closes plaintext connections.

use std::future::Future;
use std::io;
use std::net::SocketAddr;
use std::pin::Pin;
use std::sync::Arc;
use std::task::{Context, Poll};
use std::time::Duration;

use axum::serve::Listener;
use common_telemetry::{debug, error};
use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{OwnedSemaphorePermit, Semaphore, mpsc};
use tokio::time::Sleep;
use tokio_rustls::TlsAcceptor;
use tokio_rustls::server::TlsStream;

use crate::http::bounded_listener::DEFAULT_IDLE_READ_TIMEOUT;
use crate::tls::ReloadableTlsServerConfig;

/// The content type of a TLS record that carries a handshake message.
const TLS_HANDSHAKE_RECORD: u8 = 0x16;
/// How long a connection has to send its first byte and finish the handshake.
/// Handshakes run off the accept loop, so a slow client delays only itself.
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);

enum MaybeTlsInner {
    Plain(TcpStream),
    Tls(Box<TlsStream<TcpStream>>),
}

/// A connection as the HTTP server reads it, plaintext or after the handshake.
pub struct MaybeTlsStream {
    inner: MaybeTlsInner,
    _permit: Option<OwnedSemaphorePermit>,
    idle_deadline: Option<Pin<Box<Sleep>>>,
}

impl AsyncRead for MaybeTlsStream {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        let this = self.get_mut();
        let res = match &mut this.inner {
            MaybeTlsInner::Plain(stream) => Pin::new(stream).poll_read(cx, buf),
            MaybeTlsInner::Tls(stream) => Pin::new(&mut **stream).poll_read(cx, buf),
        };
        match res {
            Poll::Ready(Ok(())) => {
                this.idle_deadline = None;
                Poll::Ready(Ok(()))
            }
            Poll::Ready(Err(e)) => Poll::Ready(Err(e)),
            Poll::Pending => {
                if this._permit.is_some() {
                    let sleep = this.idle_deadline.get_or_insert_with(|| {
                        Box::pin(tokio::time::sleep(DEFAULT_IDLE_READ_TIMEOUT))
                    });
                    if sleep.as_mut().poll(cx).is_ready() {
                        return Poll::Ready(Err(io::Error::new(
                            io::ErrorKind::TimedOut,
                            "HTTP connection idle timeout",
                        )));
                    }
                }
                Poll::Pending
            }
        }
    }
}

impl AsyncWrite for MaybeTlsStream {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        let this = self.get_mut();
        let res = match &mut this.inner {
            MaybeTlsInner::Plain(stream) => Pin::new(stream).poll_write(cx, buf),
            MaybeTlsInner::Tls(stream) => Pin::new(&mut **stream).poll_write(cx, buf),
        };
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
        let res = match &mut this.inner {
            MaybeTlsInner::Plain(stream) => Pin::new(stream).poll_write_vectored(cx, bufs),
            MaybeTlsInner::Tls(stream) => Pin::new(&mut **stream).poll_write_vectored(cx, bufs),
        };
        if matches!(res, Poll::Ready(Ok(n)) if n > 0) {
            this.idle_deadline = None;
        }
        res
    }

    fn is_write_vectored(&self) -> bool {
        match &self.inner {
            MaybeTlsInner::Plain(stream) => stream.is_write_vectored(),
            MaybeTlsInner::Tls(stream) => stream.is_write_vectored(),
        }
    }

    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        match &mut self.get_mut().inner {
            MaybeTlsInner::Plain(stream) => Pin::new(stream).poll_flush(cx),
            MaybeTlsInner::Tls(stream) => Pin::new(&mut **stream).poll_flush(cx),
        }
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        match &mut self.get_mut().inner {
            MaybeTlsInner::Plain(stream) => Pin::new(stream).poll_shutdown(cx),
            MaybeTlsInner::Tls(stream) => Pin::new(&mut **stream).poll_shutdown(cx),
        }
    }
}

/// Accepts on the HTTP port and hands the server connections that are ready
/// to read HTTP: plaintext ones as they are, TLS ones after their handshake.
pub struct MaybeTlsListener {
    ready: mpsc::Receiver<(MaybeTlsStream, SocketAddr)>,
    local_addr: SocketAddr,
}

impl MaybeTlsListener {
    /// `force_tls` closes plaintext connections (`require`); without it they
    /// are served as before (`prefer`). The certificate is read from `tls` for
    /// every handshake, so a reloaded one applies to new connections.
    pub fn new(
        listener: TcpListener,
        tls: Arc<ReloadableTlsServerConfig>,
        force_tls: bool,
        connection_limiter: Option<Arc<Semaphore>>,
    ) -> io::Result<Self> {
        let local_addr = listener.local_addr()?;
        let (ready_tx, ready) = mpsc::channel(128);
        common_runtime::spawn_global(accept_loop(
            listener,
            tls,
            force_tls,
            connection_limiter,
            ready_tx,
        ));
        Ok(Self { ready, local_addr })
    }
}

impl Listener for MaybeTlsListener {
    type Io = MaybeTlsStream;
    type Addr = SocketAddr;

    async fn accept(&mut self) -> (Self::Io, Self::Addr) {
        match self.ready.recv().await {
            Some(connection) => connection,
            // The accept loop only stops once this listener is dropped.
            None => std::future::pending().await,
        }
    }

    fn local_addr(&self) -> io::Result<Self::Addr> {
        Ok(self.local_addr)
    }
}

async fn accept_loop(
    listener: TcpListener,
    tls: Arc<ReloadableTlsServerConfig>,
    force_tls: bool,
    connection_limiter: Option<Arc<Semaphore>>,
    ready: mpsc::Sender<(MaybeTlsStream, SocketAddr)>,
) {
    loop {
        let permit = if let Some(limiter) = &connection_limiter {
            tokio::select! {
                permit = limiter.clone().acquire_owned() => match permit {
                    Ok(permit) => Some(permit),
                    Err(_) => return,
                },
                _ = ready.closed() => return,
            }
        } else {
            None
        };
        let (stream, addr) = tokio::select! {
            accepted = listener.accept() => match accepted {
                Ok(accepted) => accepted,
                Err(e) => {
                    // Running out of file descriptors, as axum's own loop does.
                    error!(e; "Failed to accept an HTTP connection");
                    drop(permit);
                    tokio::time::sleep(Duration::from_secs(1)).await;
                    continue;
                }
            },
            // The server stopped and dropped its listener: free the port.
            _ = ready.closed() => return,
        };
        if let Err(e) = stream.set_nodelay(true) {
            error!(e; "Failed to set TCP_NODELAY on incoming connection");
        }
        let tls = tls.clone();
        let ready = ready.clone();
        common_runtime::spawn_global(async move {
            match tokio::time::timeout(HANDSHAKE_TIMEOUT, open(stream, &tls, force_tls)).await {
                Ok(Ok(Some(inner))) => {
                    let stream = MaybeTlsStream {
                        inner,
                        _permit: permit,
                        idle_deadline: None,
                    };
                    let _ = ready.send((stream, addr)).await;
                }
                Ok(Ok(None)) => {}
                Ok(Err(e)) => debug!("HTTP connection from {addr} failed before its request: {e}"),
                Err(_) => debug!("HTTP connection from {addr} timed out before its request"),
            }
        });
    }
}

/// The connection to serve, or `None` to close it: it ended before sending
/// anything, or it is plaintext and TLS is required.
async fn open(
    stream: TcpStream,
    tls: &ReloadableTlsServerConfig,
    force_tls: bool,
) -> io::Result<Option<MaybeTlsInner>> {
    let mut first = [0u8; 1];
    if stream.peek(&mut first).await? == 0 {
        return Ok(None);
    }
    if first[0] != TLS_HANDSHAKE_RECORD {
        return Ok((!force_tls).then_some(MaybeTlsInner::Plain(stream)));
    }
    let Some(config) = tls.get_config() else {
        return Ok(None);
    };
    let stream = TlsAcceptor::from(config).accept(stream).await?;
    Ok(Some(MaybeTlsInner::Tls(Box::new(stream))))
}
