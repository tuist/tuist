//! Remote transport over the Bazel Remote Execution API (REAPI), spoken by
//! kura's gRPC service.
//!
//! Mapping (Bazel-shaped, digest-function friction avoided entirely):
//! - An llcas action key K maps to the REAPI ActionCache key
//!   `Digest { hash: sha256(K), size: len(K) }`.
//! - Each llcas node is stored as ONE CAS blob whose content is the
//!   zstd-compressed `"TCP0" | u32 ref_count | (u32 len | digest)* | data`
//!   frame, addressed by sha256 of that content (REAPI-native).
//! - The ActionResult is the closure MANIFEST: one OutputFile per node in the
//!   value graph, `path` = the node's llcas digest in hex (root first),
//!   `digest` = the blob's sha256 digest. A reader learns every blob it needs
//!   in one round trip and fetches the missing set in one batch.
//! - Publication: FindMissingBlobs -> BatchUpdateBlobs (missing only, which
//!   makes cross-process upload dedup server-side) -> UpdateActionResult
//!   LAST, so a reader can never observe an entry whose graph is incomplete.

use std::cell::RefCell;
use std::io;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, OnceLock};
use std::time::{Duration, Instant};

pub use bazel_remote_apis::build::bazel::remote::execution::v2::Digest;
use bazel_remote_apis::build::bazel::remote::execution::v2::{
    self as reapi, action_cache_client::ActionCacheClient, batch_update_blobs_request,
    capabilities_client::CapabilitiesClient,
    content_addressable_storage_client::ContentAddressableStorageClient,
};
use futures_util::{stream, StreamExt};
use sha2::{Digest as _, Sha256};
use tonic::transport::{Channel, ClientTlsConfig, Endpoint};

use crate::token::TokenProvider;

#[derive(Default)]
pub struct OpStats {
    pub count: AtomicU64,
    pub total_ms: AtomicU64,
    pub max_ms: AtomicU64,
}

impl OpStats {
    pub fn record(&self, elapsed: Duration) {
        let ms = elapsed.as_millis() as u64;
        self.count.fetch_add(1, Ordering::Relaxed);
        self.total_ms.fetch_add(ms, Ordering::Relaxed);
        self.max_ms.fetch_max(ms, Ordering::Relaxed);
    }

    pub fn summary(&self) -> String {
        let count = self.count.load(Ordering::Relaxed);
        format!(
            "n={} sum={}ms max={}ms",
            count,
            self.total_ms.load(Ordering::Relaxed),
            self.max_ms.load(Ordering::Relaxed),
        )
    }
}

pub struct RemoteConfig {
    pub grpc_url: String,
    /// REAPI `instance_name`: the project segment only, NOT the `account/project`
    /// full handle. Kura derives the tenant (account) from the bearer token and
    /// builds the authz identifier as `{tenant}/{instance_name}`, so carrying the
    /// account here would double-count it (e.g. `tuist/tuist/tuist`, which no
    /// principal is granted). See `reapi_instance`.
    pub instance: String,
}

/// The REAPI `instance_name` for an `account/project` full handle: the project
/// segment only (everything after the first `/`). The account is conveyed to
/// Kura by the bearer token, so it must not also be part of `instance_name`.
pub fn reapi_instance(full_handle: &str) -> &str {
    full_handle
        .split_once('/')
        .map(|(_account, project)| project)
        .unwrap_or(full_handle)
}

pub struct Node {
    pub refs: Vec<Vec<u8>>,
    pub data: Vec<u8>,
}

/// One node of a value graph as it travels: the llcas digest identifies it to
/// the local CAS, the REAPI digest identifies its frame blob remotely.
#[derive(Clone, PartialEq)]
pub struct ManifestEntry {
    pub llcas_digest: Vec<u8>,
    pub blob: reapi::Digest,
    /// Frame bytes the server inlined into the GetActionResult response (see
    /// the `inline_output_files: ["*"]` request hint). `None` means the server
    /// did not inline this blob (older kura, or response budget exhausted) and
    /// it must be fetched via `batch_read` as before.
    pub contents: Option<Vec<u8>>,
}

// One request must stay under kura's 64MB decoding cap, with headroom.
const MAX_BATCH_BYTES: i64 = 32 << 20;
const MAX_CHUNK_REQUESTS: usize = 8;
// Generous because it is a per-RPC ceiling, not the dead-link detector (h2
// keepalive reaps dead connections in ~30s regardless): the snapshot fetch
// legitimately carries tens of MB in one unary response — measured 40s for
// 48MiB over a WAN link — and a 60s cap made slower links fail it
// systematically.
const RPC_TIMEOUT: Duration = Duration::from_secs(180);
const ATTEMPTS: usize = 3;
// How many times `batch_read` re-requests the subset of blobs a `BatchReadBlobs`
// call returned with a retryable per-blob status. This is a separate budget from
// `ATTEMPTS`: that one retries the RPC itself, which succeeds here -- the
// rejection rides on each response entry, so the RPC-level retry never sees it.
const BLOB_STATUS_ATTEMPTS: usize = 3;
// After a `batch_read` exhausts its per-blob retries with blobs still declined,
// how long the same `Remote` fails fast (no retries) instead. Long enough that a
// build's thousands of reads against a deterministically-pressured node don't
// each pay the retry ladder and pile read load onto it; short enough to re-probe
// for recovery several times within one build.
const PRESSURE_BACKOFF_MS: u64 = 30_000;
// The same idea for the PUBLICATION write path, which had no equivalent: every
// publication paid `retry_call`'s full ladder on every shed, and that ladder
// sleeps 200ms. A build publishing thousands of keys against a node shedding
// writes therefore spent hundreds of milliseconds per publication asleep in a
// publisher thread -- invisible in wall clock, because publications are
// background work, and visible only as `write_duration` in the build report.
//
// Shorter than the read window because a publication's retry is not a caller
// blocking on it, it is the proxy's 10s sweep: at 5s every sweep re-probes, so
// a node that recovers is picked up on the next one rather than waited out.
const WRITE_PRESSURE_BACKOFF_MS: u64 = 5_000;
// After a lookup ends UNAVAILABLE, how long the same `Remote` answers lookups
// without asking. A build blocks on every lookup, and a remote that is not
// answering can take tens of seconds to say so (the activation gateway holds a
// request for its whole activation wait first), so asking it again per lookup
// costs that wait per compile. Recovery is detected by a background probe, so
// the window only bounds how long a node that came straight back is ignored.
const LOOKUP_UNAVAILABLE_BACKOFF_MS: u64 = 5_000;
// After the server refuses a credential, how long the same `Remote` stops sending
// it. Each refused probe doubles the window up to the maximum; a new credential
// or an accepted request ends it.
const CREDENTIAL_REFUSAL_BACKOFF_MS: u64 = 60_000;
const MAX_CREDENTIAL_REFUSAL_BACKOFF_MS: u64 = 5 * 60_000;
// The background probe's lookup. Nothing publishes it, so a serving node
// answers NOT_FOUND, which is what closes the breaker.
const LOOKUP_PROBE_KEY: &[u8] = b"tuist-cas-plugin/lookup-probe";
const LOOKUP_SKIPPED: &str = "remote is not answering lookups; skipped without asking";
// The cache activation gateway's mark on an answer it gave without forwarding
// the request: it waited its full activation window and the instance still was
// not serving.
const ACTIVATION_HEADER: &str = "x-tuist-cache-activation";
const ACTIVATION_PENDING: &str = "pending";

pub(crate) fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|elapsed| elapsed.as_millis() as u64)
        .unwrap_or(0)
}

/// Delay between retries: the first retry is immediate -- the dominant
/// retryable condition is kura's graceful GOAWAY rotation, where re-issuing
/// on a fresh connection succeeds right away -- while later retries back off
/// so many concurrent fetches don't hammer a node that is genuinely
/// struggling.
const RETRY_BACKOFF: Duration = Duration::from_millis(200);

/// How kura refuses work while it drains before a restart. A draining replica
/// refuses every request until it exits, 20 s later in a hosted rollout, so the
/// refusal is retried on a new connection (see `RemoteChannel`) for as long as a
/// stale endpoint list may still route that connection back to it.
const DRAINING_MESSAGE: &str = "server is draining";
const DRAIN_RETRY_WINDOW: Duration = Duration::from_secs(5);
const DRAIN_RETRY_BACKOFF: Duration = Duration::from_millis(250);
const DRAIN_RETRY_MAX_BACKOFF: Duration = Duration::from_secs(1);

fn draining(status: &tonic::Status) -> bool {
    status.code() == tonic::Code::Unavailable
        && status.message() == DRAINING_MESSAGE
        && !activation_pending(status)
}

/// The retry policy every gRPC call shares: up to `attempts` tries on statuses
/// `should_retry` accepts, and, when more than one try is allowed, a draining
/// refusal retried for `DRAIN_RETRY_WINDOW` whatever `should_retry` says.
struct RetryLadder {
    attempts: usize,
    failures: usize,
    drain_refusals: u32,
    draining_since: Option<Instant>,
}

impl RetryLadder {
    fn new(attempts: usize) -> Self {
        Self {
            attempts,
            failures: 0,
            drain_refusals: 0,
            draining_since: None,
        }
    }

    /// How long to wait before re-issuing a call that failed with `status`, or
    /// `None` when the failure is final.
    fn next_delay(
        &mut self,
        status: &tonic::Status,
        should_retry: impl Fn(&tonic::Status) -> bool,
    ) -> Option<Duration> {
        if self.attempts > 1 && draining(status) {
            let elapsed = self
                .draining_since
                .get_or_insert_with(Instant::now)
                .elapsed();
            let remaining = DRAIN_RETRY_WINDOW.checked_sub(elapsed)?;
            let delay = match self.drain_refusals {
                0 => Duration::ZERO,
                refusals => (DRAIN_RETRY_BACKOFF * 2u32.pow((refusals - 1).min(8)))
                    .min(DRAIN_RETRY_MAX_BACKOFF),
            };
            self.drain_refusals += 1;
            return Some(delay.min(remaining));
        }
        self.failures += 1;
        if !should_retry(status) || self.failures >= self.attempts {
            return None;
        }
        Some(match self.failures {
            1 => Duration::ZERO,
            failures => RETRY_BACKOFF * (failures - 1) as u32,
        })
    }
}

/// Retries a synchronous gRPC call up to `ATTEMPTS` times on retryable statuses,
/// keeping the retry policy in one place. The caller maps success and terminal
/// errors (e.g. NotFound) at the call site.
fn retry_call<T>(op: impl FnMut() -> Result<T, tonic::Status>) -> Result<T, tonic::Status> {
    retry_call_if(op, retryable)
}

fn retry_call_if<T>(
    mut op: impl FnMut() -> Result<T, tonic::Status>,
    should_retry: impl Fn(&tonic::Status) -> bool,
) -> Result<T, tonic::Status> {
    let mut ladder = RetryLadder::new(ATTEMPTS);
    loop {
        match op() {
            Ok(value) => return Ok(value),
            Err(status) => match ladder.next_delay(&status, &should_retry) {
                Some(delay) => std::thread::sleep(delay),
                None => return Err(status),
            },
        }
    }
}

/// `retry_call` for a publication's write RPCs, with the ladder gated on a
/// per-`Remote` breaker.
///
/// The ladder exists for a node that is briefly unavailable. It is the wrong
/// answer for one that is deliberately shedding writes under load: the sleep
/// buys nothing (the outbox is full for as long as it is full), it costs a
/// publisher thread 200ms it could have spent on a publication that would
/// succeed, and re-issuing adds load to the node that is already saying it has
/// too much. So once a shed survives the ladder, the next publications make one
/// fail-fast attempt for `WRITE_PRESSURE_BACKOFF_MS`.
///
/// Failing fast is safe here in a way it would not be on the read path: a
/// publication's record is durable on disk and is deleted only once the
/// publication succeeds, so a refusal is retried by the next sweep rather than
/// lost. The one thing that must not happen is reporting it as published.
fn retry_write<T>(
    breaker: &AtomicU64,
    mut op: impl FnMut() -> Result<T, tonic::Status>,
) -> Result<T, tonic::Status> {
    let mut ladder = write_ladder(breaker);
    loop {
        match op() {
            Ok(value) => return Ok(value),
            Err(status) => match ladder.next_delay(&status, retryable) {
                Some(delay) => std::thread::sleep(delay),
                None => {
                    // Only a shed arms the breaker. An unreachable node
                    // (UNAVAILABLE) or a dropped connection is transient and
                    // unrelated to load, and failing publications fast for 5s
                    // because one connection blipped would turn a reconnect into a
                    // window of skipped publications.
                    if status.code() == tonic::Code::ResourceExhausted {
                        arm_write_pressure_backoff(breaker);
                    }
                    return Err(status);
                }
            },
        }
    }
}

fn write_ladder(breaker: &AtomicU64) -> RetryLadder {
    RetryLadder::new(if now_ms() < breaker.load(Ordering::Relaxed) {
        1
    } else {
        ATTEMPTS
    })
}

/// Opens a fresh fail-fast window, logging the transition once. Same
/// compare-exchange discipline as `arm_pressure_backoff`: eight publisher
/// threads race the same `Remote`, and a plain load-then-store would let every
/// one of them arm and log.
fn arm_write_pressure_backoff(breaker: &AtomicU64) {
    let now = now_ms();
    let mut current = breaker.load(Ordering::Relaxed);
    loop {
        if current > now {
            return;
        }
        match breaker.compare_exchange_weak(
            current,
            now + WRITE_PRESSURE_BACKOFF_MS,
            Ordering::Relaxed,
            Ordering::Relaxed,
        ) {
            Ok(_) => break,
            Err(observed) => current = observed,
        }
    }
    crate::log_line(&format!(
        "publish: server shedding writes under load; failing publications fast \
         for {}s (their records are kept and the next sweep retries)",
        WRITE_PRESSURE_BACKOFF_MS / 1000
    ));
}

/// Async counterpart of `retry_call_if`, for calls issued from within a tokio
/// task where blocking is not allowed. `op` is re-invoked (returning a fresh
/// future) per attempt.
async fn retry_call_async_if<T, F, Fut>(
    mut op: F,
    should_retry: impl Fn(&tonic::Status) -> bool,
) -> Result<T, tonic::Status>
where
    F: FnMut() -> Fut,
    Fut: std::future::Future<Output = Result<T, tonic::Status>>,
{
    let mut ladder = RetryLadder::new(ATTEMPTS);
    loop {
        match op().await {
            Ok(value) => return Ok(value),
            Err(status) => match ladder.next_delay(&status, &should_retry) {
                Some(delay) => tokio::time::sleep(delay).await,
                None => return Err(status),
            },
        }
    }
}

async fn retry_write_async<T, F, Fut>(breaker: &AtomicU64, mut op: F) -> Result<T, tonic::Status>
where
    F: FnMut() -> Fut,
    Fut: std::future::Future<Output = Result<T, tonic::Status>>,
{
    let mut ladder = write_ladder(breaker);
    loop {
        match op().await {
            Ok(value) => return Ok(value),
            Err(status) => match ladder.next_delay(&status, retryable) {
                Some(delay) => tokio::time::sleep(delay).await,
                None => {
                    if status.code() == tonic::Code::ResourceExhausted {
                        arm_write_pressure_backoff(breaker);
                    }
                    return Err(status);
                }
            },
        }
    }
}

pub(crate) fn hex(bytes: &[u8]) -> String {
    let mut s = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        s.push_str(&format!("{b:02x}"));
    }
    s
}

/// kura marks a refusal the caller can act on, rather than one that is
/// transient, with this metadata. gRPC has no payment-required code, so the
/// status itself is an ordinary permission denial and the reason travels beside
/// it.
const REFUSAL_REASON_KEY: &str = "tuist-refusal-reason";
const REFUSAL_REASON_PAYMENT_REQUIRED: &str = "payment_required";

