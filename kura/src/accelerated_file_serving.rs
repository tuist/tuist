use std::{
    borrow::Cow,
    collections::BTreeMap,
    io::Write,
    net::SocketAddr,
    sync::Arc,
    time::{Duration, Instant},
};

use axum::{
    Router,
    http::{Request, StatusCode},
};
use hyper::{body::Incoming, service::service_fn};
use hyper_util::{
    rt::{TokioExecutor, TokioIo},
    server::conn::auto::Builder as HttpBuilder,
};
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt},
    net::{TcpListener, TcpSocket, TcpStream},
    sync::{Semaphore, watch},
};
use tokio_rustls::TlsAcceptor;
use tower::ServiceExt;
use tracing::{Instrument, field, info};

use crate::{
    analytics::Analytics,
    artifact::{
        producer::ArtifactProducer,
        range::{RangeOutcome, RangeRequest, ServedRange, entity_tag, resolve_conditional_range},
    },
    auth::{AccessDecision, RequestContext as AuthRequestContext},
    config::{AcceleratedFileServingConfig, AcceleratedFileServingMode},
    constants::response_stream_chunk_bytes,
    memory::{MemoryController, ResponseStreamAdmissionPatience},
    request_observability::{
        REQUEST_ID_HEADER, RequestCompletion, RequestContext, RequestLogPolicy,
        log_request_completion, request_id, scope_request,
    },
    runtime::HttpTrafficClass,
    state::SharedState,
    store::AcceleratedArtifactFile,
    telemetry::{attach_parent_context_from_map, record_trace_context, trace_export_active},
    usage::Usage,
    utils::{blob_key, module_key},
};

#[cfg(target_os = "linux")]
use kura_core::segment::reader::range_is_cached;

#[cfg(target_os = "linux")]
mod file_range;

const MAX_HEADER_BYTES: usize = 16 * 1024;
const HEADER_TIMEOUT: Duration = Duration::from_secs(30);
// A connection on the hyper fallback path is recycled after this age: the
// server sends GOAWAY (stop opening new streams) and gives in-flight streams
// the grace period to finish before the connection is severed. Without
// recycling, long-lived Bazel/Buck2 channels pin to a demoted-but-alive
// NodePort primary indefinitely after failover. The grace is generous because
// a single ByteStream write of a large blob legitimately runs for minutes;
// idle streams are reclaimed much sooner by REAPI_WRITE_STALL_TIMEOUT. Drain
// (shutdown) triggers the same graceful path immediately.
const CONNECTION_MAX_AGE: Duration = Duration::from_secs(300);
const CONNECTION_MAX_AGE_GRACE: Duration = Duration::from_secs(900);
const IO_TIMEOUT: Duration = Duration::from_secs(120);
const KEEP_ALIVE_IDLE_TIMEOUT: Duration = Duration::from_secs(60);
const TLS_HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);
// The gateway's nginx opens one upstream connection per concurrent gRPC call,
// so a client's upload burst reaches a public listener as hundreds of
// simultaneous handshakes. At tokio's default backlog of 128 the kernel drops
// the excess SYNs (clients retry after a second) and then falls back to SYN
// cookies, resetting connections whose request bytes arrive before Kura
// accepts them: 502s at the gateway that Kura never sees. 1024 absorbs those
// bursts without the cookie fallback. It stays well below `net.core.somaxconn`
// because a queued connection keeps its first request window (about 64 KiB)
// in node kernel memory, outside the pod's limit, until Kura accepts it.
const PUBLIC_LISTEN_BACKLOG: u32 = 1024;
const NX_NAMESPACE_ID: &str = "nx";
const METRO_NAMESPACE_ID: &str = "metro";
const TENANT_SCOPE_NAMESPACE_ID: &str = "";

// Applies each listener's HTTP/1 + HTTP/2 settings to the fallback hyper
// builder that serves everything the sendfile fast path does not. Passed in per
// listener so the co-hosted HTTP+gRPC port can advertise the fixed gRPC-sized
// HTTP/2 windows (so co-hosted REAPI uploads are not throttled) while the plain
// public port keeps its own tuning.
type Http2BuilderConfig = fn(&mut HttpBuilder<TokioExecutor>);

pub(crate) fn bind_public_listener(address: SocketAddr) -> std::io::Result<TcpListener> {
    let socket = if address.is_ipv4() {
        TcpSocket::new_v4()?
    } else {
        TcpSocket::new_v6()?
    };
    socket.set_reuseaddr(true)?;
    socket.bind(address)?;
    socket.listen(PUBLIC_LISTEN_BACKLOG)
}

// The gateway gRPC port is reached only through the regional ingress, which
// does not drop upstream connections on its own, so a connection error there
// is Kura's to explain. The co-hosted port also serves clients that disconnect
// at will.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ConnectionErrorLog {
    Debug,
    Warn,
}

#[allow(clippy::too_many_arguments)]
pub async fn serve_public_http(
    listener: TcpListener,
    router: Router,
    state: SharedState,
    config: AcceleratedFileServingConfig,
    mut shutdown_rx: watch::Receiver<bool>,
    drain_rx: watch::Receiver<bool>,
    configure_http2: Http2BuilderConfig,
    connection_error_log: ConnectionErrorLog,
) -> Result<(), String> {
    let semaphore = Arc::new(Semaphore::new(config.max_concurrent));
    let address = listener
        .local_addr()
        .map_err(|error| format!("failed to read public HTTP listener address: {error}"))?;
    if config.enabled {
        info!(
            mode = config.mode.as_str(),
            max_concurrent = config.max_concurrent,
            chunk_bytes = config.chunk_bytes,
            "Kura public HTTP listener using accelerated artifact serving on {address}"
        );
    } else {
        info!("Kura public HTTP listener on {address} (accelerated artifact serving disabled)");
    }

    loop {
        tokio::select! {
            result = listener.accept() => {
                let (stream, peer) = match result {
                    Ok(stream) => stream,
                    Err(error) => {
                        tracing::warn!("public HTTP accept failed: {error}");
                        continue;
                    }
                };
                // Unary REAPI calls (FindMissingBlobs, GetActionResult) are
                // small and latency-bound; Nagle + delayed ACK stalls them.
                if let Err(error) = stream.set_nodelay(true) {
                    tracing::debug!("failed to set TCP_NODELAY: {error}");
                }
                let accepted_at = tokio::time::Instant::now();
                let router = router.clone();
                let state = state.clone();
                let connection_lease = state.runtime.public_connection();
                let retirement = connection_lease.retirement();
                let config = config.clone();
                let semaphore = semaphore.clone();
                let shutdown = connection_recycle_signal(&shutdown_rx, &drain_rx);
                tokio::spawn(
                    async move {
                        let _connection_lease = connection_lease;
                        if let Err(error) = serve_connection(stream, router, state, config, semaphore, configure_http2, accepted_at, shutdown, retirement).await {
                            log_connection_error(connection_error_log, address, peer, accepted_at.elapsed(), &error);
                        }
                    }
                    .in_current_span(),
                );
            }
            changed = shutdown_rx.changed() => {
                if changed.is_err() || *shutdown_rx.borrow() {
                    return Ok(());
                }
            }
        }
    }
}

#[allow(clippy::too_many_arguments)]
async fn serve_connection(
    mut stream: TcpStream,
    router: Router,
    state: SharedState,
    config: AcceleratedFileServingConfig,
    semaphore: Arc<Semaphore>,
    configure_http2: Http2BuilderConfig,
    accepted_at: tokio::time::Instant,
    mut shutdown: watch::Receiver<bool>,
    retirement: watch::Receiver<bool>,
) -> std::io::Result<()> {
    // With acceleration disabled every connection goes straight to the hyper
    // path, keeping the same nodelay/aging/drain semantics without peeking.
    if !config.enabled {
        return serve_hyper(
            stream,
            router,
            configure_http2,
            accepted_at,
            shutdown,
            retirement,
        )
        .await;
    }
    let mut header_buffer: Option<Vec<u8>> = None;
    loop {
        // Peek the first 4 bytes on the stack before allocating the 16 KiB
        // header buffer so h2c/gRPC (`PRI `) and non-GET connections go
        // straight to Hyper with zero buffer allocation.
        if header_buffer.is_none() {
            let mut prefix = [0_u8; 4];
            // A draining node hands even a silent connection to Hyper, which
            // owns closing it.
            let peeked = if state.runtime.is_draining() {
                0
            } else {
                tokio::select! {
                    result = tokio::time::timeout(
                        KEEP_ALIVE_IDLE_TIMEOUT,
                        stream.peek(&mut prefix),
                    ) => {
                        match result {
                            Ok(Ok(n)) => n,
                            Ok(Err(_)) | Err(_) => return Ok(()),
                        }
                    }
                    _ = shutdown.changed() => return Ok(()),
                }
            };
            if peeked == 0 || !b"GET ".starts_with(&prefix[..peeked]) {
                return serve_hyper(
                    stream,
                    router,
                    configure_http2,
                    accepted_at,
                    shutdown,
                    retirement,
                )
                .await;
            }
            header_buffer = Some(vec![0_u8; MAX_HEADER_BYTES]);
        }

        let buf = header_buffer
            .as_mut()
            .expect("header_buffer initialized before classify_route");

        // Bound the wait for the next request so idle keep-alive connections do
        // not pin a task and file descriptor forever, and close idle fast-path
        // connections promptly when the node drains.
        let classified = tokio::select! {
            classified = tokio::time::timeout(
                KEEP_ALIVE_IDLE_TIMEOUT,
                classify_route(&stream, &state, buf),
            ) => {
                match classified {
                    Ok(classified) => classified,
                    Err(_) => return Ok(()),
                }
            }
            _ = shutdown.changed() => return Ok(()),
        };

        // Match the route from a non-destructive peek before doing any access or
        // store work. Anything that is not an accelerable artifact GET, including
        // a pipelined follow-up on a reused connection, or anything that arrives
        // once the accelerator is at capacity, falls through to the normal
        // Axum/Hyper path before request bytes are consumed and without
        // re-evaluating access twice. The peek does not consume bytes, so Hyper
        // re-reads the request from the start.
        let Some((parsed, artifact)) = classified else {
            drop(header_buffer);
            return serve_hyper(
                stream,
                router,
                configure_http2,
                accepted_at,
                shutdown,
                retirement,
            )
            .await;
        };
        let keep_alive = request_wants_keep_alive(&parsed)
            && !state.runtime.retiring_connections()
            && !*retirement.borrow();
        let request_started_at = Instant::now();
        let Ok(permit) = semaphore.clone().try_acquire_owned() else {
            drop(header_buffer);
            return serve_hyper(
                stream,
                router,
                configure_http2,
                accepted_at,
                shutdown,
                retirement,
            )
            .await;
        };
        let request_id = request_id(parsed.request_id.as_deref());
        let tracing_active = trace_export_active();
        let request_span = if tracing_active {
            tracing::info_span!(
                "http.request",
                otel.name = %format!("GET {}", artifact.route),
                otel.kind = "server",
                http.request.method = "GET",
                http.request.id = %request_id,
                http.route = artifact.route,
                url.path = %artifact.path,
                http.response.status_code = field::Empty,
                otel.status_code = field::Empty,
                kura.response.serving_path = config.mode.as_str(),
                trace_id = field::Empty,
                span_id = field::Empty,
            )
        } else {
            tracing::Span::none()
        };
        if tracing_active {
            if let Some(trace_headers) = parsed.trace_headers.as_ref() {
                attach_parent_context_from_map(&request_span, trace_headers);
            }
            record_trace_context(&request_span);
        }
        let request_context = RequestContext::new(
            request_started_at,
            request_id,
            "GET",
            artifact.route,
            RequestLogPolicy {
                sample_rate: state.config.request_log_sample_rate,
                slow_request_threshold: Duration::from_millis(
                    state.config.slow_request_threshold_ms,
                ),
                warning_log_interval: Duration::from_millis(state.config.warning_log_interval_ms),
            },
            request_span.clone(),
        );
        // Enroll before asynchronous preparation, then recheck drain. Either
        // shutdown observes this guard, or we refuse to start producing usage
        // after it has observed zero inflight requests and checkpointed.
        let request_guard = state.start_http_request(HttpTrafficClass::Public);
        if state.runtime.is_draining() {
            drop(request_guard);
            drop(permit);
            drop(header_buffer);
            return serve_hyper(
                stream,
                router,
                configure_http2,
                accepted_at,
                shutdown,
                retirement,
            )
            .await;
        }
        let classified = scope_request(
            request_context.clone(),
            open_and_authorize(&state, parsed, artifact).instrument(request_span.clone()),
        )
        .await;
        match classified {
            ClassifiedRequest::Accelerate(candidate) => {
                let buf = header_buffer
                    .as_mut()
                    .expect("header_buffer initialized before consume_headers");
                consume_headers(&mut stream, candidate.header_len, buf).await?;
                let reuse = serve_accelerated(
                    stream,
                    &state,
                    &config,
                    candidate,
                    request_context,
                    keep_alive,
                )
                .await;
                drop(permit);
                match reuse? {
                    // Stop reusing the connection once the node is draining;
                    // the response just written completes the in-flight work.
                    Some(reused) if !*shutdown.borrow() => {
                        stream = reused;
                        continue;
                    }
                    _ => return Ok(()),
                }
            }
            ClassifiedRequest::Deny(denial) => {
                drop(permit);
                let buf = header_buffer
                    .as_mut()
                    .expect("header_buffer initialized before consume_headers");
                consume_headers(&mut stream, denial.header_len, buf).await?;
                // The JSON body from main, with this denial's own headers: a
                // 416 has to carry `Content-Range` so the client learns the
                // artifact's real length rather than guessing at a new range.
                let body = json_error_body(&denial.body);
                let mut headers = denial.headers;
                headers.insert(
                    REQUEST_ID_HEADER.to_owned(),
                    request_context.request_id().to_owned(),
                );
                let result = write_response(
                    &mut stream,
                    denial.status,
                    denial.reason,
                    JSON_CONTENT_TYPE,
                    &headers,
                    body.as_bytes(),
                )
                .await;
                let error_message = result.as_ref().err().map(ToString::to_string);
                state.metrics.record_http(
                    denial.route,
                    StatusCode::from_u16(denial.status)
                        .unwrap_or(StatusCode::INTERNAL_SERVER_ERROR),
                    Duration::ZERO,
                );
                let elapsed = request_context.started_at().elapsed();
                request_span.record("http.response.status_code", denial.status);
                log_request_completion(
                    &request_context,
                    RequestCompletion {
                        status: denial.status,
                        response_bytes: body.len() as u64,
                        time_to_first_byte: elapsed,
                        total_duration: elapsed,
                        serving_path: "accelerated_denial",
                        result: if result.is_ok() { "ok" } else { "error" },
                        error: error_message.as_deref(),
                    },
                );
                return result;
            }
            ClassifiedRequest::Fallback => {
                drop(permit);
                drop(request_guard);
                drop(header_buffer);
                return serve_hyper(
                    stream,
                    router,
                    configure_http2,
                    accepted_at,
                    shutdown,
                    retirement,
                )
                .await;
            }
        }
    }
}

fn request_wants_keep_alive(parsed: &ParsedRequest) -> bool {
    parsed.wants_keep_alive
}

// Which signal recycles a newly accepted connection. One open when the node
// starts draining is recycled then, so its client reconnects to a serving
// replica while this one refuses new work. One accepted during the drain,
// which a stale endpoint list still routes here, is kept until termination:
// recycling it on accept would fail the request it carries on a closed
// connection instead of answering it with a refusal the client retries.
fn connection_recycle_signal(
    termination: &watch::Receiver<bool>,
    drain: &watch::Receiver<bool>,
) -> watch::Receiver<bool> {
    if *drain.borrow() {
        termination.clone()
    } else {
        drain.clone()
    }
}

