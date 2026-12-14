use std::{
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering},
    },
    time::{Duration, SystemTime, UNIX_EPOCH},
};

#[cfg(not(any(test, feature = "test-support")))]
use std::cell::Cell;

use tokio::sync::{Notify, futures::Notified};

use crate::metrics::{InflightMetrics, Metrics};

pub use kura_core::runtime::DataDirLock;

const PUBLIC_REQUEST_LATENCY_EWMA_DENOMINATOR: u64 = 8;
#[cfg(not(any(test, feature = "test-support")))]
const PUBLIC_REQUEST_LATENCY_SAMPLE_INTERVAL: u8 = 16;
const PUBLIC_REQUEST_LATENCY_STALE_MS: u64 = 30_000;
const MAX_PUBLIC_LATENCY_PRESSURE_DIVISOR: usize = 64;
const PUBLIC_HTTP_INFLIGHT_SHIFT: u32 = 32;
const HTTP_INFLIGHT_INCREMENT: u64 = 1;
const PUBLIC_HTTP_INFLIGHT_INCREMENT: u64 = 1 << PUBLIC_HTTP_INFLIGHT_SHIFT;

#[cfg(not(any(test, feature = "test-support")))]
thread_local! {
    static PUBLIC_REQUEST_LATENCY_SAMPLE_COUNTER: Cell<u8> = const { Cell::new(0) };
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TrafficState {
    Joining,
    Serving,
    Draining,
}

impl TrafficState {
    pub fn as_i64(self) -> i64 {
        match self {
            Self::Joining => 0,
            Self::Serving => 1,
            Self::Draining => 2,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Joining => "joining",
            Self::Serving => "serving",
            Self::Draining => "draining",
        }
    }
}

// Each public connection keeps its cohort alive until all response bytes finish.
// Retirement swaps cohorts once, so health probes and new connections cannot
// hide an old keep-alive connection or prevent the old cohort from draining.
struct Cohort {
    open: AtomicUsize,
    retired: tokio::sync::watch::Sender<bool>,
}

impl Default for Cohort {
    fn default() -> Self {
        Self {
            open: AtomicUsize::new(0),
            retired: tokio::sync::watch::Sender::new(false),
        }
    }
}

#[derive(Default)]
struct PublicConnections {
    current: Arc<Cohort>,
    retired: Option<Arc<Cohort>>,
    // The cohort the latest primary demotion retired, by the controller's
    // name for that demotion.
    demoted: Option<(String, Arc<Cohort>)>,
}

pub struct PublicConnectionLease(Arc<Cohort>);

impl PublicConnectionLease {
    /// Becomes true when this connection's cohort is retired.
    pub fn retirement(&self) -> tokio::sync::watch::Receiver<bool> {
        self.0.retired.subscribe()
    }
}

/// A request extension carrying its connection's retirement, so an HTTP/1
/// response on a retired connection can close it.
#[derive(Clone)]
pub struct ConnectionRetirement(pub tokio::sync::watch::Receiver<bool>);

impl ConnectionRetirement {
    pub fn retired(&self) -> bool {
        *self.0.borrow()
    }
}

impl Drop for PublicConnectionLease {
    fn drop(&mut self) {
        self.0.open.fetch_sub(1, Ordering::AcqRel);
    }
}

pub struct RuntimeState {
    pub migration: crate::migration::MigrationState,
    connection_incarnation: String,
    retiring_connections: AtomicBool,
    public_connections: Mutex<PublicConnections>,

    draining: AtomicBool,
    drain_requested: Notify,
    serving: AtomicBool,
    // Boot guardrail for nodes whose peer view arrives from the control plane
    // (managed peers sync): serving is withheld until the first successful
    // fetch, because a node booting blind would accept writes without
    // enqueuing replication for peers it cannot see — silent, unrecoverable
    // under-replication.
    peer_view_required: AtomicBool,
    peer_view_ready: AtomicBool,
    writer_lock_owned: AtomicBool,
    http_inflight: AtomicU64,
    grpc_inflight: AtomicUsize,
    public_request_latency_ewma_micros: AtomicU64,
    public_request_latency_sampled_at_ms: AtomicU64,
    inflight_changed: Notify,
}

// The store and the bandwidth limiter live in kura-core, below this module, and see the runtime
// only through these traits.
impl kura_core::startup::DrainSignal for RuntimeState {
    fn is_draining(&self) -> bool {
        RuntimeState::is_draining(self)
    }
}

impl kura_core::bandwidth::PublicLoad for RuntimeState {
    fn public_inflight(&self) -> usize {
        RuntimeState::public_inflight(self)
    }

    fn public_latency_pressure_divisor(&self, target_ms: u64) -> usize {
        RuntimeState::public_latency_pressure_divisor(self, target_ms)
    }
}

impl RuntimeState {
    pub fn new() -> Arc<Self> {
        Arc::new(Self {
            migration: crate::migration::MigrationState::default(),
            connection_incarnation: uuid::Uuid::new_v4().to_string(),
            retiring_connections: AtomicBool::new(false),
            public_connections: Mutex::new(PublicConnections::default()),

            draining: AtomicBool::new(false),
            drain_requested: Notify::new(),
            serving: AtomicBool::new(false),
            peer_view_required: AtomicBool::new(false),
            peer_view_ready: AtomicBool::new(false),
            writer_lock_owned: AtomicBool::new(true),
            http_inflight: AtomicU64::new(0),
            grpc_inflight: AtomicUsize::new(0),
            public_request_latency_ewma_micros: AtomicU64::new(0),
            public_request_latency_sampled_at_ms: AtomicU64::new(0),
            inflight_changed: Notify::new(),
        })
    }

    pub fn connection_incarnation(&self) -> &str {
        &self.connection_incarnation
    }

    pub fn public_connection(&self) -> PublicConnectionLease {
        let connections = self
            .public_connections
            .lock()
            .expect("connection cohort lock");
        connections.current.open.fetch_add(1, Ordering::AcqRel);
        PublicConnectionLease(connections.current.clone())
    }

    pub fn retiring_connections(&self) -> bool {
        self.retiring_connections.load(Ordering::Acquire)
    }

    pub fn retire_public_connections(&self) -> usize {
        let mut connections = self
            .public_connections
            .lock()
            .expect("connection cohort lock");
        if connections.retired.is_none() {
            let retired = std::mem::take(&mut connections.current);
            self.retiring_connections.store(true, Ordering::Release);
            retired.retired.send_replace(true);
            connections.retired = Some(retired);
        }
        // Connections a demotion retired earlier are older still, and the
        // donor waits for them too.
        let demoted = connections
            .demoted
            .as_ref()
            .map_or(0, |(_, cohort)| cohort.open.load(Ordering::Acquire));
        connections
            .retired
            .as_ref()
            .expect("retired cohort")
            .open
            .load(Ordering::Acquire)
            + demoted
    }

    /// Retires the public connections open now, once per `demotion`, and
    /// reports how many of them are still open. Unlike
    /// `retire_public_connections`, which prepares a donor for deletion, this
    /// leaves later connections alone: a demoted primary keeps running and
    /// can be promoted again.
    pub fn retire_demoted_connections(&self, demotion: &str) -> usize {
        let mut connections = self
            .public_connections
            .lock()
            .expect("connection cohort lock");
        if connections
            .demoted
            .as_ref()
            .is_none_or(|(retired, _)| retired != demotion)
        {
            let retired = std::mem::take(&mut connections.current);
            retired.retired.send_replace(true);
            connections.demoted = Some((demotion.to_owned(), retired));
        }
        connections
            .demoted
            .as_ref()
            .expect("demoted cohort")
            .1
            .open
            .load(Ordering::Acquire)
    }

    pub fn request_drain(&self) -> bool {
        let entered = !self.draining.swap(true, Ordering::SeqCst);
        if entered {
            self.drain_requested.notify_waiters();
        }
        entered
    }

    pub async fn wait_for_drain(&self) {
        let notified = self.drain_requested.notified();
        tokio::pin!(notified);
        notified.as_mut().enable();
        if !self.is_draining() {
            notified.await;
        }
    }

    pub fn is_draining(&self) -> bool {
        self.draining.load(Ordering::SeqCst)
    }

    pub fn mark_serving(&self) -> bool {
        !self.serving.swap(true, Ordering::SeqCst)
    }

    pub fn require_peer_view(&self) {
        self.peer_view_required.store(true, Ordering::SeqCst);
    }

    pub fn mark_peer_view_ready(&self) {
        self.peer_view_ready.store(true, Ordering::SeqCst);
    }

    pub fn peer_view_pending(&self) -> bool {
        self.peer_view_required.load(Ordering::SeqCst)
            && !self.peer_view_ready.load(Ordering::SeqCst)
    }

    pub fn is_serving(&self) -> bool {
        self.serving.load(Ordering::SeqCst)
    }

    pub fn writer_lock_owned(&self) -> bool {
        self.writer_lock_owned.load(Ordering::SeqCst)
    }

    pub fn traffic_state(&self) -> TrafficState {
        if self.is_draining() {
            TrafficState::Draining
        } else if self.is_serving() {
            TrafficState::Serving
        } else {
            TrafficState::Joining
        }
    }

    pub fn http_inflight(&self) -> usize {
        http_inflight_counts(self.http_inflight.load(Ordering::SeqCst)).0
    }

    pub fn public_http_inflight(&self) -> usize {
        http_inflight_counts(self.http_inflight.load(Ordering::SeqCst)).1
    }

    pub fn grpc_inflight(&self) -> usize {
        self.grpc_inflight.load(Ordering::SeqCst)
    }

    pub fn public_inflight(&self) -> usize {
        self.public_http_inflight() + self.grpc_inflight()
    }

    #[cfg(test)]
    pub fn public_request_latency_ewma(&self) -> Option<Duration> {
        let micros = self
            .public_request_latency_ewma_micros
            .load(Ordering::SeqCst);
        if micros == 0 {
            None
        } else {
            Some(Duration::from_micros(micros))
        }
    }

    pub fn public_latency_pressure_divisor(&self, target_ms: u64) -> usize {
        if target_ms == 0 {
            return 1;
        }

        let ewma_micros = self
            .public_request_latency_ewma_micros
            .load(Ordering::SeqCst);
        if ewma_micros == 0 {
            return 1;
        }

        let sampled_at_ms = self
            .public_request_latency_sampled_at_ms
            .load(Ordering::SeqCst);
        if sampled_at_ms == 0
            || now_ms().saturating_sub(sampled_at_ms) > PUBLIC_REQUEST_LATENCY_STALE_MS
        {
            return 1;
        }

        let target_micros = target_ms.saturating_mul(1_000).max(1);
        let divisor = ewma_micros.div_ceil(target_micros).max(1) as usize;
        divisor.min(MAX_PUBLIC_LATENCY_PRESSURE_DIVISOR)
    }

    pub fn total_inflight(&self) -> usize {
        self.http_inflight() + self.grpc_inflight()
    }

    /// Returns a notification for shutdown drain progress.
    ///
    /// Callers must invoke [`Self::request_drain`] before waiting because
    /// completed requests notify waiters only while the runtime is draining.
    /// Create this future before checking [`Self::total_inflight`] so a
    /// completion cannot be missed between the check and the wait.
    pub fn inflight_changed(&self) -> Notified<'_> {
        self.inflight_changed.notified()
    }

    pub fn start_http_request(
        self: &Arc<Self>,
        metrics: &Metrics,
        traffic_class: HttpTrafficClass,
    ) -> InflightGuard {
        let public_load = traffic_class.contributes_to_public_load();
        let increment =
            HTTP_INFLIGHT_INCREMENT + u64::from(public_load) * PUBLIC_HTTP_INFLIGHT_INCREMENT;
        let counts = self.http_inflight.fetch_add(increment, Ordering::SeqCst) + increment;
        let (http_inflight, public_http_inflight) = http_inflight_counts(counts);
        metrics.update_http_inflight(http_inflight);
        if public_load {
            metrics.update_public_http_inflight(public_http_inflight);
        }
        InflightGuard::new(
            self.clone(),
            metrics.inflight_metrics(),
            InflightKind::Http { public_load },
        )
    }

    pub fn start_grpc_request(self: &Arc<Self>, metrics: &Metrics) -> InflightGuard {
        let count = self.grpc_inflight.fetch_add(1, Ordering::SeqCst) + 1;
        metrics.update_grpc_inflight(count);
        InflightGuard::new(self.clone(), metrics.inflight_metrics(), InflightKind::Grpc)
    }

    /// Records the time to first response byte for a completed public request.
    ///
    /// Callers invoke this once the response is ready to start streaming, not
    /// when the body finishes, so the signal stays responsiveness-focused and
    /// large downloads do not masquerade as latency in the adaptation EWMA or
    /// the `kura_public_request_latency_seconds` histogram.
    pub fn record_public_request_latency(
        &self,
        metrics: &Metrics,
        transport: &str,
        route: &str,
        duration: Duration,
    ) {
        metrics.observe_public_request_latency(transport, route, duration);

        if !should_update_public_request_latency_ewma() {
            return;
        }

        let sample_micros = duration.as_micros().min(u64::MAX as u128) as u64;
        if sample_micros == 0 {
            return;
        }

        let mut current = self
            .public_request_latency_ewma_micros
            .load(Ordering::Relaxed);
        loop {
            let next = if current == 0 {
                sample_micros
            } else {
                ((current * (PUBLIC_REQUEST_LATENCY_EWMA_DENOMINATOR - 1)) + sample_micros)
                    / PUBLIC_REQUEST_LATENCY_EWMA_DENOMINATOR
            };
            match self
                .public_request_latency_ewma_micros
                .compare_exchange_weak(current, next, Ordering::Relaxed, Ordering::Relaxed)
            {
                Ok(_) => {
                    self.public_request_latency_sampled_at_ms
                        .store(now_ms(), Ordering::Relaxed);
                    metrics.update_public_request_latency_ewma(Duration::from_micros(next));
                    break;
                }
                Err(actual) => current = actual,
            }
        }
    }
}