static PAYMENT_REQUIRED_REPORTED: std::sync::Once = std::sync::Once::new();

fn is_payment_required(status: &tonic::Status) -> bool {
    status
        .metadata()
        .get(REFUSAL_REASON_KEY)
        .and_then(|reason| reason.to_str().ok())
        == Some(REFUSAL_REASON_PAYMENT_REQUIRED)
}

/// Reported once for the life of the process, which is one build: the lookup it
/// answers runs per compilation, so saying this per lookup would bury it. The
/// caller still treats the refusal as a miss, so the build finishes uncached
/// rather than failing.
fn note_payment_required(status: &tonic::Status) {
    if !is_payment_required(status) {
        return;
    }

    PAYMENT_REQUIRED_REPORTED.call_once(|| {
        let message = status.message().to_owned();
        crate::log_line(&format!("cache refused: {message}"));
        eprintln!("warning: {message} Builds continue without the remote cache.");
    });
}

fn unhex(s: &str) -> Option<Vec<u8>> {
    if s.len() % 2 != 0 {
        return None;
    }
    (0..s.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&s[i..i + 2], 16).ok())
        .collect()
}

/// Reserved action key kura answers with the instance-wide action-cache
/// snapshot. Must byte-match the server constant; the version suffix bumps on
/// any encoding change so a mixed deployment degrades to a plain not-found
/// (v2 added the write-time watermark header and delta responses).
pub const SNAPSHOT_ACTION_KEY: &[u8] = b"tuist-actioncache-snapshot/v2";
/// `inline_output_files` hint carrying our watermark: the server then returns
/// only entries written after it (a delta), so a long-lived proxy refreshes
/// without refetching the world.
const SNAPSHOT_AFTER_HINT: &str = "tuist-snapshot-after:";

pub fn blob_digest(content: &[u8]) -> reapi::Digest {
    reapi::Digest {
        hash: hex(&Sha256::digest(content)),
        size_bytes: content.len() as i64,
    }
}

/// A served blob whose bytes do not hash to its digest is reported as data loss
/// with no bytes, which the read paths treat like an absent blob: the compiler
/// recompiles instead of restoring bytes that name a different object.
fn verified_blob_outcome((digest, code, bytes): BlobOutcome) -> BlobOutcome {
    if code != 0 || digest.as_ref() == Some(&blob_digest(&bytes)) {
        return (digest, code, bytes);
    }
    crate::log_line(&format!(
        "batch_read: {} failed its integrity check; treating it as absent",
        digest
            .as_ref()
            .map_or("a response without a digest", |digest| digest.hash.as_str())
    ));
    (digest, tonic::Code::DataLoss as i32, Vec::new())
}

/// Inlined bytes that do not hash to their digest are dropped, so the entry is
/// read through `batch_read` like one the server did not inline.
fn verified_inline_contents(contents: Vec<u8>, blob: &reapi::Digest) -> Option<Vec<u8>> {
    if blob_digest(&contents) == *blob {
        return Some(contents);
    }
    crate::log_line(&format!(
        "get_action: inlined {} failed its integrity check; reading it again",
        blob.hash
    ));
    None
}

fn action_digest(key: &[u8]) -> reapi::Digest {
    reapi::Digest {
        hash: hex(&Sha256::digest(key)),
        size_bytes: key.len() as i64,
    }
}

fn runtime() -> &'static tokio::runtime::Runtime {
    static RUNTIME: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(8)
            .enable_all()
            .build()
            .expect("tokio runtime")
    })
}

pub(crate) fn secure_endpoint(
    endpoint: Endpoint,
    roots: rustls::RootCertStore,
    additional_blocked: Vec<String>,
) -> Result<Endpoint, String> {
    // tonic builds its rustls config from the process-wide default provider,
    // which is the only way to choose its key-exchange groups. The first
    // endpoint installs it; nothing else in the proxy installs one.
    let _ = crate::certificate_trust::crypto_provider(
        crate::certificate_trust::classical_key_exchange(),
    )
    .install_default();
    endpoint
        .tls_config_with_verifier(
            ClientTlsConfig::new(),
            crate::certificate_trust::verifier(roots, additional_blocked)
                .map_err(|_| "no allowed TLS trust anchors".to_owned())?,
        )
        .map_err(|_| "could not configure secure cache transport".to_owned())
}

/// The connection a `Remote` sends on, replaced when kura answers that the
/// replica behind it is draining. An HTTP/2 connection stays on one replica,
/// and a draining replica refuses every request until it exits, so a retry on
/// the connection that carried the refusal can only be refused again.
struct ChannelSlot {
    endpoint: Endpoint,
    current: Mutex<(u64, Channel)>,
}

impl ChannelSlot {
    fn new(endpoint: Endpoint) -> Self {
        let channel = Self::connect(&endpoint);
        Self {
            endpoint,
            current: Mutex::new((0, channel)),
        }
    }

    fn connect(endpoint: &Endpoint) -> Channel {
        // connect_lazy wires the hyper connection pool and the h2 keepalive
        // timers to the *current* Tokio runtime. This runs from a proxy handler
        // thread (outside the runtime), so without entering the runtime here the
        // first RPC panics with "there is no reactor running" on a detached
        // connection task; the panic is swallowed at the FFI boundary and every
        // resolve silently degrades to a local miss (0% remote cache).
        let _runtime_guard = runtime().enter();
        endpoint.connect_lazy()
    }

    fn current(&self) -> (u64, Channel) {
        self.current.lock().unwrap().clone()
    }

    /// Replaces the channel of `generation`. Every request the draining replica
    /// refused on it asks, and only the first opens a new connection.
    fn reconnect(&self, generation: u64) {
        let mut current = self.current.lock().unwrap();
        if current.0 == generation {
            *current = (generation + 1, Self::connect(&self.endpoint));
        }
    }
}

/// The gRPC transport of a `Remote`: each call goes out on the slot's current
/// channel, and a draining refusal moves the slot to a new connection, so the
/// retry the call's ladder makes reaches a replica that is still serving.
pub(crate) struct RemoteChannel {
    slot: Arc<ChannelSlot>,
    ready: Option<(u64, Channel)>,
    credentials: Arc<CredentialBreaker>,
}

impl Clone for RemoteChannel {
    fn clone(&self) -> Self {
        Self {
            slot: self.slot.clone(),
            ready: None,
            credentials: self.credentials.clone(),
        }
    }
}

impl tonic::codegen::Service<tonic::codegen::http::Request<tonic::body::Body>> for RemoteChannel {
    type Response = tonic::codegen::http::Response<tonic::body::Body>;
    type Error = tonic::transport::Error;
    type Future = std::pin::Pin<
        Box<dyn std::future::Future<Output = Result<Self::Response, Self::Error>> + Send>,
    >;

    fn poll_ready(
        &mut self,
        cx: &mut std::task::Context<'_>,
    ) -> std::task::Poll<Result<(), Self::Error>> {
        let slot = &self.slot;
        let (_, channel) = self.ready.get_or_insert_with(|| slot.current());
        channel.poll_ready(cx)
    }

    fn call(&mut self, request: tonic::codegen::http::Request<tonic::body::Body>) -> Self::Future {
        let (generation, mut channel) = self
            .ready
            .take()
            .expect("RemoteChannel::call without poll_ready");
        let slot = self.slot.clone();
        let credentials = self.credentials.clone();
        let credential = credential_fingerprint(
            request
                .headers()
                .get("authorization")
                .map(|value| value.as_bytes()),
        );
        let method = request.uri().path().to_owned();
        if !credentials.admit(credential, &method, now_ms()) {
            return Box::pin(async { Ok(credential_paused_response()) });
        }
        let response = channel.call(request);
        Box::pin(async move {
            let response = response.await?;
            // kura refuses before it handles the request, so the refusal is a
            // trailers-only response whose status rides in the headers.
            let status = tonic::Status::from_header_map(response.headers());
            if status.as_ref().is_some_and(draining) {
                slot.reconnect(generation);
            }
            credentials.observe(credential, &method, status.as_ref());
            Ok(response)
        })
    }
}

pub struct Remote {
    config: RemoteConfig,
    tokens: Arc<TokenProvider>,
    channel: OnceLock<Result<RemoteChannel, String>>,
    chunking: std::sync::Mutex<Option<(Instant, bool)>>,
    chunking_disabled_until_ms: AtomicU64,
    uploaded_blob_bytes: AtomicU64,
    downloaded_blob_bytes: AtomicU64,
    reused_chunk_bytes: AtomicU64,
    chunk_cache: OnceLock<crate::chunk_cache::ChunkCache>,
    shared_blob_reads: SharedBlobReads,
    pub get_stats: OpStats,
    pub post_stats: OpStats,
    // Epoch-ms until which `batch_read` skips its per-blob retries because the
    // node was just seen persistently declining reads under memory pressure.
    // Retrying a deterministically-pressured node only triples its read load
    // and deepens the pressure (the same reasoning `retryable` applies to
    // server-sent Internal), so once tripped we fail fast until it may have
    // recovered. 0 means healthy.
    pressure_backoff_until_ms: AtomicU64,
    // The publication write path's own breaker. Separate from the read one
    // because the two are shed independently: kura sheds WRITES when its
    // outbox is at its cap while reads keep being served, and arming the read
    // breaker on that would fail-fast cache hits that were never in trouble.
    write_pressure_backoff_until_ms: AtomicU64,
    // Publications this `Remote` refused to attempt because it was inside that
    // window. Without it a build report cannot tell a `write_duration` that is
    // flat because publishing is healthy from one that is flat because almost
    // nothing was published.
    shed_writes: AtomicU64,
    // Shared with the background probe, which outlives the call that starts it.
    lookups: Arc<LookupBreaker>,
    // Shared with the channel, which observes every response.
    credentials: Arc<CredentialBreaker>,
}

const CAPABILITIES_PATH: &str = "/build.bazel.remote.execution.v2.Capabilities/GetCapabilities";
const REACHABILITY_ATTEMPTS: usize = 2;
const REACHABILITY_TIMEOUT: Duration = Duration::from_secs(5);

/// A request body holding one gRPC message frame.
struct OneFrame(Option<hyper::body::Bytes>);

impl hyper::body::Body for OneFrame {
    type Data = hyper::body::Bytes;
    type Error = std::convert::Infallible;

    fn poll_frame(
        mut self: std::pin::Pin<&mut Self>,
        _: &mut std::task::Context<'_>,
    ) -> std::task::Poll<Option<Result<hyper::body::Frame<Self::Data>, Self::Error>>> {
        std::task::Poll::Ready(self.0.take().map(|data| Ok(hyper::body::Frame::data(data))))
    }
}

fn retryable(status: &tonic::Status) -> bool {
    if crate::certificate_trust::tls_failure(status) {
        return false;
    }
    match status.code() {
        tonic::Code::Unavailable
        | tonic::Code::Unknown
        | tonic::Code::DeadlineExceeded
        | tonic::Code::ResourceExhausted => true,
        // Kura periodically closes an h2 connection with GOAWAY(NO_ERROR)
        // (graceful rotation), which tonic surfaces as `Internal`
        // ("h2 protocol error"); an in-flight stream on the dropped
        // connection surfaces as `Cancelled` ("connection closed"). Both are
        // transient transport conditions, not the server rejecting the
        // request -- re-issuing reconnects the lazy channel. Safe to retry
        // because every CAS op is idempotent (content-addressed reads,
        // dedup'd writes). Without this a graceful GOAWAY turned a cache hit
        // into a miss + recompile: harmless at low concurrency, a real
        // hit-rate drain once many fetches overlap.
        //
        // The codes alone are broader than that condition, though: kura maps
        // genuine storage faults to trailer-borne `Internal`, and the
        // client's own `Endpoint::timeout` surfaces as `Cancelled`
        // ("Timeout expired"). Retrying those triples the load on a server
        // that is deterministically failing and turns one 60s timeout into
        // three, so gate on the status actually coming from the local
        // transport.
        tonic::Code::Internal | tonic::Code::Cancelled => transport_caused(status),
        _ => false,
    }
}

/// Whether a per-blob status on a `BatchReadBlobs` response entry means "the
/// blob exists but the server briefly declined to serve it" rather than "the
/// blob is gone". RESOURCE_EXHAUSTED is kura shedding load under memory
/// pressure -- it zeroes its per-request REAPI materialization budget and
/// rejects every read until pressure eases -- and UNAVAILABLE is a transient
/// serving hiccup. Both are worth re-requesting: the byte is there, and
/// dropping it as absent hands the compiler a missing object it fails the build
/// on even though a retry moments later succeeds. NOT_FOUND is deliberately
/// excluded -- a genuinely evicted blob must fall through to the caller's
/// skip-and-recompile path, not spin on retries that can never find it.
fn retryable_blob_status(code: i32) -> bool {
    code == tonic::Code::ResourceExhausted as i32 || code == tonic::Code::Unavailable as i32
}

/// One blob's outcome from a `BatchReadBlobs` pass: the digest the server
/// echoed (`None` if it omitted it), the per-blob gRPC status code, and the
/// bytes (empty unless the code is 0).
type BlobOutcome = (Option<reapi::Digest>, i32, Vec<u8>);

type SharedBlobResult = Result<Arc<Vec<BlobOutcome>>, String>;
type BlobReadKey = (String, i64);
const MAX_SHARED_BLOB_READS: usize = 128;

fn blob_read_key(digest: &reapi::Digest) -> BlobReadKey {
    (digest.hash.clone(), digest.size_bytes)
}

fn chunk_eligible(digest: &reapi::Digest) -> bool {
    (2 * 1024 * 1024..=2 * 1024 * 1024 * 1024).contains(&digest.size_bytes)
}

#[derive(Default)]
struct BlobRead {
    result: Mutex<Option<SharedBlobResult>>,
    ready: Condvar,
}

/// Share active large-node transfers across demand and background workers.
/// Completed bytes live only as long as their current readers, not in a second
/// unbounded output cache. Small blobs keep the existing batched fast path.
#[derive(Default)]
struct SharedBlobReads {
    active: Mutex<std::collections::HashMap<BlobReadKey, Arc<BlobRead>>>,
}

struct BlobReadOwner<'a> {
    reads: &'a SharedBlobReads,
    key: BlobReadKey,
    flight: Arc<BlobRead>,
}

impl BlobReadOwner<'_> {
    fn finish(self, result: SharedBlobResult) -> SharedBlobResult {
        *self.flight.result.lock().unwrap() = Some(result.clone());
        result
    }
}

impl Drop for BlobReadOwner<'_> {
    fn drop(&mut self) {
        // Worker panics must release waiters too. Never hold either lock while
        // fetching, and remove the entry so a later caller can retry a failure.
        self.flight
            .result
            .lock()
            .unwrap()
            .get_or_insert_with(|| Err("shared blob read interrupted".into()));
        self.reads.active.lock().unwrap().remove(&self.key);
        self.flight.ready.notify_all();
    }
}