async fn serve_hyper<I>(
    stream: I,
    router: Router,
    configure_http2: Http2BuilderConfig,
    accepted_at: tokio::time::Instant,
    mut shutdown: watch::Receiver<bool>,
    retirement: watch::Receiver<bool>,
) -> std::io::Result<()>
where
    I: AsyncRead + AsyncWrite + Unpin + Send + 'static,
{
    let (protocol_tx, protocol) = watch::channel(None);
    let stream = PrefaceProbe {
        inner: stream,
        matched: 0,
        protocol: Some(protocol_tx),
    };
    let mut builder = HttpBuilder::new(TokioExecutor::new());
    configure_http2(&mut builder);
    let connection_retirement = crate::runtime::ConnectionRetirement(retirement.clone());
    let service = service_fn(move |mut request: Request<Incoming>| {
        let router = router.clone();
        request
            .extensions_mut()
            .insert(connection_retirement.clone());
        async move {
            router
                .oneshot(crate::utils::guard_incoming_request(request))
                .await
                .map_err(std::io::Error::other)
        }
    });
    let connection = builder.serve_connection(TokioIo::new(stream), service);
    let mut connection = std::pin::pin!(connection);

    // Serve until the connection ends on its own, ages out, the node starts
    // draining, or an HTTP/2 connection's cohort is retired. The others recycle
    // it gracefully: GOAWAY for HTTP/2 (gRPC channels finish in-flight streams
    // and reconnect elsewhere), keep-alive off for HTTP/1.
    if !*shutdown.borrow() {
        tokio::select! {
            result = connection.as_mut() => return result.map_err(std::io::Error::other),
            _ = tokio::time::sleep_until(accepted_at + CONNECTION_MAX_AGE) => {}
            _ = shutdown.changed() => {}
            _ = http2_retired(retirement, protocol) => {}
        }
    }
    connection.as_mut().graceful_shutdown();
    match tokio::time::timeout(CONNECTION_MAX_AGE_GRACE, connection).await {
        Ok(result) => result.map_err(std::io::Error::other),
        // Dropping the connection severs the streams still open on it.
        Err(_) => Err(std::io::Error::other(format!(
            "severed with streams still open {}s after graceful shutdown",
            CONNECTION_MAX_AGE_GRACE.as_secs()
        ))),
    }
}

// A retired HTTP/1 connection closes after its next response instead.
async fn http2_retired(
    mut retirement: watch::Receiver<bool>,
    mut protocol: watch::Receiver<Option<bool>>,
) {
    if retirement.wait_for(|retired| *retired).await.is_ok()
        && protocol
            .wait_for(Option::is_some)
            .await
            .is_ok_and(|protocol| *protocol == Some(true))
    {
        return;
    }
    std::future::pending().await
}

const HTTP2_PREFACE: &[u8] = b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n";

/// Reports whether the client opened with the HTTP/2 connection preface,
/// observed from the bytes hyper reads to choose a protocol.
struct PrefaceProbe<I> {
    inner: I,
    matched: usize,
    protocol: Option<watch::Sender<Option<bool>>>,
}

impl<I> PrefaceProbe<I> {
    fn observe(&mut self, read: &[u8]) {
        let Some(protocol) = &self.protocol else {
            return;
        };
        let decided = if read.is_empty() {
            Some(false)
        } else {
            let remaining = &HTTP2_PREFACE[self.matched..];
            let compared = read.len().min(remaining.len());
            if read[..compared] != remaining[..compared] {
                Some(false)
            } else {
                self.matched += compared;
                (self.matched == HTTP2_PREFACE.len()).then_some(true)
            }
        };
        if let Some(http2) = decided {
            protocol.send_replace(Some(http2));
            self.protocol = None;
        }
    }
}

impl<I: AsyncRead + Unpin> AsyncRead for PrefaceProbe<I> {
    fn poll_read(
        self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
        buf: &mut tokio::io::ReadBuf<'_>,
    ) -> std::task::Poll<std::io::Result<()>> {
        let this = self.get_mut();
        let before = buf.filled().len();
        let result = std::pin::Pin::new(&mut this.inner).poll_read(cx, buf);
        if matches!(result, std::task::Poll::Ready(Ok(()))) {
            this.observe(&buf.filled()[before..]);
        }
        result
    }
}

impl<I: AsyncWrite + Unpin> AsyncWrite for PrefaceProbe<I> {
    fn poll_write(
        self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
        buf: &[u8],
    ) -> std::task::Poll<std::io::Result<usize>> {
        std::pin::Pin::new(&mut self.get_mut().inner).poll_write(cx, buf)
    }

