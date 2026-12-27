use std::collections::HashMap;
use std::sync::{
    Arc, Mutex as StdMutex,
    atomic::{AtomicBool, AtomicU8, AtomicU64, Ordering},
};
use std::time::Instant;
use tokio::sync::{Notify, OwnedSemaphorePermit};
use tokio::time::timeout;

use crate::constants::RESPONSE_STREAM_SEND_BUFFER_BYTES;
use crate::metrics::Metrics;

mod cgroup;
mod demand;
mod pools;
mod pressure;
mod reservation;
#[cfg(test)]
mod response_tests;

pub use cgroup::{
    ContainerMemoryPressureSample, ContainerMemorySnapshot, container_memory_pressure_sample,
    container_memory_protection, container_memory_snapshot,
};
pub use demand::FloorDemandSnapshot;
pub use pressure::MemoryPressure;
pub use reservation::{
    ForegroundAdmissionTimeout, ForegroundMemoryReservation, MemoryHold, MemoryPermit,
    MmapMemoryPermit, MmapRegion, ResponseStreamAdmissionError, ResponseStreamAdmissionPatience,
    ResponseStreamMemoryPermit, ResponseTransportGuard, TransientMemoryReservation,
};

use demand::FloorDemand;
use pools::MemoryPools;
use pressure::transition;
use reservation::{
    AdmissionClass, DEGRADED_RESPONSE_STREAM_SLOT_TIMEOUT, FOREGROUND_ADMISSION_TIMEOUT,
    ForegroundWaiter, RESPONSE_MATERIALIZATION_ADMISSION_TIMEOUT, ResponseStreamWaiter,
    TransientElasticity,
};

/// Coordinates deterministic admission for memory that Kura allocates on behalf of a request.
///
/// Live transient permits never exceed `hard_limit_bytes - soft_limit_bytes`. Waiting
/// acquisitions are fair, every growth while already holding a permit is non-blocking, and the
/// permit stays with the allocation that owns the bytes. Sampled container usage never enters
/// this budget. It drives pressure-based cache trimming and background load shedding instead.
///
/// Mapped-file serving has a separate try-only limit because it covers already-resident,
/// reclaimable pages and always falls back to streaming. This controller bounds admitted work,
/// not allocations made outside its permits by the metadata store, network stack, or allocator.
#[derive(Clone)]
pub struct MemoryController {
    inner: Arc<MemoryControllerInner>,
}

/// Parses the `KURA_TEST_FORCE_MEMORY_PRESSURE` override value. Accepts the
/// [`MemoryPressure::as_str`] spellings (case-insensitive). Any other value
/// (including the unset variable) yields `None`, so a misspelled override
/// fails open to real accounting rather than silently pinning the node.
fn parse_forced_memory_pressure(value: &str) -> Option<MemoryPressure> {
    match value.trim().to_ascii_lowercase().as_str() {
        "normal" => Some(MemoryPressure::Normal),
        "constrained" => Some(MemoryPressure::Constrained),
        "critical" => Some(MemoryPressure::Critical),
        _ => None,
    }
}

/// Reads `KURA_TEST_FORCE_MEMORY_PRESSURE` once at construction. See
/// [`parse_forced_memory_pressure`].
fn forced_memory_pressure_for_tests() -> Option<MemoryPressure> {
    parse_forced_memory_pressure(&std::env::var("KURA_TEST_FORCE_MEMORY_PRESSURE").ok()?)
}

struct MmapRegionEntry {
    mappings: usize,
    _permit: OwnedSemaphorePermit,
}

struct MemoryControllerInner {
    runtime_limit_bytes: u64,
    soft_limit_bytes: u64,
    hard_limit_bytes: u64,
    /// Test-only override that pins the pressure state regardless of the
    /// resident-bytes samples, so an end-to-end run can reproduce a
    /// pressure tier deterministically (a real node never stays exactly on
    /// a tier for long). Sourced from `KURA_TEST_FORCE_MEMORY_PRESSURE`;
    /// unset in every non-test environment, so production behaviour is
    /// untouched. `pressure()` is the single reader, so every admission
    /// and shedding decision reflects it.
    forced_pressure: Option<MemoryPressure>,
    container_accounting_selected: AtomicBool,
    reclaim_file_cache: AtomicBool,
    working_set_state: AtomicU8,
    observation_sequence: AtomicU64,
    foreground_waiters: AtomicU64,
    floor_demand: FloorDemand,
    response_stream_waiters: AtomicU64,
    #[cfg(test)]
    response_stream_notify_without_waiters: AtomicBool,
    state: AtomicU8,
    pressure_changed: Notify,
    pressure_tier_changed: Notify,
    /// Mapped regions currently lent out, each holding its pool permit once.
    mmap_regions: StdMutex<HashMap<MmapRegion, MmapRegionEntry>>,
    pools: MemoryPools,
    metrics: Metrics,
}

impl MemoryController {
    #[cfg(any(test, feature = "test-support"))]
    pub fn new(metrics: Metrics, soft_limit_bytes: u64, hard_limit_bytes: u64) -> Self {
        let runtime_limit_bytes = hard_limit_bytes
            .saturating_mul(100)
            .saturating_div(85)
            .max(hard_limit_bytes.saturating_add(1));
        Self::with_runtime_limit(
            metrics,
            runtime_limit_bytes,
            soft_limit_bytes,
            hard_limit_bytes,
        )
    }

    /// Sizes the anonymous-admission budget from `anon_budget_bytes` (derived
    /// from the pod's memory floor) instead of from the ceiling. `None` keeps
    /// the ceiling-derived sizing, which is what a deployment with no published
    /// floor gets.
    pub fn with_anon_budget(
        metrics: Metrics,
        runtime_limit_bytes: u64,
        soft_limit_bytes: u64,
        hard_limit_bytes: u64,
        anon_budget_bytes: Option<u64>,
    ) -> Self {
        Self::with_runtime_limit_and_forced(
            metrics,
            runtime_limit_bytes,
            soft_limit_bytes,
            hard_limit_bytes,
            forced_memory_pressure_for_tests(),
            anon_budget_bytes,
        )
    }

    /// Ceiling-derived sizing with no published floor. Production goes through
    /// `with_anon_budget`, which passes `None` for the same effect.
    #[cfg(any(test, feature = "test-support"))]
    pub fn with_runtime_limit(
        metrics: Metrics,
        runtime_limit_bytes: u64,
        soft_limit_bytes: u64,
        hard_limit_bytes: u64,
    ) -> Self {
        Self::with_runtime_limit_and_forced(
            metrics,
            runtime_limit_bytes,
            soft_limit_bytes,
            hard_limit_bytes,
            forced_memory_pressure_for_tests(),
            None,
        )
    }

    /// Test-only constructor that pins the controller to a forced pressure tier,
    /// mirroring `KURA_TEST_FORCE_MEMORY_PRESSURE` without touching the process
    /// environment (which is shared state across parallel tests).
    #[cfg(test)]
    pub fn new_with_forced_pressure(
        metrics: Metrics,
        soft_limit_bytes: u64,
        hard_limit_bytes: u64,
        forced: MemoryPressure,
    ) -> Self {
        let runtime_limit_bytes = hard_limit_bytes
            .saturating_mul(100)
            .saturating_div(85)
            .max(hard_limit_bytes.saturating_add(1));
        Self::with_runtime_limit_and_forced(
            metrics,
            runtime_limit_bytes,
            soft_limit_bytes,
            hard_limit_bytes,
            Some(forced),
            None,
        )
    }

    fn with_runtime_limit_and_forced(
        metrics: Metrics,
        runtime_limit_bytes: u64,
        soft_limit_bytes: u64,
        hard_limit_bytes: u64,
        forced_pressure: Option<MemoryPressure>,
        anon_budget_bytes: Option<u64>,
    ) -> Self {
        metrics.update_memory_limits(soft_limit_bytes, hard_limit_bytes);
        metrics.update_memory_pressure_state(MemoryPressure::Normal.as_i64());
        let pools = MemoryPools::new(
            runtime_limit_bytes,
            soft_limit_bytes,
            hard_limit_bytes,
            anon_budget_bytes,
        );
        metrics.update_response_stream_pool_capacity(
            pools.response_streaming_bytes(),
            pools.foreground_response_streaming_bytes(),
            pools.degraded_response_stream_slots(),
        );
        metrics.update_transient_memory_capacity(
            pools.transient_capacity_bytes() as u64,
            pools.elastic_transient_capacity_bytes() as u64,
        );
        Self {
            inner: Arc::new(MemoryControllerInner {
                runtime_limit_bytes,
                soft_limit_bytes,
                hard_limit_bytes,
                forced_pressure,
                container_accounting_selected: AtomicBool::new(false),
                reclaim_file_cache: AtomicBool::new(false),
                working_set_state: AtomicU8::new(MemoryPressure::Normal.as_u8()),
                observation_sequence: AtomicU64::new(0),
                foreground_waiters: AtomicU64::new(0),
                floor_demand: FloorDemand::new(),
                response_stream_waiters: AtomicU64::new(0),
                #[cfg(test)]
                response_stream_notify_without_waiters: AtomicBool::new(false),
                state: AtomicU8::new(MemoryPressure::Normal.as_u8()),
                pressure_changed: Notify::new(),
                pressure_tier_changed: Notify::new(),
                mmap_regions: StdMutex::new(HashMap::new()),
                pools,
                metrics,
            }),
        }
    }

    pub fn observe(&self, resident_bytes: u64) -> MemoryPressure {
        // A forced tier is the test override; ignore the resident-bytes sample
        // so the pin holds instead of flickering with the real reading. Still
        // advance the observation sequence: the stall watchdog in
        // spawn_memory_pressure_tasks treats an unchanged sequence as a dead
        // sensor and terminates the process, so a pinned tier must look like
        // an ongoing observation rather than a frozen sensor.
        if let Some(forced) = self.inner.forced_pressure {
            self.inner
                .observation_sequence
                .fetch_add(1, Ordering::Release);
            self.inner
                .metrics
                .update_memory_pressure_state(forced.as_i64());
            return forced;
        }
        self.inner
            .observation_sequence
            .fetch_add(1, Ordering::Release);
        let current = self.pressure();
        let next = transition(
            current,
            resident_bytes,
            self.inner.soft_limit_bytes,
            self.inner.hard_limit_bytes,
        );

        if next != current {
            self.inner.state.store(next.as_u8(), Ordering::Relaxed);
            self.inner.pressure_changed.notify_waiters();
            self.inner.pressure_tier_changed.notify_waiters();
            self.inner
                .metrics
                .record_memory_pressure_transition(current.as_str(), next.as_str());
        }
        self.inner
            .metrics
            .update_memory_pressure_state(next.as_i64());
        next
    }

    pub fn observe_container(&self, sample: ContainerMemoryPressureSample) -> MemoryPressure {
        self.inner
            .container_accounting_selected
            .store(true, Ordering::Release);
        // File-cache reclaim has two independent arms.
        //
        // The working-set arm asks demand to trade clean file-cache warmth for request
        // capacity once the conventional working set crosses the soft watermark. Because that
        // working set is exactly the quantity that can swing more than a gibibyte between two
        // 200 ms samples as the kernel reclassifies clean artifact pages, a raw threshold would
        // flip mmap serving and drop-behind on and off every sample near the soft watermark. It
        // runs through the same hysteretic pressure state machine as admission so it only clears
        // after recovering roughly 10% below the soft watermark.
        //
        // The raw `memory.current >= hard_limit` arm is deliberately un-hysteresed. On a warm
        // serving node the kernel keeps clean page cache charged until forced to reclaim, so once
        // the cumulative footprint crosses the hard watermark this stays effectively steady state.
        // That is the intended trade for cache nodes: hold drop-behind and mmap-serving denial on
        // so request serving keeps borrowing from clean file cache instead of the container
        // sitting close to its limit.
        let working_set_reclaim =
            self.observe_working_set(sample.working_set_bytes) != MemoryPressure::Normal;
        self.inner.reclaim_file_cache.store(
            working_set_reclaim || sample.current_bytes >= self.inner.hard_limit_bytes,
            Ordering::Relaxed,
        );
        // The raw charge deliberately stops at `reclaim_file_cache` above and
        // never reaches an admission gate. `memory.current` counts clean file
        // cache, which on a warm serving node parks at the hard watermark as
        // its steady state — the kernel reclaims it only under allocation
        // demand and only as much as the allocation needs, so a raw-charge
        // admission gate closes shortly after boot and never reopens (#12174's
        // arm, latched; see the backfill and segment-refresh stalls it
        // caused). Admission everywhere follows the pressure tier instead,
        // driven by `pressure_bytes`: the memory that can actually kill the
        // container (anon, unreclaimable kernel charge, shmem, sock, dirty and
        // writeback pages). An allocation admitted against a charge-full but
        // reclaimable cgroup forces the kernel to hand clean cache back, which
        // trades cache warmth for progress, not safety.
        self.observe(sample.pressure_bytes)
    }

    fn observe_working_set(&self, working_set_bytes: u64) -> MemoryPressure {
        let current = MemoryPressure::from_u8(self.inner.working_set_state.load(Ordering::Relaxed));
        let next = transition(
            current,
            working_set_bytes,
            self.inner.soft_limit_bytes,
            self.inner.hard_limit_bytes,
        );
        if next != current {
            self.inner
                .working_set_state
                .store(next.as_u8(), Ordering::Relaxed);
        }
        next
    }