impl SharedBlobReads {
    fn fetch_batch(
        &self,
        digests: &[reapi::Digest],
        fetch: impl FnOnce(&[reapi::Digest]) -> Result<Vec<BlobOutcome>, String>,
    ) -> Result<Vec<BlobOutcome>, String> {
        let mut owned = Vec::new();
        let mut owners = Vec::new();
        let mut followers = Vec::new();
        let mut seen = std::collections::HashSet::new();
        {
            let mut active = self.active.lock().unwrap();
            for digest in digests {
                let key = blob_read_key(digest);
                if !seen.insert(key.clone()) {
                    continue;
                }
                if !chunk_eligible(digest) {
                    owned.push(digest.clone());
                } else if let Some(flight) = active.get(&key) {
                    followers.push(flight.clone());
                } else {
                    if active.len() < MAX_SHARED_BLOB_READS {
                        let flight = Arc::new(BlobRead::default());
                        active.insert(key.clone(), flight.clone());
                        owners.push(BlobReadOwner {
                            reads: self,
                            key,
                            flight,
                        });
                    }
                    owned.push(digest.clone());
                }
            }
        }
        // Complete everything this batch owns before waiting on other batches.
        // Overlapping requests in opposite orders must not wait on one another
        // while still holding unfinished ownership of their remaining digests.
        let result = if owned.is_empty() {
            Ok(Vec::new())
        } else {
            fetch(&owned)
        };
        let mut outcomes = Vec::new();
        match result {
            Ok(fetched) => {
                let mut by_digest =
                    std::collections::HashMap::<BlobReadKey, Vec<BlobOutcome>>::new();
                for outcome in fetched {
                    if let Some(digest) = &outcome.0 {
                        by_digest
                            .entry(blob_read_key(digest))
                            .or_default()
                            .push(outcome);
                    } else {
                        outcomes.push(outcome);
                    }
                }
                for owner in owners {
                    let fetched = by_digest.remove(&owner.key).unwrap_or_default();
                    let shared = owner.finish(Ok(Arc::new(fetched)))?;
                    outcomes.extend(Arc::unwrap_or_clone(shared));
                }
                outcomes.extend(by_digest.into_values().flatten());
            }
            Err(message) => {
                for owner in owners {
                    let _ = owner.finish(Err(message.clone()));
                }
                return Err(message);
            }
        }
        for flight in followers {
            let shared = {
                let mut result = flight.result.lock().unwrap();
                while result.is_none() {
                    result = flight.ready.wait(result).unwrap();
                }
                result.as_ref().unwrap().clone()?
            };
            drop(flight);
            outcomes.extend(Arc::unwrap_or_clone(shared));
        }
        Ok(outcomes)
    }

    #[cfg(test)]
    fn fetch(
        &self,
        digest: &reapi::Digest,
        fetch: impl FnOnce() -> Result<Vec<BlobOutcome>, String>,
    ) -> SharedBlobResult {
        self.fetch_batch(std::slice::from_ref(digest), |_| fetch())
            .map(Arc::new)
    }
}

/// The retry-and-backoff policy over one or more `BatchReadBlobs` passes,
/// factored out of `batch_read` so it is exercised without a live server:
/// `fetch` performs one pass. Served blobs (status 0) accumulate; retryable
/// declines (see `retryable_blob_status`) are re-requested with backoff up to
/// `BLOB_STATUS_ATTEMPTS`. Action-result materialization may also retry a
/// `NOT_FOUND`, because it can observe metadata before its blob is readable.
/// A pressure decline that survives every attempt arms
/// `pressure_backoff_until_ms` so subsequent reads make a single fail-fast pass
/// rather than pile the retry ladder onto a struggling node, and logs the
/// transition once (`backing_off` already means it was armed).
fn batch_read_retrying(
    pressure_backoff_until_ms: &AtomicU64,
    blobs: &[reapi::Digest],
    retry_not_found: bool,
    mut fetch: impl FnMut(&[reapi::Digest]) -> Result<Vec<BlobOutcome>, String>,
) -> Result<std::collections::HashMap<String, Vec<u8>>, String> {
    let backing_off = now_ms() < pressure_backoff_until_ms.load(Ordering::Relaxed);
    let attempts = if backing_off { 1 } else { BLOB_STATUS_ATTEMPTS };
    let mut contents = std::collections::HashMap::new();
    let mut pending: Vec<reapi::Digest> = blobs.to_vec();
    let mut saw_pressure_decline = false;
    for round in 1..=attempts {
        let outcomes = fetch(&pending)?;
        let mut retry: Vec<reapi::Digest> = Vec::new();
        for (digest, code, data) in outcomes {
            if code == 0 {
                if let Some(digest) = digest {
                    contents.insert(digest.hash, data);
                }
            } else if retryable_blob_status(code)
                || (retry_not_found && code == tonic::Code::NotFound as i32)
            {
                if let Some(digest) = digest {
                    retry.push(digest);
                }
                saw_pressure_decline |= retryable_blob_status(code);
            }
            // Any other status (NOT_FOUND, ...) is a genuine miss: leave it out
            // of the map so the caller's skip-and-recompile path takes over.
        }
        if retry.is_empty() {
            break;
        }
        if round == attempts {
            // Only the memory-pressure signature -- the node declined the
            // *entire* set -- arms the node-wide breaker. A budget-zeroed
            // Critical kura rejects every read; a RESOURCE_EXHAUSTED on one
            // blob that overran a per-request materialization limit leaves the
            // rest served, and arming on that would fail-fast unrelated,
            // genuinely transient declines on the same Remote for 30s.
            // `contents.is_empty()` is that signature and needs no fragile
            // parse of the per-blob status message.
            if contents.is_empty() && saw_pressure_decline {
                arm_pressure_backoff(pressure_backoff_until_ms, retry.len(), round);
            }
            break;
        }
        std::thread::sleep(RETRY_BACKOFF * round as u32);
        pending = retry;
    }
    Ok(contents)
}

/// Moves `deadline` from healthy/expired to a fresh backoff window, logging the
/// transition. The compare-exchange makes exactly one caller win: the
/// prematerializer's worker pool and the compiler threads' demand fetches race
/// the same `Remote`, so a plain load-then-store would let every racer arm and
/// log at once. A caller that finds the window already armed returns without
/// re-logging or extending it, so "back off / log once" holds under concurrency.
fn arm_pressure_backoff(deadline: &AtomicU64, declined: usize, attempts: usize) {
    let now = now_ms();
    let mut current = deadline.load(Ordering::Relaxed);
    loop {
        if current > now {
            return;
        }
        match deadline.compare_exchange_weak(
            current,
            now + PRESSURE_BACKOFF_MS,
            Ordering::Relaxed,
            Ordering::Relaxed,
        ) {
            Ok(_) => break,
            Err(observed) => current = observed,
        }
    }
    crate::log_line(&format!(
        "batch_read: server declining reads under memory pressure \
         ({declined} blob(s) unmaterialized after {attempts} attempt(s)); \
         backing off retries for {}s",
        PRESSURE_BACKOFF_MS / 1000
    ));
}

/// Whether a status was synthesized by the local h2/hyper transport rather
/// than sent by the server. tonic attaches the transport error chain as the
/// status source for local failures (GOAWAY, dropped connection, broken
/// stream); a status parsed from response trailers -- i.e. one the server
/// actually returned -- carries no source. The client's own deadline
/// (`TimeoutExpired`) is also source-borne but is deliberately not matched:
/// a hung server should cost one timeout, not `ATTEMPTS`.
fn transport_caused(status: &tonic::Status) -> bool {
    let mut source = std::error::Error::source(status);
    while let Some(error) = source {
        if error.downcast_ref::<h2::Error>().is_some()
            || error.downcast_ref::<hyper::Error>().is_some()
        {
            return true;
        }
        source = error.source();
    }
    false
}

/// Whether the cache activation gateway answered without forwarding because the
/// instance was still not serving at the end of its activation wait. Re-asking
/// waits that whole window again, so a lookup must not retry it. A kura node's
/// own UNAVAILABLE ("server is draining") stays retryable: the retry reaches the
/// other replica.
fn activation_pending(status: &tonic::Status) -> bool {
    status.code() == tonic::Code::Unavailable
        && status
            .metadata()
            .get(ACTIVATION_HEADER)
            .and_then(|value| value.to_str().ok())
            == Some(ACTIVATION_PENDING)
}

/// Lookups are not retried when the remote could not even be connected to:
/// retrying costs another connect timeout for a remote the breaker is about to
/// treat as down, and while the channel reconnects, every lookup queued on it
/// waits its own turn through those timeouts.
fn lookup_retryable(status: &tonic::Status) -> bool {
    retryable(status)
        && !activation_pending(status)
        && !connect_failed(status)
        && !lookup_skipped(status)
}

/// Whether the call failed opening a connection, before any server answered:
/// refused, unreachable, or the connect timeout (a blackholed path). A dropped
/// connection or a GOAWAY is an h2/hyper error and stays retryable.
fn connect_failed(status: &tonic::Status) -> bool {
    if status.code() != tonic::Code::Unavailable || transport_caused(status) {
        return false;
    }
    let mut source = std::error::Error::source(status);
    while let Some(error) = source {
        if let Some(error) = error.downcast_ref::<io::Error>() {
            return matches!(
                error.kind(),
                io::ErrorKind::TimedOut
                    | io::ErrorKind::ConnectionRefused
                    | io::ErrorKind::HostUnreachable
                    | io::ErrorKind::NetworkUnreachable
            );
        }
        source = error.source();
    }
    false
}

/// The status a lookup gets when it was given up because the breaker opened.
fn lookup_skipped_status() -> tonic::Status {
    tonic::Status::unavailable(LOOKUP_SKIPPED)
}

fn lookup_skipped(status: &tonic::Status) -> bool {
    status.code() == tonic::Code::Unavailable && status.message() == LOOKUP_SKIPPED
}

enum LookupAdmission {
    Ask,
    Skip,
    SkipAndProbe,
}

/// Fail-fast gate for the lookups a build waits on: action-cache resolves and
/// the blob reads behind materialization and demand fetches. Uploads are not
/// gated; a publication is durable and retried by the next sweep.
///
/// A lookup that ends UNAVAILABLE, after its own retries, opens it. While open,
/// lookups answer at once without a request. Once the window elapses the first
/// lookup to notice starts one probe in the background and still skips, so no
/// build thread ever waits on a remote that may still be down. Any answer the
/// server itself sends, on a probe or on a lookup that was already in flight,
/// closes it.
#[derive(Default)]
struct LookupBreaker {
    // Epoch-ms until which lookups are skipped. 0 means closed; a past nonzero
    // value means the window elapsed and no probe has been started for it.
    unavailable_until_ms: AtomicU64,
    skipped: AtomicU64,
    // Woken when the breaker opens, so lookups already waiting on the remote
    // give up then instead of waiting out their own failures.
    opened: tokio::sync::Notify,
}

impl LookupBreaker {
    fn admit(&self) -> LookupAdmission {
        let mut current = self.unavailable_until_ms.load(Ordering::Relaxed);
        loop {
            if current == 0 {
                return LookupAdmission::Ask;
            }
            let now = now_ms();
            if current > now {
                self.skipped.fetch_add(1, Ordering::Relaxed);
                return LookupAdmission::Skip;
            }
            // Re-armed before probing, so the lookups that arrive while the
            // probe is in flight keep skipping and exactly one caller probes.
            match self.unavailable_until_ms.compare_exchange_weak(
                current,
                now + LOOKUP_UNAVAILABLE_BACKOFF_MS,
                Ordering::Relaxed,
                Ordering::Relaxed,
            ) {
                Ok(_) => {
                    self.skipped.fetch_add(1, Ordering::Relaxed);
                    return LookupAdmission::SkipAndProbe;
                }
                Err(observed) => current = observed,
            }
        }
    }

    fn is_open(&self) -> bool {
        self.unavailable_until_ms.load(Ordering::Relaxed) != 0
    }

    /// Completes once the breaker is open (at once if it already is).
    async fn opened(&self) {
        loop {
            let mut notified = std::pin::pin!(self.opened.notified());
            notified.as_mut().enable();
            if self.is_open() {
                return;
            }
            notified.await;
        }
    }

    fn record(&self, outcome: Result<(), &tonic::Status>) {
        match outcome {
            // Given up because the breaker opened: says nothing new.
            Err(status) if lookup_skipped(status) => {}
            Err(status) if status.code() == tonic::Code::Unavailable => {
                let previous = self
                    .unavailable_until_ms
                    .fetch_max(now_ms() + LOOKUP_UNAVAILABLE_BACKOFF_MS, Ordering::Relaxed);
                if previous == 0 {
                    crate::log_line(&format!(
                        "lookups: remote answered UNAVAILABLE ({status}); answering lookups \
                         as misses without asking, probing every {}s",
                        LOOKUP_UNAVAILABLE_BACKOFF_MS / 1000
                    ));
                    self.opened.notify_waiters();
                }
            }
            // A failure of the local transport or the client's own timeout is no
            // answer, so it says nothing about whether the server is back.
            Err(status) if std::error::Error::source(status).is_some() => {}
            _ => {
                if self.unavailable_until_ms.load(Ordering::Relaxed) != 0
                    && self.unavailable_until_ms.swap(0, Ordering::Relaxed) != 0
                {
                    crate::log_line(&format!(
                        "lookups: remote answering again; {} lookup(s) were skipped",
                        self.skipped.load(Ordering::Relaxed)
                    ));
                }
            }
        }
    }
}

/// Stops a `Remote` from sending a credential the server refused with
/// PERMISSION_DENIED or UNAUTHENTICATED. Kura authorizes each operation
/// separately (a read-only credential reads but is refused writes), so a refusal
/// pauses only its gRPC method. The publication sweep re-sends each spooled
/// record every few seconds, so without this a refused credential repeats its
/// refusal for as long as the proxy runs. Each elapsed window lets one request
/// through as a probe, a new credential is always sent, and any other answer
/// the server gives closes that method's window.
struct CredentialBreaker {
    instance: String,
    open: AtomicBool,
    refusals: Mutex<std::collections::HashMap<(u64, String), CredentialRefusal>>,
    skipped: AtomicU64,
}

/// Whether a refused credential lets publications through, as the periodic
/// spool sweep needs to know before it reads any record.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PublicationGate {
    /// No publication method refuses the current credential.
    Open,
    /// A publication method refuses it and its window is still running.
    Refusing,
    /// A refused method's window ran out: the next publication probes it.
    ProbeDue,
}

struct CredentialRefusal {
    until_ms: u64,
    backoff_ms: u64,
    probing: bool,
}

fn credential_fingerprint(authorization: Option<&[u8]>) -> u64 {
    use std::hash::{Hash, Hasher};
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    authorization.hash(&mut hasher);
    hasher.finish()
}

fn refuses_credential(status: &tonic::Status) -> bool {
    matches!(
        status.code(),
        tonic::Code::PermissionDenied | tonic::Code::Unauthenticated
    )
}

impl CredentialBreaker {
    fn new(instance: String) -> Self {
        Self {
            instance,
            open: AtomicBool::new(false),
            refusals: Mutex::new(std::collections::HashMap::new()),
            skipped: AtomicU64::new(0),
        }
    }

    /// Whether a request carrying `credential` to `method` may be sent.
    fn admit(&self, credential: u64, method: &str, now_ms: u64) -> bool {
        if !self.open.load(Ordering::Relaxed) {
            return true;
        }
        let mut refusals = self.refusals.lock().unwrap();
        let Some(refusal) = refusals.get_mut(&(credential, method.to_owned())) else {
            return true;
        };
        if now_ms < refusal.until_ms {
            self.skipped.fetch_add(1, Ordering::Relaxed);
            return false;
        }
        // Re-armed before probing, so exactly one request asks per window.
        refusal.until_ms = now_ms + refusal.backoff_ms;
        refusal.probing = true;
        true
    }

    /// Whether `method` refuses `credential` for the current window, without
    /// claiming the window's probe.
    #[cfg(test)]
    fn refusing(&self, credential: u64, method: &str, now_ms: u64) -> bool {
        self.open.load(Ordering::Relaxed)
            && self
                .refusals
                .lock()
                .unwrap()
                .get(&(credential, method.to_owned()))
                .is_some_and(|refusal| now_ms < refusal.until_ms)
    }