    fn poll_write_vectored(
        self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
        bufs: &[std::io::IoSlice<'_>],
    ) -> std::task::Poll<std::io::Result<usize>> {
        std::pin::Pin::new(&mut self.get_mut().inner).poll_write_vectored(cx, bufs)
    }

    fn is_write_vectored(&self) -> bool {
        self.inner.is_write_vectored()
    }

    fn poll_flush(
        self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
    ) -> std::task::Poll<std::io::Result<()>> {
        std::pin::Pin::new(&mut self.get_mut().inner).poll_flush(cx)
    }

    fn poll_shutdown(
        self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
    ) -> std::task::Poll<std::io::Result<()>> {
        std::pin::Pin::new(&mut self.get_mut().inner).poll_shutdown(cx)
    }
}

fn log_connection_error(
    log: ConnectionErrorLog,
    listener: std::net::SocketAddr,
    peer: std::net::SocketAddr,
    age: Duration,
    error: &std::io::Error,
) {
    let error = crate::analytics::error_cause_chain(error);
    let connection_age_ms = u64::try_from(age.as_millis()).unwrap_or(u64::MAX);
    match log {
        ConnectionErrorLog::Debug => tracing::debug!(
            %listener,
            %peer,
            connection_age_ms,
            "public HTTP connection failed: {error}"
        ),
        ConnectionErrorLog::Warn => tracing::warn!(
            %listener,
            %peer,
            connection_age_ms,
            "public HTTP connection failed: {error}"
        ),
    }
}

// The TLS twin of `serve_public_http`: same accept loop, same per-connection
// hyper serving (nodelay, connection aging, drain GOAWAY), with a rustls
// handshake in between. TLS is incompatible with the sendfile accelerator, so
// every connection takes the hyper path directly.
pub async fn serve_public_tls(
    listener: TcpListener,
    router: Router,
    tls_config: Arc<rustls::ServerConfig>,
    runtime: Arc<crate::runtime::RuntimeState>,
    mut shutdown_rx: watch::Receiver<bool>,
    drain_rx: watch::Receiver<bool>,
    configure_http2: Http2BuilderConfig,
) -> Result<(), String> {
    let acceptor = TlsAcceptor::from(tls_config);
    let address = listener
        .local_addr()
        .map_err(|error| format!("failed to read public HTTPS listener address: {error}"))?;
    info!("Kura public HTTPS listener on {address}");

    loop {
        tokio::select! {
            result = listener.accept() => {
                let (stream, _) = match result {
                    Ok(stream) => stream,
                    Err(error) => {
                        tracing::warn!("public HTTPS accept failed: {error}");
                        continue;
                    }
                };
                if let Err(error) = stream.set_nodelay(true) {
                    tracing::debug!("failed to set TCP_NODELAY: {error}");
                }
                let accepted_at = tokio::time::Instant::now();
                let acceptor = acceptor.clone();
                let connection_lease = runtime.public_connection();
                let retirement = connection_lease.retirement();
                let router = router.clone();
                let shutdown = connection_recycle_signal(&shutdown_rx, &drain_rx);
                tokio::spawn(
                    async move {
                        let _connection_lease = connection_lease;
                        let stream = match tokio::time::timeout(
                            TLS_HANDSHAKE_TIMEOUT,
                            acceptor.accept(stream),
                        )
                        .await
                        {
                            Ok(Ok(stream)) => stream,
                            Ok(Err(error)) => {
                                tracing::debug!("public TLS handshake failed: {error}");
                                return;
                            }
                            Err(_) => {
                                tracing::debug!("public TLS handshake timed out");
                                return;
                            }
                        };
                        if let Err(error) =
                            serve_hyper(stream, router, configure_http2, accepted_at, shutdown, retirement)
                                .await
                        {
                            tracing::debug!("public HTTPS connection failed: {error}");
                        }
                    }
                    .in_current_span(),
                );
            }
            changed = shutdown_rx.changed() => {
                if changed.is_err() || *shutdown_rx.borrow() {
                    return Ok(());
                }
            }
        }
    }
}

enum ClassifiedRequest {
    Accelerate(AcceleratedCandidate),
    Deny(Denial),
    Fallback,
}

struct Denial {
    header_len: usize,
    route: &'static str,
    status: u16,
    reason: &'static str,
    headers: BTreeMap<String, String>,
    body: String,
}

struct AcceleratedCandidate {
    header_len: usize,
    transfer: AcceleratedTransferMetadata,
    file: AcceleratedArtifactFile,
    range: ServedRange,
    /// Where the credential that authorized the request was issued.
    origin: Option<Arc<str>>,
}

struct AcceleratedTransferMetadata {
    producer: ArtifactProducer,
    namespace_id: String,
    analytics_key: Option<String>,
    route: &'static str,
}

impl From<ArtifactRequest> for AcceleratedTransferMetadata {
    fn from(artifact: ArtifactRequest) -> Self {
        Self {
            producer: artifact.producer,
            namespace_id: artifact.namespace_id,
            analytics_key: artifact.analytics_key,
            route: artifact.route,
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
struct ParsedRequest {
    method: Cow<'static, str>,
    target: String,
    version: u8,
    header_len: usize,
    authorization: Option<String>,
    request_id: Option<String>,
    range: Option<String>,
    if_range: Option<String>,
    accept_endpoint_redirect: bool,
    wants_keep_alive: bool,
    trace_headers: Option<BTreeMap<String, String>>,
}

#[derive(Debug, PartialEq, Eq)]
#[cfg_attr(test, derive(Clone))]
struct ArtifactRequest {
    producer: ArtifactProducer,
    tenant_id: String,
    namespace_id: String,
    key: String,
    analytics_key: Option<String>,
    artifact_hash: Option<String>,
    route: &'static str,
    path: String,
}

async fn classify_route(
    stream: &TcpStream,
    state: &SharedState,
    header_buffer: &mut [u8],
) -> Option<(ParsedRequest, ArtifactRequest)> {
    if !cfg!(target_os = "linux") || state.runtime.is_draining() {
        return None;
    }
    let parsed = match peek_request(stream, header_buffer).await {
        Ok(Some(parsed)) => parsed,
        Ok(None) => return None,
        Err(error) => {
            tracing::debug!("failed to classify request for acceleration: {error}");
            return None;
        }
    };
    if parsed.version != 1 || parsed.method != "GET" || parsed.accept_endpoint_redirect {
        return None;
    }
    let artifact = artifact_request(&parsed.target, &state.config.tenant_id)?;
    Some((parsed, artifact))
}

async fn open_and_authorize(
    state: &SharedState,
    parsed: ParsedRequest,
    artifact: ArtifactRequest,
) -> ClassifiedRequest {
    let lookup_span = if trace_export_active() {
        tracing::info_span!(
            "kura.store.manifest_lookup",
            kura.artifact.producer = artifact.producer.as_str(),
            kura.store.result = field::Empty,
        )
    } else {
        tracing::Span::none()
    };
    let manifest_result = state
        .store
        .fetch_artifact_for_serving(artifact.producer, &artifact.namespace_id, &artifact.key)
        .instrument(lookup_span.clone())
        .await;
    let manifest = match manifest_result {
        Ok(Some(manifest)) => {
            lookup_span.record("kura.store.result", "hit");
            manifest
        }
        Ok(None) => {
            lookup_span.record("kura.store.result", "miss");
            return ClassifiedRequest::Fallback;
        }
        Err(_) => {
            lookup_span.record("kura.store.result", "error");
            return ClassifiedRequest::Fallback;
        }
    };
    let open_span = if trace_export_active() {
        tracing::info_span!(
            "kura.store.artifact_open",
            kura.artifact.producer = artifact.producer.as_str(),
            kura.store.serving_path = "accelerated",
            kura.store.result = field::Empty,
        )
    } else {
        tracing::Span::none()
    };
    let file_result = state
        .store
        .open_accelerated_artifact_file(&manifest)
        .instrument(open_span.clone())
        .await;
    let file = match file_result {
        Ok(Some(file)) => {
            open_span.record("kura.store.result", "ok");
            file
        }
        Ok(None) => {
            open_span.record("kura.store.result", "missing");
            return ClassifiedRequest::Fallback;
        }
        Err(_) => {
            open_span.record("kura.store.result", "error");
            return ClassifiedRequest::Fallback;
        }
    };
    let mut origin = None;
    if let Some(auth) = state.auth.as_ref() {
        let mut fast_allowed = false;
        if !trace_export_active()
            && let Some(auth_str) = parsed.authorization.as_deref()
        {
            let identity = state.account_identity.load();
            let req_tenant = artifact.tenant_id.trim();
            let tenant_matches = !req_tenant.is_empty()
                && (req_tenant.eq_ignore_ascii_case(&identity.handle)
                    || req_tenant.eq_ignore_ascii_case(&state.config.tenant_id)
                    || identity
                        .aliases
                        .iter()
                        .any(|alias| req_tenant.eq_ignore_ascii_case(alias)));
            let namespace = if artifact.namespace_id.is_empty() {
                None
            } else {
                Some(artifact.namespace_id.as_str())
            };
            if tenant_matches
                && let Some(fast_origin) = auth.try_fast_allow_http(
                    auth_str,
                    &identity.handle,
                    namespace,
                    "GET",
                    "artifact.read",
                )
            {
                origin = fast_origin;
                fast_allowed = true;
            }
        }
        if !fast_allowed {
            let mut access_context = request_context(state, &parsed, &artifact);
            state.canonicalize_auth_context(&mut access_context);
            let access_span = if trace_export_active() {
                tracing::info_span!(
                    "kura.auth.access",
                    kura.auth.transport = "http",
                    kura.auth.route = artifact.route,
                    kura.auth.result = field::Empty,
                )
            } else {
                tracing::Span::none()
            };
            let access = auth
                .evaluate_access(&access_context)
                .instrument(access_span.clone())
                .await;
            match access {
                AccessDecision::Allow => {
                    access_span.record("kura.auth.result", "allow");
                    origin = access_context
                        .authorization
                        .as_deref()
                        .and_then(|authorization| auth.origin(authorization));
                }
                AccessDecision::Deny(deny) => {
                    access_span.record("kura.auth.result", "deny");
                    return ClassifiedRequest::Deny(Denial {
                        header_len: parsed.header_len,
                        route: artifact.route,
                        status: deny.status,
                        reason: reason_for_status(deny.status),
                        headers: BTreeMap::new(),
                        body: deny.message,
                    });
                }
            }
        }
    }

    // Resolved after access, so an unauthorized caller cannot learn an
    // artifact's size from a 416's `Content-Range`.
    let range = if parsed.range.is_none() {
        ServedRange::full(file.size)
    } else {
        let etag = entity_tag(file.version_ms, file.size);
        match resolve_conditional_range(
            RangeRequest::new(parsed.range.as_deref(), parsed.if_range.as_deref()),
            &etag,
            file.size,
        ) {
            RangeOutcome::Full => ServedRange::full(file.size),
            RangeOutcome::Partial(range) => range,
            RangeOutcome::Unsatisfiable => {
                // Counted here rather than in the Deny branch, which only knows
                // about HTTP and would report this plane's 416s as an
                // `kura_http_requests_total` entry with no matching artifact read.
                // This is the plane that carries plain-HTTP artifact GETs on Linux,
                // so leaving it out would hide the 416s most likely to happen.
                state
                    .metrics
                    .record_artifact_read(artifact.producer, "range_not_satisfiable", 0);
                return ClassifiedRequest::Deny(Denial {
                    header_len: parsed.header_len,
                    route: artifact.route,
                    status: 416,
                    reason: reason_for_status(416),
                    headers: BTreeMap::from([
                        ("accept-ranges".to_owned(), "bytes".to_owned()),
                        ("content-range".to_owned(), format!("bytes */{}", file.size)),
                    ]),
                    body: format!(
                        "Requested range is not satisfiable for a {}-byte artifact",
                        file.size
                    ),
                });
            }
        }
    };

    ClassifiedRequest::Accelerate(AcceleratedCandidate {
        header_len: parsed.header_len,
        transfer: artifact.into(),
        file,
        range,
        origin,
    })
}

async fn peek_request(
    stream: &TcpStream,
    header_buffer: &mut [u8],
) -> std::io::Result<Option<ParsedRequest>> {
    let started_at = Instant::now();
    loop {
        if started_at.elapsed() > HEADER_TIMEOUT {
            return Ok(None);
        }
        stream.readable().await?;
        let read = stream.peek(header_buffer).await?;
        if read == 0 {
            return Ok(None);
        }
        match parse_request(&header_buffer[..read]) {
            Ok(Some(request)) => return Ok(Some(request)),
            Ok(None) if read == header_buffer.len() => return Ok(None),
            Ok(None) => continue,
            Err(_) => return Ok(None),
        }
    }
}

fn parse_request(bytes: &[u8]) -> Result<Option<ParsedRequest>, httparse::Error> {
    let mut headers = [httparse::EMPTY_HEADER; 64];
    let mut request = httparse::Request::new(&mut headers);
    let status = request.parse(bytes)?;
    let header_len = match status {
        httparse::Status::Complete(header_len) => header_len,
        httparse::Status::Partial => return Ok(None),
    };
    let Some(method) = request.method else {
        return Ok(None);
    };
    let Some(target) = request.path else {
        return Ok(None);
    };
    let Some(version) = request.version else {
        return Ok(None);
    };

    let collect_trace_headers = trace_export_active();
    let mut trace_headers = collect_trace_headers.then(BTreeMap::new);
    let mut authorization: Option<String> = None;
    let mut seen_authorization = false;
    let mut request_id: Option<String> = None;
    let mut range: Option<String> = None;
    let mut if_range: Option<String> = None;
    let mut accept_endpoint_redirect = false;
    let mut connection_close = false;
    let mut has_transfer_encoding = false;
    let mut has_nonzero_content_length = false;

    for header in request
        .headers
        .iter()
        .filter(|header| !header.name.is_empty())
    {
        if header.name.eq_ignore_ascii_case("authorization") {
            let value = if seen_authorization {
                String::new()
            } else {
                std::str::from_utf8(header.value)
                    .unwrap_or_default()
                    .trim()
                    .to_owned()
            };
            seen_authorization = true;
            authorization = Some(value);
        } else if header.name.eq_ignore_ascii_case(REQUEST_ID_HEADER) {
            if let Ok(value) = std::str::from_utf8(header.value) {
                request_id = Some(value.trim().to_owned());
            }
        } else if header.name.eq_ignore_ascii_case("range") {
            if let Ok(value) = std::str::from_utf8(header.value) {
                range = Some(value.trim().to_owned());
            }
        } else if header.name.eq_ignore_ascii_case("if-range") {
            if let Ok(value) = std::str::from_utf8(header.value) {
                if_range = Some(value.trim().to_owned());
            }
        } else if header
            .name
            .eq_ignore_ascii_case("x-tuist-accept-endpoint-redirect")
        {
            if std::str::from_utf8(header.value).is_ok() {
                accept_endpoint_redirect = true;
            }
        } else if header.name.eq_ignore_ascii_case("connection") {
            if let Ok(value) = std::str::from_utf8(header.value) {
                connection_close = value
                    .split(',')
                    .any(|token| token.trim().eq_ignore_ascii_case("close"));
            }
        } else if header.name.eq_ignore_ascii_case("transfer-encoding") {
            if std::str::from_utf8(header.value).is_ok() {
                has_transfer_encoding = true;
            }
        } else if header.name.eq_ignore_ascii_case("content-length")
            && let Ok(value) = std::str::from_utf8(header.value)
        {
            has_nonzero_content_length = value.trim() != "0";
        }

        if let Some(map) = trace_headers.as_mut()
            && let Ok(value) = std::str::from_utf8(header.value)
        {
            map.insert(header.name.to_ascii_lowercase(), value.trim().to_owned());
        }
    }

    let method = if method == "GET" {
        Cow::Borrowed("GET")
    } else {
        Cow::Owned(method.to_owned())
    };
    let wants_keep_alive =
        !connection_close && !has_transfer_encoding && !has_nonzero_content_length;

    Ok(Some(ParsedRequest {
        method,
        target: target.to_owned(),
        version,
        header_len,
        authorization,
        request_id,
        range,
        if_range,
        accept_endpoint_redirect,
        wants_keep_alive,
        trace_headers,
    }))
}

async fn consume_headers(
    stream: &mut TcpStream,
    header_len: usize,
    header_buffer: &mut [u8],
) -> std::io::Result<()> {
    stream
        .read_exact(&mut header_buffer[..header_len])
        .await
        .map(|_| ())
}

async fn serve_accelerated(
    stream: TcpStream,
    state: &SharedState,
    config: &AcceleratedFileServingConfig,
    candidate: AcceleratedCandidate,
    request_context: Arc<RequestContext>,
    keep_alive: bool,
) -> std::io::Result<Option<TcpStream>> {
    let transfer_started_at = Instant::now();
    let AcceleratedCandidate {
        transfer,
        file,
        range,
        origin,
        ..
    } = candidate;
    let AcceleratedTransferMetadata {
        producer,
        namespace_id,
        analytics_key,
        route,
    } = transfer;
    // Accelerated requests are always for this node's tenant: cross-tenant
    // requests fall back to the Axum path during classification. Attribute
    // usage and analytics to the configured tenant so the numbers match the
    // Axum handlers, which key off the node tenant rather than the per-request
    // namespace tenant alias.
    let tenant_id = &state.config.tenant_id;
    let mode = config.mode;
    let chunk_bytes = config.chunk_bytes;
    let memory = state.memory.clone();
    let metrics = state.metrics.clone();
    // Sized from the bytes this response will actually send, not the whole
    // artifact: a resume asks for the tail it is missing and should reserve
    // only that, so it is admitted under a budget a full re-send would be
    // shed under.
    let response_stream_bytes = response_stream_chunk_bytes(range.length);
    let response_stream_permit = match memory
        .acquire_response_stream_memory(
            response_stream_bytes,
            "http",
            ResponseStreamAdmissionPatience::Blocking,
        )
        .await
    {
        Ok(permit) => permit,
        // Shedding for want of a response-stream permit is capacity
        // backpressure, not a fault: the node is healthy and the same request
        // succeeds once a permit frees. It is 429 so a 5xx on an artifact read
        // keeps meaning a real server fault (an unreachable auth backend, or a
        // transfer that failed for a reason other than the client going away).
        Err(_) => {
            let mut stream = stream;
            let headers = BTreeMap::from([
                (
                    "retry-after".to_owned(),
                    memory.response_stream_retry_after_seconds().to_string(),
                ),
                (
                    REQUEST_ID_HEADER.to_owned(),
                    request_context.request_id().to_owned(),
                ),
            ]);
            let body = json_error_body(
                "The server is limiting concurrent artifact response streams; retry shortly",
            );
            write_response(
                &mut stream,
                429,
                "Too Many Requests",
                JSON_CONTENT_TYPE,
                &headers,
                body.as_bytes(),
            )
            .await?;
            state
                .metrics
                .record_capacity_shed(crate::metrics::shed_kind::RESPONSE_STREAM);
            state.metrics.record_http(
                route,
                StatusCode::TOO_MANY_REQUESTS,
                transfer_started_at.elapsed(),
            );
            let elapsed = request_context.started_at().elapsed();
            request_context.request_span().record(
                "http.response.status_code",
                StatusCode::TOO_MANY_REQUESTS.as_u16(),
            );
            log_request_completion(
                &request_context,
                RequestCompletion {
                    status: StatusCode::TOO_MANY_REQUESTS.as_u16(),
                    response_bytes: body.len() as u64,
                    time_to_first_byte: elapsed,
                    total_duration: elapsed,
                    serving_path: "accelerated_shed",
                    result: "ok",
                    error: None,
                },
            );
            return Ok(None);
        }
    };
    let response_status = StatusCode::from_u16(range.status().0).unwrap_or(StatusCode::OK);
    let tracing_active = trace_export_active();
    let body_span = if tracing_active {
        let span = tracing::info_span!(
            parent: request_context.request_span(),
            "kura.http.response_body",
            http.request.id = %request_context.request_id(),
            http.response.status_code = response_status.as_u16(),
            kura.artifact.producer = producer.as_str(),
            kura.response.serving_path = mode.as_str(),
            http.response.body.size = field::Empty,
            kura.request.time_to_first_byte_ms = field::Empty,
            kura.request.duration_ms = field::Empty,
            kura.response.result = field::Empty,
            trace_id = field::Empty,
            span_id = field::Empty,
        );
        record_trace_context(&span);
        span
    } else {
        tracing::Span::none()
    };
    let request_started_at = request_context.started_at();

    // A small response whose bytes are all in the page cache is sent from this
    // worker, which saves the blocking-pool hand-off and taking the socket out
    // of the reactor and back. `sendfile` waits for disk on a cold page even
    // when the socket is non-blocking, so anything else keeps the hand-off.
    #[cfg(target_os = "linux")]
    let inline_sendfile = mode == AcceleratedFileServingMode::Sendfile
        && range_is_cached(
            &file.handle,
            file.offset.saturating_add(range.start),
            range.length,
        );
    #[cfg(not(target_os = "linux"))]
    let inline_sendfile = false;

    let result: Result<(Option<TcpStream>, u64, Duration), (u64, std::io::Error)> =
        if inline_sendfile {
            #[cfg(target_os = "linux")]
            {
                let transfer = serve_accelerated_inline_sendfile(
                    stream,
                    &file,
                    chunk_bytes,
                    range,
                    request_started_at,
                    request_context.request_id(),
                    keep_alive,
                    &state.memory,
                    &state.metrics,
                    response_stream_permit,
                );
                let outcome = if tracing_active {
                    transfer.instrument(body_span.clone()).await
                } else {
                    transfer.await
                };
                outcome.map(|(stream, sent, ttfb)| (keep_alive.then_some(stream), sent, ttfb))
            }
            #[cfg(not(target_os = "linux"))]
            unreachable!()
        } else {
            let transfer_span = body_span.clone();
            let response_request_id = request_context.request_id().to_owned();
            let artifact_size = file.size;
            let blocking = tokio::task::spawn_blocking(
                move || -> Result<(std::net::TcpStream, u64, Duration), (u64, std::io::Error)> {
                    let _entered = transfer_span.enter();
                    let _response_stream_permit = response_stream_permit;
                    let mut stream = stream.into_std().map_err(|error| (0, error))?;
                    let mut setup = || -> std::io::Result<Duration> {
                        stream.set_nonblocking(false)?;
                        stream.set_write_timeout(Some(IO_TIMEOUT))?;
                        let (status, reason) = range.status();
                        let content_type = sanitized_content_type(&file.content_type);
                        let mut etag_buf = [0_u8; 48];
                        let etag = format_etag_stack(&mut etag_buf, file.version_ms, artifact_size);
                        let head = format_headers(
                            status,
                            reason,
                            content_type,
                            range.length,
                            range.content_range(artifact_size).as_deref(),
                            Some(etag),
                            file.content_sha256.as_deref(),
                            &response_request_id,
                            keep_alive,
                        )?;
                        // Coalesce the response head with the first body segment via
                        // `MSG_MORE` only when body bytes actually follow; an empty
                        // response must flush immediately.
                        send_response_head(&mut stream, &head, range.length > 0)?;
                        // Time to first byte is measured once the headers are on the
                        // wire, before the body transfer, so large downloads do not
                        // inflate the responsiveness signal.
                        Ok(request_started_at.elapsed())
                    };
                    let time_to_first_byte = match setup() {
                        Ok(time_to_first_byte) => time_to_first_byte,
                        Err(error) => return Err((0, error)),
                    };
                    let mut cache_drop = AcceleratedReadCacheDrop::new(chunk_bytes, &file, range);
                    // `sent` is written through even when the transfer fails, so a
                    // response that dies mid-body still reports how much of the link
                    // it consumed for nothing.
                    let mut sent = 0_u64;
                    let transfer = transfer_file(
                        &mut stream,
                        &file,
                        mode,
                        chunk_bytes,
                        range,
                        &memory,
                        &mut cache_drop,
                        &mut sent,
                    );
                    cache_drop.finish(&file, &memory);
                    cache_drop.record(&metrics);
                    match transfer {
                        Ok(()) => Ok((stream, sent, time_to_first_byte)),
                        Err(error) => Err((sent, error)),
                    }
                },
            )
            .await
            .map_err(std::io::Error::other)?;
            match blocking {
                Ok((std_stream, bytes, time_to_first_byte)) => {
                    let reused = if keep_alive {
                        std_stream.set_nonblocking(true)?;
                        Some(TcpStream::from_std(std_stream)?)
                    } else {
                        None
                    };
                    Ok((reused, bytes, time_to_first_byte))
                }
                Err(error) => Err(error),
            }
        };

    match result {
        Ok((reused, bytes, time_to_first_byte)) => {
            state.metrics.record_artifact_serving_path("accelerated");
            let total_duration = request_context.started_at().elapsed();
            if tracing_active {
                request_context
                    .request_span()
                    .record("http.response.status_code", response_status.as_u16());
                body_span.record("http.response.body.size", bytes);
                body_span.record(
                    "kura.request.time_to_first_byte_ms",
                    time_to_first_byte.as_secs_f64() * 1_000.0,
                );
                body_span.record(
                    "kura.request.duration_ms",
                    total_duration.as_secs_f64() * 1_000.0,
                );
                body_span.record("kura.response.result", "ok");
            }
            state.runtime.record_public_request_latency(
                &state.metrics,
                "http",
                route,
                time_to_first_byte,
            );
            state
                .metrics
                .record_http(route, response_status, time_to_first_byte);
            state.metrics.record_artifact_read(producer, "ok", bytes);
            state.metrics.record_artifact_egress(
                producer,
                "ok",
                bytes,
                transfer_started_at.elapsed(),
            );
            record_usage(
                state.usage.as_ref(),
                producer,
                tenant_id,
                &namespace_id,
                origin.as_ref(),
                bytes,
            );
            record_analytics(
                state.analytics.as_ref(),
                producer,
                tenant_id,
                &namespace_id,
                analytics_key.as_deref(),
                bytes,
            );
            log_request_completion(
                &request_context,
                RequestCompletion {
                    status: response_status.as_u16(),
                    response_bytes: bytes,
                    time_to_first_byte,
                    total_duration,
                    serving_path: mode.as_str(),
                    result: "ok",
                    error: None,
                },
            );
            Ok(reused)
        }
        Err((bytes, error)) => {
            let failure = TransferFailure::classify(&error);
            let total_duration = request_context.started_at().elapsed();
            request_context
                .request_span()
                .record("http.response.status_code", failure.status().as_u16());
            if failure.status().is_server_error() {
                request_context
                    .request_span()
                    .record("otel.status_code", "ERROR");
            }
            body_span.record("http.response.body.size", bytes);
            body_span.record(
                "kura.request.time_to_first_byte_ms",
                total_duration.as_secs_f64() * 1_000.0,
            );
            body_span.record(
                "kura.request.duration_ms",
                total_duration.as_secs_f64() * 1_000.0,
            );
            body_span.record("kura.response.result", failure.result());
            state
                .metrics
                .record_http(route, failure.status(), transfer_started_at.elapsed());
            // Carrying the byte count onto the failure result is what makes the
            // waste measurable: `kura_artifact_egress_bytes_total` split by
            // `result` separates link capacity that delivered an artifact from
            // capacity spent on a transfer the client threw away and will ask
            // for again. Usage and analytics stay unrecorded, so the tenant
            // is not billed for bytes that never landed.
            state
                .metrics
                .record_artifact_read(producer, failure.result(), bytes);
            state.metrics.record_artifact_egress(
                producer,
                failure.result(),
                bytes,
                transfer_started_at.elapsed(),
            );
            let error_message = error.to_string();
            log_request_completion(
                &request_context,
                RequestCompletion {
                    status: failure.status().as_u16(),
                    response_bytes: bytes,
                    time_to_first_byte: total_duration,
                    total_duration,
                    serving_path: mode.as_str(),
                    result: failure.result(),
                    error: Some(&error_message),
                },
            );
            Err(error)
        }
    }
}

struct AcceleratedReadCacheDrop {
    interval_bytes: u64,
    page_bytes: u64,
    // Where in the backing file this response's first byte lives, and how many
    // bytes follow it. A ranged response starts partway into the artifact, so
    // the pages it touches are offset from the artifact's own start and the
    // prefix it never reads must not be advised away.
    base_offset: u64,
    length: u64,
    advised_through: u64,
    sent_through: u64,
    next_advice_at: u64,
    pressure_active: bool,
    advised_bytes: u64,
    failed: bool,
}

impl AcceleratedReadCacheDrop {
    fn new(chunk_bytes: usize, file: &AcceleratedArtifactFile, range: ServedRange) -> Self {
        Self {
            interval_bytes: chunk_bytes.max(1) as u64,
            page_bytes: system_page_bytes(),
            base_offset: file.offset.saturating_add(range.start),
            length: range.length,
            advised_through: 0,
            sent_through: 0,
            next_advice_at: 0,
            pressure_active: false,
            advised_bytes: 0,
            failed: false,
        }
    }

    fn observe_progress(
        &mut self,
        file: &AcceleratedArtifactFile,
        memory: &MemoryController,
        sent_through: u64,
        finish: bool,
    ) {
        self.sent_through = self.sent_through.max(sent_through.min(self.length));
        if !memory.should_reclaim_file_cache() {
            self.pressure_active = false;
            self.advised_through = align_up(
                self.base_offset.saturating_add(self.sent_through),
                self.page_bytes,
            );
            self.next_advice_at = self.sent_through.saturating_add(self.interval_bytes);
            return;
        }
        if !self.pressure_active {
            self.pressure_active = true;
            // Skip the older prefix rather than walking an arbitrarily large
            // range while holding an accelerator permit. Those pages are the
            // first to age into the inactive list; the most recently touched
            // transfer window is what keeps the working set elevated.
            self.advised_through = align_up(
                self.base_offset
                    .saturating_add(self.sent_through.saturating_sub(self.interval_bytes)),
                self.page_bytes,
            );
            self.next_advice_at = self.sent_through.saturating_add(self.interval_bytes);
        } else if !finish && self.sent_through < self.next_advice_at {
            return;
        }

        let completed_through = align_down(
            self.base_offset.saturating_add(self.sent_through),
            self.page_bytes,
        );
        let bytes = completed_through.saturating_sub(self.advised_through);
        if bytes == 0 {
            return;
        }
        if let Err(error) = file.handle.drop_cached_pages(self.advised_through, bytes) {
            if !self.failed {
                tracing::warn!(
                    error = %error,
                    "failed to release accelerated read file cache under memory pressure"
                );
            }
            self.failed = true;
        } else {
            self.advised_bytes = self.advised_bytes.saturating_add(bytes);
        }
        self.advised_through = completed_through;
        self.next_advice_at = self.sent_through.saturating_add(self.interval_bytes);
    }

    fn finish(&mut self, file: &AcceleratedArtifactFile, memory: &MemoryController) {
        self.observe_progress(file, memory, self.sent_through, true);
    }

    fn record(&self, metrics: &crate::metrics::Metrics) {
        if self.advised_bytes > 0 {
            metrics.record_memory_action("accelerated_read_file_cache_drop");
            metrics
                .record_memory_action_bytes("accelerated_read_file_cache_drop", self.advised_bytes);
        }
        if self.failed {
            metrics.record_memory_action("accelerated_read_file_cache_drop_failed");
        }
    }
}

fn align_up(value: u64, alignment: u64) -> u64 {
    value
        .saturating_add(alignment.saturating_sub(1))
        .saturating_div(alignment)
        .saturating_mul(alignment)
}

fn align_down(value: u64, alignment: u64) -> u64 {
    value.saturating_div(alignment).saturating_mul(alignment)
}

fn system_page_bytes() -> u64 {
    static PAGE_BYTES: std::sync::OnceLock<u64> = std::sync::OnceLock::new();
    *PAGE_BYTES.get_or_init(|| {
        #[cfg(unix)]
        {
            let page_bytes = unsafe { libc::sysconf(libc::_SC_PAGESIZE) };
            if page_bytes > 0 {
                return page_bytes as u64;
            }
        }
        4096
    })
}

fn record_usage(
    usage: Option<&Usage>,
    producer: ArtifactProducer,
    tenant_id: &str,
    namespace_id: &str,
    origin: Option<&Arc<str>>,
    bytes: u64,
) {
    let Some(usage) = usage else {
        return;
    };
    usage.record_public_download(
        tenant_id,
        namespace_id,
        origin,
        artifact_kind_for_usage(producer),
        bytes,
    );
}

fn record_analytics(
    analytics: Option<&Analytics>,
    producer: ArtifactProducer,
    tenant_id: &str,
    namespace_id: &str,
    key: Option<&str>,
    bytes: u64,
) {
    let (Some(analytics), Some(key)) = (analytics, key) else {
        return;
    };
    if namespace_id.is_empty() {
        return;
    }
    match producer {
        ArtifactProducer::Xcode => {
            analytics.enqueue_xcode_download(tenant_id, namespace_id, key, bytes)
        }
        ArtifactProducer::Gradle => {
            analytics.enqueue_gradle_download(tenant_id, namespace_id, key, bytes)
        }
        _ => {}
    }
}

fn artifact_kind_for_usage(producer: ArtifactProducer) -> &'static str {
    match producer {
        ArtifactProducer::Xcode => "xcode",
        ArtifactProducer::Gradle => "gradle",
        ArtifactProducer::Nx => "nx",
        ArtifactProducer::Metro => "metro",
        ArtifactProducer::Module => "module",
        ArtifactProducer::Reapi => "reapi",
    }
}

fn artifact_request(target: &str, tenant_id: &str) -> Option<ArtifactRequest> {
    let (path, query) = target.split_once('?').unwrap_or((target, ""));
    let params = parse_query_params(query)?;
    if let Some(hash) = one_segment_after(path, "/v1/cache/") {
        return Some(ArtifactRequest {
            producer: ArtifactProducer::Nx,
            tenant_id: "default".to_owned(),
            namespace_id: NX_NAMESPACE_ID.to_owned(),
            key: hash.to_owned(),
            analytics_key: None,
            artifact_hash: Some(hash.to_owned()),
            route: "/v1/cache/{hash}",
            path: path.to_owned(),
        });
    }
    if let Some(cache_key) = one_segment_after(path, "/api/metro/cache/") {
        return Some(ArtifactRequest {
            producer: ArtifactProducer::Metro,
            tenant_id: "default".to_owned(),
            namespace_id: METRO_NAMESPACE_ID.to_owned(),
            key: cache_key.to_owned(),
            analytics_key: None,
            artifact_hash: Some(cache_key.to_owned()),
            route: "/api/metro/cache/{cache_key}",
            path: path.to_owned(),
        });
    }
    if let Some(id) = one_segment_after(path, "/api/cache/cas/") {
        let (request_tenant_id, namespace_id) = namespace_from_params(&params, tenant_id)?;
        return Some(ArtifactRequest {
            producer: ArtifactProducer::Xcode,
            tenant_id: request_tenant_id,
            namespace_id,
            key: blob_key(id),
            analytics_key: Some(id.to_owned()),
            artifact_hash: Some(id.to_owned()),
            route: "/api/cache/cas/{id}",
            path: path.to_owned(),
        });
    }
    if let Some(cache_key) = one_segment_after(path, "/api/cache/gradle/") {
        let (request_tenant_id, namespace_id) = namespace_from_params(&params, tenant_id)?;
        return Some(ArtifactRequest {
            producer: ArtifactProducer::Gradle,
            tenant_id: request_tenant_id,
            namespace_id,
            key: cache_key.to_owned(),
            analytics_key: Some(cache_key.to_owned()),
            artifact_hash: Some(cache_key.to_owned()),
            route: "/api/cache/gradle/{cache_key}",
            path: path.to_owned(),
        });
    }
    if one_segment_after(path, "/api/cache/module/").is_some() {
        let (request_tenant_id, namespace_id) = namespace_from_params(&params, tenant_id)?;
        let category = params.cache_category.as_deref().unwrap_or("builds");
        let hash = params.hash.as_deref().filter(|value| !value.is_empty())?;
        let name = params.name.as_deref().filter(|value| !value.is_empty())?;
        return Some(ArtifactRequest {
            producer: ArtifactProducer::Module,
            tenant_id: request_tenant_id,
            namespace_id,
            key: module_key(category, hash, name),
            analytics_key: None,
            artifact_hash: Some(hash.to_owned()),
            route: "/api/cache/module/{id}",
            path: path.to_owned(),
        });
    }
    None
}

fn request_context(
    state: &SharedState,
    parsed: &ParsedRequest,
    artifact: &ArtifactRequest,
) -> AuthRequestContext {
    AuthRequestContext {
        transport: "http".into(),
        method: parsed.method.as_ref().to_owned(),
        operation: "artifact.read".into(),
        server_tenant_id: state.config.tenant_id.clone(),
        tenant_id: Some(artifact.tenant_id.clone()),
        namespace_id: if artifact.namespace_id.is_empty() {
            None
        } else {
            Some(artifact.namespace_id.clone())
        },
        authorization: parsed.authorization.clone(),
        headers: BTreeMap::new(),
    }
}

fn one_segment_after<'a>(path: &'a str, prefix: &str) -> Option<&'a str> {
    path.strip_prefix(prefix)
        .filter(|segment| !segment.is_empty() && !segment.contains('/'))
}

#[derive(Default)]
struct ParsedArtifactQuery<'a> {
    tenant_id: Option<Cow<'a, str>>,
    account_handle: Option<Cow<'a, str>>,
    namespace_id: Option<Cow<'a, str>>,
    project_handle: Option<Cow<'a, str>>,
    cache_category: Option<Cow<'a, str>>,
    hash: Option<Cow<'a, str>>,
    name: Option<Cow<'a, str>>,
}