fn should_update_public_request_latency_ewma() -> bool {
    #[cfg(any(test, feature = "test-support"))]
    return true;

    #[cfg(not(any(test, feature = "test-support")))]
    PUBLIC_REQUEST_LATENCY_SAMPLE_COUNTER.with(|counter| {
        let current = counter.get();
        counter.set((current + 1) % PUBLIC_REQUEST_LATENCY_SAMPLE_INTERVAL);
        current == 0
    })
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum HttpTrafficClass {
    Public,
    Background,
}

impl HttpTrafficClass {
    fn contributes_to_public_load(self) -> bool {
        matches!(self, Self::Public)
    }
}

#[derive(Clone, Copy)]
enum InflightKind {
    Http { public_load: bool },
    Grpc,
}

pub struct InflightGuard {
    runtime: Arc<RuntimeState>,
    metrics: Arc<InflightMetrics>,
    kind: InflightKind,
    active: bool,
}

impl InflightGuard {
    fn new(runtime: Arc<RuntimeState>, metrics: Arc<InflightMetrics>, kind: InflightKind) -> Self {
        Self {
            runtime,
            metrics,
            kind,
            active: true,
        }
    }
}

impl Drop for InflightGuard {
    fn drop(&mut self) {
        if !self.active {
            return;
        }
        self.active = false;
        match self.kind {
            InflightKind::Http { public_load } => {
                let decrement = HTTP_INFLIGHT_INCREMENT
                    + u64::from(public_load) * PUBLIC_HTTP_INFLIGHT_INCREMENT;
                let counts = self
                    .runtime
                    .http_inflight
                    .fetch_sub(decrement, Ordering::SeqCst)
                    .saturating_sub(decrement);
                let (http_inflight, public_http_inflight) = http_inflight_counts(counts);
                self.metrics.update_http(http_inflight);
                if public_load {
                    self.metrics.update_public_http(public_http_inflight);
                }
            }
            InflightKind::Grpc => {
                let previous = self.runtime.grpc_inflight.fetch_sub(1, Ordering::SeqCst);
                self.metrics.update_grpc(previous.saturating_sub(1));
            }
        }
        if self.runtime.is_draining() {
            self.runtime.inflight_changed.notify_waiters();
        }
    }
}

fn http_inflight_counts(counts: u64) -> (usize, usize) {
    (
        (counts as u32) as usize,
        ((counts >> PUBLIC_HTTP_INFLIGHT_SHIFT) as u32) as usize,
    )
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_else(|_| Duration::from_secs(0))
        .as_millis() as u64
}

#[cfg(test)]
mod tests {
    use std::{sync::Barrier, time::Duration};

    use tokio::time::timeout;

    use super::*;

    #[tokio::test]
    async fn inflight_change_notification_resolves_on_request_completion() {
        let runtime = RuntimeState::new();
        let metrics = Metrics::new("region".into(), "tenant".into());
        let guard = runtime.start_http_request(&metrics, HttpTrafficClass::Public);

        runtime.request_drain();
        let notified = runtime.inflight_changed();
        drop(guard);

        timeout(Duration::from_secs(1), notified)
            .await
            .expect("request completion should wake inflight waiters");
    }

    #[tokio::test]
    async fn inflight_requests_do_not_notify_before_drain() {
        let runtime = RuntimeState::new();
        let metrics = Metrics::new("region".into(), "tenant".into());
        let notified = runtime.inflight_changed();
        tokio::pin!(notified);
        notified.as_mut().enable();

        let guard = runtime.start_http_request(&metrics, HttpTrafficClass::Public);
        drop(guard);

        assert!(timeout(Duration::from_millis(10), notified).await.is_err());
    }

    #[test]
    #[ignore = "performance benchmark run manually"]
    fn inflight_request_accounting_benchmark() {
        const WORKERS: usize = 8;
        const REQUESTS_PER_WORKER: usize = 50_000;
        const SAMPLES: usize = 8;

        fn measure() -> f64 {
            let runtime = RuntimeState::new();
            let metrics = Metrics::new("region".into(), "tenant".into());
            let barrier = Arc::new(Barrier::new(WORKERS + 1));
            let started_at = std::time::Instant::now();
            std::thread::scope(|scope| {
                for _ in 0..WORKERS {
                    let runtime = runtime.clone();
                    let metrics = metrics.clone();
                    let barrier = barrier.clone();
                    scope.spawn(move || {
                        barrier.wait();
                        for _ in 0..REQUESTS_PER_WORKER {
                            drop(runtime.start_http_request(&metrics, HttpTrafficClass::Public));
                        }
                    });
                }
                barrier.wait();
            });
            let requests = (WORKERS * REQUESTS_PER_WORKER) as f64;
            requests / started_at.elapsed().as_secs_f64()
        }

        let mut rates = Vec::with_capacity(SAMPLES - 1);
        for sample in 0..SAMPLES {
            let rate = measure();
            if sample > 0 {
                rates.push(rate);
            }
        }
        rates.sort_by(f64::total_cmp);
        println!(
            "METRIC request_accounting_requests_per_second={:.3}",
            rates[rates.len() / 2]
        );
    }

    #[test]
    fn public_http_inflight_excludes_background_http_requests() {
        let runtime = RuntimeState::new();
        let metrics = Metrics::new("region".into(), "tenant".into());

        let background = runtime.start_http_request(&metrics, HttpTrafficClass::Background);
        assert_eq!(runtime.http_inflight(), 1);
        assert_eq!(runtime.public_http_inflight(), 0);

        let public = runtime.start_http_request(&metrics, HttpTrafficClass::Public);
        assert_eq!(runtime.http_inflight(), 2);
        assert_eq!(runtime.public_http_inflight(), 1);
        assert_eq!(runtime.public_inflight(), 1);

        drop(public);
        assert_eq!(runtime.http_inflight(), 1);
        assert_eq!(runtime.public_http_inflight(), 0);

        drop(background);
        assert_eq!(runtime.http_inflight(), 0);
        assert_eq!(runtime.public_http_inflight(), 0);
    }

    #[test]
    fn public_latency_pressure_divisor_tracks_recent_request_latency() {
        let runtime = RuntimeState::new();
        let metrics = Metrics::new("region".into(), "tenant".into());

        assert_eq!(runtime.public_latency_pressure_divisor(100), 1);

        runtime.record_public_request_latency(
            &metrics,
            "http",
            "/api/cache/cas/{id}",
            Duration::from_millis(250),
        );

        assert_eq!(
            runtime.public_request_latency_ewma(),
            Some(Duration::from_millis(250))
        );
        assert_eq!(runtime.public_latency_pressure_divisor(100), 3);
        assert_eq!(runtime.public_latency_pressure_divisor(0), 1);
    }
    #[test]
    fn retirement_tracks_only_the_original_connection_cohort() {
        let runtime = RuntimeState::new();
        let first = runtime.public_connection();
        let second = runtime.public_connection();
        assert_eq!(runtime.retire_public_connections(), 2);
        assert!(runtime.retiring_connections());
        assert!(!runtime.is_draining());
        let replacement = runtime.public_connection();
        assert!(*first.retirement().borrow());
        assert!(!*replacement.retirement().borrow());
        drop(first);
        assert_eq!(runtime.retire_public_connections(), 1);
        drop(second);
        assert_eq!(runtime.retire_public_connections(), 0);
        drop(replacement);
        assert_eq!(runtime.retire_public_connections(), 0);
        assert_ne!(
            runtime.connection_incarnation(),
            RuntimeState::new().connection_incarnation()
        );
    }

    #[test]
    fn each_demotion_retires_the_connections_open_at_that_demotion() {
        let runtime = RuntimeState::new();
        let first = runtime.public_connection();
        assert_eq!(runtime.retire_demoted_connections("a"), 1);
        assert!(*first.retirement().borrow());
        assert!(!runtime.retiring_connections());
        let promoted_again = runtime.public_connection();
        assert!(!*promoted_again.retirement().borrow());
        // Polling the same demotion does not retire later connections.
        assert_eq!(runtime.retire_demoted_connections("a"), 1);
        assert!(!*promoted_again.retirement().borrow());
        drop(first);
        assert_eq!(runtime.retire_demoted_connections("a"), 0);
        // A second demotion of the same process retires what it opened since.
        assert_eq!(runtime.retire_demoted_connections("b"), 1);
        assert!(*promoted_again.retirement().borrow());
        let later = runtime.public_connection();
        assert!(!*later.retirement().borrow());
        // A thin-migration donor waits for the demoted connections as well.
        assert_eq!(runtime.retire_public_connections(), 2);
        drop(promoted_again);
        assert_eq!(runtime.retire_public_connections(), 1);
        drop(later);
        assert_eq!(runtime.retire_public_connections(), 0);
    }
}