    /// What the publication methods allow `credential` at `now_ms`. Any method
    /// still inside its window refuses the publication, which needs all three.
    fn publication_gate(&self, credential: u64, now_ms: u64) -> PublicationGate {
        if !self.open.load(Ordering::Relaxed) {
            return PublicationGate::Open;
        }
        let refusals = self.refusals.lock().unwrap();
        let mut gate = PublicationGate::Open;
        for method in PUBLICATION_METHODS {
            if let Some(refusal) = refusals.get(&(credential, method.to_owned())) {
                if now_ms < refusal.until_ms {
                    return PublicationGate::Refusing;
                }
                gate = PublicationGate::ProbeDue;
            }
        }
        gate
    }

    fn observe(&self, credential: u64, method: &str, status: Option<&tonic::Status>) {
        self.observe_at(credential, method, status, now_ms());
    }

    fn observe_at(
        &self,
        credential: u64,
        method: &str,
        status: Option<&tonic::Status>,
        now_ms: u64,
    ) {
        match status {
            Some(status) if refuses_credential(status) => {
                self.refused(credential, method, status, now_ms)
            }
            // These say nothing about the credential: the request may never have
            // reached the code that checks it.
            Some(status)
                if matches!(
                    status.code(),
                    tonic::Code::Unavailable
                        | tonic::Code::ResourceExhausted
                        | tonic::Code::Unknown
                        | tonic::Code::DeadlineExceeded
                        | tonic::Code::Cancelled
                        | tonic::Code::Internal
                ) => {}
            _ => self.accepted(credential, method),
        }
    }

    fn refused(&self, credential: u64, method: &str, status: &tonic::Status, now_ms: u64) {
        let mut refusals = self.refusals.lock().unwrap();
        match refusals.get_mut(&(credential, method.to_owned())) {
            // Requests already in flight when the window opened come back
            // refused too; only a refused probe lengthens it.
            Some(refusal) => {
                if refusal.probing {
                    refusal.backoff_ms =
                        (refusal.backoff_ms * 2).min(MAX_CREDENTIAL_REFUSAL_BACKOFF_MS);
                    refusal.until_ms = now_ms + refusal.backoff_ms;
                    refusal.probing = false;
                }
            }
            None => {
                // A refusal of a newer credential retires the older ones.
                refusals.retain(|(refused, _), _| *refused == credential);
                refusals.insert(
                    (credential, method.to_owned()),
                    CredentialRefusal {
                        until_ms: now_ms + CREDENTIAL_REFUSAL_BACKOFF_MS,
                        backoff_ms: CREDENTIAL_REFUSAL_BACKOFF_MS,
                        probing: false,
                    },
                );
                self.open.store(true, Ordering::Relaxed);
                crate::log_line(&format!(
                    "cache credential refused for {} by {method} ({status}); pausing those \
                     requests until the credential changes, retrying after {}s",
                    self.instance,
                    CREDENTIAL_REFUSAL_BACKOFF_MS / 1000
                ));
            }
        }
    }

    fn accepted(&self, credential: u64, method: &str) {
        if !self.open.load(Ordering::Relaxed) {
            return;
        }
        let mut refusals = self.refusals.lock().unwrap();
        let before = refusals.len();
        refusals.retain(|(refused, refused_method), _| {
            *refused == credential && refused_method != method
        });
        if refusals.len() < before {
            crate::log_line(&format!(
                "cache credential accepted again for {} by {method}; {} request(s) were not sent",
                self.instance,
                self.skipped.load(Ordering::Relaxed)
            ));
        }
        if refusals.is_empty() {
            self.open.store(false, Ordering::Relaxed);
        }
    }
}

const CREDENTIAL_PAUSED: &str =
    "the cache refused this credential; requests are paused until it changes";

// What a publication sends after its existence probe: blob presence, the upload
// and the action entry.
const PUBLICATION_METHODS: [&str; 3] = [
    "/build.bazel.remote.execution.v2.ContentAddressableStorage/FindMissingBlobs",
    "/build.bazel.remote.execution.v2.ContentAddressableStorage/BatchUpdateBlobs",
    "/build.bazel.remote.execution.v2.ActionCache/UpdateActionResult",
];

/// The trailers-only answer a request the breaker holds back gets, decoded by
/// the client exactly like the server's own refusal.
fn credential_paused_response() -> tonic::codegen::http::Response<tonic::body::Body> {
    let mut response = tonic::codegen::http::Response::new(tonic::body::Body::empty());
    let headers = response.headers_mut();
    headers.insert(
        "content-type",
        tonic::codegen::http::HeaderValue::from_static("application/grpc"),
    );
    headers.insert(
        "grpc-status",
        tonic::codegen::http::HeaderValue::from(tonic::Code::PermissionDenied as i32),
    );
    headers.insert(
        "grpc-message",
        tonic::codegen::http::HeaderValue::from_static(CREDENTIAL_PAUSED),
    );
    response
}

type AuthValue = tonic::metadata::MetadataValue<tonic::metadata::Ascii>;

/// Keeps account routing and authorization together, including spawned RPCs.
fn authed_request<T>(message: T, auth: &tonic::metadata::MetadataMap) -> tonic::Request<T> {
    let mut request = tonic::Request::new(message);
    *request.metadata_mut() = auth.clone();
    request
}

impl Remote {
    pub fn new(config: RemoteConfig, tokens: Arc<TokenProvider>) -> Arc<Self> {
        let credentials = Arc::new(CredentialBreaker::new(config.instance.clone()));
        Arc::new(Self {
            config,
            tokens,
            channel: OnceLock::new(),
            chunking: std::sync::Mutex::new(None),
            chunking_disabled_until_ms: AtomicU64::new(0),
            uploaded_blob_bytes: AtomicU64::new(0),
            downloaded_blob_bytes: AtomicU64::new(0),
            reused_chunk_bytes: AtomicU64::new(0),
            chunk_cache: OnceLock::new(),
            shared_blob_reads: SharedBlobReads::default(),
            get_stats: OpStats::default(),
            post_stats: OpStats::default(),
            pressure_backoff_until_ms: AtomicU64::new(0),
            write_pressure_backoff_until_ms: AtomicU64::new(0),
            shed_writes: AtomicU64::new(0),
            lookups: Arc::default(),
            credentials,
        })
    }

    /// Whether this `Remote` is inside a window in which the server was last
    /// seen shedding publication writes.
    ///
    /// The publication path asks BEFORE it does any work, not just before each
    /// write RPC: a shedding node fails the write at the end either way, so
    /// probing the action cache, walking the value closure and asking which
    /// blobs are missing are three round trips and a pile of local reads spent
    /// to arrive at a refusal that is already known.
    pub fn shedding_writes(&self) -> bool {
        now_ms() < self.write_pressure_backoff_until_ms.load(Ordering::Relaxed)
    }

    /// Whether this node was just seen declining blob reads under memory
    /// pressure. A blob missing from a batch read while this holds may still
    /// be on the node, so its absence says nothing about what the node stores.
    pub fn declining_reads(&self) -> bool {
        now_ms() < self.pressure_backoff_until_ms.load(Ordering::Relaxed)
    }

    /// Whether this lookup should be answered as a miss without asking, because
    /// the remote's last answer was UNAVAILABLE. Counts the skip, and starts the
    /// background probe when the window has elapsed.
    pub fn skip_lookup(&self) -> bool {
        match self.lookups.admit() {
            LookupAdmission::Ask => false,
            LookupAdmission::Skip => true,
            LookupAdmission::SkipAndProbe => {
                self.probe_lookups();
                true
            }
        }
    }

    /// Runs a lookup's network work, and gives it up (`None`) the moment the
    /// breaker opens. A lookup admitted before the breaker opened would
    /// otherwise keep waiting on the remote that opened it: on a path that went
    /// dark, until h2 keepalive gives up on the connection and then through a
    /// reconnect per queued request, which stalled a build for minutes after it
    /// already knew the remote was down.
    fn until_lookups_open<F: std::future::Future>(&self, work: F) -> Option<F::Output> {
        runtime().block_on(async {
            match futures_util::future::select(
                std::pin::pin!(work),
                std::pin::pin!(self.lookups.opened()),
            )
            .await
            {
                futures_util::future::Either::Left((output, _)) => Some(output),
                futures_util::future::Either::Right(_) => None,
            }
        })
    }

    /// Lookups answered without asking because the remote was not answering.
    pub fn skipped_lookups(&self) -> u64 {
        self.lookups.skipped.load(Ordering::Relaxed)
    }

    fn probe_lookups(&self) {
        let Ok(mut client) = self.ac_client() else {
            return;
        };
        let Ok(request) = self.authed(reapi::GetActionResultRequest {
            instance_name: self.config.instance.clone(),
            action_digest: Some(action_digest(LOOKUP_PROBE_KEY)),
            ..Default::default()
        }) else {
            return;
        };
        let lookups = self.lookups.clone();
        runtime().spawn(async move {
            lookups.record(client.get_action_result(request).await.as_ref().map(|_| ()));
        });
    }

    /// Counts a publication skipped because `shedding_writes` was true.
    pub fn record_shed_write(&self) {
        self.shed_writes.fetch_add(1, Ordering::Relaxed);
    }

    pub fn shed_writes(&self) -> u64 {
        self.shed_writes.load(Ordering::Relaxed)
    }

    /// Blob payload bytes handed to the transport, including retry attempts.
    pub fn uploaded_blob_bytes(&self) -> u64 {
        self.uploaded_blob_bytes.load(Ordering::Relaxed)
    }

    pub fn enable_chunk_cache(&self, directory: std::path::PathBuf, full_handle: &str) {
        let _ = self.chunk_cache.set(crate::chunk_cache::ChunkCache::new(
            directory,
            format!("{}\0{full_handle}", self.config.grpc_url),
        ));
    }

    pub fn refresh_token(&self, lead: Duration) {
        self.tokens.refresh_if_expiring(lead);
    }

    pub fn downloaded_blob_bytes(&self) -> u64 {
        self.downloaded_blob_bytes.load(Ordering::Relaxed)
    }
    pub fn reused_chunk_bytes(&self) -> u64 {
        self.reused_chunk_bytes.load(Ordering::Relaxed)
    }

    pub fn uses_chunked_compression(&self, size: usize) -> bool {
        size >= 2 * 1024 * 1024 && self.supports_chunking()
    }

    fn credential(&self) -> Result<Option<AuthValue>, tonic::Status> {
        let token = self
            .tokens
            .current_for_endpoint(&self.config.grpc_url)
            .map_err(tonic::Status::unauthenticated)?;
        // Invalid supplied credentials must never become absent headers.
        Ok(token.map(|token| {
            AuthValue::try_from(format!("Bearer {token}"))
                .unwrap_or_else(|_| AuthValue::from_static("Bearer"))
        }))
    }

    /// Whether a request a publication needs would be held back because the
    /// server refused the current credential for it, so the publication can
    /// skip the local work it would spend before reaching that request.
    pub fn publication_refused(&self) -> bool {
        self.publication_gate() == PublicationGate::Refusing
    }

    /// What a refused credential allows publications right now. A credential
    /// the proxy withholds from this endpoint is `Refusing` until the CLI hands
    /// over a cache token. Any other credential that cannot be read is `Open`:
    /// the publication fails on it by itself.
    pub fn publication_gate(&self) -> PublicationGate {
        match self.credential() {
            Ok(credential) => self.credentials.publication_gate(
                credential_fingerprint(credential.as_ref().map(|value| value.as_bytes())),
                now_ms(),
            ),
            Err(status)
                if status
                    .message()
                    .starts_with(crate::token::CREDENTIAL_WITHHELD) =>
            {
                PublicationGate::Refusing
            }
            Err(_) => PublicationGate::Open,
        }
    }

    /// Records a refusal of the current credential by the first publication
    /// method, as if the server had answered it at `now_ms`.
    #[cfg(test)]
    pub(crate) fn refuse_publications_at(&self, now_ms: u64) {
        let credential = self.credential().expect("a readable credential");
        self.credentials.observe_at(
            credential_fingerprint(credential.as_ref().map(|value| value.as_bytes())),
            PUBLICATION_METHODS[0],
            Some(&tonic::Status::permission_denied("refused")),
            now_ms,
        );
    }

    /// Requests not sent because the server had refused their credential.
    pub fn skipped_credential_requests(&self) -> u64 {
        self.credentials.skipped.load(Ordering::Relaxed)
    }

    fn authorization(&self) -> Result<tonic::metadata::MetadataMap, tonic::Status> {
        let mut metadata = tonic::metadata::MetadataMap::new();
        if let Some(credential) = self.credential()? {
            metadata.insert("authorization", credential);
        }
        if let Some(account) = self.tokens.account_handle() {
            let value = AuthValue::try_from(account)
                .map_err(|_| tonic::Status::invalid_argument("invalid cache account handle"))?;
            value
                .to_str()
                .map_err(|_| tonic::Status::invalid_argument("invalid cache account handle"))?;
            metadata.insert("x-tuist-account-handle", value);
        }
        Ok(metadata)
    }

    fn authed<T>(&self, message: T) -> Result<tonic::Request<T>, tonic::Status> {
        Ok(authed_request(message, &self.authorization()?))
    }

    /// An authed request carrying a git ref (the branch a publish is attributed
    /// to, or the trunk to scope a view by) as metadata.
    ///
    /// Sent twice, and both are load-bearing. Git allows any UTF-8 in a ref name,
    /// but an ASCII metadata value takes visible ASCII only, so `feature/café`
    /// fails to convert and used to be dropped in silence: the publish went out
    /// untagged, or the view came back unscoped, and nothing said why. The `-bin`
    /// header carries the bytes whatever they are.
    ///
    /// The ASCII header stays because a node that predates the binary one reads
    /// only that, and dropping it would untag every ASCII ref on the way through
    /// a rolling deploy. So: ASCII when it fits, bytes always, and a reader takes
    /// the binary one first.
    fn authed_with<T>(
        &self,
        message: T,
        header: &'static str,
        binary_header: &'static str,
        value: Option<&str>,
    ) -> Result<tonic::Request<T>, tonic::Status> {
        let mut request = self.authed(message)?;
        if let Some(value) = value.filter(|value| !value.is_empty()) {
            if let Ok(ascii) = tonic::metadata::MetadataValue::try_from(value) {
                request.metadata_mut().insert(header, ascii);
            }
            request.metadata_mut().insert_bin(
                binary_header,
                tonic::metadata::MetadataValue::from_bytes(value.as_bytes()),
            );
        }
        Ok(request)
    }

    fn channel(&self) -> Result<RemoteChannel, String> {
        self.channel
            .get_or_init(|| {
                let mut endpoint = Endpoint::from_shared(self.config.grpc_url.clone())
                    .map_err(|e| format!("bad grpc url: {e}"))?
                    .connect_timeout(Duration::from_secs(5))
                    .timeout(RPC_TIMEOUT)
                    // h2 keepalive prevents the stale-idle-connection class
                    // that plagued the HTTP/1.1 transport.
                    .http2_keep_alive_interval(Duration::from_secs(20))
                    .keep_alive_while_idle(true)
                    .keep_alive_timeout(Duration::from_secs(10))
                    // Bulk-transfer windows: with default ~64KB stream
                    // windows, a 500KB batch response costs ~8 window-update
                    // round trips, which dominates on links with real RTT
                    // (measured ~31ms per 30-blob resolve over the VM bridge
                    // vs ~1ms server-side).
                    .initial_stream_window_size(Some(16 * 1024 * 1024))
                    .initial_connection_window_size(Some(64 * 1024 * 1024));
                // Public kura endpoints are https (TLS with the system trust
                // store); private-network endpoints stay plaintext h2c.
                if self.config.grpc_url.starts_with("https://") {
                    let mut roots = rustls::RootCertStore::empty();
                    roots.add_parsable_certificates(rustls_native_certs::load_native_certs().certs);
                    endpoint = secure_endpoint(endpoint, roots, Vec::new())?;
                }
                // connect_lazy establishes (and transparently re-establishes)
                // the connection per request, so a Kura restart or transient
                // unreachability during the proxy's first call no longer gets
                // cached as a permanent Err that poisons every later RPC. The
                // only errors cached here are deterministic endpoint/TLS config
                // errors, which will never succeed on retry anyway.
                Ok(RemoteChannel {
                    slot: Arc::new(ChannelSlot::new(endpoint)),
                    ready: None,
                    credentials: self.credentials.clone(),
                })
            })
            .clone()
    }