fn namespace_from_params(
    params: &ParsedArtifactQuery<'_>,
    tenant_id: &str,
) -> Option<(String, String)> {
    let request_tenant_id = params
        .tenant_id
        .as_deref()
        .or(params.account_handle.as_deref())
        .filter(|value| !value.is_empty())?;
    if request_tenant_id != tenant_id {
        return None;
    }
    let namespace_id = params
        .namespace_id
        .as_deref()
        .or(params.project_handle.as_deref())
        .filter(|value| !value.is_empty())
        .unwrap_or(TENANT_SCOPE_NAMESPACE_ID);
    Some((request_tenant_id.to_owned(), namespace_id.to_owned()))
}

/// Decodes the query as the router's `Query` extractor and authorization do,
/// and declines (leaving the request to the router, which refuses it) a query
/// that names the tenant, namespace or upload more than once, so both paths
/// answer the same request the same way.
fn parse_query_params(query: &str) -> Option<ParsedArtifactQuery<'_>> {
    let mut params = ParsedArtifactQuery::default();
    let mut seen_targets = [false; 3];
    for (key, value) in form_urlencoded::parse(query.as_bytes()) {
        let target = match key.as_ref() {
            "tenant_id" | "account_handle" => Some(0),
            "namespace_id" | "project_handle" => Some(1),
            "upload_id" => Some(2),
            _ => None,
        };
        if let Some(target) = target
            && std::mem::replace(&mut seen_targets[target], true)
        {
            return None;
        }
        match key.as_ref() {
            "tenant_id" => params.tenant_id = Some(value),
            "account_handle" => params.account_handle = Some(value),
            "namespace_id" => params.namespace_id = Some(value),
            "project_handle" => params.project_handle = Some(value),
            "cache_category" => params.cache_category = Some(value),
            "hash" => params.hash = Some(value),
            "name" => params.name = Some(value),
            _ => {}
        }
    }
    Some(params)
}

async fn write_response(
    stream: &mut TcpStream,
    status: u16,
    reason: &str,
    content_type: &str,
    headers: &BTreeMap<String, String>,
    body: &[u8],
) -> std::io::Result<()> {
    let mut response = Vec::new();
    write!(
        response,
        "HTTP/1.1 {status} {reason}\r\ncontent-length: {}\r\ncontent-type: {content_type}\r\nconnection: close\r\n",
        body.len()
    )?;
    append_headers(&mut response, headers)?;
    response.extend_from_slice(b"\r\n");
    response.extend_from_slice(body);
    stream.write_all(&response).await
}

/// Room for a response head with every optional header present.
const RESPONSE_HEAD_CAPACITY_BYTES: usize = 512;

// Intentionally stack-allocated for the common <= 512-byte response head,
// spilling to `Heap` only if an oversized header list exceeds the inline capacity.
#[allow(clippy::large_enum_variant)]
enum ResponseHeadBuf {
    Stack {
        buf: [u8; RESPONSE_HEAD_CAPACITY_BYTES],
        len: usize,
    },
    Heap(Vec<u8>),
}

impl ResponseHeadBuf {
    fn new() -> Self {
        Self::Stack {
            buf: [0; RESPONSE_HEAD_CAPACITY_BYTES],
            len: 0,
        }
    }

    fn as_slice(&self) -> &[u8] {
        match self {
            Self::Stack { buf, len } => &buf[..*len],
            Self::Heap(vec) => vec.as_slice(),
        }
    }
}

impl std::ops::Deref for ResponseHeadBuf {
    type Target = [u8];

    fn deref(&self) -> &Self::Target {
        self.as_slice()
    }
}