    pub fn pressure(&self) -> MemoryPressure {
        if let Some(forced) = self.inner.forced_pressure {
            return forced;
        }
        MemoryPressure::from_u8(self.inner.state.load(Ordering::Relaxed))
    }

    pub fn pressure_tier_changed(&self) -> tokio::sync::futures::Notified<'_> {
        self.inner.pressure_tier_changed.notified()
    }

    // Every admission gate below follows the pressure tier alone. The raw
    // cgroup charge (`memory.current`) is deliberately not consulted: it is
    // dominated by reclaimable clean file cache on a warm serving node, sits
    // at the hard watermark as steady state, and only recedes under
    // allocation demand — a gate on it is a latch, not a gate (see
    // `observe_container`). The raw charge still drives `reclaim_file_cache`,
    // which selects a serving mode (drop-behind, mmap denial) rather than
    // blocking work.

    pub fn allow_manifest_cache_admission(&self) -> bool {
        self.pressure() == MemoryPressure::Normal
    }

    pub fn allow_segment_refresh(&self) -> bool {
        self.pressure() == MemoryPressure::Normal
    }

    /// Copy-forward driven by a REAPI read path that vouched for the blob
    /// (`GetActionResult`, `FindMissingBlobs`) runs one tier deeper than
    /// serve-path promotion. Those RPCs tell the client the blob will still be
    /// there for its follow-up fetch, so skipping the refresh at `Constrained`
    /// withdraws that guarantee in the regime where eviction is most likely to
    /// collect the blob first. It still stops at `Critical`, where the read
    /// path's own write would compound the squeeze.
    pub fn allow_read_triggered_refresh(&self) -> bool {
        self.pressure() != MemoryPressure::Critical
    }

    /// Gates the *usage* (metering) outbox. Metering has no feedback into the
    /// write path — a delayed usage batch costs nothing but freshness — so it
    /// stays sheddable.
    pub fn pause_usage_outbox(&self) -> bool {
        self.pressure() == MemoryPressure::Critical
    }

    pub fn allow_background_admission(&self) -> bool {
        self.pressure() == MemoryPressure::Normal
    }

    pub async fn wait_for_background_headroom(&self) {
        while !self.allow_background_admission() {
            let changed = self.inner.pressure_changed.notified();
            if self.allow_background_admission() {
                return;
            }
            changed.await;
        }
    }

    pub fn runtime_limit_bytes(&self) -> u64 {
        self.inner.runtime_limit_bytes
    }

    pub fn transient_capacity_bytes(&self) -> u64 {
        self.inner.pools.transient_capacity_bytes() as u64
    }

    pub fn hard_limit_bytes(&self) -> u64 {
        self.inner.hard_limit_bytes
    }

    pub fn uses_container_accounting(&self) -> bool {
        self.inner
            .container_accounting_selected
            .load(Ordering::Acquire)
    }

    pub fn should_reclaim_file_cache(&self) -> bool {
        self.inner.reclaim_file_cache.load(Ordering::Relaxed)
            || self.pressure() != MemoryPressure::Normal
    }

    pub fn observation_sequence(&self) -> u64 {
        self.inner.observation_sequence.load(Ordering::Acquire)
    }

    pub fn transient_reserved_bytes(&self) -> u64 {
        self.inner.pools.transient_reserved_bytes() as u64
    }

    /// Foreground demand on the floor pool, which `/status/rollout` reports
    /// so the orchestrator can size the floor from it.
    pub fn floor_demand(&self) -> FloorDemandSnapshot {
        self.inner.floor_demand.snapshot()
    }

    pub fn elastic_transient_capacity_bytes(&self) -> u64 {
        self.inner.pools.elastic_transient_capacity_bytes() as u64
    }

    /// Floor bytes set aside for write replies, outside
    /// `transient_capacity_bytes`.
    pub fn write_reply_reserve_bytes(&self) -> u64 {
        self.inner.pools.write_reply_reserve_bytes() as u64
    }

    /// Floor bytes held, across the shared floor pool and the slice set aside
    /// for write replies.
    pub fn floor_reserved_bytes(&self) -> u64 {
        self.transient_reserved_bytes() + self.inner.pools.write_reply_reserved_bytes() as u64
    }

    pub fn elastic_transient_reserved_bytes(&self) -> u64 {
        self.inner.pools.elastic_transient_reserved_bytes() as u64
    }

    /// Transient bytes held across both pools. File-cache policies compare a
    /// reservation against this to detect overlapping work, and a borrowed
    /// reservation is as much an overlap as a floor-derived one.
    pub fn foreground_transient_reserved_bytes(&self) -> u64 {
        self.transient_reserved_bytes()
            .saturating_add(self.elastic_transient_reserved_bytes())
    }

    /// Everything a borrowing foreground caller may hold: the floor-derived
    /// pool plus the ceiling headroom above it. Callers that size a window
    /// against the budget have to use this, or they clamp themselves to the
    /// floor and never reach the pool at all.
    pub fn foreground_transient_capacity_bytes(&self) -> u64 {
        self.transient_capacity_bytes()
            .saturating_add(self.elastic_transient_capacity_bytes())
    }

    /// Session bookkeeping scales at one slot per MiB of transient capacity: the
    /// old 128-slot limit at 128 MiB of headroom. This is a concurrency sizing
    /// ratio, not a payload reservation; part storage and assembly retain their
    /// independent byte permits. Pressure stops elastic borrowing and halves
    /// ceiling-derived capacity. Already-open sessions may drain above this cap.
    pub fn multipart_upload_capacity(&self) -> usize {
        // Sized from the whole floor, the reply slice included, like the other
        // floor-derived limits.
        let floor_bytes = self.transient_capacity_bytes() + self.write_reply_reserve_bytes();
        let ceiling_bytes = floor_bytes + self.elastic_transient_capacity_bytes();
        let capacity_bytes = match self.pressure() {
            MemoryPressure::Normal => ceiling_bytes,
            MemoryPressure::Constrained => floor_bytes.min(ceiling_bytes / 2),
            MemoryPressure::Critical => return 0,
        };
        usize::try_from(capacity_bytes / (1024 * 1024))
            .unwrap_or(usize::MAX)
            .max(1)
    }

    pub fn snapshot_cache_target_bytes(&self, capacity_bytes: usize) -> usize {
        match self.pressure() {
            MemoryPressure::Normal => capacity_bytes,
            MemoryPressure::Constrained => capacity_bytes / 2,
            MemoryPressure::Critical => 0,
        }
    }

    pub fn peer_staging_budget_bytes(&self) -> u64 {
        self.inner
            .hard_limit_bytes
            .saturating_sub(self.inner.soft_limit_bytes)
            .saturating_div(2)
            .clamp(1, 256 * 1024 * 1024)
    }

    pub fn manifest_cache_target_bytes(&self, capacity_bytes: usize) -> usize {
        match self.pressure() {
            MemoryPressure::Normal => capacity_bytes,
            MemoryPressure::Constrained => capacity_bytes / 2,
            MemoryPressure::Critical => 0,
        }
    }

    pub fn bounded_cache_target_entries(&self, capacity: usize) -> usize {
        match self.pressure() {
            MemoryPressure::Normal => capacity,
            MemoryPressure::Constrained => capacity / 2,
            MemoryPressure::Critical => 0,
        }
    }

    pub fn reapi_response_budget_bytes(&self) -> usize {
        self.inner
            .pools
            .reapi_response_budget_bytes(self.inner.soft_limit_bytes, self.pressure())
    }

    pub fn reapi_materialization_limit_bytes(&self) -> usize {
        self.inner.pools.reapi_materialization_limit_bytes()
    }

    /// Like `try_acquire_reapi_materialization`, but waits for headroom.
    /// For background work (snapshot index builds) that should queue behind
    /// in-flight response materialization rather than fail because of it.
    pub async fn acquire_background_reapi_materialization(
        &self,
        requested_bytes: usize,
    ) -> Result<Option<MemoryPermit>, ()> {
        if requested_bytes == 0 {
            return Ok(None);
        }
        if requested_bytes > self.reapi_materialization_limit_bytes() {
            return Err(());
        }
        let transient = self
            .reserve_transient(requested_bytes as u64, AdmissionClass::Background)
            .await?;
        Ok(Some(MemoryPermit {
            _transient: Arc::new(transient),
        }))
    }

    pub fn try_acquire_reapi_materialization(
        &self,
        requested_bytes: usize,
    ) -> Result<Option<MemoryPermit>, ()> {
        if requested_bytes == 0 {
            return Ok(None);
        }
        if requested_bytes > self.reapi_materialization_limit_bytes() {
            return Err(());
        }
        let transient =
            self.try_reserve_transient(requested_bytes as u64, AdmissionClass::Foreground)?;
        Ok(Some(MemoryPermit {
            _transient: Arc::new(transient),
        }))
    }

    /// Admission for decoding an upload in memory, under the same per-request
    /// limit as `try_acquire_reapi_materialization`. Write decoding borrows
    /// the ceiling headroom above a full floor while pressure is normal: the
    /// permit lives until the upload persists, which the server bounds, unlike
    /// a response a slow client holds.
    pub fn try_acquire_reapi_write_decode(
        &self,
        requested_bytes: usize,
    ) -> Result<Option<MemoryPermit>, ()> {
        if requested_bytes == 0 {
            return Ok(None);
        }
        if requested_bytes > self.reapi_materialization_limit_bytes() {
            return Err(());
        }
        let transient = self.try_reserve_transient_with(
            requested_bytes as u64,
            AdmissionClass::Foreground,
            TransientElasticity::MayBorrowCeilingHeadroom,
        )?;
        Ok(Some(MemoryPermit {
            _transient: Arc::new(transient),
        }))
    }

    pub fn try_acquire_response_materialization(
        &self,
        content_bytes: usize,
    ) -> Result<Option<MemoryPermit>, ()> {
        self.try_acquire_reapi_materialization(content_bytes.checked_mul(2).ok_or(())?)
    }

    /// Admission for a response the node is about to materialize, waiting for
    /// headroom rather than refusing on a momentarily full pool.
    ///
    /// The pool this waits on is the floor-derived one, deliberately. The
    /// elastic pool is ceiling headroom above the pod's `memory.min`: anonymous
    /// memory the kernel cannot reclaim and the guarantee does not cover. It is
    /// lent to write decoding, whose reservation tracks a message high-water and
    /// churns with the stream. A materialized response is the opposite shape --
    /// its permit lives until the client has read the whole body, and no
    /// server-side deadline bounds that -- so borrowing there would park
    /// unprotected memory above the floor for as long as the slowest reader
    /// takes. Waiting keeps the burst inside the guarantee instead.
    ///
    /// Callers must hold no other materialization permit when they call this:
    /// the pool is what they are waiting on, so waiting while holding part of it
    /// is hold-and-wait. Acquire a request's whole response budget here, once,
    /// and draw the individual responses down from it.
    pub async fn reserve_response_materialization(
        &self,
        content_bytes: usize,
    ) -> Result<Option<MemoryPermit>, ()> {
        let requested_bytes = content_bytes.checked_mul(2).ok_or(())?;
        if requested_bytes == 0 {
            return Ok(None);
        }
        // No wait makes room for a response the pool could never admit.
        if requested_bytes > self.reapi_materialization_limit_bytes() {
            return Err(());
        }
        if let Ok(transient) =
            self.try_reserve_transient(requested_bytes as u64, AdmissionClass::Foreground)
        {
            return Ok(Some(MemoryPermit {
                _transient: Arc::new(transient),
            }));
        }
        self.inner
            .metrics
            .record_memory_action("response_materialization_admission_wait");
        // Registering as a waiter is what stops a later arrival from taking the
        // headroom this one is queued for.
        let _waiter = ForegroundWaiter::new(self.inner.clone(), requested_bytes as u64);
        let transient = timeout(
            RESPONSE_MATERIALIZATION_ADMISSION_TIMEOUT,
            self.reserve_transient(requested_bytes as u64, AdmissionClass::Foreground),
        )
        .await
        .map_err(|_| self.inner.floor_demand.record_timeout())??;
        Ok(Some(MemoryPermit {
            _transient: Arc::new(transient),
        }))
    }

    /// Non-waiting admission for the mmap fast path.
    ///
    /// mmap serving is an optimization over the streaming reader, so queueing
    /// for it would spend the admission budget twice: once here, and again in
    /// the streaming path this falls back to, delaying a read by up to two full
    /// admission timeouts before it degrades. A miss returns immediately and is
    /// not counted as a rejection, because the read still proceeds by another
    /// route.
    pub fn try_acquire_mmap_response_stream_memory(
        &self,
        requested_bytes: usize,
        protocol: &'static str,
    ) -> Option<ResponseStreamMemoryPermit> {
        let (permit, elastic) = self
            .try_acquire_response_stream_memory(requested_bytes, protocol)
            .ok()?;
        self.inner.metrics.record_response_stream_admission(
            protocol,
            if elastic { "elastic" } else { "immediate" },
            std::time::Duration::ZERO,
        );
        Some(permit)
    }

    /// Admits a public read that could not reserve its full streaming buffers.
    ///
    /// A degraded stream keeps the smallest reader chunk but holds a slot
    /// counted at Hyper's real per-stream send buffer, not at that chunk size.
    /// Both the slot and the transient reservation are mandatory so slow
    /// readers cannot escape the process-wide memory bound. The wait and its
    /// queue are bounded: once either fills, the caller sheds the response with
    /// a retryable error instead of opening an unaccounted stream.
    pub async fn acquire_degraded_response_stream_memory(
        &self,
        requested_bytes: usize,
        protocol: &'static str,
    ) -> Result<ResponseStreamMemoryPermit, ResponseStreamAdmissionError> {
        let started_at = Instant::now();
        let queue = self
            .inner
            .pools
            .try_acquire_response_stream_waiter(requested_bytes)
            .map_err(|()| {
                self.inner.metrics.record_response_stream_admission(
                    protocol,
                    "queue_full",
                    started_at.elapsed(),
                );
                ResponseStreamAdmissionError::QueueFull
            })?;
        let _waiter = ResponseStreamWaiter::new(self.inner.clone(), protocol, queue);
        let slot = timeout(
            DEGRADED_RESPONSE_STREAM_SLOT_TIMEOUT,
            self.inner.pools.acquire_degraded_response_stream(),
        )
        .await
        .ok()
        .flatten()
        .ok_or_else(|| {
            self.inner.metrics.record_response_stream_admission(
                protocol,
                "degraded_timeout",
                started_at.elapsed(),
            );
            ResponseStreamAdmissionError::Timeout
        })?;
        // The 8 KiB degraded reader chunk is not the stream's complete memory
        // cost. Hyper may retain a much larger per-stream send buffer while a
        // client is slow, so charge that real upper bound against live
        // headroom as well as using it to size the concurrency pool. Inline
        // values can be larger still and remain fully charged.
        let bytes = requested_bytes.max(RESPONSE_STREAM_SEND_BUFFER_BYTES) as u64;
        let transient = self
            .try_reserve_transient(bytes, AdmissionClass::Foreground)
            .map_err(|()| {
                self.inner.metrics.record_response_stream_admission(
                    protocol,
                    "degraded_memory_unavailable",
                    started_at.elapsed(),
                );
                ResponseStreamAdmissionError::QueueFull
            })?;
        self.inner.metrics.record_response_stream_admission(
            protocol,
            "degraded",
            started_at.elapsed(),
        );
        let metrics = self
            .inner
            .metrics
            .begin_response_stream_reservation(protocol, bytes);
        Ok(ResponseStreamMemoryPermit {
            concurrency: Some(slot),
            foreground_concurrency: None,
            background_concurrency: None,
            elastic_concurrency: None,
            transient: Some(transient),
            metrics,
            bytes,
        })
    }

    #[cfg(test)]
    pub fn degraded_response_stream_slots(&self) -> usize {
        self.inner.pools.degraded_response_stream_slots()
    }

    pub async fn reserve_background_transient(
        &self,
        requested_bytes: u64,
    ) -> Result<TransientMemoryReservation, ()> {
        self.reserve_transient(requested_bytes, AdmissionClass::Background)
            .await
    }

    pub fn try_reserve_foreground_memory(
        &self,
        requested_bytes: u64,
    ) -> Result<ForegroundMemoryReservation, ()> {
        if requested_bytes > 0 && self.inner.foreground_waiters.load(Ordering::Acquire) > 0 {
            return Err(());
        }
        self.try_reserve_transient(requested_bytes, AdmissionClass::Foreground)
            .map(ForegroundMemoryReservation::new)
    }

    /// A foreground reservation that may draw on ceiling headroom above the
    /// floor-derived pool while pressure is normal.
    ///
    /// For callers that would otherwise refuse or queue a write. A caller that
    /// queues does so on the floor-derived pool.
    pub fn try_reserve_elastic_foreground_memory(
        &self,
        requested_bytes: u64,
    ) -> Result<ForegroundMemoryReservation, ()> {
        if requested_bytes > 0 && self.inner.foreground_waiters.load(Ordering::Acquire) > 0 {
            return Err(());
        }
        self.try_reserve_transient_with(
            requested_bytes,
            AdmissionClass::Foreground,
            TransientElasticity::MayBorrowCeilingHeadroom,
        )
        .map(ForegroundMemoryReservation::new)
    }

    /// Upload staging admission. Borrows ceiling headroom before queueing: a
    /// refused upload is dropped rather than retried by the client, and a queue
    /// behind a full floor used to shed uploads while the headroom sat idle.
    /// Unlike a materialized response, the reservation covers the staging
    /// file's page cache, which writeback makes reclaimable even while a slow
    /// client holds the permit.
    pub async fn reserve_foreground_memory(
        &self,
        requested_bytes: u64,
    ) -> Result<(ForegroundMemoryReservation, bool), ForegroundAdmissionTimeout> {
        match self.try_reserve_elastic_foreground_memory(requested_bytes) {
            Ok(reservation) => Ok((reservation, false)),
            Err(()) => {
                self.inner
                    .metrics
                    .record_memory_action("foreground_upload_admission_wait");
                let _waiter = ForegroundWaiter::new(self.inner.clone(), requested_bytes);
                match timeout(
                    FOREGROUND_ADMISSION_TIMEOUT,
                    self.reserve_transient(requested_bytes, AdmissionClass::Foreground),
                )
                .await
                {
                    Ok(Ok(reservation)) => {
                        Ok((ForegroundMemoryReservation::new(reservation), true))
                    }
                    Ok(Err(())) | Err(_) => {
                        self.inner.floor_demand.record_timeout();
                        self.inner
                            .metrics
                            .record_memory_action("foreground_upload_admission_timeout");
                        Err(ForegroundAdmissionTimeout)
                    }
                }
            }
        }
    }

    pub fn mmap_serving_pool_bytes(&self) -> usize {
        self.inner.pools.mmap_serving_bytes()
    }

    /// Bytes of the mmap serving pool lent out to mapped regions.
    #[cfg(any(test, feature = "test-support"))]
    pub fn mmap_serving_reserved_bytes(&self) -> usize {
        self.inner.pools.mmap_serving_reserved_bytes()
    }

    /// Lends `region` out of the mmap pool, charging `requested_bytes` (the
    /// page-aligned span) once per distinct region rather than once per
    /// mapping. Mapped bytes are clean, resident page cache with their own
    /// try-only pool; the transient budget covers unreclaimable anonymous work
    /// and is charged separately by the response-stream admission. Charging the
    /// mapped span there as well exhausted transient once the mmap pool filled,
    /// and the degraded response pool, which needs a small transient
    /// reservation per stream, could then admit nothing.
    pub fn try_acquire_mmap_serving(
        &self,
        region: MmapRegion,
        requested_bytes: usize,
    ) -> Option<MmapMemoryPermit> {
        if self.should_reclaim_file_cache() {
            return None;
        }
        self.try_acquire_resident_mapping(region, requested_bytes)
    }

    /// Like [`Self::try_acquire_mmap_serving`], for a range the caller only
    /// maps once all of it is in the page cache. Sending such a range adds
    /// nothing to the cache and saves the copy's buffer, so it stays allowed
    /// while the cache is being reclaimed, which on a warm node is always.
    pub fn try_acquire_resident_mapping(
        &self,
        region: MmapRegion,
        requested_bytes: usize,
    ) -> Option<MmapMemoryPermit> {
        if requested_bytes == 0 {
            return None;
        }
        let mut regions = self
            .inner
            .mmap_regions
            .lock()
            .expect("mmap region lock poisoned");
        if let Some(entry) = regions.get_mut(&region) {
            entry.mappings += 1;
        } else {
            let permits = u32::try_from(requested_bytes).ok()?;
            let permit = self.inner.pools.try_acquire_mmap_serving(permits)?;
            regions.insert(
                region.clone(),
                MmapRegionEntry {
                    mappings: 1,
                    _permit: permit,
                },
            );
        }
        drop(regions);
        Some(MmapMemoryPermit {
            controller: self.clone(),
            region,
        })
    }

    fn release_mmap_region(&self, region: &MmapRegion) {
        let mut regions = self
            .inner
            .mmap_regions
            .lock()
            .expect("mmap region lock poisoned");
        let Some(entry) = regions.get_mut(region) else {
            return;
        };
        entry.mappings = entry.mappings.saturating_sub(1);
        if entry.mappings == 0 {
            regions.remove(region);
        }
    }

    /// Distinct mapped regions currently charged to the mmap pool.
    #[cfg(test)]
    fn mapped_region_count(&self) -> usize {
        self.inner
            .mmap_regions
            .lock()
            .expect("mmap region lock poisoned")
            .len()
    }

    pub fn response_streaming_pool_bytes(&self) -> usize {
        self.inner.pools.response_streaming_bytes()
    }

    /// `Retry-After` for a response-stream shed, drawn from a window whose
    /// ceiling tracks how many reads are already queued for a permit.
    pub fn response_stream_retry_after_seconds(&self) -> u64 {
        crate::backpressure::retry_after_seconds(self.response_stream_retry_after_ceiling_seconds())
    }

    fn response_stream_retry_after_ceiling_seconds(&self) -> u64 {
        crate::backpressure::retry_after_ceiling_seconds(
            self.inner.response_stream_waiters.load(Ordering::Acquire),
            self.inner.pools.response_stream_retry_backlog() as u64,
        )
    }

    #[cfg(any(test, feature = "test-support"))]
    pub fn response_stream_waiter_count(&self) -> usize {
        self.inner.response_stream_waiters.load(Ordering::Acquire) as usize
    }

    #[cfg(any(test, feature = "test-support"))]
    pub fn foreground_response_streaming_pool_bytes(&self) -> usize {
        self.inner.pools.foreground_response_streaming_bytes()
    }

    #[cfg(any(test, feature = "test-support"))]
    pub fn elastic_foreground_response_streaming_pool_bytes(&self) -> usize {
        self.inner
            .pools
            .elastic_foreground_response_streaming_bytes()
    }

    pub async fn acquire_response_stream_memory(
        &self,
        requested_bytes: usize,
        protocol: &'static str,
        patience: ResponseStreamAdmissionPatience,
    ) -> Result<ResponseStreamMemoryPermit, ResponseStreamAdmissionError> {
        let started_at = Instant::now();
        if self.inner.response_stream_waiters.load(Ordering::Acquire) == 0
            && let Ok((permit, elastic)) =
                self.try_acquire_response_stream_memory(requested_bytes, protocol)
        {
            self.inner.metrics.record_response_stream_admission(
                protocol,
                if elastic { "elastic" } else { "immediate" },
                started_at.elapsed(),
            );
            return Ok(permit);
        }

        if requested_bytes > self.response_streaming_pool_bytes() {
            self.inner.metrics.record_response_stream_admission(
                protocol,
                "queue_full",
                started_at.elapsed(),
            );
            return Err(ResponseStreamAdmissionError::QueueFull);
        }

        let queue = self
            .inner
            .pools
            .try_acquire_response_stream_waiter(requested_bytes)
            .map_err(|()| {
                self.inner.metrics.record_response_stream_admission(
                    protocol,
                    "queue_full",
                    started_at.elapsed(),
                );
                ResponseStreamAdmissionError::QueueFull
            })?;
        let _waiter = ResponseStreamWaiter::new(self.inner.clone(), protocol, queue);
        let result = timeout(patience.timeout(), async {
            let _turn = self
                .inner
                .pools
                .acquire_response_stream_admission_turn()
                .await;
            loop {
                let changed = self.inner.pressure_changed.notified();
                tokio::pin!(changed);
                changed.as_mut().enable();
                if let Ok((permit, elastic)) =
                    self.try_acquire_response_stream_memory(requested_bytes, protocol)
                {
                    return (permit, elastic);
                }
                changed.await;
            }
        })
        .await;

        match result {
            Ok((permit, elastic)) => {
                self.inner.metrics.record_response_stream_admission(
                    protocol,
                    if elastic { "elastic" } else { "waited" },
                    started_at.elapsed(),
                );
                Ok(permit)
            }
            Err(_) => {
                self.inner.metrics.record_response_stream_admission(
                    protocol,
                    "timeout",
                    started_at.elapsed(),
                );
                Err(ResponseStreamAdmissionError::Timeout)
            }
        }
    }

    fn try_acquire_response_stream_memory(
        &self,
        requested_bytes: usize,
        protocol: &'static str,
    ) -> Result<(ResponseStreamMemoryPermit, bool), ()> {
        let permits = u32::try_from(requested_bytes).map_err(|_| ())?;
        let fixed: Result<ResponseStreamMemoryPermit, ()> = (|| {
            let foreground_concurrency = self
                .inner
                .pools
                .try_acquire_foreground_response_streaming(permits)?;
            let transient =
                self.try_reserve_transient(requested_bytes as u64, AdmissionClass::Foreground)?;
            Ok(self.response_stream_memory_permit(
                (None, Some(foreground_concurrency), None, None),
                transient,
                protocol,
                requested_bytes as u64,
            ))
        })();
        if let Ok(permit) = fixed {
            return Ok((permit, false));
        }

        // A normal-memory node may lend unused transient capacity to public
        // response streams. The dedicated elastic semaphore and the retained
        // foreground reserve keep this from starving uploads or turning a
        // burst of slow clients into unbounded memory use.
        if self.pressure() != MemoryPressure::Normal {
            return Err(());
        }
        let elastic_concurrency = self
            .inner
            .pools
            .try_acquire_elastic_foreground_response_streaming(permits)?;
        let transient =
            self.try_reserve_transient(requested_bytes as u64, AdmissionClass::Foreground)?;
        Ok((
            self.response_stream_memory_permit(
                (None, None, None, Some(elastic_concurrency)),
                transient,
                protocol,
                requested_bytes as u64,
            ),
            true,
        ))
    }

    pub fn try_acquire_background_response_stream_memory(
        &self,
        requested_bytes: usize,
        protocol: &'static str,
    ) -> Result<ResponseStreamMemoryPermit, ResponseStreamAdmissionError> {
        let started_at = Instant::now();
        let result = (|| {
            if requested_bytes > self.response_streaming_pool_bytes() {
                return Err(());
            }
            let permits = u32::try_from(requested_bytes).map_err(|_| ())?;
            let background_concurrency = self
                .inner
                .pools
                .try_acquire_background_response_streaming(permits)?;
            let transient =
                self.try_reserve_transient(requested_bytes as u64, AdmissionClass::PeerResponse)?;
            Ok(self.response_stream_memory_permit(
                (None, None, Some(background_concurrency), None),
                transient,
                protocol,
                requested_bytes as u64,
            ))
        })();
        match result {
            Ok(permit) => {
                self.inner.metrics.record_response_stream_admission(
                    protocol,
                    "immediate",
                    started_at.elapsed(),
                );
                Ok(permit)
            }
            Err(()) => {
                self.inner.metrics.record_response_stream_admission(
                    protocol,
                    "queue_full",
                    started_at.elapsed(),
                );
                Err(ResponseStreamAdmissionError::QueueFull)
            }
        }
    }

    fn response_stream_memory_permit(
        &self,
        (concurrency, foreground_concurrency, background_concurrency, elastic_concurrency): (
            Option<tokio::sync::OwnedSemaphorePermit>,
            Option<tokio::sync::OwnedSemaphorePermit>,
            Option<tokio::sync::OwnedSemaphorePermit>,
            Option<tokio::sync::OwnedSemaphorePermit>,
        ),
        transient: TransientMemoryReservation,
        protocol: &'static str,
        bytes: u64,
    ) -> ResponseStreamMemoryPermit {
        let metrics = self
            .inner
            .metrics
            .begin_response_stream_reservation(protocol, bytes);
        ResponseStreamMemoryPermit {
            concurrency,
            foreground_concurrency,
            background_concurrency,
            elastic_concurrency,
            transient: Some(transient),
            metrics,
            bytes,
        }
    }

    async fn reserve_transient(
        &self,
        requested_bytes: u64,
        class: AdmissionClass,
    ) -> Result<TransientMemoryReservation, ()> {
        if requested_bytes == 0 {
            return Ok(self.empty_transient(TransientElasticity::Fixed));
        }
        if requested_bytes > self.transient_capacity_bytes() {
            return Err(());
        }
        let permits = u32::try_from(requested_bytes).map_err(|_| ())?;
        loop {
            self.wait_until_admission_allowed(class).await;
            let permit = self.inner.pools.acquire_transient(permits).await?;
            if self.allow_transient_admission(class) {
                if class == AdmissionClass::Foreground {
                    // A foreground caller waits here inside a ForegroundWaiter,
                    // so its bytes are still queued: count them once.
                    self.inner.floor_demand.record_admitted(
                        self.transient_reserved_bytes()
                            .saturating_sub(requested_bytes),
                    );
                }
                return Ok(TransientMemoryReservation {
                    controller: self.clone(),
                    permit: Some(permit),
                    elastic_permit: None,
                    elasticity: TransientElasticity::Fixed,
                    bytes: requested_bytes,
                });
            }
            drop(permit);
        }
    }

    fn empty_transient(&self, elasticity: TransientElasticity) -> TransientMemoryReservation {
        TransientMemoryReservation {
            controller: self.clone(),
            permit: None,
            elastic_permit: None,
            elasticity,
            bytes: 0,
        }
    }

    fn try_reserve_transient(
        &self,
        requested_bytes: u64,
        class: AdmissionClass,
    ) -> Result<TransientMemoryReservation, ()> {
        self.try_reserve_transient_with(requested_bytes, class, TransientElasticity::Fixed)
    }

    fn try_reserve_transient_with(
        &self,
        requested_bytes: u64,
        class: AdmissionClass,
        elasticity: TransientElasticity,
    ) -> Result<TransientMemoryReservation, ()> {
        if requested_bytes == 0 {
            return Ok(self.empty_transient(elasticity));
        }
        let borrows = elasticity == TransientElasticity::MayBorrowCeilingHeadroom;
        let capacity_bytes = if borrows {
            self.foreground_transient_capacity_bytes()
        } else {
            self.transient_capacity_bytes()
        };
        if !self.allow_transient_admission(class) || requested_bytes > capacity_bytes {
            return Err(());
        }
        let permits = u32::try_from(requested_bytes).map_err(|_| ())?;
        let mut reservation = self.empty_transient(elasticity);
        match self.inner.pools.try_acquire_transient(permits) {
            Ok(permit) => {
                reservation.permit = Some(permit);
                if class == AdmissionClass::Foreground {
                    self.inner
                        .floor_demand
                        .record_admitted(self.transient_reserved_bytes());
                }
            }
            Err(()) if borrows => {
                reservation.elastic_permit = Some(self.try_acquire_elastic_transient(permits)?)
            }
            Err(()) => return Err(()),
        }
        reservation.bytes = requested_bytes;
        Ok(reservation)
    }

    pub(super) fn try_acquire_elastic_transient(
        &self,
        permits: u32,
    ) -> Result<tokio::sync::OwnedSemaphorePermit, ()> {
        if self.pressure() != MemoryPressure::Normal {
            return Err(());
        }
        let permit = self.inner.pools.try_acquire_elastic_transient(permits)?;
        self.inner
            .metrics
            .record_memory_action("transient_ceiling_headroom_borrowed");
        Ok(permit)
    }

    fn allow_transient_admission(&self, class: AdmissionClass) -> bool {
        match class {
            AdmissionClass::Foreground | AdmissionClass::PeerResponse => {
                self.pressure() != MemoryPressure::Critical
            }
            AdmissionClass::Background => self.allow_background_admission(),
        }
    }

    async fn wait_until_admission_allowed(&self, class: AdmissionClass) {
        while !self.allow_transient_admission(class) {
            let changed = self.inner.pressure_changed.notified();
            if self.allow_transient_admission(class) {
                return;
            }
            changed.await;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn pressure_tier_signal_ignores_response_permit_releases() {
        let controller =
            MemoryController::new(Metrics::new("local".into(), "tenant".into()), 100, 200);
        let mut changed = Box::pin(controller.pressure_tier_changed());
        assert!(futures_util::poll!(&mut changed).is_pending());
        controller.inner.pressure_changed.notify_waiters();
        assert!(futures_util::poll!(&mut changed).is_pending());
        controller.observe(150);
        assert!(futures_util::poll!(&mut changed).is_ready());
    }

    fn mmap_region(source: &str, len: usize) -> MmapRegion {
        MmapRegion {
            source: Arc::from(source),
            offset: 0,
            len: len as u64,
        }
    }
    use super::reservation::RESPONSE_STREAM_ADMISSION_TIMEOUT;
    use crate::constants::RESPONSE_STREAM_MIN_CHUNK_BYTES;
    use tokio::sync::Barrier;
    use tokio::task::JoinSet;

    #[tokio::test(flavor = "multi_thread", worker_threads = 8)]
    #[ignore = "performance benchmark run manually"]
    async fn response_stream_uncontended_admission_benchmark() {
        const WORKERS: usize = 8;
        const ADMISSIONS_PER_WORKER: usize = 50_000;
        const SAMPLES: usize = 8;

        async fn measure(controller: MemoryController, always_notify: bool) -> f64 {
            controller
                .inner
                .response_stream_notify_without_waiters
                .store(always_notify, Ordering::Release);
            let barrier = Arc::new(Barrier::new(WORKERS + 1));
            let mut workers = JoinSet::new();
            for _ in 0..WORKERS {
                let controller = controller.clone();
                let barrier = barrier.clone();
                workers.spawn(async move {
                    barrier.wait().await;
                    for _ in 0..ADMISSIONS_PER_WORKER {
                        let (permit, _) = controller
                            .try_acquire_response_stream_memory(1, "http")
                            .expect("benchmark admission should have headroom");
                        std::hint::black_box(&permit);
                        drop(permit);
                    }
                });
            }

            let started_at = Instant::now();
            barrier.wait().await;
            while let Some(result) = workers.join_next().await {
                result.expect("benchmark worker should finish");
            }
            (WORKERS * ADMISSIONS_PER_WORKER) as f64 / started_at.elapsed().as_secs_f64()
        }

        let controller = MemoryController::with_runtime_limit(
            Metrics::new("benchmark".into(), "benchmark".into()),
            2 * 1024 * 1024 * 1024,
            1024 * 1024 * 1024,
            1536 * 1024 * 1024,
        );
        let mut baseline_rates = Vec::with_capacity(SAMPLES - 1);
        let mut candidate_rates = Vec::with_capacity(SAMPLES - 1);
        let mut paired_speedups = Vec::with_capacity(SAMPLES - 1);
        for sample in 0..SAMPLES {
            let baseline_first = sample % 2 == 0;
            let first = measure(controller.clone(), baseline_first).await;
            let second = measure(controller.clone(), !baseline_first).await;
            if sample > 0 {
                let (baseline, candidate) = if baseline_first {
                    (first, second)
                } else {
                    (second, first)
                };
                baseline_rates.push(baseline);
                candidate_rates.push(candidate);
                paired_speedups.push(candidate / baseline);
            }
        }
        baseline_rates.sort_by(f64::total_cmp);
        candidate_rates.sort_by(f64::total_cmp);
        paired_speedups.sort_by(f64::total_cmp);
        println!(
            "METRIC response_stream_admissions_per_second={:.3} baseline_admissions_per_second={:.3} paired_speedup_ratio={:.6}",
            candidate_rates[candidate_rates.len() / 2],
            baseline_rates[baseline_rates.len() / 2],
            paired_speedups[paired_speedups.len() / 2],
        );
    }

    #[test]
    fn forced_pressure_override_parses_only_known_spellings() {
        // Fails open: a misspelled or unset value never pins the node.
        assert_eq!(parse_forced_memory_pressure(""), None);
        assert_eq!(parse_forced_memory_pressure("nope"), None);
        assert_eq!(parse_forced_memory_pressure("  Critical-ish "), None);
        // Known tiers, case- and whitespace-insensitive.
        assert_eq!(
            parse_forced_memory_pressure("normal"),
            Some(MemoryPressure::Normal)
        );
        assert_eq!(
            parse_forced_memory_pressure("  CONSTRAINED "),
            Some(MemoryPressure::Constrained)
        );
        assert_eq!(
            parse_forced_memory_pressure("Critical"),
            Some(MemoryPressure::Critical)
        );
    }

    #[test]
    fn forced_pressure_still_advances_the_observation_sequence() {
        // The stall watchdog in spawn_memory_pressure_tasks terminates Kura
        // when observation_sequence stops advancing. A forced tier must still
        // look like an ongoing observation, or the pinned-pressure scenario
        // self-terminates within five seconds.
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::new_with_forced_pressure(
            metrics,
            100,
            200,
            MemoryPressure::Constrained,
        );
        let before = controller.observation_sequence();
        let pressure = controller.observe(50);
        assert_eq!(pressure, MemoryPressure::Constrained);
        assert!(
            controller.observation_sequence() > before,
            "a forced tier must still advance the observation sequence so the stall watchdog does not terminate the process"
        );
    }

    #[test]
    fn pressure_uses_hysteresis_before_recovering() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::new(metrics, 100, 200);

        assert_eq!(controller.observe(150), MemoryPressure::Constrained);
        assert_eq!(controller.observe(95), MemoryPressure::Constrained);
        assert_eq!(controller.observe(90), MemoryPressure::Normal);
        assert_eq!(controller.observe(220), MemoryPressure::Critical);
        assert_eq!(controller.observe(185), MemoryPressure::Critical);
        assert_eq!(controller.observe(180), MemoryPressure::Constrained);
    }

    #[test]
    fn clean_file_cache_at_the_hard_limit_keeps_admission_open() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::with_runtime_limit(metrics, 240, 100, 200);

        assert_eq!(
            controller.observe_container(ContainerMemoryPressureSample {
                current_bytes: 220,
                pressure_bytes: 60,
                working_set_bytes: 180,
                reclaimable_inactive_file_bytes: 40,
                limit_bytes: Some(240),
            }),
            // The tier follows `pressure_bytes`, which excludes the clean file
            // cache making up the bulk of the charge. The raw charge parks at
            // the hard watermark for the life of a warm node and the kernel
            // reclaims it only under allocation demand, so a raw-charge gate
            // would latch closed here and never reopen. Admission — foreground
            // and background alike — must stay open; the raw charge only
            // switches serving into drop-behind mode.
            MemoryPressure::Normal
        );
        assert!(controller.should_reclaim_file_cache());
        assert!(
            controller
                .try_acquire_mmap_serving(mmap_region("probe", 1), 1)
                .is_none()
        );
        assert!(
            controller
                .try_acquire_resident_mapping(mmap_region("probe", 1), 1)
                .is_some(),
            "a warm node sits at the hard watermark, and must still map what is resident"
        );
        assert!(controller.allow_background_admission());
        assert!(controller.allow_segment_refresh());
        assert!(controller.allow_manifest_cache_admission());
        assert!(!controller.pause_usage_outbox());
        assert!(
            controller.allow_transient_admission(AdmissionClass::Foreground),
            "clean file cache at the hard watermark must not shed public reads"
        );

        assert_eq!(
            controller.observe_container(ContainerMemoryPressureSample {
                current_bytes: 80,
                pressure_bytes: 60,
                working_set_bytes: 60,
                reclaimable_inactive_file_bytes: 20,
                limit_bytes: Some(240),
            }),
            MemoryPressure::Normal
        );
        assert!(!controller.should_reclaim_file_cache());
        assert!(
            controller
                .try_acquire_mmap_serving(mmap_region("probe", 1), 1)
                .is_some()
        );
        assert!(controller.allow_background_admission());
    }

    #[test]
    fn working_set_reclaim_arm_recovers_with_hysteresis() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        // soft = 100, hard = 200, recovery clears at 90 (10% below the soft watermark).
        let controller = MemoryController::with_runtime_limit(metrics, 240, 100, 200);

        assert_eq!(
            controller.observe_container(ContainerMemoryPressureSample {
                current_bytes: 150,
                pressure_bytes: 40,
                working_set_bytes: 180,
                reclaimable_inactive_file_bytes: 40,
                limit_bytes: Some(240),
            }),
            MemoryPressure::Normal
        );
        assert!(controller.should_reclaim_file_cache());

        // Working set dips below the soft watermark but stays above the recovery
        // threshold. A raw threshold would clear reclaim here; hysteresis keeps it on.
        assert_eq!(
            controller.observe_container(ContainerMemoryPressureSample {
                current_bytes: 120,
                pressure_bytes: 40,
                working_set_bytes: 95,
                reclaimable_inactive_file_bytes: 25,
                limit_bytes: Some(240),
            }),
            MemoryPressure::Normal
        );
        assert!(controller.should_reclaim_file_cache());

        // Only once the working set recovers below the hysteresis threshold does the
        // reclaim signal clear.
        assert_eq!(
            controller.observe_container(ContainerMemoryPressureSample {
                current_bytes: 110,
                pressure_bytes: 40,
                working_set_bytes: 85,
                reclaimable_inactive_file_bytes: 25,
                limit_bytes: Some(240),
            }),
            MemoryPressure::Normal
        );
        assert!(!controller.should_reclaim_file_cache());
    }

    #[test]
    fn multipart_capacity_scales_with_memory_headroom() {
        const MIB: u64 = 1024 * 1024;
        for (runtime_mib, expected) in [(512, 128), (1024, 256), (4096, 1024)] {
            let controller = MemoryController::with_runtime_limit(
                Metrics::new("local".into(), "tenant".into()),
                runtime_mib * MIB,
                runtime_mib * 60 / 100 * MIB,
                runtime_mib * 85 / 100 * MIB,
            );
            assert_eq!(controller.multipart_upload_capacity(), expected);
        }
    }

    #[test]
    fn multipart_capacity_stops_borrowing_under_pressure_and_recovers() {
        const MIB: u64 = 1024 * 1024;
        let controller = MemoryController::with_anon_budget(
            Metrics::new("local".into(), "tenant".into()),
            4096 * MIB,
            2457 * MIB,
            3481 * MIB,
            Some(256 * MIB),
        );
        assert_eq!(controller.multipart_upload_capacity(), 1024);
        controller.observe_container(ContainerMemoryPressureSample {
            current_bytes: 4000 * MIB,
            pressure_bytes: 100 * MIB,
            working_set_bytes: 4000 * MIB,
            reclaimable_inactive_file_bytes: 0,
            limit_bytes: Some(4096 * MIB),
        });
        assert_eq!(controller.multipart_upload_capacity(), 1024);
        assert_eq!(controller.observe(2600 * MIB), MemoryPressure::Constrained);
        assert_eq!(controller.multipart_upload_capacity(), 256);
        assert_eq!(controller.observe(3500 * MIB), MemoryPressure::Critical);
        assert_eq!(controller.multipart_upload_capacity(), 0);
        controller.observe(100 * MIB);
        assert_eq!(controller.multipart_upload_capacity(), 1024);
    }

    #[test]
    fn multipart_capacity_keeps_one_slot_on_tiny_noncritical_budgets() {
        let controller =
            MemoryController::new(Metrics::new("local".into(), "tenant".into()), 100, 200);
        assert_eq!(controller.multipart_upload_capacity(), 1);
        controller.observe(150);
        assert_eq!(controller.multipart_upload_capacity(), 1);
        controller.observe(250);
        assert_eq!(controller.multipart_upload_capacity(), 0);
    }

    #[test]
    fn admission_follows_the_tier_not_the_raw_charge() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::with_runtime_limit(metrics, 240, 100, 200);

        // Raw charge at the watermark with a low non-reclaimable figure is a
        // warm node, not an overload: every gate stays open.
        assert_eq!(
            controller.observe_container(ContainerMemoryPressureSample {
                current_bytes: 200,
                pressure_bytes: 40,
                working_set_bytes: 40,
                reclaimable_inactive_file_bytes: 160,
                limit_bytes: Some(240),
            }),
            MemoryPressure::Normal
        );
        assert!(controller.should_reclaim_file_cache());
        assert!(controller.allow_background_admission());
        assert!(controller.allow_transient_admission(AdmissionClass::Foreground));

        // Non-reclaimable growth moves the tier, and the tier — not the raw
        // charge — is what closes background admission. This is the memory
        // that can actually kill the container.
        assert_eq!(
            controller.observe_container(ContainerMemoryPressureSample {
                current_bytes: 200,
                pressure_bytes: 150,
                working_set_bytes: 160,
                reclaimable_inactive_file_bytes: 40,
                limit_bytes: Some(240),
            }),
            MemoryPressure::Constrained
        );
        assert!(!controller.allow_background_admission());
        assert!(!controller.allow_segment_refresh());
        assert!(!controller.allow_manifest_cache_admission());
        assert!(!controller.pause_usage_outbox());
        assert!(controller.allow_transient_admission(AdmissionClass::Foreground));

        // Critical is what pauses the usage outbox.
        assert_eq!(
            controller.observe_container(ContainerMemoryPressureSample {
                current_bytes: 230,
                pressure_bytes: 220,
                working_set_bytes: 225,
                reclaimable_inactive_file_bytes: 5,
                limit_bytes: Some(240),
            }),
            MemoryPressure::Critical
        );
        assert!(controller.pause_usage_outbox());
        assert!(!controller.allow_transient_admission(AdmissionClass::Foreground));

        // Recovery reopens the gates through the tier's own hysteresis; the
        // raw charge still at the watermark does not hold them closed.
        assert_eq!(
            controller.observe_container(ContainerMemoryPressureSample {
                current_bytes: 200,
                pressure_bytes: 40,
                working_set_bytes: 40,
                reclaimable_inactive_file_bytes: 160,
                limit_bytes: Some(240),
            }),
            MemoryPressure::Normal
        );
        assert!(controller.allow_background_admission());
        assert!(!controller.pause_usage_outbox());
    }

    #[test]
    fn the_anon_budget_bounds_transient_admission_below_the_ceiling_headroom() {
        // A 4Gi ceiling gives 1Gi of ceiling-derived headroom, but anon above the
        // pod's floor is memory the kernel can only OOM-kill, so a published
        // floor has to win. The floor-to-ceiling gap stays available to page
        // cache and mmap-served segments, which reclaim instead.
        let runtime_limit = 4 * 1024 * 1024 * 1024_u64;
        let soft_limit = runtime_limit * 60 / 100;
        let hard_limit = runtime_limit * 85 / 100;
        let ceiling_headroom = (hard_limit - soft_limit) as usize;

        let unbounded = MemoryController::with_anon_budget(
            Metrics::new("us-east".into(), "tenant".into()),
            runtime_limit,
            soft_limit,
            hard_limit,
            None,
        );
        assert_eq!(
            unbounded.transient_capacity_bytes() + unbounded.write_reply_reserve_bytes(),
            ceiling_headroom as u64
        );

        let anon_budget = 600 * 1024 * 1024_u64;
        let bounded = MemoryController::with_anon_budget(
            Metrics::new("us-east".into(), "tenant".into()),
            runtime_limit,
            soft_limit,
            hard_limit,
            Some(anon_budget),
        );
        assert_eq!(
            bounded.transient_capacity_bytes() + bounded.write_reply_reserve_bytes(),
            anon_budget
        );
        assert!(bounded.transient_capacity_bytes() < unbounded.transient_capacity_bytes());

        // A floor roomier than the ceiling allows cannot inflate the budget past
        // what the ceiling can actually hold.
        let generous = MemoryController::with_anon_budget(
            Metrics::new("us-east".into(), "tenant".into()),
            runtime_limit,
            soft_limit,
            hard_limit,
            Some(runtime_limit * 4),
        );
        assert_eq!(
            generous.transient_capacity_bytes() + generous.write_reply_reserve_bytes(),
            ceiling_headroom as u64
        );
    }

    /// A controller whose floor-derived budget is a fraction of its ceiling
    /// headroom, which is the shape every governed instance has in production.
    fn elastic_controller(forced: Option<MemoryPressure>) -> (MemoryController, u64, u64) {
        let runtime_limit = 4 * 1024 * 1024 * 1024_u64;
        let soft_limit = runtime_limit * 60 / 100;
        let hard_limit = runtime_limit * 85 / 100;
        let anon_budget = 192 * 1024 * 1024_u64;
        let controller = MemoryController::with_runtime_limit_and_forced(
            Metrics::new("us-west".into(), "tenant".into()),
            runtime_limit,
            soft_limit,
            hard_limit,
            forced,
            Some(anon_budget),
        );
        // The shared floor pool: the published floor less the reply slice.
        let floor_pool = controller.transient_capacity_bytes();
        assert_eq!(
            floor_pool + controller.write_reply_reserve_bytes(),
            anon_budget
        );
        (controller, floor_pool, hard_limit - soft_limit)
    }

    #[test]
    fn the_elastic_pool_is_exactly_the_headroom_the_floor_clamp_discards() {
        let (controller, floor_pool, ceiling_headroom) = elastic_controller(None);
        let reply_slice = controller.write_reply_reserve_bytes();

        assert_eq!(
            controller.elastic_transient_capacity_bytes(),
            ceiling_headroom - floor_pool - reply_slice
        );
        // Borrowing can never take anonymous admission past what a node with no
        // published floor would already have granted.
        assert_eq!(
            controller.foreground_transient_capacity_bytes() + reply_slice,
            ceiling_headroom
        );
    }

    #[test]
    fn a_decode_reservation_borrows_ceiling_headroom_once_the_floor_pool_is_full() {
        let (controller, anon_budget, _) = elastic_controller(None);

        let mut held = controller
            .try_reserve_foreground_memory(anon_budget)
            .unwrap();
        assert_eq!(controller.transient_reserved_bytes(), anon_budget);

        // The floor-derived pool is empty, so a fixed reservation is refused
        // exactly as it is today.
        assert!(controller.try_reserve_foreground_memory(1024).is_err());

        let mut elastic = controller
            .try_reserve_elastic_foreground_memory(0)
            .expect("a zero-byte reservation always admits");
        assert!(elastic.try_resize(64 * 1024 * 1024).is_ok());
        assert_eq!(
            controller.elastic_transient_reserved_bytes(),
            64 * 1024 * 1024
        );

        // Shrinking returns borrowed ceiling memory before the protected floor
        // allocation, so a node stops borrowing as soon as it stops needing to.
        assert!(elastic.try_resize(0).is_ok());
        assert_eq!(controller.elastic_transient_reserved_bytes(), 0);
        assert_eq!(controller.transient_reserved_bytes(), anon_budget);
        assert!(held.try_resize(0).is_ok());
    }

    // A reply's permit outlives its request for as long as the client takes to
    // read it, so it holds floor memory only and the headroom the request
    // borrowed goes back with the request, however long the reply is held.
    #[test]
    fn a_reply_reservation_holds_floor_memory_only() {
        let (controller, anon_budget, _) = elastic_controller(None);
        let mebibyte = 1024 * 1024_u64;

        // The request holds 1 MiB of floor and 3 MiB borrowed above it, and
        // the floor pool has 1 MiB left.
        let mut held = controller
            .try_reserve_foreground_memory(anon_budget - 2 * mebibyte)
            .unwrap();
        let mut request = controller.try_reserve_elastic_foreground_memory(0).unwrap();
        request.try_resize(mebibyte).unwrap();
        request.try_resize(4 * mebibyte).unwrap();
        assert_eq!(
            controller.transient_reserved_bytes(),
            anon_budget - mebibyte
        );
        assert_eq!(controller.elastic_transient_reserved_bytes(), 3 * mebibyte);

        // More than the request's floor bytes and the pool's remainder is
        // refused, and the request keeps what it held.
        assert!(request.try_reserve_reply(3 * mebibyte).is_err());
        assert_eq!(
            controller.transient_reserved_bytes(),
            anon_budget - mebibyte
        );
        assert_eq!(controller.elastic_transient_reserved_bytes(), 3 * mebibyte);

        let reply = request
            .try_reserve_reply(2 * mebibyte)
            .unwrap()
            .expect("a non-empty reply holds a permit");
        assert_eq!(controller.transient_reserved_bytes(), anon_budget);
        drop(request);
        assert_eq!(controller.elastic_transient_reserved_bytes(), 0);
        assert_eq!(controller.transient_reserved_bytes(), anon_budget);

        drop(reply);
        assert_eq!(
            controller.transient_reserved_bytes(),
            anon_budget - 2 * mebibyte
        );
        assert!(held.try_resize(0).is_ok());
    }

    // A read queued on a full floor takes every permit the floor releases, so
    // a try-only reply there fails however small it is. Replies draw on their
    // own floor slice instead, or a read burst refuses every write.
    #[tokio::test]
    async fn a_write_reply_is_admitted_while_a_read_waits_on_a_full_floor() {
        let (controller, _, _) = elastic_controller(None);
        let floor = controller.transient_capacity_bytes();
        let held = controller.try_reserve_foreground_memory(floor).unwrap();
        let waiting_read = tokio::spawn({
            let controller = controller.clone();
            async move {
                controller
                    .reserve_response_materialization(512)
                    .await
                    .map(drop)
            }
        });
        while controller.inner.foreground_waiters.load(Ordering::Acquire) == 0 {
            tokio::task::yield_now().await;
        }

        let mut write = controller.try_reserve_elastic_foreground_memory(0).unwrap();
        write.try_resize(64 * 1024).unwrap();
        let reply = write
            .try_reserve_reply(4096)
            .expect("the reply slice admits a write's reply behind a queued read")
            .expect("a non-empty reply holds a permit");
        assert_eq!(controller.transient_reserved_bytes(), floor);

        // The slice is floor memory set aside, not more of it, and a reply
        // larger than the slice still falls back to the shared floor.
        assert!(
            write
                .try_reserve_reply(controller.write_reply_reserve_bytes() + 1)
                .is_err()
        );
        drop((reply, write, held));
        waiting_read.await.unwrap().unwrap();
    }

    #[test]
    fn borrowing_stops_above_normal_pressure() {
        let (controller, anon_budget, _) = elastic_controller(Some(MemoryPressure::Constrained));

        let mut held = controller
            .try_reserve_foreground_memory(anon_budget)
            .unwrap();
        let mut elastic = controller.try_reserve_elastic_foreground_memory(0).unwrap();

        // Constrained is where anonymous growth above the floor stops being
        // something the kernel can resolve by reclaiming, so the borrow closes.
        assert!(elastic.try_resize(1024).is_err());
        assert_eq!(controller.elastic_transient_reserved_bytes(), 0);
        assert!(held.try_resize(0).is_ok());
    }

    #[test]
    fn a_fixed_reservation_never_reaches_the_elastic_pool() {
        let (controller, anon_budget, _) = elastic_controller(None);

        let mut held = controller
            .try_reserve_foreground_memory(anon_budget)
            .unwrap();
        let mut fixed = controller.try_reserve_foreground_memory(0).unwrap();

        assert!(fixed.try_resize(1024).is_err());
        assert_eq!(controller.elastic_transient_reserved_bytes(), 0);
        assert!(held.try_resize(0).is_ok());
    }

    #[test]
    fn a_warm_serving_node_keeps_admitting_reads_and_background_work_at_the_limit() {
        // Mirrors a production 2 GiB cache node: the cgroup charge sits just over
        // the 85% hard watermark because the kernel is holding clean artifact
        // pages, while the real working set is a small fraction of the limit.
        // This is the steady state of a warm node, not an overload. It must not
        // shed reads, and it must not latch background work closed either — the
        // charge never recedes voluntarily, so a raw-charge background gate
        // starved backfill, segment refresh, and the usage outbox for the life
        // of the process.
        let metrics = Metrics::new("us-east".into(), "tenant".into());
        let runtime_limit = 2 * 1024 * 1024 * 1024_u64;
        let soft_limit = runtime_limit * 60 / 100;
        let hard_limit = runtime_limit * 85 / 100;
        let controller =
            MemoryController::with_runtime_limit(metrics, runtime_limit, soft_limit, hard_limit);

        assert_eq!(
            controller.observe_container(ContainerMemoryPressureSample {
                current_bytes: 1_852_125_184,
                pressure_bytes: 192_602_112,
                working_set_bytes: 191_483_904,
                reclaimable_inactive_file_bytes: 1_600_000_000,
                limit_bytes: Some(runtime_limit),
            }),
            MemoryPressure::Normal
        );
        assert!(controller.should_reclaim_file_cache());
        assert!(controller.allow_background_admission());
        assert!(controller.allow_segment_refresh());
        assert!(!controller.pause_usage_outbox());
        assert!(
            controller
                .try_acquire_response_stream_memory(
                    crate::constants::response_stream_chunk_bytes(4 * 1024 * 1024),
                    "http"
                )
                .is_ok(),
            "a public artifact read must be admitted while the charge is clean file cache"
        );
    }

    #[test]
    fn reapi_response_budget_shrinks_with_memory_pressure() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::new(metrics, 128 * 1024 * 1024, 256 * 1024 * 1024);

        assert_eq!(controller.reapi_response_budget_bytes(), 32 * 1024 * 1024);

        controller.observe(128 * 1024 * 1024);
        assert_eq!(controller.reapi_response_budget_bytes(), 16 * 1024 * 1024);

        controller.observe(256 * 1024 * 1024);
        assert_eq!(controller.reapi_response_budget_bytes(), 0);
    }

    #[test]
    fn reapi_materialization_limit_is_clamped_from_memory_headroom() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let small = MemoryController::new(metrics.clone(), 24 * 1024 * 1024, 48 * 1024 * 1024);
        let medium = MemoryController::new(metrics.clone(), 128 * 1024 * 1024, 256 * 1024 * 1024);
        let large = MemoryController::new(metrics, 8 * 1024 * 1024 * 1024, 9 * 1024 * 1024 * 1024);

        assert_eq!(small.reapi_materialization_limit_bytes(), 12 * 1024 * 1024);
        assert_eq!(medium.reapi_materialization_limit_bytes(), 64 * 1024 * 1024);
        assert_eq!(large.reapi_materialization_limit_bytes(), 128 * 1024 * 1024);
    }

    #[test]
    fn default_runtime_preserves_the_sixty_four_mebibyte_response_contract() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::with_runtime_limit(
            metrics,
            1024 * 1024 * 1024,
            614 * 1024 * 1024,
            870 * 1024 * 1024,
        );

        assert_eq!(
            controller.reapi_materialization_limit_bytes(),
            128 * 1024 * 1024
        );
        assert_eq!(controller.reapi_response_budget_bytes(), 64 * 1024 * 1024);
    }

    #[tokio::test]
    async fn the_reapi_response_budget_is_always_admissible_on_an_idle_pool() {
        for (soft_limit_bytes, hard_limit_bytes) in [
            (24 * 1024 * 1024, 48 * 1024 * 1024),
            (64 * 1024 * 1024, 96 * 1024 * 1024),
            (512 * 1024 * 1024, 640 * 1024 * 1024),
            (1843 * 1024 * 1024, 2035 * 1024 * 1024),
            (8 * 1024 * 1024 * 1024, 9 * 1024 * 1024 * 1024),
        ] {
            let metrics = Metrics::new("eu-west".into(), "tenant".into());
            let controller = MemoryController::new(metrics, soft_limit_bytes, hard_limit_bytes);
            let budget = controller.reapi_response_budget_bytes();

            assert!(
                controller
                    .reserve_response_materialization(budget)
                    .await
                    .is_ok(),
                "a {budget}-byte budget must fit the {}-byte materialization limit at soft {soft_limit_bytes}, hard {hard_limit_bytes}",
                controller.reapi_materialization_limit_bytes()
            );
        }
    }

    #[test]
    fn mmap_serving_pool_is_bounded_by_memory_headroom() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let tiny = MemoryController::new(metrics.clone(), 89 * 1024 * 1024, 108 * 1024 * 1024);
        let small = MemoryController::new(metrics.clone(), 128 * 1024 * 1024, 192 * 1024 * 1024);
        let medium = MemoryController::new(metrics.clone(), 512 * 1024 * 1024, 768 * 1024 * 1024);
        let large = MemoryController::new(metrics, 2 * 1024 * 1024 * 1024, 4 * 1024 * 1024 * 1024);

        assert_eq!(tiny.mmap_serving_pool_bytes(), 19 * 1024 * 1024);
        assert_eq!(small.mmap_serving_pool_bytes(), 64 * 1024 * 1024);
        assert_eq!(medium.mmap_serving_pool_bytes(), 256 * 1024 * 1024);
        assert_eq!(large.mmap_serving_pool_bytes(), 512 * 1024 * 1024);
    }

    #[test]
    fn mmap_serving_permits_are_non_blocking_and_pressure_sensitive() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::new(metrics, 128 * 1024 * 1024, 256 * 1024 * 1024);

        let permit = controller
            .try_acquire_mmap_serving(mmap_region("a", 64 * 1024 * 1024), 64 * 1024 * 1024)
            .expect("permit should be available");
        // Mapped pages are bounded by the mmap pool alone; they never consume
        // the transient budget that anonymous response buffers draw from.
        assert_eq!(controller.transient_reserved_bytes(), 0);
        assert!(
            controller
                .try_acquire_mmap_serving(mmap_region("b", 65 * 1024 * 1024), 65 * 1024 * 1024)
                .is_none()
        );

        drop(permit);
        controller.observe(128 * 1024 * 1024);
        assert_eq!(controller.transient_reserved_bytes(), 0);
        assert!(
            controller
                .try_acquire_mmap_serving(mmap_region("c", 1), 1)
                .is_none()
        );
    }

    #[test]
    fn mmap_serving_charges_a_region_once_across_concurrent_mappings() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::new(metrics, 128 * 1024 * 1024, 192 * 1024 * 1024);
        assert_eq!(controller.mmap_serving_pool_bytes(), 64 * 1024 * 1024);
        let span = 48 * 1024 * 1024;

        // Two responses mapping the same artifact alias the same page-cache
        // pages, so the pool sees one region, and a second distinct region of
        // the same size no longer fits.
        let first = controller
            .try_acquire_mmap_serving(mmap_region("hot", span), span)
            .expect("first mapping fits the pool");
        let second = controller
            .try_acquire_mmap_serving(mmap_region("hot", span), span)
            .expect("a concurrent mapping of the same region is free");
        assert_eq!(controller.mapped_region_count(), 1);
        assert!(
            controller
                .try_acquire_mmap_serving(mmap_region("cold", span), span)
                .is_none()
        );

        // The region stays charged until its last mapping drops.
        drop(first);
        assert_eq!(controller.mapped_region_count(), 1);
        assert!(
            controller
                .try_acquire_mmap_serving(mmap_region("cold", span), span)
                .is_none()
        );
        drop(second);
        assert_eq!(controller.mapped_region_count(), 0);
        let cold = controller
            .try_acquire_mmap_serving(mmap_region("cold", span), span)
            .expect("the released region's permits are available again");
        assert_eq!(controller.mapped_region_count(), 1);
        drop(cold);
        assert_eq!(controller.mapped_region_count(), 0);
    }

    #[tokio::test]
    async fn degraded_reads_stay_admissible_while_mmap_serving_holds_its_pool() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::with_runtime_limit(
            metrics,
            4 * 1024 * 1024 * 1024,
            2_576_351_232,
            3_650_093_056,
        );
        controller.observe(0);

        let mapped = controller
            .try_acquire_mmap_serving(
                mmap_region("whole-pool", controller.mmap_serving_pool_bytes()),
                controller.mmap_serving_pool_bytes(),
            )
            .expect("the whole mmap pool should be available");
        let mut streams = Vec::new();
        while let Ok(stream) =
            controller.try_acquire_response_stream_memory(4 * 1024 * 1024, "http")
        {
            streams.push(stream);
        }
        assert!(!streams.is_empty());

        // With the fixed and elastic response pools exhausted and the mmap pool
        // fully lent out, a public read must still find transient headroom for
        // its degraded reservation instead of being shed.
        let degraded_stream_bytes =
            RESPONSE_STREAM_SEND_BUFFER_BYTES + RESPONSE_STREAM_MIN_CHUNK_BYTES * 2;
        let degraded = match controller
            .acquire_degraded_response_stream_memory(degraded_stream_bytes, "http")
            .await
        {
            Ok(permit) => permit,
            Err(error) => panic!("degraded admission failed: {error:?}"),
        };

        drop(degraded);
        drop(streams);
        drop(mapped);
        assert_eq!(controller.transient_reserved_bytes(), 0);
    }

    #[test]
    fn response_streaming_pool_scales_with_memory_headroom() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let small = MemoryController::with_runtime_limit(
            metrics.clone(),
            256 * 1024 * 1024,
            179 * 1024 * 1024,
            217 * 1024 * 1024,
        );
        let large = MemoryController::with_runtime_limit(
            metrics,
            4 * 1024 * 1024 * 1024,
            2 * 1024 * 1024 * 1024,
            3 * 1024 * 1024 * 1024,
        );

        assert_eq!(small.response_streaming_pool_bytes(), 19 * 1024 * 1024);
        assert_eq!(
            small.foreground_response_streaming_pool_bytes(),
            13 * 1024 * 1024
        );
        assert_eq!(large.response_streaming_pool_bytes(), 512 * 1024 * 1024);
        assert_eq!(
            large.foreground_response_streaming_pool_bytes(),
            506 * 1024 * 1024
        );
        assert_eq!(
            large.elastic_foreground_response_streaming_pool_bytes(),
            256 * 1024 * 1024
        );
    }

    #[test]
    fn small_runtime_keeps_a_full_backfill_response_reservation() {
        let controller = MemoryController::with_runtime_limit(
            Metrics::new("eu-west".into(), "tenant".into()),
            128 * 1024 * 1024,
            76 * 1024 * 1024,
            108 * 1024 * 1024,
        );

        assert_eq!(controller.response_streaming_pool_bytes(), 10 * 1024 * 1024);
        assert_eq!(
            controller.foreground_response_streaming_pool_bytes(),
            4 * 1024 * 1024
        );
        controller
            .try_acquire_background_response_stream_memory(6 * 1024 * 1024, "backfill")
            .expect("small profiles must still serve the largest supported inline artifact");
    }

    #[tokio::test]
    async fn response_stream_permit_is_held_until_the_last_transport_guard_drops() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::with_runtime_limit(
            metrics,
            256 * 1024 * 1024,
            128 * 1024 * 1024,
            192 * 1024 * 1024,
        );
        let permit = controller
            .acquire_response_stream_memory(
                1024 * 1024,
                "http",
                ResponseStreamAdmissionPatience::Degradable,
            )
            .await
            .expect("stream permit should be admitted");
        assert_eq!(controller.transient_reserved_bytes(), 1024 * 1024);

        let guard = permit.into_transport_guard();
        let transport_owned = guard.clone();
        drop(guard);
        assert_eq!(controller.transient_reserved_bytes(), 1024 * 1024);
        drop(transport_owned);
        assert_eq!(controller.transient_reserved_bytes(), 0);
        controller
            .acquire_response_stream_memory(
                controller.foreground_response_streaming_pool_bytes(),
                "bytestream",
                ResponseStreamAdmissionPatience::Blocking,
            )
            .await
            .expect("dropping the body should release every stream permit");
    }

    #[test]
    fn failed_response_stream_admission_rolls_back_the_weighted_pool() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::with_runtime_limit(
            metrics,
            256 * 1024 * 1024,
            128 * 1024 * 1024,
            192 * 1024 * 1024,
        );
        controller.observe(controller.hard_limit_bytes());
        assert!(
            controller
                .try_acquire_response_stream_memory(1024 * 1024, "http")
                .is_err()
        );

        controller.observe(0);
        controller
            .try_acquire_response_stream_memory(
                controller.foreground_response_streaming_pool_bytes(),
                "http",
            )
            .expect("failed transient admission must not leak weighted permits");
    }

    #[test]
    fn backfill_keeps_a_progress_quantum_without_consuming_public_response_capacity() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::with_runtime_limit(
            metrics,
            256 * 1024 * 1024,
            128 * 1024 * 1024,
            192 * 1024 * 1024,
        );
        assert_eq!(
            controller.observe(128 * 1024 * 1024),
            MemoryPressure::Constrained
        );
        let foreground_bytes = controller.foreground_response_streaming_pool_bytes();
        let foreground = controller
            .try_acquire_response_stream_memory(foreground_bytes, "http")
            .expect("foreground ceiling should be available");
        controller
            .inner
            .response_stream_waiters
            .store(1, Ordering::Release);
        let backfill_quantum = 6 * 1024 * 1024;
        let backfill = controller
            .try_acquire_background_response_stream_memory(backfill_quantum, "backfill")
            .expect("one maximum backfill response must progress despite a public waiter");
        assert_eq!(
            controller.transient_reserved_bytes(),
            (foreground_bytes + backfill_quantum) as u64
        );
        assert!(
            controller
                .try_acquire_background_response_stream_memory(1, "backfill")
                .is_err(),
            "the shared pool must remain a hard aggregate bound"
        );
        drop(backfill);
        drop(foreground);

        controller
            .inner
            .response_stream_waiters
            .store(0, Ordering::Release);
        let backfill = controller
            .try_acquire_background_response_stream_memory(backfill_quantum, "backfill")
            .expect("the reserved backfill quantum should be available");
        let foreground = controller
            .try_acquire_response_stream_memory(foreground_bytes, "http")
            .expect("backfill must not consume capacity promised to public responses");
        assert!(
            controller
                .try_acquire_background_response_stream_memory(1, "backfill")
                .is_err(),
            "backfill must remain bounded to its reserved progress quantum"
        );
        drop(foreground);
        drop(backfill);
    }

    #[test]
    fn public_response_streams_borrow_a_bounded_elastic_tier_only_while_normal() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::with_runtime_limit(
            metrics,
            512 * 1024 * 1024,
            256 * 1024 * 1024,
            384 * 1024 * 1024,
        );
        let foreground_bytes = controller.foreground_response_streaming_pool_bytes();
        let elastic_bytes = controller.elastic_foreground_response_streaming_pool_bytes();
        let (_fixed, fixed_elastic) = controller
            .try_acquire_response_stream_memory(foreground_bytes, "http")
            .expect("fixed response-stream capacity should be available");
        assert!(!fixed_elastic);
        let (_elastic, elastic) = controller
            .try_acquire_response_stream_memory(elastic_bytes, "http")
            .expect("normal-memory nodes should lend bounded transient capacity");
        assert!(elastic);
        assert!(
            controller
                .try_acquire_response_stream_memory(1, "http")
                .is_err(),
            "the elastic tier must remain a bounded pool"
        );
        assert!(
            controller
                .try_reserve_foreground_memory(32 * 1024 * 1024)
                .is_ok(),
            "elastic serving must retain foreground capacity for uploads"
        );

        let constrained = MemoryController::with_runtime_limit(
            Metrics::new("eu-west".into(), "tenant".into()),
            512 * 1024 * 1024,
            256 * 1024 * 1024,
            384 * 1024 * 1024,
        );
        let foreground_bytes = constrained.foreground_response_streaming_pool_bytes();
        let _fixed = constrained
            .try_acquire_response_stream_memory(foreground_bytes, "http")
            .expect("fixed capacity should be available");
        constrained.observe(256 * 1024 * 1024);
        assert!(
            constrained
                .try_acquire_response_stream_memory(1, "http")
                .is_err(),
            "elastic response serving must stop under memory pressure"
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn public_response_burst_uses_elastic_capacity_without_displacing_backfill() {
        const REQUEST_BYTES: usize = 512 * 1024;
        const EXTRA_REQUESTS: usize = 64;

        let controller = MemoryController::with_runtime_limit(
            Metrics::new("eu-west".into(), "tenant".into()),
            2 * 1024 * 1024 * 1024,
            1200 * 1024 * 1024,
            1700 * 1024 * 1024,
        );
        let backfill = controller
            .try_acquire_background_response_stream_memory(6 * 1024 * 1024, "backfill")
            .expect("the backfill progress quantum should be available");
        let expected_admitted = (controller.foreground_response_streaming_pool_bytes()
            + controller.elastic_foreground_response_streaming_pool_bytes())
            / REQUEST_BYTES;
        let requests = expected_admitted + EXTRA_REQUESTS;
        let barrier = Arc::new(Barrier::new(requests));
        let started_at = Instant::now();
        let mut tasks = JoinSet::new();

        for _ in 0..requests {
            let controller = controller.clone();
            let barrier = barrier.clone();
            tasks.spawn(async move {
                barrier.wait().await;
                controller.try_acquire_response_stream_memory(REQUEST_BYTES, "http")
            });
        }

        let mut admitted = Vec::with_capacity(expected_admitted);
        let mut full_size_unavailable = 0;
        while let Some(result) = tasks.join_next().await {
            match result.expect("burst task should not panic") {
                Ok((permit, _)) => admitted.push(permit),
                Err(()) => full_size_unavailable += 1,
            }
        }

        eprintln!(
            "admitted {} public response streams in {:?}",
            admitted.len(),
            started_at.elapsed()
        );
        assert_eq!(admitted.len(), expected_admitted);
        assert_eq!(full_size_unavailable, EXTRA_REQUESTS);
        assert_eq!(
            controller.transient_reserved_bytes(),
            (6 * 1024 * 1024 + admitted.len() * REQUEST_BYTES) as u64
        );

        let barrier = Arc::new(Barrier::new(EXTRA_REQUESTS));
        let mut tasks = JoinSet::new();
        for _ in 0..EXTRA_REQUESTS {
            let controller = controller.clone();
            let barrier = barrier.clone();
            tasks.spawn(async move {
                barrier.wait().await;
                assert!(
                    controller
                        .acquire_response_stream_memory(
                            REQUEST_BYTES,
                            "http",
                            ResponseStreamAdmissionPatience::Degradable,
                        )
                        .await
                        .is_err(),
                    "the full-size tier should remain exhausted"
                );
                controller
                    .acquire_degraded_response_stream_memory(
                        RESPONSE_STREAM_MIN_CHUNK_BYTES * 4,
                        "http",
                    )
                    .await
            });
        }

        let mut degraded = Vec::with_capacity(EXTRA_REQUESTS);
        while let Some(result) = tasks.join_next().await {
            degraded.push(
                result
                    .expect("degraded burst task should not panic")
                    .expect("public requests should fall back to bounded degraded streams"),
            );
        }
        assert_eq!(degraded.len(), EXTRA_REQUESTS);

        drop(degraded);
        drop(admitted);
        drop(backfill);
    }

    #[tokio::test]
    async fn a_degradable_caller_gives_up_far_sooner_than_one_that_would_error() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::with_runtime_limit(
            metrics,
            256 * 1024 * 1024,
            128 * 1024 * 1024,
            192 * 1024 * 1024,
        );
        controller.observe(0);
        // Occupy the whole pool so neither caller can be admitted.
        let _fixed = controller
            .try_acquire_response_stream_memory(
                controller.foreground_response_streaming_pool_bytes(),
                "http",
            )
            .expect("the pool should start empty");
        let _elastic = controller
            .try_acquire_response_stream_memory(
                controller.elastic_foreground_response_streaming_pool_bytes(),
                "http",
            )
            .expect("the elastic pool should start empty");

        let started_at = Instant::now();
        assert!(
            controller
                .acquire_response_stream_memory(
                    1024 * 1024,
                    "http",
                    ResponseStreamAdmissionPatience::Degradable,
                )
                .await
                .is_err()
        );
        let degradable_wait = started_at.elapsed();

        // An HTTP read still serves the object after this returns, so waiting
        // longer would only delay bytes it could already be sending.
        assert!(
            degradable_wait < RESPONSE_STREAM_ADMISSION_TIMEOUT / 2,
            "a degradable caller must not pay the blocking timeout, waited {degradable_wait:?}"
        );
        assert!(
            ResponseStreamAdmissionPatience::Blocking.timeout()
                > ResponseStreamAdmissionPatience::Degradable.timeout(),
            "a caller whose fallback is an error must be the more patient one"
        );
    }

    #[tokio::test]
    async fn releasing_a_response_stream_wakes_a_queued_waiter() {
        let controller = MemoryController::with_runtime_limit(
            Metrics::new("eu-west".into(), "tenant".into()),
            256 * 1024 * 1024,
            128 * 1024 * 1024,
            192 * 1024 * 1024,
        );
        let held = controller
            .try_acquire_response_stream_memory(
                controller.foreground_response_streaming_pool_bytes(),
                "http",
            )
            .expect("the fixed response pool should start empty")
            .0;
        let _elastic = controller
            .try_acquire_response_stream_memory(
                controller.elastic_foreground_response_streaming_pool_bytes(),
                "http",
            )
            .expect("the elastic response pool should start empty")
            .0;

        let waiter = tokio::spawn({
            let controller = controller.clone();
            async move {
                controller
                    .acquire_response_stream_memory(
                        1024 * 1024,
                        "http",
                        ResponseStreamAdmissionPatience::Blocking,
                    )
                    .await
            }
        });
        while controller
            .inner
            .response_stream_waiters
            .load(Ordering::SeqCst)
            == 0
        {
            tokio::task::yield_now().await;
        }

        drop(held);
        let admitted = tokio::time::timeout(std::time::Duration::from_secs(1), waiter)
            .await
            .expect("a released response permit should wake the queued waiter")
            .expect("the waiter task should not panic")
            .expect("the queued response should acquire released capacity");
        drop(admitted);
    }

    #[tokio::test]
    async fn degraded_streams_are_capped_at_the_complete_live_buffer_charge() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::with_runtime_limit(
            metrics,
            256 * 1024 * 1024,
            128 * 1024 * 1024,
            192 * 1024 * 1024,
        );
        controller.observe(0);

        let degraded_stream_bytes =
            RESPONSE_STREAM_SEND_BUFFER_BYTES + RESPONSE_STREAM_MIN_CHUNK_BYTES * 2;
        // The cap counts Hyper's per-stream send buffer and both live reader
        // chunks, so the aggregate stays bounded.
        let slots = controller.degraded_response_stream_slots();
        assert_eq!(
            slots,
            controller.response_streaming_pool_bytes() / degraded_stream_bytes
        );

        let mut held = Vec::new();
        for _ in 0..slots {
            held.push(
                controller
                    .acquire_degraded_response_stream_memory(degraded_stream_bytes, "http")
                    .await
                    .expect("a stream inside the cap must be admitted"),
            );
        }
        assert!(
            held.iter().all(|permit| permit.holds_degraded_slot()),
            "every stream inside the cap must hold a slot"
        );
        assert_eq!(
            controller.transient_reserved_bytes(),
            (slots * degraded_stream_bytes) as u64,
            "each degraded stream must reserve its complete live-buffer cost"
        );

        // Past the cap the wait stays bounded and no unaccounted stream is
        // returned to the caller.
        let overflow = controller
            .acquire_degraded_response_stream_memory(degraded_stream_bytes, "http")
            .await;
        assert_eq!(overflow.err(), Some(ResponseStreamAdmissionError::Timeout));
        assert!(
            controller
                .inner
                .metrics
                .render()
                .contains("outcome=\"degraded_timeout\"")
        );

        drop(held.pop());
        assert!(
            controller
                .acquire_degraded_response_stream_memory(degraded_stream_bytes, "http")
                .await
                .expect("a released slot must admit another stream")
                .holds_degraded_slot(),
            "a released slot must become reusable"
        );
    }

    #[tokio::test]
    async fn degraded_streams_require_transient_memory_headroom() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::with_runtime_limit(
            metrics,
            256 * 1024 * 1024,
            128 * 1024 * 1024,
            192 * 1024 * 1024,
        );
        controller.observe(192 * 1024 * 1024);

        let result = controller
            .acquire_degraded_response_stream_memory(8 * 1024, "http")
            .await;

        assert_eq!(result.err(), Some(ResponseStreamAdmissionError::QueueFull));
        assert!(
            controller
                .inner
                .metrics
                .render()
                .contains("outcome=\"degraded_memory_unavailable\"")
        );
    }

    #[tokio::test]
    async fn background_work_waits_until_memory_pressure_recovers() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::new(metrics, 100, 200);
        controller.observe(100);

        let wait = tokio::spawn({
            let controller = controller.clone();
            async move { controller.wait_for_background_headroom().await }
        });
        tokio::task::yield_now().await;
        assert!(!wait.is_finished());

        controller.observe(90);
        wait.await.expect("memory waiter should finish");
    }

    #[test]
    fn transient_permits_use_a_fixed_budget_independent_of_samples() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::with_runtime_limit(metrics, 1_000, 700, 850);
        controller.observe(800);

        let first = controller
            .try_acquire_reapi_materialization(75)
            .expect("first half of the transient budget should fit")
            .expect("non-zero reservation should return a permit");
        let second = controller
            .try_acquire_reapi_materialization(75)
            .expect("second half should fit despite the sampled usage")
            .expect("non-zero reservation should return a permit");
        assert!(controller.try_acquire_reapi_materialization(1).is_err());
        assert_eq!(controller.transient_reserved_bytes(), 150);
        drop((first, second));
        assert_eq!(controller.transient_reserved_bytes(), 0);
    }

    #[tokio::test]
    async fn a_response_waits_for_headroom_instead_of_shedding_on_a_full_pool() {
        let (controller, anon_budget, _) = elastic_controller(None);
        let held = controller
            .try_reserve_foreground_memory(anon_budget)
            .unwrap();

        // A refused read is an artifact the client fetches again, and the pool
        // it is refused against drains in milliseconds. Waiting for it costs a
        // little latency on a cache hit; shedding costs a round trip and, on
        // Bazel, a retry storm. The memory stays inside the floor either way,
        // which borrowing ceiling headroom would not.
        let waiting = tokio::spawn({
            let controller = controller.clone();
            async move { controller.reserve_response_materialization(4096).await }
        });
        tokio::task::yield_now().await;
        assert!(!waiting.is_finished());

        drop(held);
        waiting
            .await
            .expect("the response should acquire once the pool frees")
            .expect("a freed pool admits the response");
    }

    #[tokio::test(start_paused = true)]
    async fn a_waiting_response_still_sheds_once_the_pool_never_frees() {
        let (controller, anon_budget, _) = elastic_controller(None);
        let _held = controller
            .try_reserve_foreground_memory(anon_budget)
            .unwrap();

        // The wait is bounded: a pool held by stalled responses must not turn
        // every later read into a hung request. Past the deadline the answer is
        // the shed it always was.
        let started_at = tokio::time::Instant::now();
        assert!(
            controller
                .reserve_response_materialization(4096)
                .await
                .is_err()
        );
        assert!(started_at.elapsed() >= RESPONSE_MATERIALIZATION_ADMISSION_TIMEOUT);

        // The floor is sized from this: the shed response's bytes count as
        // demand above the full pool, not just as a pool at capacity.
        let demand = controller.floor_demand();
        assert_eq!(demand.recent_peak_bytes, anon_budget + 2 * 4096);
        assert_eq!((demand.waits, demand.timeouts), (1, 1));
    }

    #[tokio::test]
    async fn a_waiting_response_never_reaches_the_elastic_pool() {
        let (controller, anon_budget, _) = elastic_controller(None);
        let held = controller
            .try_reserve_foreground_memory(anon_budget)
            .unwrap();

        // The elastic pool is ceiling headroom above the floor: anonymous memory
        // the kernel cannot reclaim and `memory.min` does not protect. A
        // materialized response holds its permit until the client has read the
        // whole body, which no server-side deadline bounds, so it is exactly the
        // caller that must not park memory there.
        let waiting = tokio::spawn({
            let controller = controller.clone();
            async move { controller.reserve_response_materialization(4096).await }
        });
        tokio::task::yield_now().await;
        assert_eq!(controller.elastic_transient_reserved_bytes(), 0);
        assert!(!waiting.is_finished());

        drop(held);
        assert!(waiting.await.expect("join").is_ok());
        assert_eq!(controller.elastic_transient_reserved_bytes(), 0);
    }

    #[tokio::test]
    async fn a_response_larger_than_the_pool_sheds_without_waiting() {
        let (controller, _, _) = elastic_controller(None);
        let limit = controller.reapi_materialization_limit_bytes();

        // No amount of waiting makes room for a response the pool could never
        // admit, so the per-response cap is still checked before the wait.
        let started_at = std::time::Instant::now();
        assert!(
            controller
                .reserve_response_materialization(limit + 1)
                .await
                .is_err()
        );
        assert!(started_at.elapsed() < RESPONSE_MATERIALIZATION_ADMISSION_TIMEOUT);
    }

    #[tokio::test(start_paused = true)]
    async fn a_timed_out_response_leaves_nothing_latched_behind_it() {
        let (controller, anon_budget, _) = elastic_controller(None);
        let held = controller
            .try_reserve_foreground_memory(anon_budget)
            .unwrap();

        // A response permit is released only when the client has finished
        // reading the body, so a stalled reader can hold the pool for a long
        // time and every read behind it will time out. That must cost exactly
        // those requests and nothing more: no waiter left registered, no pool
        // bytes stranded, and the next read served the moment the pool frees.
        assert!(
            controller
                .reserve_response_materialization(4096)
                .await
                .is_err()
        );
        assert_eq!(controller.transient_reserved_bytes(), anon_budget);

        drop(held);
        assert_eq!(controller.transient_reserved_bytes(), 0);
        let recovered = controller
            .reserve_response_materialization(4096)
            .await
            .expect("the pool is free again");
        assert!(recovered.is_some());
    }

    #[tokio::test]
    async fn a_queued_response_cannot_wedge_an_upload_or_a_write_stream() {
        let (controller, anon_budget, _) = elastic_controller(None);
        let held = controller
            .try_reserve_foreground_memory(anon_budget)
            .unwrap();

        // A queued read registers as a foreground waiter, which is what stops a
        // later arrival from taking the headroom it is queued for. That must not
        // become a way for read contention to wedge the write paths: uploads
        // still queue and are served, and a gRPC write stream still grows,
        // because growth draws on the pools directly rather than through the
        // waiter guard.
        let reading = tokio::spawn({
            let controller = controller.clone();
            async move { controller.reserve_response_materialization(4096).await }
        });
        tokio::task::yield_now().await;
        assert!(!reading.is_finished());

        let mut writer = controller
            .try_reserve_elastic_foreground_memory(0)
            .expect("a write stream still admits while reads are queued");
        assert!(
            writer.try_resize(4 * 1024 * 1024).is_ok(),
            "write-stream growth must not queue behind reads"
        );

        let uploading = tokio::spawn({
            let controller = controller.clone();
            async move { controller.reserve_foreground_memory(4096).await }
        });

        drop(held);
        assert!(reading.await.expect("join").is_ok());
        assert!(uploading.await.expect("join").is_ok());
        assert!(writer.try_resize(0).is_ok());
    }

    #[tokio::test]
    async fn background_reservations_wait_for_normal_pressure() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::with_runtime_limit(metrics, 1_000, 700, 850);
        controller.observe(700);

        let reservation = tokio::spawn({
            let controller = controller.clone();
            async move { controller.reserve_background_transient(10).await }
        });
        tokio::task::yield_now().await;
        assert!(!reservation.is_finished());

        controller.observe(630);
        let reservation = reservation
            .await
            .expect("reservation task should finish")
            .expect("reservation should succeed after recovery");
        assert_eq!(controller.transient_reserved_bytes(), 10);
        drop(reservation);
        assert_eq!(controller.transient_reserved_bytes(), 0);
    }

    #[test]
    fn peer_response_reservations_continue_while_constrained() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::with_runtime_limit(metrics, 1_000, 700, 850);

        assert_eq!(controller.observe(700), MemoryPressure::Constrained);
        let permit = controller
            .try_acquire_background_response_stream_memory(10, "backfill")
            .expect("bounded peer responses should remain available while constrained");
        drop(permit);

        assert_eq!(controller.observe(850), MemoryPressure::Critical);
        assert!(
            controller
                .try_acquire_background_response_stream_memory(10, "backfill")
                .is_err(),
            "critical pressure must still shed peer responses"
        );
    }

    #[tokio::test]
    async fn foreground_reservation_waiters_wake_as_capacity_is_released() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::with_runtime_limit(
            metrics,
            512 * 1024 * 1024,
            128 * 1024 * 1024,
            256 * 1024 * 1024,
        );
        let mut tasks = Vec::new();
        for _ in 0..24 {
            let controller = controller.clone();
            tasks.push(tokio::spawn(async move {
                let (reservation, _) = controller
                    .reserve_foreground_memory(32 * 1024 * 1024)
                    .await
                    .expect("foreground reservation should eventually fit");
                tokio::task::yield_now().await;
                drop(reservation);
            }));
        }

        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            for task in tasks {
                task.await.expect("reservation task should not panic");
            }
        })
        .await
        .expect("all reservation waiters should be notified");
        assert_eq!(controller.transient_reserved_bytes(), 0);
    }

    #[tokio::test]
    async fn foreground_waiter_is_not_bypassed_by_a_smaller_new_arrival() {
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let controller = MemoryController::with_runtime_limit(metrics, 100, 40, 50);
        let (first, _) = controller
            .reserve_foreground_memory(10)
            .await
            .expect("the first reservation should fill the budget");

        let (older_acquired_tx, older_acquired_rx) = tokio::sync::oneshot::channel();
        let (release_older_tx, release_older_rx) = tokio::sync::oneshot::channel();
        let older = tokio::spawn({
            let controller = controller.clone();
            async move {
                let (reservation, _) = controller
                    .reserve_foreground_memory(10)
                    .await
                    .expect("the older waiter should acquire the whole budget");
                older_acquired_tx
                    .send(())
                    .expect("the acquisition signal should be observed");
                let _ = release_older_rx.await;
                drop(reservation);
            }
        });
        while controller.inner.foreground_waiters.load(Ordering::Acquire) == 0 {
            tokio::task::yield_now().await;
        }

        let younger = tokio::spawn({
            let controller = controller.clone();
            async move {
                let (reservation, _) = controller
                    .reserve_foreground_memory(1)
                    .await
                    .expect("the younger waiter should eventually acquire");
                drop(reservation);
            }
        });
        drop(first);

        tokio::time::timeout(std::time::Duration::from_secs(1), older_acquired_rx)
            .await
            .expect("the older waiter should acquire first")
            .expect("the older waiter should send its signal");
        assert!(!younger.is_finished());
        release_older_tx
            .send(())
            .expect("the older reservation should still be held");
        older.await.expect("the older task should finish");
        younger.await.expect("the younger task should finish");
    }
}