    fn cas_client(&self) -> Result<ContentAddressableStorageClient<RemoteChannel>, String> {
        Ok(ContentAddressableStorageClient::new(self.channel()?)
            .max_decoding_message_size(256 << 20))
    }

    fn ac_client(&self) -> Result<ActionCacheClient<RemoteChannel>, String> {
        // Kura's wildcard inlining packs blob contents greedily up to its
        // response budget, whose ceiling is exactly 64MB
        // (MAX_REAPI_RESPONSE_BUDGET_BYTES); the budget counts content bytes,
        // not the few bytes per file of protobuf framing added by embedding
        // them, so a cap equal to the budget can reject a maximally-packed
        // response and turn the largest cached graphs into permanent misses.
        // 96MB keeps deliberate headroom above the server ceiling.
        Ok(ActionCacheClient::new(self.channel()?).max_decoding_message_size(96 << 20))
    }

    /// Fetches the closure manifest for an action key. `Ok(None)` is a
    /// definitive miss; `Err` is a transport problem.
    ///
    /// Asks the server to inline every output blob it can afford, which is a
    /// deliberate latency-for-bytes trade: the request goes out before the
    /// local store is consulted, so on a warm store the response carries (and
    /// the server bills as egress) frame bytes for blobs the caller already
    /// holds and will discard. Cold-store resolves -- the dominant remote-hit
    /// case -- waste nothing and save a full WAN round-trip per resolve.
    pub fn get_action(&self, key: &[u8]) -> Result<Option<Vec<ManifestEntry>>, String> {
        self.get_action_with_inline(key, true)
    }

    /// Existence probe for the publish path: the same lookup without the
    /// wildcard inline hint. Publish callers only compare the manifest's
    /// first entry, so asking the server to materialize and ship every output
    /// blob (16-way concurrent reads, claims on the shared materialization
    /// pool, billed egress up to the response budget) would pay all of that
    /// for bytes that are immediately dropped.
    pub fn probe_action(&self, key: &[u8]) -> Result<Option<Vec<ManifestEntry>>, String> {
        self.get_action_with_inline(key, false)
    }

    fn get_action_with_inline(
        &self,
        key: &[u8],
        inline_outputs: bool,
    ) -> Result<Option<Vec<ManifestEntry>>, String> {
        if self.skip_lookup() {
            return Err(format!("get_action: {LOOKUP_SKIPPED}"));
        }
        let started = Instant::now();
        let result = (|| {
            let mut client = self.ac_client()?;
            let request = reapi::GetActionResultRequest {
                instance_name: self.config.instance.clone(),
                action_digest: Some(action_digest(key)),
                // Kura extension: `"*"` asks the server to inline every output
                // file's frame bytes into this response (best-effort, within
                // its response budget), collapsing the action lookup + blob
                // fetch into one round-trip. A server without the extension
                // matches no literal `"*"` path and inlines nothing, in which
                // case the caller batch-reads as before.
                inline_output_files: if inline_outputs {
                    if self.chunk_cache.get().is_some() {
                        vec!["*".into(), "tuist-inline-max-bytes:2097151".into()]
                    } else {
                        vec!["*".into()]
                    }
                } else {
                    Vec::new()
                },
                ..Default::default()
            };
            let response = retry_call_if(
                || {
                    let request = self.authed(request.clone())?;
                    self.until_lookups_open(client.get_action_result(request))
                        .unwrap_or_else(|| Err(lookup_skipped_status()))
                },
                lookup_retryable,
            );
            self.lookups.record(response.as_ref().map(|_| ()));
            match response {
                Ok(response) => {
                    let manifest = response
                        .into_inner()
                        .output_files
                        .into_iter()
                        .filter_map(|file| {
                            let llcas_digest = unhex(&file.path)?;
                            let blob = file.digest?;
                            let contents = (!file.contents.is_empty())
                                .then_some(file.contents)
                                .and_then(|contents| verified_inline_contents(contents, &blob));
                            Some(ManifestEntry {
                                llcas_digest,
                                contents,
                                blob,
                            })
                        })
                        .collect();
                    Ok(Some(manifest))
                }
                Err(status) if status.code() == tonic::Code::NotFound => Ok(None),
                Err(status) => {
                    note_payment_required(&status);
                    Err(format!("get_action: {status}"))
                }
            }
        })();
        self.get_stats.record(started.elapsed());
        result
    }

    /// Fetches the instance's action-cache snapshot: kura answers the reserved
    /// snapshot key with the namespace's complete key→value map inlined into a
    /// single output file (see `SNAPSHOT_ACTION_KEY`). `Ok(None)` means the
    /// server has no snapshot support (an ordinary not-found), and the caller
    /// stays on the per-key path.
    /// `after` asks for a delta: only entries written after that watermark.
    pub fn get_snapshot(
        &self,
        after: Option<u64>,
        trunk: Option<&str>,
    ) -> Result<Option<Vec<u8>>, String> {
        let mut client = self.ac_client()?;
        let mut inline_output_files = vec!["*".to_string()];
        if let Some(after) = after {
            inline_output_files.push(format!("{SNAPSHOT_AFTER_HINT}{after}"));
        }
        let request = reapi::GetActionResultRequest {
            instance_name: self.config.instance.clone(),
            action_digest: Some(action_digest(SNAPSHOT_ACTION_KEY)),
            inline_output_files,
            ..Default::default()
        };
        let response = retry_call(|| {
            runtime().block_on(client.get_action_result(self.authed_with(
                request.clone(),
                "x-tuist-trunk-branch",
                "x-tuist-trunk-branch-bin",
                trunk,
            )?))
        });
        match response {
            Ok(response) => {
                let Some(file) = response.into_inner().output_files.into_iter().next() else {
                    return Ok(None);
                };
                if file.contents.is_empty() {
                    return Ok(None);
                }
                if file
                    .digest
                    .as_ref()
                    .is_some_and(|digest| blob_digest(&file.contents) != *digest)
                {
                    return Err("get_snapshot: payload failed its integrity check".into());
                }
                Ok(Some(file.contents))
            }
            Err(status) if status.code() == tonic::Code::NotFound => Ok(None),
            Err(status) => {
                note_payment_required(&status);
                Err(format!("get_snapshot: {status}"))
            }
        }
    }

    /// Reads blobs, returning the bytes keyed by content hash for every blob
    /// the server served. Blobs the server reports absent (NOT_FOUND) are
    /// simply missing from the map -- the caller treats that as an incomplete
    /// graph and recompiles. Blobs the server briefly declined under load
    /// (RESOURCE_EXHAUSTED/UNAVAILABLE) are re-requested with backoff before
    /// giving up, because the byte is there and reporting it absent fails the
    /// build on a missing object; a persistent decline is logged so a build
    /// that then fails has a cause in the proxy log.
    pub fn batch_read(
        &self,
        blobs: &[reapi::Digest],
    ) -> Result<std::collections::HashMap<String, Vec<u8>>, String> {
        let started = Instant::now();
        if self.skip_lookup() {
            return Err(format!("batch_read: {LOOKUP_SKIPPED}"));
        }
        let result =
            batch_read_retrying(&self.pressure_backoff_until_ms, blobs, false, |pending| {
                self.batch_read_with_chunks(pending)
            });
        self.get_stats.record(started.elapsed());
        result
    }

    /// Reads blobs immediately following an action-cache hit. A Kura node can
    /// briefly report a blob absent while the action result that references it
    /// is already visible, so this path gives NOT_FOUND the same bounded retry
    /// budget as a transient serving decline.
    pub fn batch_read_after_action_result(
        &self,
        blobs: &[reapi::Digest],
    ) -> Result<std::collections::HashMap<String, Vec<u8>>, String> {
        let started = Instant::now();
        if self.skip_lookup() {
            return Err(format!("batch_read: {LOOKUP_SKIPPED}"));
        }
        let result = batch_read_retrying(&self.pressure_backoff_until_ms, blobs, true, |pending| {
            self.batch_read_with_chunks(pending)
        });
        self.get_stats.record(started.elapsed());
        result
    }

    fn batch_read_with_chunks(&self, blobs: &[reapi::Digest]) -> Result<Vec<BlobOutcome>, String> {
        if self.chunk_cache.get().is_none()
            || !blobs.iter().any(chunk_eligible)
            || !self.supports_chunking()
        {
            return self.batch_read_verified(blobs);
        }
        let mut outcomes = Vec::new();
        // Release verified results before starting the next working batch, so
        // a demand reader never waits for unrelated outputs later in the graph.
        for batch in chunk_digests(blobs) {
            outcomes.extend(
                self.shared_blob_reads
                    .fetch_batch(batch, |owned| self.batch_read_with_chunks_once(owned))?,
            );
        }
        Ok(outcomes)
    }

    fn batch_read_with_chunks_once(
        &self,
        blobs: &[reapi::Digest],
    ) -> Result<Vec<BlobOutcome>, String> {
        let Some(cache) = self.chunk_cache.get() else {
            return self.batch_read_verified(blobs);
        };
        if !blobs.iter().any(chunk_eligible) || !self.supports_chunking() {
            return self.batch_read_verified(blobs);
        }
        let (large, mut whole): (Vec<_>, Vec<_>) = blobs.iter().cloned().partition(chunk_eligible);
        // A split the activation gateway refused comes back as a per-blob
        // decline, which `batch_read_retrying` re-requests. Those passes must
        // not ask a remote that is not answering again.
        if self.lookups.is_open() {
            return Err(format!("batch_read: {LOOKUP_SKIPPED}"));
        }
        let client = self
            .cas_client()?
            .max_decoding_message_size(2 * 1024 * 1024);
        let auth = self.authorization().map_err(|status| status.to_string())?;
        let splits = match self.until_lookups_open(async {
            stream::iter(large)
                .map(|blob| {
                    let client = client.clone();
                    let auth = auth.clone();
                    async move {
                        let request = reapi::SplitBlobRequest {
                            instance_name: self.config.instance.clone(),
                            blob_digest: Some(blob.clone()),
                            ..Default::default()
                        };
                        let result = retry_call_async_if(
                            || {
                                let mut client = client.clone();
                                let request = authed_request(request.clone(), &auth);
                                async move { client.split_blob(request).await }
                            },
                            |status| {
                                // Pressure belongs to the original blob's retry budget,
                                // not a nested per-recipe ladder.
                                retryable(status) && !retryable_blob_status(status.code() as i32)
                            },
                        )
                        .await;
                        (blob, result)
                    }
                })
                .buffer_unordered(MAX_CHUNK_REQUESTS)
                .collect::<Vec<_>>()
                .await
        }) {
            Some(splits) => splits,
            None => return Err(format!("batch_read: {LOOKUP_SKIPPED}")),
        };
        // kura declines a split under pressure with UNAVAILABLE while serving the
        // rest of the read, so only the activation gateway's answer says the
        // remote is not serving.
        if let Some(pending) = splits.iter().find_map(|(_, result)| {
            result
                .as_ref()
                .err()
                .filter(|status| activation_pending(status))
        }) {
            self.lookups.record(Err(pending));
        }
        let mut recipes = Vec::new();
        let mut outcomes = Vec::new();
        for (blob, result) in splits {
            let recipe = match result {
                Ok(response) => response.into_inner(),
                Err(status) if status.code() == tonic::Code::Unimplemented => {
                    self.chunking_disabled_until_ms
                        .store(now_ms() + 300_000, Ordering::Relaxed);
                    whole.push(blob);
                    continue;
                }
                Err(status)
                    if matches!(
                        status.code(),
                        tonic::Code::NotFound | tonic::Code::FailedPrecondition
                    ) =>
                {
                    whole.push(blob);
                    continue;
                }
                Err(status) if retryable_blob_status(status.code() as i32) => {
                    outcomes.push((Some(blob), status.code() as i32, Vec::new()));
                    continue;
                }
                Err(status) => {
                    // A per-blob split failure is a per-blob outcome: other
                    // independent outputs in the same batch can still be
                    // restored, so surface this one and keep going instead of
                    // aborting every sibling.
                    let code = status.code() as i32;
                    outcomes.push((
                        Some(blob),
                        if (0..=16).contains(&code) {
                            code
                        } else {
                            tonic::Code::Internal as i32
                        },
                        Vec::new(),
                    ));
                    continue;
                }
            };
            let chunks = recipe.chunk_digests;
            if recipe.chunking_function != reapi::chunking_function::Value::FastCdc2020 as i32
                || chunks.is_empty()
                || chunks.len() > 16_384
                || chunks.iter().any(|c| {
                    c.size_bytes <= 0
                        || c.size_bytes > 2 * 1024 * 1024
                        || c.hash.len() != 64
                        || !c
                            .hash
                            .bytes()
                            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
                })
                || chunks.iter().map(|c| c.size_bytes).sum::<i64>() != blob.size_bytes
            {
                whole.push(blob);
                continue;
            }
            recipes.push((blob, chunks));
        }

        let mut available = std::collections::HashMap::<BlobReadKey, (i32, Vec<u8>)>::new();
        let mut missing = whole.clone();
        let mut expected: std::collections::HashSet<_> = whole.iter().map(blob_read_key).collect();
        let whole_keys = expected.clone();
        for (_, chunks) in &recipes {
            for chunk in chunks {
                let key = blob_read_key(chunk);
                if available.contains_key(&key) || expected.contains(&key) {
                    continue;
                }
                if let Some(bytes) = cache.get(chunk) {
                    self.reused_chunk_bytes
                        .fetch_add(bytes.len() as u64, Ordering::Relaxed);
                    available.insert(key, (0, bytes));
                } else {
                    expected.insert(key);
                    missing.push(chunk.clone());
                }
            }
        }
        // Small outputs and missing chunks from every recipe share the same
        // size-bounded batch read. Deduplicate chunks shared by several outputs.
        for (digest, code, bytes) in self.batch_read_once(&missing)? {
            let digest = digest.ok_or("chunk response omitted a digest")?;
            let key = blob_read_key(&digest);
            if !expected.remove(&key) {
                return Err("chunk response repeated or returned an unrequested digest".into());
            }
            if code == tonic::Code::PermissionDenied as i32
                || code == tonic::Code::Unauthenticated as i32
                || !(0..=16).contains(&code)
            {
                return Err(format!("chunk read rejected with status {code}"));
            }
            if code == 0 {
                if blob_digest(&bytes) != digest {
                    if whole_keys.contains(&key) {
                        return Err("whole-blob fallback failed its integrity check".into());
                    }
                    continue;
                }
                if !whole_keys.contains(&key) {
                    cache.put(&digest, &bytes);
                }
            }
            available.insert(key, (code, bytes));
        }
        if !expected.is_empty() {
            return Err("chunk response omitted requested digests".into());
        }
        let mut fallback = Vec::new();
        for (blob, chunks) in recipes {
            let mut rejected = None;
            for chunk in &chunks {
                if let Some((code, _)) = available.get(&blob_read_key(chunk)) {
                    if *code != 0
                        && *code != tonic::Code::NotFound as i32
                        && rejected.is_none_or(retryable_blob_status)
                    {
                        rejected = Some(*code);
                    }
                }
            }
            if let Some(code) = rejected {
                outcomes.push((Some(blob), code, Vec::new()));
                continue;
            }
            let mut assembled = Vec::new();
            for chunk in chunks {
                let Some((0, bytes)) = available.get(&blob_read_key(&chunk)) else {
                    break;
                };
                assembled.extend_from_slice(bytes);
            }
            if blob_digest(&assembled) == blob {
                outcomes.push((Some(blob), 0, assembled));
            } else {
                fallback.push(blob);
            }
        }
        for blob in whole {
            if let Some((code, bytes)) = available.remove(&blob_read_key(&blob)) {
                outcomes.push((Some(blob), code, bytes));
            }
        }
        for outcome in self.batch_read_once(&fallback)? {
            if outcome.1 == 0
                && outcome
                    .0
                    .as_ref()
                    .is_none_or(|digest| blob_digest(&outcome.2) != *digest)
            {
                return Err("whole-blob fallback failed its integrity check".into());
            }
            outcomes.push(outcome);
        }
        Ok(outcomes)
    }