impl Write for ResponseHeadBuf {
    fn write(&mut self, data: &[u8]) -> std::io::Result<usize> {
        match self {
            Self::Stack { buf, len } => {
                if *len + data.len() <= buf.len() {
                    buf[*len..*len + data.len()].copy_from_slice(data);
                    *len += data.len();
                    return Ok(data.len());
                }
                let mut vec = Vec::with_capacity((*len + data.len()).max(1024));
                vec.extend_from_slice(&buf[..*len]);
                vec.extend_from_slice(data);
                *self = Self::Heap(vec);
                Ok(data.len())
            }
            Self::Heap(vec) => {
                vec.extend_from_slice(data);
                Ok(data.len())
            }
        }
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

fn format_etag_stack(buf: &mut [u8; 48], version_ms: u64, size: u64) -> &str {
    let mut cursor = std::io::Cursor::new(&mut buf[..]);
    write!(cursor, "\"{version_ms}-{size}\"").expect("etag always fits in 48 bytes");
    let len = cursor.position() as usize;
    std::str::from_utf8(&buf[..len]).expect("ASCII etag")
}

#[allow(clippy::too_many_arguments)]
fn format_headers(
    status: u16,
    reason: &str,
    content_type: &str,
    content_length: u64,
    content_range: Option<&str>,
    etag: Option<&str>,
    content_sha256: Option<&str>,
    request_id: &str,
    keep_alive: bool,
) -> std::io::Result<ResponseHeadBuf> {
    let connection = if keep_alive { "keep-alive" } else { "close" };
    // The socket is unbuffered and has `TCP_NODELAY` set, so formatting into
    // it sends every literal and argument as its own system call and segment.
    // Build the head once on the stack and send it whole.
    let mut head = ResponseHeadBuf::new();
    // `accept-ranges` rides on the full response too: a client only knows it
    // may resume a download if the server said so before the download died.
    write!(
        head,
        "HTTP/1.1 {status} {reason}\r\ncontent-length: {content_length}\r\ncontent-type: {content_type}\r\naccept-ranges: bytes\r\nx-request-id: {request_id}\r\nconnection: {connection}\r\n"
    )?;
    if let Some(content_range) = content_range {
        write!(head, "content-range: {content_range}\r\n")?;
    }
    // Paired with `accept-ranges`: the validator the client echoes in
    // `If-Range` so a resume can be refused when the artifact moved on.
    if let Some(etag) = etag {
        write!(head, "etag: {etag}\r\n")?;
    }
    // The uploader's digest of the WHOLE object, on partial responses too. Only
    // hex is written, since these header lines go to the socket unescaped.
    if let Some(content_sha256) =
        content_sha256.filter(|value| value.bytes().all(|byte| byte.is_ascii_hexdigit()))
    {
        write!(head, "tuist-checksum-sha256: {content_sha256}\r\n")?;
    }
    head.write_all(b"\r\n")?;
    Ok(head)
}

#[cfg(target_os = "linux")]
#[allow(clippy::too_many_arguments)]
async fn serve_accelerated_inline_sendfile(
    stream: TcpStream,
    file: &AcceleratedArtifactFile,
    chunk_bytes: usize,
    range: ServedRange,
    request_started_at: Instant,
    request_id: &str,
    keep_alive: bool,
    memory: &MemoryController,
    metrics: &crate::metrics::Metrics,
    response_stream_permit: crate::memory::ResponseStreamMemoryPermit,
) -> Result<(TcpStream, u64, Duration), (u64, std::io::Error)> {
    use std::os::fd::AsRawFd;
    use tokio::io::Interest;

    let _response_stream_permit = response_stream_permit;
    let artifact_size = file.size;
    let (status, reason) = range.status();
    let content_type = sanitized_content_type(&file.content_type);
    let mut etag_buf = [0_u8; 48];
    let etag = format_etag_stack(&mut etag_buf, file.version_ms, artifact_size);
    let content_range = range.content_range(artifact_size);
    let head = format_headers(
        status,
        reason,
        content_type,
        range.length,
        content_range.as_deref(),
        Some(etag),
        file.content_sha256.as_deref(),
        request_id,
        keep_alive,
    )
    .map_err(|error| (0, error))?;

    let out_fd = stream.as_raw_fd();
    let head_flags = if range.length > 0 {
        libc::MSG_MORE | libc::MSG_NOSIGNAL
    } else {
        libc::MSG_NOSIGNAL
    };
    let head_bytes = head.as_slice();
    let mut head_written = 0_usize;
    while head_written < head_bytes.len() {
        let remaining = &head_bytes[head_written..];
        let res = stream.try_io(Interest::WRITABLE, || {
            loop {
                let sent = unsafe {
                    libc::send(
                        out_fd,
                        remaining.as_ptr().cast::<libc::c_void>(),
                        remaining.len(),
                        head_flags,
                    )
                };
                if sent < 0 {
                    let error = std::io::Error::last_os_error();
                    if error.kind() == std::io::ErrorKind::Interrupted {
                        continue;
                    }
                    return Err(error);
                }
                return Ok(sent as usize);
            }
        });
        match res {
            Ok(0) => {
                return Err((
                    0,
                    std::io::Error::new(
                        std::io::ErrorKind::WriteZero,
                        "failed to write accelerated response headers",
                    ),
                ));
            }
            Ok(n) => head_written += n,
            Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                match tokio::time::timeout(IO_TIMEOUT, stream.writable()).await {
                    Ok(Ok(())) => continue,
                    Ok(Err(err)) => return Err((0, err)),
                    Err(_) => {
                        return Err((
                            0,
                            std::io::Error::new(
                                std::io::ErrorKind::TimedOut,
                                "timed out writing accelerated response headers",
                            ),
                        ));
                    }
                }
            }
            Err(error) => return Err((0, error)),
        }
    }
    let time_to_first_byte = request_started_at.elapsed();

    let (start, end) = file_range::bounds(
        file.offset,
        range.start,
        range.length,
        libc::off_t::MAX as u64,
    )
    .ok_or_else(|| {
        (
            0,
            std::io::Error::new(std::io::ErrorKind::InvalidData, "file range exceeds off_t"),
        )
    })?;
    let mut offset = start as libc::off_t;
    let in_fd = file.handle.as_std().as_raw_fd();
    let length = end - start;
    let mut cache_drop = AcceleratedReadCacheDrop::new(chunk_bytes, file, range);
    let mut sent_total = 0_u64;

    let transfer: std::io::Result<()> = async {
        while (offset as u64) < end {
            let chunk = file_range::chunk(offset as u64, end, chunk_bytes as u64) as usize;
            let res = stream.try_io(Interest::WRITABLE, || {
                loop {
                    let sent = unsafe { libc::sendfile(out_fd, in_fd, &mut offset, chunk) };
                    if sent < 0 {
                        let error = std::io::Error::last_os_error();
                        if error.kind() == std::io::ErrorKind::Interrupted {
                            continue;
                        }
                        return Err(error);
                    }
                    return Ok(sent as usize);
                }
            });
            match res {
                Ok(0) => break,
                Ok(n) => {
                    sent_total += n as u64;
                    cache_drop.observe_progress(file, memory, sent_total, false);
                }
                Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                    match tokio::time::timeout(IO_TIMEOUT, stream.writable()).await {
                        Ok(Ok(())) => continue,
                        Ok(Err(err)) => return Err(err),
                        Err(_) => {
                            return Err(std::io::Error::new(
                                std::io::ErrorKind::TimedOut,
                                "timed out sending accelerated artifact body",
                            ));
                        }
                    }
                }
                Err(error) => return Err(error),
            }
        }
        ensure_complete_transfer("sendfile", sent_total, length)
    }
    .await;

    cache_drop.finish(file, memory);
    cache_drop.record(metrics);
    match transfer {
        Ok(()) => Ok((stream, sent_total, time_to_first_byte)),
        Err(error) => Err((sent_total, error)),
    }
}

#[cfg(test)]
#[allow(clippy::too_many_arguments)]
fn write_headers(
    stream: &mut impl Write,
    status: u16,
    reason: &str,
    content_type: &str,
    content_length: u64,
    content_range: Option<&str>,
    etag: Option<&str>,
    content_sha256: Option<&str>,
    request_id: &str,
    keep_alive: bool,
) -> std::io::Result<()> {
    let head = format_headers(
        status,
        reason,
        content_type,
        content_length,
        content_range,
        etag,
        content_sha256,
        request_id,
        keep_alive,
    )?;
    stream.write_all(&head)
}

#[cfg(target_os = "linux")]
fn send_response_head(
    stream: &mut std::net::TcpStream,
    head: &[u8],
    body_follows: bool,
) -> std::io::Result<()> {
    use std::os::fd::AsRawFd;

    if !body_follows {
        return stream.write_all(head);
    }
    let out_fd = stream.as_raw_fd();
    let mut written = 0;
    while written < head.len() {
        let remaining = &head[written..];
        let sent = unsafe {
            libc::send(
                out_fd,
                remaining.as_ptr().cast::<libc::c_void>(),
                remaining.len(),
                libc::MSG_MORE | libc::MSG_NOSIGNAL,
            )
        };
        if sent < 0 {
            let error = std::io::Error::last_os_error();
            if error.kind() == std::io::ErrorKind::Interrupted {
                continue;
            }
            return Err(error);
        }
        if sent == 0 {
            return Err(std::io::Error::new(
                std::io::ErrorKind::WriteZero,
                "failed to write accelerated response headers",
            ));
        }
        written += sent as usize;
    }
    Ok(())
}

#[cfg(not(target_os = "linux"))]
fn send_response_head(
    stream: &mut std::net::TcpStream,
    head: &[u8],
    _body_follows: bool,
) -> std::io::Result<()> {
    stream.write_all(head)
}

fn append_headers(
    output: &mut impl Write,
    headers: &BTreeMap<String, String>,
) -> std::io::Result<()> {
    for (name, value) in headers {
        if name.contains(['\r', '\n', ':']) || value.contains(['\r', '\n']) {
            continue;
        }
        write!(output, "{name}: {value}\r\n")?;
    }
    Ok(())
}

fn sanitized_content_type(content_type: &str) -> &str {
    if axum::http::HeaderValue::from_str(content_type).is_ok() {
        content_type
    } else {
        "application/octet-stream"
    }
}

/// The accelerated path answers the same routes as the Axum handlers, so its
/// errors have to be the same bytes: the published contract declares
/// `application/json` for them, and a generated client rejects a mismatched
/// content type before it can decode the status into its typed case. A shed
/// answered as `text/plain` here reached clients as an undecodable response
/// rather than as backpressure.
const JSON_CONTENT_TYPE: &str = "application/json";

/// Mirrors `error_response` in `http.rs`: `{"message": "..."}`.
fn json_error_body(message: &str) -> String {
    serde_json::json!({ "message": message }).to_string()
}

fn reason_for_status(status: u16) -> &'static str {
    match status {
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        413 => "Payload Too Large",
        416 => "Range Not Satisfiable",
        429 => "Too Many Requests",
        500 => "Internal Server Error",
        503 => "Service Unavailable",
        _ => "Error",
    }
}

#[allow(clippy::too_many_arguments)]
#[cfg(target_os = "linux")]
fn transfer_file(
    stream: &mut std::net::TcpStream,
    file: &AcceleratedArtifactFile,
    mode: AcceleratedFileServingMode,
    chunk_bytes: usize,
    range: ServedRange,
    memory: &MemoryController,
    cache_drop: &mut AcceleratedReadCacheDrop,
    sent: &mut u64,
) -> std::io::Result<()> {
    let (start, end) = file_range::bounds(
        file.offset,
        range.start,
        range.length,
        libc::off_t::MAX as u64,
    )
    .ok_or_else(|| {
        std::io::Error::new(std::io::ErrorKind::InvalidData, "file range exceeds off_t")
    })?;
    let bounds = (start as libc::off_t, end);
    match mode {
        AcceleratedFileServingMode::Sendfile => {
            transfer_sendfile(stream, file, chunk_bytes, bounds, memory, cache_drop, sent)
        }
        AcceleratedFileServingMode::Splice => {
            transfer_splice(stream, file, chunk_bytes, bounds, memory, cache_drop, sent)
        }
    }
}

#[allow(clippy::too_many_arguments)]
#[cfg(not(target_os = "linux"))]
fn transfer_file(
    _stream: &mut std::net::TcpStream,
    _file: &AcceleratedArtifactFile,
    _mode: AcceleratedFileServingMode,
    _chunk_bytes: usize,
    _range: ServedRange,
    _memory: &MemoryController,
    _cache_drop: &mut AcceleratedReadCacheDrop,
    _sent: &mut u64,
) -> std::io::Result<()> {
    Err(std::io::Error::new(
        std::io::ErrorKind::Unsupported,
        "accelerated file serving requires Linux",
    ))
}

#[allow(clippy::too_many_arguments)]
#[cfg(target_os = "linux")]
fn transfer_sendfile(
    stream: &mut std::net::TcpStream,
    file: &AcceleratedArtifactFile,
    chunk_bytes: usize,
    (mut offset, end): (libc::off_t, u64),
    memory: &MemoryController,
    cache_drop: &mut AcceleratedReadCacheDrop,
    sent_total: &mut u64,
) -> std::io::Result<()> {
    use std::os::fd::AsRawFd;

    let in_fd = file.handle.as_std().as_raw_fd();
    let out_fd = stream.as_raw_fd();
    let length = end - offset as u64;
    while (offset as u64) < end {
        let chunk = file_range::chunk(offset as u64, end, chunk_bytes as u64) as usize;
        let sent = unsafe { libc::sendfile(out_fd, in_fd, &mut offset, chunk) };
        if sent < 0 {
            let error = std::io::Error::last_os_error();
            if error.kind() == std::io::ErrorKind::Interrupted {
                continue;
            }
            return Err(error);
        }
        // Unlike the splice counterpart below, a zero here is the input file
        // hitting EOF: the destination is a blocking socket, so it would move a
        // byte, park, or fail rather than accept nothing. Breaking to
        // `ensure_complete_transfer` reports the short file, which is right.
        if sent == 0 {
            break;
        }
        *sent_total += sent as u64;
        cache_drop.observe_progress(file, memory, *sent_total, false);
    }
    ensure_complete_transfer("sendfile", *sent_total, length)
}

#[allow(clippy::too_many_arguments)]
#[cfg(target_os = "linux")]
fn transfer_splice(
    stream: &mut std::net::TcpStream,
    file: &AcceleratedArtifactFile,
    chunk_bytes: usize,
    (mut offset, end): (libc::off_t, u64),
    memory: &MemoryController,
    cache_drop: &mut AcceleratedReadCacheDrop,
    sent_total: &mut u64,
) -> std::io::Result<()> {
    use std::os::fd::AsRawFd;

    let in_fd = file.handle.as_std().as_raw_fd();
    let out_fd = stream.as_raw_fd();
    let mut pipe_fds = [0_i32; 2];
    if unsafe { libc::pipe(pipe_fds.as_mut_ptr()) } != 0 {
        return Err(std::io::Error::last_os_error());
    }

    let result = (|| {
        let length = end - offset as u64;
        while (offset as u64) < end {
            let chunk = file_range::chunk(offset as u64, end, chunk_bytes as u64) as usize;
            let spliced_in = unsafe {
                libc::splice(
                    in_fd,
                    &mut offset,
                    pipe_fds[1],
                    std::ptr::null_mut(),
                    chunk,
                    0,
                )
            };
            if spliced_in < 0 {
                let error = std::io::Error::last_os_error();
                if error.kind() == std::io::ErrorKind::Interrupted {
                    continue;
                }
                return Err(error);
            }
            if spliced_in == 0 {
                break;
            }

            let mut pending = spliced_in as usize;
            while pending > 0 {
                let spliced_out = unsafe {
                    libc::splice(
                        pipe_fds[0],
                        std::ptr::null_mut(),
                        out_fd,
                        std::ptr::null_mut(),
                        pending,
                        0,
                    )
                };
                if spliced_out < 0 {
                    let error = std::io::Error::last_os_error();
                    if error.kind() == std::io::ErrorKind::Interrupted {
                        continue;
                    }
                    return Err(error);
                }
                // Zero out of the pipe means the socket will take nothing more,
                // which is the peer going away rather than the input running
                // short. Saying so keeps it out of `ensure_complete_transfer`,
                // whose UnexpectedEof is reserved for a file that disagrees
                // with the record describing it. The pipe provably holds
                // `pending` bytes and the socket is blocking, so the kernel
                // should move a byte, park, or fail: this is not expected to be
                // reachable, hence the message, which separates it from an
                // ordinary peer reset once both are classified as aborts.
                if spliced_out == 0 {
                    return Err(std::io::Error::new(
                        std::io::ErrorKind::ConnectionAborted,
                        "splice to socket returned 0",
                    ));
                }
                pending -= spliced_out as usize;
                *sent_total += spliced_out as u64;
            }
            cache_drop.observe_progress(file, memory, *sent_total, false);
        }
        ensure_complete_transfer("splice", *sent_total, length)
    })();

    unsafe {
        libc::close(pipe_fds[0]);
        libc::close(pipe_fds[1]);
    }
    result
}

// The status recorded for a body the peer stopped reading. Borrowed from
// nginx so it reads the same way in dashboards, and deliberately not a 5xx:
// the response line already went out as 200, and a client that hung up is not
// a server fault. It exists only in metrics; nothing writes it to the wire.
const CLIENT_CLOSED_REQUEST: u16 = 499;

/// Why an in-flight accelerated transfer ended early.
///
/// `serve_accelerated` writes the `200 OK` response line before the body, so by
/// the time any of these happen the status is already committed. Classifying
/// them keeps a peer hanging up out of the server-error budget while leaving
/// the failures that are genuinely ours visible.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum TransferFailure {
    /// The peer went away mid-body.
    ClientAborted,
    /// The socket accepted nothing for `IO_TIMEOUT`.
    WriteTimeout,
    /// The file yielded fewer bytes than the store's metadata promised, so the
    /// artifact on disk disagrees with the record describing it.
    Incomplete,
    Failed,
}

impl TransferFailure {
    fn classify(error: &std::io::Error) -> Self {
        match error.kind() {
            std::io::ErrorKind::BrokenPipe
            | std::io::ErrorKind::ConnectionReset
            | std::io::ErrorKind::ConnectionAborted => Self::ClientAborted,
            // A blocking socket carrying SO_SNDTIMEO reports the expired write
            // as EAGAIN, which maps to WouldBlock rather than TimedOut.
            std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut => Self::WriteTimeout,
            std::io::ErrorKind::UnexpectedEof => Self::Incomplete,
            _ => Self::Failed,
        }
    }

    fn status(self) -> StatusCode {
        match self {
            Self::ClientAborted => {
                StatusCode::from_u16(CLIENT_CLOSED_REQUEST).expect("499 is a valid status code")
            }
            Self::WriteTimeout | Self::Incomplete | Self::Failed => {
                StatusCode::INTERNAL_SERVER_ERROR
            }
        }
    }

    fn result(self) -> &'static str {
        match self {
            Self::ClientAborted => "client_aborted",
            Self::WriteTimeout => "write_timeout",
            Self::Incomplete => "incomplete",
            Self::Failed => "error",
        }
    }
}

/// Confirms a transfer moved every byte the response promised.
///
/// `expected` is the length of the range being served, not the artifact's
/// size, so a satisfied partial response is complete at its own last byte
/// while a file that runs short of the range still reports `UnexpectedEof`.
/// That keeps `Incomplete` meaning what it has always meant: the bytes on disk
/// disagree with the record describing them.
#[cfg(target_os = "linux")]
fn ensure_complete_transfer(operation: &str, sent: u64, expected: u64) -> std::io::Result<()> {
    if sent == expected {
        Ok(())
    } else {
        Err(std::io::Error::new(
            std::io::ErrorKind::UnexpectedEof,
            format!("{operation} transferred {sent} bytes but expected {expected}"),
        ))
    }
}

#[cfg(test)]
mod tests {
    use std::{
        sync::Arc,
        time::{Duration, Instant},
    };

    use crate::artifact::producer::ArtifactProducer;
    use crate::{
        io::IoController,
        memory::{MemoryController, ResponseStreamAdmissionPatience},
        metrics::Metrics,
        store::AcceleratedArtifactFile,
    };
    use tempfile::tempdir;

    use crate::artifact::range::ServedRange;

    use super::{
        AcceleratedCandidate, AcceleratedReadCacheDrop, AcceleratedTransferMetadata,
        ArtifactRequest, MAX_HEADER_BYTES, ParsedRequest, RequestContext, RequestLogPolicy,
        TransferFailure, artifact_request, consume_headers, json_error_body, parse_request,
        peek_request, request_wants_keep_alive, sanitized_content_type, serve_accelerated,
        system_page_bytes,
    };

    // A burst of handshakes larger than tokio's default backlog of 128 must all
    // complete while nothing accepts: past the backlog the kernel drops SYNs
    // (a one-second client retry) and then resets connections it answered with
    // SYN cookies, which a gateway reports as 502.
    #[cfg(target_os = "linux")]
    #[tokio::test]
    async fn public_listener_absorbs_a_handshake_burst_beyond_the_default_backlog() {
        const BURST: usize = 512;
        let somaxconn = std::fs::read_to_string("/proc/sys/net/core/somaxconn")
            .ok()
            .and_then(|value| value.trim().parse::<usize>().ok())
            .unwrap_or(0);
        if somaxconn <= BURST {
            eprintln!("skipping: net.core.somaxconn {somaxconn} cannot hold {BURST} handshakes");
            return;
        }
        let listener =
            super::bind_public_listener(std::net::SocketAddr::from(([127, 0, 0, 1], 0))).unwrap();
        let address = listener.local_addr().unwrap();

        let attempts = (0..BURST).map(|_| {
            tokio::time::timeout(
                Duration::from_millis(500),
                tokio::net::TcpStream::connect(address),
            )
        });
        let connected = futures_util::future::join_all(attempts)
            .await
            .into_iter()
            .filter(|attempt| matches!(attempt, Ok(Ok(_))))
            .count();

        assert_eq!(connected, BURST);
    }

    fn benchmark_artifact_request() -> ArtifactRequest {
        ArtifactRequest {
            producer: ArtifactProducer::Xcode,
            tenant_id: "account".into(),
            namespace_id: "ios".into(),
            key: "blob/0123456789abcdef".into(),
            analytics_key: Some("0123456789abcdef".into()),
            artifact_hash: Some("0123456789abcdef".into()),
            route: "/api/cache/cas/{id}",
            path: "/api/cache/cas/0123456789abcdef".into(),
        }
    }

    #[test]
    fn accelerated_transfer_metadata_moves_owned_strings() {
        let artifact = benchmark_artifact_request();
        let namespace_allocation = artifact.namespace_id.as_ptr();
        let analytics_allocation = artifact
            .analytics_key
            .as_ref()
            .expect("benchmark request has analytics key")
            .as_ptr();

        let metadata = AcceleratedTransferMetadata::from(artifact);

        assert_eq!(metadata.namespace_id.as_ptr(), namespace_allocation);
        assert_eq!(
            metadata
                .analytics_key
                .as_ref()
                .expect("metadata keeps analytics key")
                .as_ptr(),
            analytics_allocation
        );
    }

    #[test]
    #[ignore = "performance benchmark run manually"]
    fn accelerated_setup_ownership_benchmark() {
        const ITERATIONS: usize = 200_000;
        const SAMPLE_COUNT: usize = 9;

        fn measure(template: &ArtifactRequest, move_owned: bool) -> Duration {
            let file = Arc::new(());
            let configured_tenant = "account";
            let content_type = "application/octet-stream";
            let started_at = Instant::now();
            for _ in 0..ITERATIONS {
                let candidate_file = file.clone();
                let artifact = template.clone();
                if move_owned {
                    let metadata = AcceleratedTransferMetadata::from(artifact);
                    std::hint::black_box(candidate_file);
                    std::hint::black_box(configured_tenant.as_ptr());
                    std::hint::black_box(metadata.namespace_id.as_ptr());
                    std::hint::black_box(
                        metadata.analytics_key.as_ref().map(|value| value.as_ptr()),
                    );
                    std::hint::black_box(metadata.route.as_ptr());
                    std::hint::black_box(sanitized_content_type(content_type).as_ptr());
                } else {
                    let cloned_file = candidate_file.clone();
                    let tenant_id = configured_tenant.to_owned();
                    let namespace_id = artifact.namespace_id.clone();
                    let analytics_key = artifact.analytics_key.clone();
                    let route = artifact.route.to_owned();
                    let content_type = sanitized_content_type(content_type).to_owned();
                    std::hint::black_box(cloned_file);
                    std::hint::black_box(tenant_id.as_ptr());
                    std::hint::black_box(namespace_id.as_ptr());
                    std::hint::black_box(analytics_key.as_ref().map(|value| value.as_ptr()));
                    std::hint::black_box(route.as_ptr());
                    std::hint::black_box(content_type.as_ptr());
                }
            }
            started_at.elapsed()
        }

        let template = benchmark_artifact_request();
        let mut speedups = Vec::with_capacity(SAMPLE_COUNT - 1);
        for sample in 0..SAMPLE_COUNT {
            let (baseline, candidate) = if sample % 2 == 0 {
                (measure(&template, false), measure(&template, true))
            } else {
                let candidate = measure(&template, true);
                let baseline = measure(&template, false);
                (baseline, candidate)
            };
            if sample > 0 {
                speedups.push(baseline.as_secs_f64() / candidate.as_secs_f64());
            }
        }
        speedups.sort_by(f64::total_cmp);
        println!(
            "accelerated setup ownership benchmark: speedup={:.6}",
            speedups[speedups.len() / 2]
        );
    }

    #[tokio::test]
    async fn request_peek_and_consumption_reuse_the_connection_buffer() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
            .await
            .expect("bind test listener");
        let address = listener.local_addr().expect("test listener address");
        let client = tokio::spawn(async move {
            let mut stream = tokio::net::TcpStream::connect(address)
                .await
                .expect("connect test client");
            tokio::io::AsyncWriteExt::write_all(
                &mut stream,
                b"GET /api/cache/cas/key?tenant_id=tenant HTTP/1.1\r\nhost: localhost\r\ncontent-length: 4\r\n\r\nbody",
            )
            .await
            .expect("write test request");
        });
        let (mut server, _) = listener.accept().await.expect("accept test client");
        let mut header_buffer = vec![0_u8; MAX_HEADER_BYTES];
        let allocation = header_buffer.as_ptr();

        let request = peek_request(&server, &mut header_buffer)
            .await
            .expect("peek request")
            .expect("complete request");
        consume_headers(&mut server, request.header_len, &mut header_buffer)
            .await
            .expect("consume headers");