    /// `batch_read_once` for callers that restore the bytes as they are. The
    /// chunked read path checks every piece it assembles itself, so only the
    /// whole-blob reads it does not take go through here.
    fn batch_read_verified(&self, blobs: &[reapi::Digest]) -> Result<Vec<BlobOutcome>, String> {
        Ok(self
            .batch_read_once(blobs)?
            .into_iter()
            .map(verified_blob_outcome)
            .collect())
    }

    /// One `BatchReadBlobs` pass: fetches `blobs` in size-bounded chunks
    /// concurrently over the multiplexed channel (bulk resolves can carry
    /// gigabytes, and a sequential chunk loop turns them into round-trip
    /// ladders). Each returned tuple is `(echoed digest, per-blob status code,
    /// bytes)`: the RPC itself is retried inside, but a per-blob status rides
    /// out for `batch_read_retrying` to interpret and selectively re-request.
    fn batch_read_once(&self, blobs: &[reapi::Digest]) -> Result<Vec<BlobOutcome>, String> {
        if blobs.is_empty() {
            return Ok(Vec::new());
        }
        if self.lookups.is_open() {
            return Err(format!("batch_read: {LOOKUP_SKIPPED}"));
        }
        let client = self.cas_client()?;
        let instance = self.config.instance.clone();
        let auth = self.authorization().map_err(|status| status.to_string())?;
        let chunks = chunk_digests(blobs);
        let work = async {
            let mut join_set = tokio::task::JoinSet::new();
            for chunk in &chunks {
                let client = client.clone();
                let auth = auth.clone();
                let request = reapi::BatchReadBlobsRequest {
                    instance_name: instance.clone(),
                    digests: chunk.to_vec(),
                    ..Default::default()
                };
                join_set.spawn(async move {
                    retry_call_async_if(
                        || {
                            let mut client = client.clone();
                            let request = request.clone();
                            let auth = auth.clone();
                            async move {
                                client
                                    .batch_read_blobs(authed_request(request, &auth))
                                    .await
                            }
                        },
                        lookup_retryable,
                    )
                    .await
                    .map(|response| response.into_inner().responses)
                });
            }
            let mut all = Vec::new();
            while let Some(joined) = join_set.join_next().await {
                match joined {
                    Ok(Ok(responses)) => all.extend(responses),
                    Ok(Err(status)) => {
                        self.lookups.record(Err(&status));
                        return Err(format!("batch_read: {status}"));
                    }
                    Err(join_error) => return Err(format!("batch_read join: {join_error}")),
                }
            }
            self.lookups.record(Ok(()));
            Ok(all)
        };
        let responses = self
            .until_lookups_open(work)
            .unwrap_or_else(|| Err(format!("batch_read: {LOOKUP_SKIPPED}")))?;
        Ok(responses
            .into_iter()
            .map(|response| {
                self.downloaded_blob_bytes
                    .fetch_add(response.data.len() as u64, Ordering::Relaxed);
                // The loop owns each response; move the bytes out rather than
                // deep-copying every fetched blob (batches run to 32MB while
                // the requesting compiler blocks on the resolve).
                let code = response
                    .status
                    .as_ref()
                    .map(|status| status.code)
                    .unwrap_or(-1);
                (response.digest, code, response.data)
            })
            .collect())
    }

    /// Returns the subset of digests the server does not have.
    pub fn find_missing(&self, blobs: Vec<reapi::Digest>) -> Result<Vec<reapi::Digest>, String> {
        let started = Instant::now();
        let result = (|| {
            let mut client = self.cas_client()?;
            let request = reapi::FindMissingBlobsRequest {
                instance_name: self.config.instance.clone(),
                blob_digests: blobs,
                ..Default::default()
            };
            let response = retry_call(|| {
                runtime().block_on(client.find_missing_blobs(self.authed(request.clone())?))
            })
            .map_err(|status| format!("find_missing: {status}"))?;
            Ok(response.into_inner().missing_blob_digests)
        })();
        self.get_stats.record(started.elapsed());
        result
    }

    /// Uploads blobs in size-bounded batches.
    pub fn batch_update(&self, items: Vec<(reapi::Digest, Vec<u8>)>) -> Result<(), String> {
        if !items
            .iter()
            .any(|(_, bytes)| bytes.len() >= 2 * 1024 * 1024)
            || !self.supports_chunking()
        {
            return self.batch_update_whole(items, false);
        }
        let mut batch = Vec::new();
        let mut size = 0;
        for item in items {
            if !batch.is_empty() && size + item.1.len() > MAX_BATCH_BYTES as usize {
                self.batch_update_with_chunks(std::mem::take(&mut batch))?;
                size = 0;
            }
            size += item.1.len();
            batch.push(item);
        }
        self.batch_update_with_chunks(batch)
    }

    fn batch_update_with_chunks(&self, items: Vec<(reapi::Digest, Vec<u8>)>) -> Result<(), String> {
        if items.is_empty() {
            return Ok(());
        }
        if !self.supports_chunking() {
            return self.batch_update_whole(items, false);
        }
        let mut whole = Vec::new();
        let mut recipes = Vec::new();
        let mut chunks = std::collections::HashMap::new();
        for (digest, data) in &items {
            if data.len() < 2 * 1024 * 1024 {
                whole.push((digest.clone(), data.clone()));
                continue;
            }
            if blob_digest(data) != *digest {
                return Err("chunked upload digest does not match its bytes".into());
            }
            let selected: Vec<_> = fastcdc::v2020::FastCDC::with_level(
                data,
                128 * 1024,
                512 * 1024,
                2 * 1024 * 1024,
                fastcdc::v2020::Normalization::Level2,
            )
            .map(|chunk| {
                let bytes = &data[chunk.offset..chunk.offset + chunk.length];
                (blob_digest(bytes), bytes)
            })
            .collect();
            if selected.len() < 2 || selected.len() > 16_384 {
                whole.push((digest.clone(), data.clone()));
                continue;
            }
            let mut recipe = Vec::new();
            for (chunk, bytes) in selected {
                recipe.push(chunk.clone());
                chunks
                    .entry(blob_read_key(&chunk))
                    .or_insert((chunk, bytes));
            }
            recipes.push((digest.clone(), recipe));
        }
        if recipes.is_empty() {
            return self.batch_update_whole(items, false);
        }
        if let Some(cache) = self.chunk_cache.get() {
            for (digest, bytes) in chunks.values() {
                cache.put(digest, bytes);
            }
        }
        // The closure probe tests whole outputs, not their chunks. Pool this
        // second, finer-grained presence query across the missing outputs.
        let missing =
            self.find_missing(chunks.values().map(|(digest, _)| digest.clone()).collect())?;
        let mut seen = std::collections::HashSet::new();
        for digest in missing {
            let key = blob_read_key(&digest);
            let (_, bytes) = chunks
                .get(&key)
                .ok_or("chunk presence response contained an unrequested digest")?;
            if seen.insert(key) {
                whole.push((digest, bytes.to_vec()));
            }
        }
        self.batch_update_whole(whole, true)?;
        let client = self.cas_client()?;
        let auth = self.authorization().map_err(|status| status.to_string())?;
        let splices = runtime().block_on(async {
            stream::iter(recipes)
                .map(|(digest, chunk_digests)| {
                    let client = client.clone();
                    let auth = auth.clone();
                    async move {
                        let request = reapi::SpliceBlobRequest {
                            instance_name: self.config.instance.clone(),
                            blob_digest: Some(digest.clone()),
                            chunk_digests,
                            chunking_function: reapi::chunking_function::Value::FastCdc2020 as i32,
                            ..Default::default()
                        };
                        let result =
                            retry_write_async(&self.write_pressure_backoff_until_ms, || {
                                let mut client = client.clone();
                                let request = authed_request(request.clone(), &auth);
                                async move { client.splice_blob(request).await }
                            })
                            .await;
                        (digest, result)
                    }
                })
                .buffer_unordered(MAX_CHUNK_REQUESTS)
                .collect::<Vec<_>>()
                .await
        });
        let mut fallback = std::collections::HashSet::new();
        for (digest, result) in splices {
            match result {
                Ok(response) if response.get_ref().blob_digest.as_ref() == Some(&digest) => {}
                Ok(_) => return Err("splice response did not confirm the uploaded digest".into()),
                Err(status) if status.code() == tonic::Code::Unimplemented => {
                    self.chunking_disabled_until_ms
                        .store(now_ms() + 300_000, Ordering::Relaxed);
                    fallback.insert(blob_read_key(&digest));
                }
                Err(status)
                    if matches!(
                        status.code(),
                        tonic::Code::NotFound | tonic::Code::FailedPrecondition
                    ) =>
                {
                    fallback.insert(blob_read_key(&digest));
                }
                Err(status) => return Err(format!("splice_blob: {status}")),
            }
        }
        self.batch_update_whole(
            items
                .into_iter()
                .filter(|(digest, _)| fallback.contains(&blob_read_key(digest)))
                .collect(),
            false,
        )
    }

    /// Whether a gRPC server at the endpoint answers a `GetCapabilities` call.
    ///
    /// Sent as a raw HTTP/2 request because a tonic `Status` does not say who
    /// produced it: a refused connection and a server's own `UNAVAILABLE`
    /// arrive identically. Any HTTP 200 response is an answer, whatever
    /// `grpc-status` it carries. A connection or protocol failure, a non-200
    /// response, or no response within the timeout is not.
    pub fn reachable(&self) -> bool {
        let Ok(channel) = self.channel() else {
            return false;
        };
        (0..REACHABILITY_ATTEMPTS).any(|_| self.answers_capabilities(channel.clone()))
    }

    fn answers_capabilities(&self, mut channel: RemoteChannel) -> bool {
        use prost::Message as _;
        use tonic::codegen::{http, Service};

        let message = reapi::GetCapabilitiesRequest {
            instance_name: self.config.instance.clone(),
        }
        .encode_to_vec();
        let mut frame = Vec::with_capacity(5 + message.len());
        frame.push(0);
        frame.extend_from_slice(&(message.len() as u32).to_be_bytes());
        frame.extend_from_slice(&message);

        let Ok(mut request) = http::Request::post(CAPABILITIES_PATH)
            .header("content-type", "application/grpc")
            .header("te", "trailers")
            .body(tonic::body::Body::new(OneFrame(Some(
                hyper::body::Bytes::from(frame),
            ))))
        else {
            return false;
        };
        let Ok(authorization) = self.authed(()) else {
            return false;
        };
        let (metadata, _, ()) = authorization.into_parts();
        request.headers_mut().extend(metadata.into_headers());

        runtime().block_on(async move {
            let exchange = async {
                if std::future::poll_fn(|cx| channel.poll_ready(cx))
                    .await
                    .is_err()
                {
                    return false;
                }
                matches!(
                    channel.call(request).await,
                    Ok(response) if response.status() == http::StatusCode::OK
                )
            };
            tokio::time::timeout(REACHABILITY_TIMEOUT, exchange)
                .await
                .unwrap_or(false)
        })
    }

    // Only enable the algorithm/parameters this implementation understands. A
    // failed handshake is an optional optimization failure, so old endpoints
    // continue to use the original transport. Each Remote is endpoint-scoped.
    fn supports_chunking(&self) -> bool {
        if now_ms() < self.chunking_disabled_until_ms.load(Ordering::Relaxed) {
            return false;
        }
        let mut cached = self.chunking.lock().unwrap();
        if let Some((checked, supported)) = *cached {
            if checked.elapsed() < Duration::from_secs(300) {
                return supported;
            }
        }
        let supported = (|| {
            let Ok(channel) = self.channel() else {
                return false;
            };
            let mut client = CapabilitiesClient::new(channel);
            let Ok(mut request) = self.authed(reapi::GetCapabilitiesRequest {
                instance_name: self.config.instance.clone(),
            }) else {
                return false;
            };
            request.set_timeout(Duration::from_secs(5));
            let Ok(Ok(response)) = runtime().block_on(async {
                tokio::time::timeout(Duration::from_secs(5), client.get_capabilities(request)).await
            }) else {
                return false;
            };
            let Some(capabilities) = response.into_inner().cache_capabilities else {
                return false;
            };
            capabilities.splice_blob_support
                && capabilities.split_blob_support
                && capabilities.fast_cdc_2020_params.is_some_and(|params| {
                    params.avg_chunk_size_bytes == 512 * 1024 && params.seed == 0
                })
        })();
        *cached = Some((Instant::now(), supported));
        supported
    }

    fn batch_update_whole(
        &self,
        items: Vec<(reapi::Digest, Vec<u8>)>,
        validate_responses: bool,
    ) -> Result<(), String> {
        let started = Instant::now();
        let result = (|| {
            let mut client = self.cas_client()?;
            let mut pending: Vec<batch_update_blobs_request::Request> = items
                .into_iter()
                .map(|(digest, data)| batch_update_blobs_request::Request {
                    digest: Some(digest),
                    data: data.into(),
                    ..Default::default()
                })
                .collect();
            while !pending.is_empty() {
                let mut size = 0i64;
                let mut take = 0usize;
                for request in &pending {
                    let blob_size = request.digest.as_ref().map(|d| d.size_bytes).unwrap_or(0);
                    if take > 0 && size + blob_size > MAX_BATCH_BYTES {
                        break;
                    }
                    size += blob_size;
                    take += 1;
                }
                let chunk: Vec<_> = pending.drain(..take).collect();
                let request = reapi::BatchUpdateBlobsRequest {
                    instance_name: self.config.instance.clone(),
                    requests: chunk,
                    ..Default::default()
                };
                let mut expected: std::collections::HashSet<_> = request
                    .requests
                    .iter()
                    .filter_map(|entry| entry.digest.as_ref())
                    .map(|digest| (digest.hash.clone(), digest.size_bytes))
                    .collect();
                let response = retry_write(&self.write_pressure_backoff_until_ms, || {
                    self.uploaded_blob_bytes
                        .fetch_add(size as u64, Ordering::Relaxed);
                    runtime().block_on(client.batch_update_blobs(self.authed(request.clone())?))
                })
                .map_err(|status| format!("batch_update: {status}"))?;
                for entry in response.into_inner().responses {
                    if validate_responses {
                        let digest = entry
                            .digest
                            .ok_or("batch_update response omitted a digest")?;
                        if !expected.remove(&(digest.hash, digest.size_bytes)) {
                            return Err(
                                "batch_update response repeated or returned an unrequested digest"
                                    .into(),
                            );
                        }
                        if entry.status.is_none() {
                            return Err("batch_update response omitted a status".into());
                        }
                    }
                    if let Some(status) = entry.status {
                        if status.code != 0 {
                            // A shed can arrive either way, and only the RPC-level
                            // one goes through `retry_write`: kura refuses the whole
                            // call when its outbox is already at its cap, but a call
                            // that exhausts capacity mid-request comes back OK with
                            // the refusal on the individual blob. Both mean the same
                            // thing about the node, so both must arm the breaker.
                            // Without this the per-blob shape left every later
                            // publication paying a probe, a closure walk and a
                            // missing-blob query to reach a refusal already known,
                            // which is most of what the breaker exists to stop.
                            if status.code == tonic::Code::ResourceExhausted as i32 {
                                arm_write_pressure_backoff(&self.write_pressure_backoff_until_ms);
                            }
                            return Err(format!("batch_update blob rejected: {}", status.message));
                        }
                    }
                }
                if validate_responses && !expected.is_empty() {
                    return Err("batch_update response omitted requested blobs".into());
                }
            }
            Ok(())
        })();
        self.post_stats.record(started.elapsed());
        result
    }

    /// Publishes the entry. Called only after every blob in the manifest is
    /// known to be on the server.
    pub fn update_action(
        &self,
        key: &[u8],
        manifest: &[ManifestEntry],
        branch: Option<&str>,
        trunk: Option<&str>,
    ) -> Result<(), String> {
        let started = Instant::now();
        let result = (|| {
            let mut client = self.ac_client()?;
            let action_result = reapi::ActionResult {
                output_files: manifest
                    .iter()
                    .map(|entry| reapi::OutputFile {
                        path: hex(&entry.llcas_digest),
                        digest: Some(entry.blob.clone()),
                        ..Default::default()
                    })
                    .collect(),
                ..Default::default()
            };
            let request = reapi::UpdateActionResultRequest {
                instance_name: self.config.instance.clone(),
                action_digest: Some(action_digest(key)),
                action_result: Some(action_result),
                ..Default::default()
            };
            retry_write(&self.write_pressure_backoff_until_ms, || {
                // The trunk rides the write too: kura keeps trunk-baseline
                // keys sticky against feature-branch republishes.
                let mut request = self.authed_with(
                    request.clone(),
                    "x-tuist-branch",
                    "x-tuist-branch-bin",
                    branch,
                )?;
                if let Some(trunk) = trunk.filter(|trunk| !trunk.is_empty()) {
                    if let Ok(value) = tonic::metadata::MetadataValue::try_from(trunk) {
                        request.metadata_mut().insert("x-tuist-trunk-branch", value);
                    }
                    request.metadata_mut().insert_bin(
                        "x-tuist-trunk-branch-bin",
                        tonic::metadata::MetadataValue::from_bytes(trunk.as_bytes()),
                    );
                }
                runtime().block_on(client.update_action_result(request))
            })
            .map_err(|status| format!("update_action: {status}"))?;
            Ok(())
        })();
        self.post_stats.record(started.elapsed());
        result
    }
}

/// Splits digests into read batches that respect the size cap; oversized
/// blobs go in single-item batches (kura accepts up to its 64MB cap).
pub(crate) fn chunk_digests(blobs: &[reapi::Digest]) -> Vec<&[reapi::Digest]> {
    let mut chunks = Vec::new();
    let mut start = 0usize;
    let mut size = 0i64;
    for (index, digest) in blobs.iter().enumerate() {
        if index > start && size + digest.size_bytes > MAX_BATCH_BYTES {
            chunks.push(&blobs[start..index]);
            start = index;
            size = 0;
        }
        size += digest.size_bytes;
    }
    if start < blobs.len() {
        chunks.push(&blobs[start..]);
    }
    chunks
}

pub fn encode_frame(refs: &[Vec<u8>], data: &[u8]) -> Vec<u8> {
    let mut out =
        Vec::with_capacity(16 + data.len() + refs.iter().map(|r| r.len() + 4).sum::<usize>());
    out.extend_from_slice(b"TCP0");
    out.extend_from_slice(&(refs.len() as u32).to_le_bytes());
    for reference in refs {
        out.extend_from_slice(&(reference.len() as u32).to_le_bytes());
        out.extend_from_slice(reference);
    }
    out.extend_from_slice(data);
    out
}

pub fn decode_frame(frame: &[u8]) -> Option<Node> {
    if frame.len() < 8 || &frame[0..4] != b"TCP0" {
        return None;
    }
    let mut offset = 4;
    let ref_count = u32::from_le_bytes(frame[offset..offset + 4].try_into().ok()?) as usize;
    offset += 4;
    let mut refs = Vec::with_capacity(ref_count);
    for _ in 0..ref_count {
        if frame.len() < offset + 4 {
            return None;
        }
        let len = u32::from_le_bytes(frame[offset..offset + 4].try_into().ok()?) as usize;
        offset += 4;
        if frame.len() < offset + len {
            return None;
        }
        refs.push(frame[offset..offset + len].to_vec());
        offset += len;
    }
    Some(Node {
        refs,
        data: frame[offset..].to_vec(),
    })
}

pub fn compress_frame(mut frame: &[u8]) -> Vec<u8> {
    thread_local! {
        static CONTEXT: RefCell<zstd::zstd_safe::CCtx<'static>> =
            RefCell::new(zstd::zstd_safe::CCtx::create());
    }
    CONTEXT.with(|context| {
        let mut context = context.borrow_mut();
        if context.init(1).is_err() {
            return Vec::new();
        }
        // Preserve encode_all's streaming bytes: compressed content determines
        // the remote digest, so bulk compression would change blob identities.
        let mut encoder = zstd::stream::write::Encoder::with_context(Vec::new(), &mut context);
        if io::copy(&mut frame, &mut encoder).is_err() {
            return Vec::new();
        }
        encoder.finish().unwrap_or_default()
    })
}

/// Small compressed outputs cannot reuse transfer chunks. Keep their original
/// encoding, and return the actual choice for the publication's digest memo.
pub fn compress_frame_for_transfer(frame: &[u8], chunking: bool) -> (Vec<u8>, bool) {
    if chunking && frame.len() >= 2 * 1024 * 1024 {
        let chunked = compress_frame_in_chunks(frame);
        if chunked.len() >= 2 * 1024 * 1024 {
            return (chunked, true);
        }
    }
    (compress_frame(frame), false)
}

/// Independent compression histories preserve content-defined boundaries after
/// edits. The concatenated frames decode to the original bytes with the existing
/// decoder, including in clients released before chunked transfers existed.
pub fn compress_frame_in_chunks(frame: &[u8]) -> Vec<u8> {
    let mut result = Vec::new();
    for chunk in fastcdc::v2020::FastCDC::with_level(
        frame,
        128 * 1024,
        512 * 1024,
        2 * 1024 * 1024,
        fastcdc::v2020::Normalization::Level2,
    ) {
        let Ok(compressed) =
            zstd::stream::encode_all(&frame[chunk.offset..chunk.offset + chunk.length], 1)
        else {
            return Vec::new();
        };
        result.extend(compressed);
    }
    result
}

pub fn decompress_frame(blob: &[u8]) -> Option<Vec<u8>> {
    zstd::stream::decode_all(blob).ok()
}

#[cfg(test)]
mod tests {

    fn shared_test_digest(bytes: &[u8]) -> super::Digest {
        super::Digest {
            size_bytes: 3 * 1024 * 1024,
            ..super::blob_digest(bytes)
        }
    }

    fn wait_for_blob_read_follower(reads: &super::SharedBlobReads, digest: &super::Digest) {
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
        loop {
            // The map and the batch's unwind guard own two references.
            let joined = reads
                .active
                .lock()
                .unwrap()
                .get(&(digest.hash.clone(), digest.size_bytes))
                .is_some_and(|flight| std::sync::Arc::strong_count(flight) > 2);
            if joined {
                return;
            }
            assert!(std::time::Instant::now() < deadline, "reader did not join");
            std::thread::yield_now();
        }
    }