        assert_eq!(header_buffer.as_ptr(), allocation);
        let mut body = [0_u8; 4];
        tokio::io::AsyncReadExt::read_exact(&mut server, &mut body)
            .await
            .expect("read unconsumed body");
        assert_eq!(&body, b"body");
        client.await.expect("test client task");
    }

    fn test_request_context(request_id: &str, route: &str) -> Arc<RequestContext> {
        RequestContext::new(
            Instant::now(),
            request_id.into(),
            "GET",
            route.to_owned(),
            RequestLogPolicy {
                sample_rate: 0.0,
                slow_request_threshold: Duration::from_secs(30),
                warning_log_interval: Duration::from_secs(60),
            },
            tracing::Span::none(),
        )
    }

    #[test]
    fn client_hangups_are_not_server_errors() {
        for kind in [
            std::io::ErrorKind::BrokenPipe,
            std::io::ErrorKind::ConnectionReset,
            std::io::ErrorKind::ConnectionAborted,
        ] {
            let failure = TransferFailure::classify(&std::io::Error::from(kind));
            assert_eq!(failure, TransferFailure::ClientAborted, "{kind:?}");
            assert_eq!(failure.result(), "client_aborted");
            assert!(
                !failure.status().is_server_error(),
                "{kind:?} must not be counted as a 5xx"
            );
            assert_eq!(failure.status().as_u16(), 499);
        }
    }

    #[test]
    fn write_stalls_and_short_transfers_stay_server_errors() {
        for kind in [std::io::ErrorKind::WouldBlock, std::io::ErrorKind::TimedOut] {
            let failure = TransferFailure::classify(&std::io::Error::from(kind));
            assert_eq!(failure, TransferFailure::WriteTimeout, "{kind:?}");
            assert_eq!(failure.result(), "write_timeout");
            assert!(failure.status().is_server_error(), "{kind:?}");
        }

        let incomplete = TransferFailure::classify(&std::io::Error::new(
            std::io::ErrorKind::UnexpectedEof,
            "sendfile transferred 1 bytes but expected 2",
        ));
        assert_eq!(incomplete, TransferFailure::Incomplete);
        assert_eq!(incomplete.result(), "incomplete");
        assert!(incomplete.status().is_server_error());

        let other = TransferFailure::classify(&std::io::Error::other("disk fell over"));
        assert_eq!(other, TransferFailure::Failed);
        assert_eq!(other.result(), "error");
        assert!(other.status().is_server_error());
    }

    #[cfg(target_os = "linux")]
    #[tokio::test]
    async fn accelerated_download_resumes_after_a_real_disconnect() {
        for mode in [
            super::AcceleratedFileServingMode::Sendfile,
            super::AcceleratedFileServingMode::Splice,
        ] {
            tokio::time::timeout(Duration::from_secs(10), assert_disconnect_and_resume(mode))
                .await
                .unwrap_or_else(|_| panic!("{} disconnect and resume timed out", mode.as_str()));
        }
    }

    #[cfg(target_os = "linux")]
    async fn assert_disconnect_and_resume(mode: super::AcceleratedFileServingMode) {
        use tokio::{
            io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
            net::TcpSocket,
            sync::{Semaphore, watch},
        };

        async fn read_head(client: &mut BufReader<tokio::net::TcpStream>) -> String {
            let mut headers = String::new();
            loop {
                let start = headers.len();
                assert_ne!(
                    client.read_line(&mut headers).await.unwrap(),
                    0,
                    "EOF in headers"
                );
                if &headers[start..] == "\r\n" {
                    return headers;
                }
            }
        }

        let context = crate::test_support::test_context(|config| {
            config.accelerated_file_serving.mode = mode;
        })
        .await;
        let payload: Vec<u8> = (0..2 * 1024 * 1024_usize)
            .map(|i| (i * 97 + (i >> 8) * 31 + (i >> 16)) as u8)
            .collect();
        context
            .state
            .store
            .persist_artifact_from_bytes(
                ArtifactProducer::Xcode,
                "ios",
                &super::blob_key("resumable"),
                "application/octet-stream",
                &payload,
            )
            .await
            .expect("persist file-backed artifact");

        let listener = TcpSocket::new_v4().unwrap();
        // Accepted sockets inherit this limit. The full payload cannot drain
        // into kernel buffers before the first client resets the connection.
        listener.set_send_buffer_size(64 * 1024).unwrap();
        listener.bind("127.0.0.1:0".parse().unwrap()).unwrap();
        let listener = listener.listen(2).unwrap();
        let addr = listener.local_addr().unwrap();
        let (_shutdown_tx, shutdown) = watch::channel(false);
        let semaphore = Arc::new(Semaphore::new(1));
        let get = async |socket: TcpSocket, range_headers: &str| {
            let mut client = socket.connect(addr).await.expect("connect test client");
            let (server, _) = listener.accept().await.expect("accept test client");
            let task = tokio::spawn(super::serve_connection(
                server,
                axum::Router::new(), // A fallback response cannot pass this test.
                context.state.clone(),
                context.state.config.accelerated_file_serving.clone(),
                semaphore.clone(),
                |_| {},
                tokio::time::Instant::now(),
                shutdown.clone(),
                shutdown.clone(),
            ));
            let tenant = &context.state.config.tenant_id;
            client.write_all(format!(
                "GET /api/cache/cas/resumable?tenant_id={tenant}&namespace_id=ios HTTP/1.1\r\n\
                 Host: localhost\r\nConnection: close\r\n{range_headers}\r\n"
            ).as_bytes()).await.expect("send GET");
            (BufReader::new(client), task)
        };

        let socket = TcpSocket::new_v4().unwrap();
        socket.set_recv_buffer_size(32 * 1024).unwrap();
        // Zero linger resets immediately; only a positive timeout can block on drop.
        #[allow(deprecated)]
        socket.set_linger(Some(Duration::ZERO)).unwrap(); // Drop sends a TCP reset.
        let (mut client, first) = get(socket, "").await;
        let headers = read_head(&mut client).await;
        assert!(headers.starts_with("HTTP/1.1 200 OK\r\n"), "{headers}");
        let etag = headers
            .lines()
            .find_map(|line| line.strip_prefix("etag: "))
            .expect("first download must advertise a validator");
        let mut downloaded = vec![0; 73_193];
        client
            .read_exact(&mut downloaded)
            .await
            .expect("receive part of the artifact");
        assert!(
            downloaded == payload[..downloaded.len()],
            "first response must carry the prefix"
        );
        drop(client);
        first
            .await
            .expect("first connection task")
            .expect_err("interrupted body must fail");

        let reads = "kura_artifact_reads_total_total";
        let ok = format!(r#"{reads}{{producer="xcode",result="ok"}}"#);
        let aborted = format!(r#"{reads}{{producer="xcode",result="client_aborted"}} 1"#);
        let rendered = context.state.metrics.render();
        assert!(rendered.lines().any(|line| line == aborted), "{rendered}");
        assert!(
            !rendered.contains(&ok),
            "a disconnected transfer is not a success"
        );
        assert!(
            !rendered.contains(r#"status="500""#),
            "a disconnect is not a 5xx"
        );

        let offset = downloaded.len();
        let range_headers = format!("Range: bytes={offset}-\r\nIf-Range: {etag}\r\n");
        let (mut client, resumed) = get(TcpSocket::new_v4().unwrap(), &range_headers).await;
        let headers = read_head(&mut client).await;
        assert!(
            headers.starts_with("HTTP/1.1 206 Partial Content\r\n"),
            "{headers}"
        );
        let size = payload.len();
        assert!(
            headers.contains(&format!(
                "content-range: bytes {offset}-{}/{size}\r\n",
                size - 1
            )),
            "{headers}"
        );
        assert!(
            headers.contains(&format!("content-length: {}\r\n", size - offset)),
            "{headers}"
        );
        client
            .read_to_end(&mut downloaded)
            .await
            .expect("receive remainder of artifact");
        resumed
            .await
            .expect("resume connection task")
            .expect("resume completes");
        assert!(
            downloaded == payload,
            "resuming must reconstruct the original bytes"
        );
        let rendered = context.state.metrics.render();
        assert!(
            rendered.lines().any(|line| line == format!("{ok} 1")),
            "{rendered}"
        );
    }

    fn parsed_with_headers(headers: &[(&str, &str)]) -> ParsedRequest {
        let mut raw = String::from("GET /api/cache/cas/hash HTTP/1.1\r\n");
        for (name, value) in headers {
            raw.push_str(name);
            raw.push_str(": ");
            raw.push_str(value);
            raw.push_str("\r\n");
        }
        raw.push_str("\r\n");
        parse_request(raw.as_bytes())
            .expect("test headers should parse")
            .expect("test headers should be complete")
    }

    #[test]
    fn keep_alive_defaults_on_and_disables_for_close_or_unconsumed_body() {
        assert!(request_wants_keep_alive(&parsed_with_headers(&[(
            "host",
            "localhost"
        )])));
        assert!(request_wants_keep_alive(&parsed_with_headers(&[(
            "connection",
            "keep-alive"
        )])));
        assert!(request_wants_keep_alive(&parsed_with_headers(&[(
            "content-length",
            "0"
        )])));

        assert!(!request_wants_keep_alive(&parsed_with_headers(&[(
            "connection",
            "close"
        )])));
        assert!(!request_wants_keep_alive(&parsed_with_headers(&[(
            "connection",
            "keep-alive, close"
        )])));
        assert!(!request_wants_keep_alive(&parsed_with_headers(&[(
            "content-length",
            "10"
        )])));
        assert!(!request_wants_keep_alive(&parsed_with_headers(&[(
            "transfer-encoding",
            "chunked"
        )])));
    }

    #[test]
    fn parses_xcode_artifact_request() {
        let request = artifact_request(
            "/api/cache/cas/hash?account_handle=acme&project_handle=ios",
            "acme",
        )
        .expect("request should parse");

        assert_eq!(request.producer, ArtifactProducer::Xcode);
        assert_eq!(request.namespace_id, "ios");
        assert_eq!(request.key, "blob/hash");
        assert_eq!(request.artifact_hash.as_deref(), Some("hash"));
    }

    #[test]
    fn parses_module_artifact_request() {
        let request = artifact_request(
            "/api/cache/module/cache?tenant_id=acme&namespace_id=ios&cache_category=builds&hash=abc&name=App",
            "acme",
        )
        .expect("request should parse");

        assert_eq!(request.producer, ArtifactProducer::Module);
        assert_eq!(request.namespace_id, "ios");
        assert_eq!(request.key, "builds/abc/App");
        assert_eq!(request.artifact_hash.as_deref(), Some("abc"));
    }

    #[test]
    fn module_nx_and_metro_requests_carry_auth_artifact_hash() {
        let nx = artifact_request("/v1/cache/nx-hash", "acme").expect("nx request should parse");
        assert_eq!(nx.artifact_hash.as_deref(), Some("nx-hash"));

        let metro = artifact_request("/api/metro/cache/metro-key", "acme")
            .expect("metro request should parse");
        assert_eq!(metro.artifact_hash.as_deref(), Some("metro-key"));
    }

    #[test]
    fn error_bodies_match_the_axum_error_shape() {
        // Auth denials share this helper with the shed above, so both answer the
        // `application/json` the routes publish rather than the plain text the
        // accelerated path used to write.
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&json_error_body("nope"))
                .expect("body should be JSON"),
            serde_json::json!({ "message": "nope" })
        );
    }

    #[test]
    fn sanitizes_content_type_with_unsafe_characters() {
        assert_eq!(sanitized_content_type("application/zip"), "application/zip");
        assert_eq!(
            sanitized_content_type("text/plain\r\nset-cookie: x=y"),
            "application/octet-stream"
        );
    }

    #[tokio::test(start_paused = true)]
    async fn accelerator_sends_retryable_error_before_success_when_memory_is_exhausted() {
        let context = crate::test_support::test_context(|_| {}).await;
        let response_pool_bytes = context
            .state
            .memory
            .foreground_response_streaming_pool_bytes();
        let pool_hog = context
            .state
            .memory
            .acquire_response_stream_memory(
                response_pool_bytes,
                "http",
                ResponseStreamAdmissionPatience::Blocking,
            )
            .await
            .expect("response pool should be available before the test");
        let elastic_pool_hog = context
            .state
            .memory
            .acquire_response_stream_memory(
                context
                    .state
                    .memory
                    .elastic_foreground_response_streaming_pool_bytes(),
                "http",
                ResponseStreamAdmissionPatience::Blocking,
            )
            .await
            .expect("elastic response pool should be available before the test");

        let path = context.state.config.tmp_dir.join("accelerated-artifact");
        std::fs::write(&path, b"artifact").expect("write accelerated artifact");
        let file = AcceleratedArtifactFile {
            handle: Arc::new(
                context
                    .state
                    .io
                    .open_persistent_read_file(&path)
                    .await
                    .expect("open accelerated artifact"),
            ),
            offset: 0,
            size: 8,
            content_type: "application/octet-stream".into(),
            version_ms: 1,
            content_sha256: None,
        };
        let range = ServedRange::full(file.size);
        let candidate = AcceleratedCandidate {
            header_len: 0,
            transfer: ArtifactRequest {
                producer: ArtifactProducer::Xcode,
                tenant_id: context.state.config.tenant_id.clone(),
                namespace_id: "ios".into(),
                key: "blob/hash".into(),
                analytics_key: None,
                artifact_hash: Some("hash".into()),
                route: "/api/cache/cas/{id}",
                path: "/api/cache/cas/hash".into(),
            }
            .into(),
            file,
            range,
            origin: None,
        };
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
            .await
            .expect("bind test listener");
        let address = listener.local_addr().expect("test listener address");
        let mut client = tokio::net::TcpStream::connect(address)
            .await
            .expect("connect test client");
        let (server, _) = listener.accept().await.expect("accept test client");

        let reuse = serve_accelerated(
            server,
            &context.state,
            &context.state.config.accelerated_file_serving,
            candidate,
            test_request_context("accelerated-test", "/api/cache/cas/{id}"),
            false,
        )
        .await
        .expect("accelerated response should complete");
        assert!(reuse.is_none());
        let mut response = Vec::new();
        tokio::io::AsyncReadExt::read_to_end(&mut client, &mut response)
            .await
            .expect("read accelerated response");
        let response = String::from_utf8(response).expect("response should be valid UTF-8");
        assert!(response.starts_with("HTTP/1.1 429 Too Many Requests\r\n"));
        // The published contract declares `application/json` for this status, and a
        // generated client checks the content type before it decodes the status, so
        // these bytes have to match what the Axum path writes.
        assert!(response.contains("content-type: application/json\r\n"));
        assert!(response.contains("x-request-id: accelerated-test\r\n"));
        let body = response
            .split_once("\r\n\r\n")
            .expect("response should have a body")
            .1;
        let body: serde_json::Value = serde_json::from_str(body).expect("body should be JSON");
        assert_eq!(
            body,
            serde_json::json!({
                "message": "The server is limiting concurrent artifact response streams; retry shortly"
            })
        );
        let retry_after: u64 = response
            .lines()
            .find_map(|line| line.strip_prefix("retry-after: "))
            .expect("shed must be retryable")
            .trim()
            .parse()
            .expect("numeric retry-after");
        assert!(
            (crate::backpressure::MIN_RETRY_AFTER_SECONDS
                ..=crate::backpressure::SATURATED_RETRY_AFTER_CEILING_SECONDS)
                .contains(&retry_after),
            "retry-after {retry_after} outside the jittered window"
        );
        assert!(!response.contains("200 OK"));

        drop((elastic_pool_hog, pool_hog));
    }

    /// The sendfile/splice body path only exists on Linux, so the 206 wire
    /// format is asserted where it actually runs.
    #[cfg(target_os = "linux")]
    #[tokio::test]
    async fn an_accelerated_ranged_read_writes_a_206_and_only_the_requested_tail() {
        let context = crate::test_support::test_context(|_| {}).await;
        let path = context.state.config.tmp_dir.join("ranged-artifact");
        std::fs::write(&path, b"previous0123456789next").expect("write segment with neighbors");
        let file = AcceleratedArtifactFile {
            handle: Arc::new(
                context
                    .state
                    .io
                    .open_persistent_read_file(&path)
                    .await
                    .expect("open accelerated artifact"),
            ),
            offset: 8,
            size: 10,
            content_type: "application/octet-stream".into(),
            version_ms: 1,
            content_sha256: None,
        };
        let crate::artifact::range::RangeOutcome::Partial(range) =
            crate::artifact::range::resolve_range(Some("bytes=6-"), file.size)
        else {
            panic!("expected a partial range");
        };
        let candidate = AcceleratedCandidate {
            header_len: 0,
            transfer: ArtifactRequest {
                producer: ArtifactProducer::Module,
                tenant_id: context.state.config.tenant_id.clone(),
                namespace_id: "ios".into(),
                key: "builds/hash/Module.framework".into(),
                analytics_key: None,
                artifact_hash: Some("hash".into()),
                route: "/api/cache/module/{id}",
                path: "/api/cache/module/hash".into(),
            }
            .into(),
            file,
            range,
            origin: None,
        };

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
            .await
            .expect("bind test listener");
        let address = listener.local_addr().expect("test listener address");
        let mut client = tokio::net::TcpStream::connect(address)
            .await
            .expect("connect test client");
        let (server, _) = listener.accept().await.expect("accept test client");

        serve_accelerated(
            server,
            &context.state,
            &context.state.config.accelerated_file_serving,
            candidate,
            test_request_context("ranged-transfer-test", "/api/cache/module/{id}"),
            false,
        )
        .await
        .expect("ranged accelerated transfer should succeed");

        let mut response = Vec::new();
        tokio::io::AsyncReadExt::read_to_end(&mut client, &mut response)
            .await
            .expect("read accelerated response");
        let response = String::from_utf8(response).expect("response should be valid UTF-8");
        assert!(
            response.starts_with("HTTP/1.1 206 Partial Content\r\n"),
            "got: {response}"
        );
        assert!(
            response.contains("content-range: bytes 6-9/10\r\n"),
            "got: {response}"
        );
        assert!(
            response.contains("content-length: 4\r\n"),
            "got: {response}"
        );
        assert!(
            response.contains("accept-ranges: bytes\r\n"),
            "got: {response}"
        );
        assert!(response.ends_with("\r\n\r\n6789"), "got: {response}");
    }

    /// A full accelerated response must still say resume is on offer, or a
    /// client has no reason to try one after a transfer dies.
    #[cfg(target_os = "linux")]
    #[tokio::test]
    async fn an_accelerated_full_read_advertises_accept_ranges_without_claiming_partial() {
        let context = crate::test_support::test_context(|_| {}).await;
        let path = context.state.config.tmp_dir.join("full-artifact");
        std::fs::write(&path, b"0123456789").expect("write accelerated artifact");
        let file = AcceleratedArtifactFile {
            handle: Arc::new(
                context
                    .state
                    .io
                    .open_persistent_read_file(&path)
                    .await
                    .expect("open accelerated artifact"),
            ),
            offset: 0,
            size: 10,
            content_type: "application/octet-stream".into(),
            version_ms: 1,
            content_sha256: None,
        };
        let range = ServedRange::full(file.size);
        let candidate = AcceleratedCandidate {
            header_len: 0,
            transfer: ArtifactRequest {
                producer: ArtifactProducer::Module,
                tenant_id: context.state.config.tenant_id.clone(),
                namespace_id: "ios".into(),
                key: "builds/hash/Module.framework".into(),
                analytics_key: None,
                artifact_hash: Some("hash".into()),
                route: "/api/cache/module/{id}",
                path: "/api/cache/module/hash".into(),
            }
            .into(),
            file,
            range,
            origin: None,
        };

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
            .await
            .expect("bind test listener");
        let address = listener.local_addr().expect("test listener address");
        let mut client = tokio::net::TcpStream::connect(address)
            .await
            .expect("connect test client");
        let (server, _) = listener.accept().await.expect("accept test client");

        serve_accelerated(
            server,
            &context.state,
            &context.state.config.accelerated_file_serving,
            candidate,
            test_request_context("full-transfer-test", "/api/cache/module/{id}"),
            false,
        )
        .await
        .expect("full accelerated transfer should succeed");

        let mut response = Vec::new();
        tokio::io::AsyncReadExt::read_to_end(&mut client, &mut response)
            .await
            .expect("read accelerated response");
        let response = String::from_utf8(response).expect("response should be valid UTF-8");
        assert!(
            response.starts_with("HTTP/1.1 200 OK\r\n"),
            "got: {response}"
        );
        assert!(
            response.contains("accept-ranges: bytes\r\n"),
            "got: {response}"
        );
        assert!(!response.contains("content-range:"), "got: {response}");
        assert!(response.ends_with("\r\n\r\n0123456789"), "got: {response}");
    }

    #[tokio::test]
    async fn accelerated_reads_release_file_cache_only_under_memory_pressure() {
        let directory = tempdir().expect("temporary directory");
        let path = directory.path().join("artifact");
        let size = system_page_bytes();
        let artifact = std::fs::File::create(&path).expect("create artifact");
        artifact.set_len(size).expect("size artifact");
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let io = IoController::new(
            metrics.clone(),
            4,
            Duration::from_secs(1),
            vec![directory.path().to_path_buf()],
        )
        .expect("create input-output controller");
        let file = AcceleratedArtifactFile {
            handle: Arc::new(
                io.open_persistent_read_file(&path)
                    .await
                    .expect("open artifact"),
            ),
            offset: 0,
            size,
            content_type: "application/octet-stream".into(),
            version_ms: 1,
            content_sha256: None,
        };
        let memory = MemoryController::new(metrics, 100, 200);

        let mut cache_drop =
            AcceleratedReadCacheDrop::new(1024 * 1024, &file, ServedRange::full(size));
        cache_drop.observe_progress(&file, &memory, file.size, false);
        assert_eq!(cache_drop.advised_bytes, 0);
        memory.observe(100);
        cache_drop.observe_progress(&file, &memory, file.size, false);
        assert_eq!(cache_drop.advised_bytes, size);
    }

    #[tokio::test]
    async fn accelerated_reads_release_file_cache_incrementally() {
        let directory = tempdir().expect("temporary directory");
        let path = directory.path().join("large-artifact");
        let chunk_bytes = 1024 * 1024;
        let size = 2 * chunk_bytes as u64;
        let offset = 100;
        let artifact = std::fs::File::create(&path).expect("create artifact");
        artifact.set_len(size + offset).expect("size artifact");
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let io = IoController::new(
            metrics.clone(),
            4,
            Duration::from_secs(1),
            vec![directory.path().to_path_buf()],
        )
        .expect("create input-output controller");
        let file = AcceleratedArtifactFile {
            handle: Arc::new(
                io.open_persistent_read_file(&path)
                    .await
                    .expect("open artifact"),
            ),
            offset,
            size,
            content_type: "application/octet-stream".into(),
            version_ms: 1,
            content_sha256: None,
        };
        let memory = MemoryController::new(metrics, 100, 200);
        memory.observe(100);
        let mut cache_drop =
            AcceleratedReadCacheDrop::new(chunk_bytes, &file, ServedRange::full(size));

        cache_drop.observe_progress(&file, &memory, chunk_bytes as u64, false);
        assert_eq!(
            cache_drop.advised_bytes,
            chunk_bytes as u64 - cache_drop.page_bytes
        );
        cache_drop.observe_progress(
            &file,
            &memory,
            chunk_bytes as u64 + cache_drop.page_bytes,
            false,
        );
        assert_eq!(
            cache_drop.advised_bytes,
            chunk_bytes as u64 - cache_drop.page_bytes
        );
        cache_drop.observe_progress(&file, &memory, size, false);
        assert_eq!(cache_drop.advised_bytes, size - cache_drop.page_bytes);
    }

    #[test]
    fn decodes_the_query_like_the_router_and_declines_repeated_targets() {
        let request = artifact_request(
            "/api/cache/cas/hash?account%5Fhandle=ac%6De&project_handle=app%2Da",
            "acme",
        )
        .expect("request should parse");
        assert_eq!(request.tenant_id, "acme");
        assert_eq!(request.namespace_id, "app-a");

        for query in [
            "tenant_id=acme&namespace_id=app-a&namespace_id=app-a",
            "tenant_id=acme&namespace_id=app-a&namespace%5Fid=app-b",
            "tenant_id=acme&namespace_id=app-a&project_handle=app-b",
            "tenant_id=acme&account_handle=acme&namespace_id=app-a",
            "tenant_id=acme&namespace_id=app-a&upload_id=a&upload_id=b",
        ] {
            assert!(
                artifact_request(&format!("/api/cache/cas/hash?{query}"), "acme").is_none(),
                "{query}"
            );
            assert!(
                artifact_request(&format!("/v1/cache/hash?{query}"), "acme").is_none(),
                "{query}"
            );
        }
    }

    #[test]
    fn rejects_cross_tenant_requests() {
        assert!(artifact_request("/api/cache/gradle/cache?tenant_id=other", "acme").is_none());
    }

    #[test]
    fn parses_http_request_without_consuming_body() {
        let parsed = parse_request(
            b"GET /api/cache/cas/hash?tenant_id=acme HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer tok\r\n\r\n",
        )
        .expect("request should parse")
        .expect("request should be complete");

        assert_eq!(parsed.method, "GET");
        assert_eq!(parsed.version, 1);
        assert_eq!(parsed.header_len, 95);
        assert_eq!(parsed.authorization.as_deref(), Some("Bearer tok"));
        assert!(parsed.wants_keep_alive);
    }

    #[tokio::test]
    async fn serve_hyper_recycles_connections_gracefully_on_drain() {
        use std::time::Duration;

        use axum::{
            Router,
            body::Body,
            http::{Request, StatusCode},
            routing::get,
        };
        use hyper_util::rt::{TokioExecutor, TokioIo};
        use tokio::sync::watch;

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (shutdown_tx, shutdown_rx) = watch::channel(false);
        let router = Router::new().route("/ping", get(|| async { "pong" }));
        let server = tokio::spawn(async move {
            let (stream, _) = listener.accept().await.unwrap();
            super::serve_hyper(
                stream,
                router,
                |_| {},
                tokio::time::Instant::now(),
                shutdown_rx,
                watch::channel(false).1,
            )
            .await
        });

        // A raw HTTP/2 prior-knowledge client, the transport shape gRPC
        // channels use on the co-hosted plaintext port.
        let stream = tokio::net::TcpStream::connect(addr).await.unwrap();
        let (mut send_request, connection) =
            hyper::client::conn::http2::handshake(TokioExecutor::new(), TokioIo::new(stream))
                .await
                .expect("h2c handshake");
        let client_connection = tokio::spawn(connection);

        let response = send_request
            .send_request(
                Request::builder()
                    .uri(format!("http://{addr}/ping"))
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .expect("request before drain succeeds");
        assert_eq!(response.status(), StatusCode::OK);

        shutdown_tx.send(true).unwrap();

        // Drain must recycle the connection gracefully: the server sends
        // GOAWAY and both ends resolve cleanly well within the grace period,
        // instead of the client hanging until the connection is severed.
        let server_result = tokio::time::timeout(Duration::from_secs(5), server)
            .await
            .expect("server connection should close after drain GOAWAY")
            .unwrap();
        assert!(
            server_result.is_ok(),
            "server side should close cleanly: {server_result:?}"
        );
        let client_result = tokio::time::timeout(Duration::from_secs(5), client_connection)
            .await
            .expect("client connection should observe the GOAWAY close")
            .unwrap();
        assert!(
            client_result.is_ok(),
            "client should see a clean GOAWAY close: {client_result:?}"
        );
    }

    #[tokio::test]
    async fn warn_listener_reports_connection_errors_with_their_cause() {
        use std::{
            io,
            sync::{Arc, Mutex},
            time::Duration,
        };

        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        #[derive(Clone, Default)]
        struct Capture(Arc<Mutex<Vec<u8>>>);

        impl io::Write for Capture {
            fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
                self.0
                    .lock()
                    .expect("capture lock")
                    .extend_from_slice(bytes);
                Ok(bytes.len())
            }

            fn flush(&mut self) -> io::Result<()> {
                Ok(())
            }
        }

        let capture = Capture::default();
        let writer = capture.clone();
        let subscriber = tracing_subscriber::fmt()
            .with_ansi(false)
            .with_max_level(tracing::Level::DEBUG)
            .with_writer(move || writer.clone())
            .finish();
        let _subscriber = tracing::subscriber::set_default(subscriber);

        let context = crate::test_support::test_context(|_| {}).await;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (_shutdown_tx, shutdown_rx) = tokio::sync::watch::channel(false);
        let (_drain_tx, drain_rx) = tokio::sync::watch::channel(false);
        let server = tokio::spawn(super::serve_public_http(
            listener,
            axum::Router::new(),
            context.state.clone(),
            crate::config::AcceleratedFileServingConfig {
                enabled: false,
                ..context.state.config.accelerated_file_serving.clone()
            },
            shutdown_rx,
            drain_rx,
            |_| {},
            super::ConnectionErrorLog::Warn,
        ));

        // The HTTP/2 preface and an empty SETTINGS, then a DATA frame on
        // stream 0, which the server must treat as a connection error.
        let mut stream = tokio::net::TcpStream::connect(addr).await.unwrap();
        stream
            .write_all(b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")
            .await
            .unwrap();
        stream
            .write_all(&[0, 0, 0, 0x4, 0, 0, 0, 0, 0])
            .await
            .unwrap();
        stream
            .write_all(&[0, 0, 1, 0x0, 0, 0, 0, 0, 0, 0])
            .await
            .unwrap();
        let mut received = Vec::new();
        let _ =
            tokio::time::timeout(Duration::from_secs(5), stream.read_to_end(&mut received)).await;

        let logged = tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                let output =
                    String::from_utf8_lossy(&capture.0.lock().expect("capture lock")).into_owned();
                if output.contains("public HTTP connection failed") {
                    return output;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .expect("the broken connection should be logged");
        server.abort();

        let line = logged
            .lines()
            .find(|line| line.contains("public HTTP connection failed"))
            .unwrap();
        assert!(line.contains(" WARN "), "{line}");
        assert!(line.contains(&format!("listener={addr}")), "{line}");
        assert!(line.contains("peer=127.0.0.1:"), "{line}");
        assert!(line.contains("connection_age_ms="), "{line}");
        assert!(
            line.contains(
                "http2 error -> connection error detected: unspecific protocol error detected"
            ),
            "{line}"
        );
    }

    #[test]
    fn preface_probe_classifies_split_reads() {
        let probe = |reads: &[&[u8]]| {
            let (protocol_tx, protocol) = tokio::sync::watch::channel(None);
            let mut probe = super::PrefaceProbe {
                inner: (),
                matched: 0,
                protocol: Some(protocol_tx),
            };
            for read in reads {
                probe.observe(read);
            }
            *protocol.borrow()
        };
        assert_eq!(
            probe(&[b"PRI * HTTP", b"/2.0\r\n\r\nSM\r\n\r\n\0\0"]),
            Some(true)
        );
        assert_eq!(probe(&[b"PRI * HTTP"]), None);
        assert_eq!(probe(&[b"GET /up HTTP/1.1\r\n"]), Some(false));
        assert_eq!(probe(&[b"PRI", b""]), Some(false));
    }

    // The transfer socket is unbuffered with `TCP_NODELAY`, so each write is
    // a system call and a segment of its own.
    #[test]
    fn response_head_reaches_the_socket_in_one_write() {
        #[derive(Default)]
        struct CountingWriter {
            writes: usize,
            bytes: Vec<u8>,
        }

        impl std::io::Write for CountingWriter {
            fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
                self.writes += 1;
                self.bytes.extend_from_slice(bytes);
                Ok(bytes.len())
            }

            fn flush(&mut self) -> std::io::Result<()> {
                Ok(())
            }
        }

        let checksum = "ab".repeat(32);
        let mut socket = CountingWriter::default();
        super::write_headers(
            &mut socket,
            206,
            "Partial Content",
            "application/octet-stream",
            100,
            Some("bytes 5-104/2000"),
            Some("\"17-2000\""),
            Some(&checksum),
            "request-1",
            true,
        )
        .expect("head should be written");

        assert_eq!(socket.writes, 1);
        assert_eq!(
            String::from_utf8(socket.bytes).expect("head is ASCII"),
            format!(
                "HTTP/1.1 206 Partial Content\r\ncontent-length: 100\r\ncontent-type: application/octet-stream\r\naccept-ranges: bytes\r\nx-request-id: request-1\r\nconnection: keep-alive\r\ncontent-range: bytes 5-104/2000\r\netag: \"17-2000\"\r\ntuist-checksum-sha256: {checksum}\r\n\r\n"
            )
        );
    }

    // `send_response_head` passes `MSG_MORE` only when body bytes follow so the
    // head coalesces with the first body segment. A zero-byte response must
    // flush without waiting on Linux's ~200 ms cork timer, and a tiny body must
    // uncork the head immediately on a reused keep-alive connection.
    #[cfg(target_os = "linux")]
    #[tokio::test]
    async fn accelerated_empty_and_tiny_responses_flush_without_cork_delay() {
        use tokio::io::AsyncReadExt;

        let context = crate::test_support::test_context(|_| {}).await;

        for mode in [
            super::AcceleratedFileServingMode::Sendfile,
            super::AcceleratedFileServingMode::Splice,
        ] {
            let mut config = context.state.config.accelerated_file_serving.clone();
            config.mode = mode;

            let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
                .await
                .expect("bind test listener");
            let address = listener.local_addr().expect("test listener address");
            let mut client = tokio::net::TcpStream::connect(address)
                .await
                .expect("connect test client");
            let (mut server, _) = listener.accept().await.expect("accept test client");
            server.set_nodelay(true).expect("enable TCP_NODELAY");

            for (idx, payload) in [b"".as_slice(), b"0123456789".as_slice()]
                .into_iter()
                .enumerate()
            {
                let path = context
                    .state
                    .config
                    .tmp_dir
                    .join(format!("flush-{}-{idx}", mode.as_str()));
                std::fs::write(&path, payload).expect("write test payload");
                let file = AcceleratedArtifactFile {
                    handle: Arc::new(
                        context
                            .state
                            .io
                            .open_persistent_read_file(&path)
                            .await
                            .expect("open test artifact"),
                    ),
                    offset: 0,
                    size: payload.len() as u64,
                    content_type: "application/octet-stream".into(),
                    version_ms: 1,
                    content_sha256: None,
                };
                let candidate = AcceleratedCandidate {
                    header_len: 0,
                    transfer: ArtifactRequest {
                        producer: ArtifactProducer::Gradle,
                        tenant_id: context.state.config.tenant_id.clone(),
                        namespace_id: "bench".into(),
                        key: format!("key-{idx}"),
                        analytics_key: None,
                        artifact_hash: Some(format!("hash-{idx}")),
                        route: "/api/cache/gradle/{cache_key}",
                        path: format!("/api/cache/gradle/key-{idx}"),
                    }
                    .into(),
                    file,
                    range: ServedRange::full(payload.len() as u64),
                    origin: None,
                };

                let serve_task = tokio::spawn({
                    let state = context.state.clone();
                    let config = config.clone();
                    async move {
                        serve_accelerated(
                            server,
                            &state,
                            &config,
                            candidate,
                            test_request_context(
                                &format!("flush-{idx}"),
                                "/api/cache/gradle/{cache_key}",
                            ),
                            true,
                        )
                        .await
                    }
                });

                let mut received = Vec::new();
                let mut buf = [0_u8; 1024];
                let mut header_end = None;
                let response = tokio::time::timeout(Duration::from_millis(100), async {
                    loop {
                        let read = client.read(&mut buf).await.expect("read response");
                        assert!(read > 0, "unexpected EOF reading accelerated response");
                        received.extend_from_slice(&buf[..read]);
                        if header_end.is_none()
                            && let Some(pos) = received.windows(4).position(|w| w == b"\r\n\r\n")
                        {
                            header_end = Some(pos + 4);
                        }
                        if let Some(end) = header_end
                            && received.len() >= end + payload.len()
                        {
                            break (end, received);
                        }
                    }
                })
                .await
                .unwrap_or_else(|_| {
                    panic!(
                        "mode={} payload_len={} stalled past 100ms",
                        mode.as_str(),
                        payload.len()
                    )
                });

                let (end, received) = response;
                let head = std::str::from_utf8(&received[..end]).expect("ASCII response head");
                assert!(head.starts_with("HTTP/1.1 200 OK\r\n"), "head: {head}");
                assert!(
                    head.contains(&format!("content-length: {}\r\n", payload.len())),
                    "head: {head}"
                );
                assert_eq!(&received[end..], payload);

                server = serve_task
                    .await
                    .expect("serve task joined")
                    .expect("serve succeeded")
                    .expect("keep-alive stream returned");
            }
        }
    }
}