    #[test]
    fn shared_blob_read_errors_and_panics_release_waiters_and_allow_retry() {
        for panic in [false, true] {
            let reads = super::SharedBlobReads::default();
            let digest = shared_test_digest(b"shared");
            let (started_tx, started_rx) = std::sync::mpsc::channel();
            let (release_tx, release_rx) = std::sync::mpsc::channel();
            std::thread::scope(|scope| {
                let reads = &reads;
                let digest = &digest;
                let leader = scope.spawn(move || {
                    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                        reads.fetch(digest, || {
                            started_tx.send(()).unwrap();
                            release_rx
                                .recv_timeout(std::time::Duration::from_secs(5))
                                .unwrap();
                            assert!(!panic, "simulated worker panic");
                            Err("simulated read error".into())
                        })
                    }))
                });
                started_rx
                    .recv_timeout(std::time::Duration::from_secs(5))
                    .unwrap();
                let follower =
                    scope.spawn(move || reads.fetch(digest, || panic!("duplicate transfer")));
                wait_for_blob_read_follower(reads, digest);
                release_tx.send(()).unwrap();
                assert!(follower.join().unwrap().is_err());
                let result = leader.join().unwrap();
                if panic {
                    assert!(result.is_err());
                } else {
                    assert!(result.unwrap().is_err());
                }
            });
            assert!(reads.active.lock().unwrap().is_empty());
            assert!(reads.fetch(&digest, || Ok(Vec::new())).is_ok());
        }
    }

    #[test]
    fn shared_blob_reads_do_not_serialize_other_digests_or_retain_results() {
        let reads = super::SharedBlobReads::default();
        let digest = shared_test_digest(b"first");
        let result = reads
            .fetch(&digest, || {
                // Even the same hash with a different size must not join this read.
                let other = super::Digest {
                    size_bytes: digest.size_bytes + 1,
                    ..digest.clone()
                };
                assert!(reads.fetch(&other, || Ok(Vec::new())).is_ok());
                Ok(vec![(Some(digest.clone()), 0, b"first".to_vec())])
            })
            .unwrap();
        assert!(reads.active.lock().unwrap().is_empty());
        assert_eq!(std::sync::Arc::strong_count(&result), 1);
        let retained = std::sync::Arc::downgrade(&result);
        drop(result);
        assert!(retained.upgrade().is_none());
    }

    #[test]
    fn shared_blob_reads_bypass_coalescing_at_the_bookkeeping_limit() {
        let reads = super::SharedBlobReads::default();
        for index in 0..super::MAX_SHARED_BLOB_READS {
            reads
                .active
                .lock()
                .unwrap()
                .insert((index.to_string(), 1), std::sync::Arc::default());
        }
        assert!(reads
            .fetch(&shared_test_digest(b"overflow"), || Ok(Vec::new()))
            .is_ok());
        assert_eq!(
            reads.active.lock().unwrap().len(),
            super::MAX_SHARED_BLOB_READS
        );
    }

    #[test]
    fn overlapping_batches_finish_owned_reads_before_waiting_on_shared_reads() {
        let reads = super::SharedBlobReads::default();
        let first = shared_test_digest(b"first");
        let shared = shared_test_digest(b"shared");
        let last = shared_test_digest(b"last");
        let (started_tx, started_rx) = std::sync::mpsc::channel();
        let (release_tx, release_rx) = std::sync::mpsc::channel();
        let (second_tx, second_rx) = std::sync::mpsc::channel();
        std::thread::scope(|scope| {
            let reads = &reads;
            let first = &first;
            let shared = &shared;
            let last = &last;
            let one = scope.spawn(move || {
                reads
                    .fetch_batch(&[first.clone(), shared.clone()], |owned| {
                        assert_eq!(owned, &[first.clone(), shared.clone()]);
                        started_tx.send(()).unwrap();
                        release_rx
                            .recv_timeout(std::time::Duration::from_secs(5))
                            .unwrap();
                        Ok(owned
                            .iter()
                            .map(|digest| (Some(digest.clone()), 0, vec![1]))
                            .collect())
                    })
                    .unwrap()
            });
            started_rx
                .recv_timeout(std::time::Duration::from_secs(5))
                .unwrap();
            let two = scope.spawn(move || {
                reads
                    .fetch_batch(&[last.clone(), shared.clone()], |owned| {
                        assert_eq!(owned, std::slice::from_ref(last));
                        second_tx.send(()).unwrap();
                        Ok(vec![(Some(last.clone()), 0, vec![2])])
                    })
                    .unwrap()
            });
            second_rx
                .recv_timeout(std::time::Duration::from_secs(5))
                .unwrap();
            wait_for_blob_read_follower(&reads, &shared);
            release_tx.send(()).unwrap();
            assert_eq!(one.join().unwrap().len(), 2);
            let result = two.join().unwrap();
            assert_eq!(result.len(), 2);
            assert!(result
                .iter()
                .any(|outcome| outcome.0 == Some(shared.clone()) && outcome.2 == [1]));
        });
        assert!(reads.active.lock().unwrap().is_empty());
    }

    #[test]
    fn recognises_a_refusal_the_caller_can_act_on() {
        let mut status = tonic::Status::permission_denied("upgrade to Tuist Pro");
        status.metadata_mut().insert(
            super::REFUSAL_REASON_KEY,
            tonic::metadata::MetadataValue::from_static(super::REFUSAL_REASON_PAYMENT_REQUIRED),
        );

        assert!(super::is_payment_required(&status));
    }

    // A node that is merely unreachable, or a credential that genuinely lacks
    // access, must not be reported as a billing problem.
    #[test]
    fn does_not_mistake_an_ordinary_refusal_for_an_exhausted_plan() {
        assert!(!super::is_payment_required(
            &tonic::Status::permission_denied("nope")
        ));
        assert!(!super::is_payment_required(&tonic::Status::unavailable(
            "node down"
        )));
    }
    use std::sync::atomic::{AtomicU64, Ordering};

    use super::{reapi_instance, retryable, retryable_blob_status};

    #[test]
    fn reapi_instance_strips_the_account_from_a_full_handle() {
        // Kura prepends the token's tenant to instance_name, so instance_name is
        // the project only; the full handle would become account/account/project.
        assert_eq!(reapi_instance("tuist/tuist"), "tuist");
        assert_eq!(reapi_instance("acme/ios-app"), "ios-app");
    }

    #[test]
    fn reapi_instance_passes_through_a_bare_project() {
        assert_eq!(reapi_instance("tuist"), "tuist");
        assert_eq!(reapi_instance(""), "");
    }

    #[test]
    fn server_sent_internal_and_cancelled_are_terminal() {
        // A status constructed directly models one parsed from response
        // trailers: no error source, so it was the server speaking, not the
        // local transport. Kura maps genuine storage faults to Internal --
        // retrying those only amplifies load on a failing node.
        assert!(!retryable(&tonic::Status::internal("failed to load blob")));
        assert!(!retryable(&tonic::Status::cancelled("Timeout expired")));
    }

    #[test]
    fn transport_borne_internal_and_cancelled_are_retryable() {
        // tonic attaches the h2/hyper error chain as the status source when
        // the failure is local (GOAWAY rotation, dropped connection).
        let goaway: h2::Error = h2::Reason::NO_ERROR.into();
        let status = tonic::Status::from_error(Box::new(goaway));
        assert_eq!(status.code(), tonic::Code::Internal);
        assert!(retryable(&status));

        let cancel: h2::Error = h2::Reason::CANCEL.into();
        let status = tonic::Status::from_error(Box::new(cancel));
        assert_eq!(status.code(), tonic::Code::Cancelled);
        assert!(retryable(&status));
    }

    #[test]
    fn plain_transport_codes_stay_retryable() {
        assert!(retryable(&tonic::Status::unavailable("draining")));
        assert!(retryable(&tonic::Status::deadline_exceeded("slow")));
        assert!(!retryable(&tonic::Status::not_found("miss")));
        assert!(!retryable(&tonic::Status::out_of_range(
            "message length too large"
        )));
    }

    #[test]
    fn the_ordinary_ladder_is_three_attempts_with_one_backoff() {
        let mut ladder = super::RetryLadder::new(super::ATTEMPTS);
        let unavailable = tonic::Status::unavailable("connection refused");
        assert_eq!(
            ladder.next_delay(&unavailable, retryable),
            Some(std::time::Duration::ZERO)
        );
        assert_eq!(
            ladder.next_delay(&unavailable, retryable),
            Some(super::RETRY_BACKOFF)
        );
        assert_eq!(ladder.next_delay(&unavailable, retryable), None);
    }

    #[test]
    fn a_draining_refusal_is_retried_for_the_drain_window_only() {
        let mut ladder = super::RetryLadder::new(super::ATTEMPTS);
        let refusal = tonic::Status::unavailable(super::DRAINING_MESSAGE);
        let delays: Vec<_> = (0..6)
            .map(|_| ladder.next_delay(&refusal, |_| false))
            .collect();
        assert_eq!(
            delays,
            [0, 250, 500, 1_000, 1_000, 1_000]
                .map(|ms| Some(std::time::Duration::from_millis(ms)))
                .to_vec(),
            "immediately on the new connection, then backing off"
        );
        // Refusals do not use up the ordinary attempts.
        assert!(ladder
            .next_delay(&tonic::Status::unavailable("reset"), retryable)
            .is_some());

        ladder.draining_since = Some(std::time::Instant::now() - super::DRAIN_RETRY_WINDOW);
        assert_eq!(ladder.next_delay(&refusal, retryable), None);
    }

    #[test]
    fn the_activation_gateways_answer_is_never_a_drain_refusal() {
        let mut status = tonic::Status::unavailable(super::DRAINING_MESSAGE);
        status.metadata_mut().insert(
            super::ACTIVATION_HEADER,
            super::ACTIVATION_PENDING.parse().unwrap(),
        );
        assert!(!super::draining(&status));
        let mut ladder = super::RetryLadder::new(super::ATTEMPTS);
        assert_eq!(ladder.next_delay(&status, super::lookup_retryable), None);
    }

    #[test]
    fn a_fail_fast_write_does_not_wait_out_a_drain() {
        let mut ladder = super::RetryLadder::new(1);
        let refusal = tonic::Status::unavailable(super::DRAINING_MESSAGE);
        assert_eq!(ladder.next_delay(&refusal, retryable), None);
    }

    #[test]
    fn per_blob_backpressure_is_retryable_but_absence_is_not() {
        // RESOURCE_EXHAUSTED (8) is kura declining a blob it holds under memory
        // pressure, and UNAVAILABLE (14) is a transient serving hiccup: both
        // mean re-request. NOT_FOUND (5) is a genuine eviction that must fall
        // through to skip-and-recompile, and OK (0) is served, not retried.
        assert!(retryable_blob_status(tonic::Code::ResourceExhausted as i32));
        assert!(retryable_blob_status(tonic::Code::Unavailable as i32));
        assert!(!retryable_blob_status(tonic::Code::NotFound as i32));
        assert!(!retryable_blob_status(0));
    }

    fn exhausted(pending: &[super::Digest]) -> Result<Vec<super::BlobOutcome>, String> {
        Ok(pending
            .iter()
            .map(|digest| {
                (
                    Some(digest.clone()),
                    tonic::Code::ResourceExhausted as i32,
                    Vec::new(),
                )
            })
            .collect())
    }

    #[test]
    fn transient_backpressure_is_retried_then_served() {
        // The exact production shape, minus the sustained pressure: the first
        // pass declines the blob with RESOURCE_EXHAUSTED, the retry serves it.
        // Before this fix that first decline was dropped as a miss and the
        // build failed on the (present) object.
        let breaker = AtomicU64::new(0);
        let digest = super::Digest {
            hash: "aa".into(),
            size_bytes: 3,
        };
        let mut round = 0;
        let served =
            super::batch_read_retrying(&breaker, std::slice::from_ref(&digest), false, |pending| {
                round += 1;
                if round == 1 {
                    exhausted(pending)
                } else {
                    Ok(vec![(Some(pending[0].clone()), 0, vec![1, 2, 3])])
                }
            })
            .unwrap();
        assert_eq!(
            served.get("aa"),
            Some(&vec![1, 2, 3]),
            "the retry delivered the byte"
        );
        assert_eq!(round, 2, "it took exactly one retry");
        assert_eq!(
            breaker.load(Ordering::Relaxed),
            0,
            "a recovery does not arm the backoff"
        );
    }

    #[test]
    fn persistent_backpressure_arms_the_backoff_then_fails_fast() {
        let breaker = AtomicU64::new(0);
        let digest = super::Digest {
            hash: "bb".into(),
            size_bytes: 1,
        };

        let mut first_calls = 0;
        let served =
            super::batch_read_retrying(&breaker, std::slice::from_ref(&digest), false, |pending| {
                first_calls += 1;
                exhausted(pending)
            })
            .unwrap();
        assert!(served.is_empty(), "a declined blob is never served");
        assert_eq!(
            first_calls,
            super::BLOB_STATUS_ATTEMPTS,
            "the first read exhausts its retries"
        );
        assert!(
            breaker.load(Ordering::Relaxed) > 0,
            "a sustained decline arms the backoff"
        );

        let mut second_calls = 0;
        let _ =
            super::batch_read_retrying(&breaker, std::slice::from_ref(&digest), false, |pending| {
                second_calls += 1;
                exhausted(pending)
            })
            .unwrap();
        assert_eq!(
            second_calls, 1,
            "within the backoff window the next read makes one fail-fast pass"
        );
    }

    #[test]
    fn not_found_is_skipped_without_retry_or_backoff() {
        let breaker = AtomicU64::new(0);
        let digest = super::Digest {
            hash: "cc".into(),
            size_bytes: 1,
        };
        let mut calls = 0;
        let served =
            super::batch_read_retrying(&breaker, std::slice::from_ref(&digest), false, |pending| {
                calls += 1;
                Ok(vec![(
                    Some(pending[0].clone()),
                    tonic::Code::NotFound as i32,
                    Vec::new(),
                )])
            })
            .unwrap();
        assert!(served.is_empty(), "an evicted blob is not served");
        assert_eq!(calls, 1, "a genuine miss is not retried");
        assert_eq!(
            breaker.load(Ordering::Relaxed),
            0,
            "a miss does not arm the backoff"
        );
    }

    #[test]
    fn action_result_materialization_retries_a_transient_not_found_without_backoff() {
        let breaker = AtomicU64::new(0);
        let digest = super::Digest {
            hash: "dd".into(),
            size_bytes: 1,
        };
        let mut calls = 0;

        let served =
            super::batch_read_retrying(&breaker, std::slice::from_ref(&digest), true, |pending| {
                calls += 1;
                if calls == 1 {
                    Ok(vec![(
                        Some(pending[0].clone()),
                        tonic::Code::NotFound as i32,
                        Vec::new(),
                    )])
                } else {
                    Ok(vec![(Some(pending[0].clone()), 0, vec![1])])
                }
            })
            .unwrap();

        assert_eq!(served.get("dd"), Some(&vec![1]));
        assert_eq!(calls, 2);
        assert_eq!(breaker.load(Ordering::Relaxed), 0);
    }

    #[test]
    fn a_partial_decline_does_not_arm_the_node_wide_backoff() {
        // One blob declined with RESOURCE_EXHAUSTED because it overran a
        // per-request materialization limit -- not node-wide memory pressure --
        // leaves the rest of the batch served. Arming the breaker off that would
        // fail-fast unrelated transient declines on the same Remote for 30s, so
        // only a decline of the *whole* set (nothing served) counts as pressure.
        let breaker = AtomicU64::new(0);
        let pending = [
            super::Digest {
                hash: "aa".into(),
                size_bytes: 3,
            },
            super::Digest {
                hash: "bb".into(),
                size_bytes: 1,
            },
        ];
        let mut calls = 0;
        let served = super::batch_read_retrying(&breaker, &pending, false, |pending| {
            calls += 1;
            Ok(pending
                .iter()
                .map(|digest| {
                    if digest.hash == "aa" {
                        (Some(digest.clone()), 0, vec![1, 2, 3])
                    } else {
                        (
                            Some(digest.clone()),
                            tonic::Code::ResourceExhausted as i32,
                            Vec::new(),
                        )
                    }
                })
                .collect())
        })
        .unwrap();
        assert_eq!(
            served.get("aa"),
            Some(&vec![1, 2, 3]),
            "the served blob is delivered"
        );
        assert!(
            !served.contains_key("bb"),
            "the declined blob falls through to recompile"
        );
        assert_eq!(
            calls,
            super::BLOB_STATUS_ATTEMPTS,
            "the declined subset is still retried"
        );
        assert_eq!(
            breaker.load(Ordering::Relaxed),
            0,
            "a partial decline does not arm the node-wide backoff"
        );
    }

    #[test]
    fn arming_is_idempotent_within_the_window() {
        // Concurrent materializer workers all reach the arm site at once; the
        // compare-exchange lets exactly one set the deadline, so the window is
        // not re-extended (nor the transition re-logged) once per racer.
        let breaker = AtomicU64::new(0);
        super::arm_pressure_backoff(&breaker, 1, super::BLOB_STATUS_ATTEMPTS);
        let first = breaker.load(Ordering::Relaxed);
        assert!(first > 0, "the first arm opens the window");
        super::arm_pressure_backoff(&breaker, 1, super::BLOB_STATUS_ATTEMPTS);
        assert_eq!(
            breaker.load(Ordering::Relaxed),
            first,
            "a second arm within the window does not extend it"
        );
    }
}

#[cfg(test)]
mod credential_breaker_tests {
    use super::{
        CredentialBreaker, PublicationGate, CREDENTIAL_REFUSAL_BACKOFF_MS,
        MAX_CREDENTIAL_REFUSAL_BACKOFF_MS,
    };

    const REFUSED: u64 = 1;
    const ROTATED: u64 = 2;
    const WRITE: &str = "/build.bazel.remote.execution.v2.ActionCache/UpdateActionResult";
    const READ: &str = "/build.bazel.remote.execution.v2.ActionCache/GetActionResult";

    fn denied() -> tonic::Status {
        tonic::Status::permission_denied("no")
    }

    fn refused_at(now: u64) -> CredentialBreaker {
        let breaker = CredentialBreaker::new("acme/app".into());
        breaker.observe_at(REFUSED, WRITE, Some(&denied()), now);
        breaker
    }

    #[test]
    fn a_refusal_pauses_only_that_credential_and_method() {
        let breaker = refused_at(0);
        assert!(!breaker.admit(REFUSED, WRITE, 1));
        assert!(breaker.refusing(REFUSED, WRITE, 1));
        assert!(
            breaker.admit(REFUSED, READ, 1),
            "a read-only credential keeps reading"
        );
        assert!(
            breaker.admit(ROTATED, WRITE, 1),
            "a new credential is always sent"
        );
    }

    // What the spool sweep reads from: nothing while a publication method
    // refuses, one record once the window runs out, every record again once the
    // probe is answered by anything but another refusal.
    #[test]
    fn the_publication_gate_follows_the_refusal_window_and_its_probe() {
        let breaker = CredentialBreaker::new("acme/app".into());
        assert_eq!(breaker.publication_gate(REFUSED, 0), PublicationGate::Open);
        breaker.observe_at(REFUSED, READ, Some(&denied()), 0);
        assert_eq!(
            breaker.publication_gate(REFUSED, 1),
            PublicationGate::Open,
            "a refused read holds back no publication"
        );

        breaker.observe_at(REFUSED, WRITE, Some(&denied()), 0);
        assert_eq!(breaker.publication_gate(REFUSED, 1), PublicationGate::Refusing);
        assert_eq!(
            breaker.publication_gate(ROTATED, 1),
            PublicationGate::Open,
            "a new credential is not held back"
        );

        let elapsed = CREDENTIAL_REFUSAL_BACKOFF_MS;
        assert_eq!(breaker.publication_gate(REFUSED, elapsed), PublicationGate::ProbeDue);
        assert!(breaker.admit(REFUSED, WRITE, elapsed), "the probe");
        assert_eq!(
            breaker.publication_gate(REFUSED, elapsed + 1),
            PublicationGate::Refusing,
            "while the probe is out"
        );
        breaker.observe_at(REFUSED, WRITE, None, elapsed + 2);
        assert_eq!(breaker.publication_gate(REFUSED, elapsed + 3), PublicationGate::Open);
    }

    #[test]
    fn each_window_lets_one_probe_through_and_a_refused_probe_doubles_it() {
        let breaker = refused_at(0);
        let elapsed = CREDENTIAL_REFUSAL_BACKOFF_MS;
        assert!(breaker.admit(REFUSED, WRITE, elapsed), "the probe");
        assert!(
            !breaker.admit(REFUSED, WRITE, elapsed),
            "only one probe per window"
        );

        breaker.observe_at(REFUSED, WRITE, Some(&denied()), elapsed);
        let doubled = elapsed + 2 * CREDENTIAL_REFUSAL_BACKOFF_MS;
        assert!(!breaker.admit(REFUSED, WRITE, doubled - 1));
        assert!(breaker.admit(REFUSED, WRITE, doubled));
    }

    #[test]
    fn refusals_already_in_flight_do_not_lengthen_the_window() {
        let breaker = refused_at(0);
        breaker.observe_at(REFUSED, WRITE, Some(&denied()), 10);
        assert!(breaker.admit(REFUSED, WRITE, CREDENTIAL_REFUSAL_BACKOFF_MS));
    }

    #[test]
    fn the_window_stops_growing_at_five_minutes() {
        let breaker = refused_at(0);
        let mut now = 0;
        for _ in 0..10 {
            now += MAX_CREDENTIAL_REFUSAL_BACKOFF_MS;
            assert!(breaker.admit(REFUSED, WRITE, now));
            breaker.observe_at(
                REFUSED,
                WRITE,
                Some(&tonic::Status::unauthenticated("no")),
                now,
            );
        }
        let five_minutes = 5 * 60_000;
        assert!(!breaker.admit(REFUSED, WRITE, now + five_minutes - 1));
        assert!(breaker.admit(REFUSED, WRITE, now + five_minutes));
    }

    #[test]
    fn an_answered_request_resumes_its_method() {
        let breaker = refused_at(0);
        breaker.observe_at(REFUSED, READ, Some(&denied()), 0);
        breaker.observe_at(REFUSED, WRITE, Some(&tonic::Status::not_found("miss")), 1);
        assert!(breaker.admit(REFUSED, WRITE, 2));
        assert!(
            !breaker.admit(REFUSED, READ, 2),
            "another method stays paused"
        );

        breaker.observe_at(REFUSED, READ, None, 3);
        assert!(breaker.admit(REFUSED, READ, 4));
    }

    #[test]
    fn a_newer_credential_retires_the_older_ones() {
        let breaker = refused_at(0);
        breaker.observe_at(ROTATED, WRITE, Some(&denied()), 1);
        assert!(breaker.admit(REFUSED, WRITE, 2));
        assert!(!breaker.admit(ROTATED, WRITE, 2));

        breaker.observe_at(ROTATED, WRITE, None, 3);
        assert!(breaker.admit(ROTATED, WRITE, 4));
        assert!(breaker.refusals.lock().unwrap().is_empty());
    }

    #[test]
    fn transient_failures_neither_pause_nor_resume() {
        let breaker = CredentialBreaker::new("acme/app".into());
        breaker.observe_at(REFUSED, WRITE, Some(&tonic::Status::unavailable("down")), 0);
        assert!(breaker.admit(REFUSED, WRITE, 1));

        let breaker = refused_at(0);
        breaker.observe_at(REFUSED, WRITE, Some(&tonic::Status::unavailable("down")), 1);
        assert!(!breaker.admit(REFUSED, WRITE, 2));
    }
}
