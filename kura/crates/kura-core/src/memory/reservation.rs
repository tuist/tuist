use std::{
    sync::{Arc, atomic::Ordering},
    time::Duration,
};

use tokio::sync::OwnedSemaphorePermit;

use crate::metrics::ResponseStreamReservationMetrics;

use super::{MemoryController, MemoryControllerInner};

mod charges;

pub(super) const FOREGROUND_ADMISSION_TIMEOUT: std::time::Duration =
    std::time::Duration::from_secs(30);
pub(super) const RESPONSE_STREAM_ADMISSION_TIMEOUT: Duration = Duration::from_secs(5);
/// How long a response waits for materialization headroom before shedding.
///
/// Shorter than the response-stream deadline above, because the two are bounding
/// different things. That one waits for a stream slot the node will free as soon
/// as a stream finishes; this one waits on a pool whose permits are released
/// only when a client has finished reading a body, which nothing server-side
/// bounds. Momentary contention clears far inside a second -- measured p99 was
/// 369ms with demand at four times the pool -- so a second rides out everything
/// the pool can actually turn over, while a pool held by stalled readers costs a
/// second per read rather than five before the shed it was always going to be.
pub(super) const RESPONSE_MATERIALIZATION_ADMISSION_TIMEOUT: Duration = Duration::from_secs(1);
/// How long a caller that can degrade will wait for a full-size reservation.
///
/// Short on purpose. When failing admission meant returning `503` it was worth
/// waiting a long time to avoid that, but a degradable caller's fallback is a
/// served response, so a long wait only delays bytes it could already be
/// sending. This is long enough to ride out the microsecond-to-millisecond
/// contention of a slot being released by a finishing stream, and short enough
/// not to show up in the tail.
pub(super) const DEGRADABLE_RESPONSE_STREAM_ADMISSION_TIMEOUT: Duration =
    Duration::from_millis(250);
pub(super) const DEGRADED_RESPONSE_STREAM_SLOT_TIMEOUT: Duration = Duration::from_secs(5);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum AdmissionClass {
    Foreground,
    Background,
    PeerResponse,
}

pub struct MemoryPermit {
    pub(super) _transient: Arc<TransientMemoryReservation>,
}

/// Keeps a permit's reservation after the permit is dropped.
#[derive(Clone)]
pub struct MemoryHold {
    _transient: Arc<TransientMemoryReservation>,
}

tokio::task_local! {
    static READ_HOLD: MemoryHold;
}

impl MemoryHold {
    /// Runs `read` so that the blocking reads it starts hold this reservation
    /// too. A blocking read outlives a request that is dropped, and memory it
    /// is still filling must not be admitted to another one.
    pub async fn during<T>(hold: Option<Self>, read: impl Future<Output = T>) -> T {
        match hold {
            Some(hold) => READ_HOLD.scope(hold, read).await,
            None => read.await,
        }
    }

    pub(crate) fn current() -> Option<Self> {
        READ_HOLD.try_with(Clone::clone).ok()
    }
}

impl MemoryPermit {
    pub fn hold(&self) -> MemoryHold {
        MemoryHold {
            _transient: self._transient.clone(),
        }
    }

    /// Fails while a [`MemoryHold`] still needs the whole reservation.
    pub fn shrink_to(&mut self, retained_bytes: usize) -> Result<(), ()> {
        let retained_bytes = u64::try_from(retained_bytes).map_err(|_| ())?;
        let transient = Arc::get_mut(&mut self._transient).ok_or(())?;
        if retained_bytes > transient.bytes {
            return Err(());
        }
        transient.try_resize_foreground(retained_bytes)
    }
}

/// Identity of a mapped file region. The mmap pool charges each distinct
/// region once, however many concurrent responses map it: mappings of the same
/// file pages alias the same page-cache pages, so the physical footprint does
/// not grow with the number of readers.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct MmapRegion {
    pub source: Arc<str>,
    pub offset: u64,
    pub len: u64,
}

/// One mapping's share of a region's pool charge. The pool permit is held by
/// the region entry and released when the last mapping of that region drops.
pub struct MmapMemoryPermit {
    pub(super) controller: MemoryController,
    pub(super) region: MmapRegion,
}

impl Drop for MmapMemoryPermit {
    fn drop(&mut self) {
        self.controller.release_mmap_region(&self.region);
    }
}

pub struct ResponseStreamMemoryPermit {
    pub(super) concurrency: Option<OwnedSemaphorePermit>,
    pub(super) foreground_concurrency: Option<OwnedSemaphorePermit>,
    pub(super) background_concurrency: Option<OwnedSemaphorePermit>,
    pub(super) elastic_concurrency: Option<OwnedSemaphorePermit>,
    pub(super) transient: Option<TransientMemoryReservation>,
    pub(super) metrics: Arc<ResponseStreamReservationMetrics>,
    pub(super) bytes: u64,
}

impl ResponseStreamMemoryPermit {
    #[cfg(test)]
    pub(super) fn holds_degraded_slot(&self) -> bool {
        self.concurrency.is_some()
    }

    pub fn into_transport_guard(self) -> ResponseTransportGuard {
        ResponseTransportGuard {
            _resources: Arc::new(ResponseTransportResources {
                _stream: Some(self),
                _materialized: Vec::new(),
            }),
        }
    }
}

impl Drop for ResponseStreamMemoryPermit {
    fn drop(&mut self) {
        let mut transient = self.transient.take();
        self.metrics.remove(self.bytes);
        drop(self.concurrency.take());
        drop(self.foreground_concurrency.take());
        drop(self.background_concurrency.take());
        drop(self.elastic_concurrency.take());
        if let Some(transient) = transient.as_mut() {
            drop(transient.permit.take());
            drop(transient.elastic_permit.take());
            let has_waiters = transient
                .controller
                .inner
                .response_stream_waiters
                .load(Ordering::SeqCst)
                > 0;
            #[cfg(test)]
            let has_waiters = has_waiters
                || transient
                    .controller
                    .inner
                    .response_stream_notify_without_waiters
                    .load(Ordering::Acquire);
            if has_waiters {
                transient.controller.inner.pressure_changed.notify_waiters();
            }
        }
    }
}

#[derive(Clone)]
pub struct ResponseTransportGuard {
    _resources: Arc<ResponseTransportResources>,
}

struct ResponseTransportResources {
    _stream: Option<ResponseStreamMemoryPermit>,
    _materialized: Vec<MemoryPermit>,
}

impl ResponseTransportGuard {
    pub fn from_materialization_permits(permits: Vec<MemoryPermit>) -> Self {
        Self {
            _resources: Arc::new(ResponseTransportResources {
                _stream: None,
                _materialized: permits,
            }),
        }
    }
}

pub struct TransientMemoryReservation {
    pub(super) controller: MemoryController,
    pub(super) permit: Option<OwnedSemaphorePermit>,
    /// Bytes drawn from the elastic pool, held apart from `permit` because
    /// `OwnedSemaphorePermit::merge` panics across semaphores. Released before
    /// `permit` on the way down, so borrowed ceiling headroom goes back first.
    pub(super) elastic_permit: Option<OwnedSemaphorePermit>,
    pub(super) elasticity: TransientElasticity,
    pub(super) bytes: u64,
}

/// Whether a reservation may draw on ceiling headroom above the floor-derived
/// pool. Opt-in per reservation rather than per admission class: the callers
/// that shed on the floor differ in what a refusal costs them. Write decoding
/// and upload staging borrow; response materialization, whose permit outlives
/// any server-side deadline, does not.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum TransientElasticity {
    Fixed,
    MayBorrowCeilingHeadroom,
}

pub struct ForegroundMemoryReservation {
    transient: TransientMemoryReservation,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ForegroundAdmissionTimeout;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ResponseStreamAdmissionError {
    QueueFull,
    Timeout,
}

/// How long admission should wait, decided by what the caller does when it
/// fails. The two response transports differ: an HTTP artifact read degrades to
/// a smaller reservation and still serves the object, while a ByteStream read
/// surfaces `RESOURCE_EXHAUSTED`. Waiting is worth much more to the caller whose
/// alternative is an error, so the patience is the caller's to choose rather
/// than a single constant shared by both.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ResponseStreamAdmissionPatience {
    /// The caller degrades on failure and still serves the response.
    Degradable,
    /// The caller returns a retryable error on failure.
    Blocking,
}

impl ResponseStreamAdmissionPatience {
    pub(super) fn timeout(self) -> Duration {
        match self {
            Self::Degradable => DEGRADABLE_RESPONSE_STREAM_ADMISSION_TIMEOUT,
            Self::Blocking => RESPONSE_STREAM_ADMISSION_TIMEOUT,
        }
    }
}

impl ForegroundMemoryReservation {
    pub(super) fn new(transient: TransientMemoryReservation) -> Self {
        Self { transient }
    }

    pub fn try_resize(&mut self, requested_bytes: u64) -> Result<(), ()> {
        self.transient.try_resize_foreground(requested_bytes)
    }

    /// Reserves a reply for the work this reservation admitted. A reply's
    /// permit lives until the client has read it, which nothing server-side
    /// bounds, so it holds floor-derived memory only: this reservation's own
    /// floor bytes first, then the floor pool. The ceiling headroom this
    /// reservation borrowed goes back with it.
    pub fn try_reserve_reply(&mut self, bytes: u64) -> Result<Option<MemoryPermit>, ()> {
        if bytes == 0 {
            return Ok(None);
        }
        Ok(Some(MemoryPermit {
            _transient: Arc::new(self.transient.try_split_off_floor_backed(bytes)?),
        }))
    }
}

pub(super) struct ForegroundWaiter {
    inner: Arc<MemoryControllerInner>,
    requested_bytes: u64,
}

pub(super) struct ResponseStreamWaiter {
    inner: Arc<MemoryControllerInner>,
    protocol: &'static str,
    _queue: (OwnedSemaphorePermit, OwnedSemaphorePermit),
}

impl ResponseStreamWaiter {
    pub(super) fn new(
        inner: Arc<MemoryControllerInner>,
        protocol: &'static str,
        queue: (OwnedSemaphorePermit, OwnedSemaphorePermit),
    ) -> Self {
        inner.response_stream_waiters.fetch_add(1, Ordering::SeqCst);
        inner.metrics.add_response_stream_waiter(protocol);
        Self {
            inner,
            protocol,
            _queue: queue,
        }
    }
}

impl Drop for ResponseStreamWaiter {
    fn drop(&mut self) {
        self.inner
            .response_stream_waiters
            .fetch_sub(1, Ordering::SeqCst);
        self.inner
            .metrics
            .remove_response_stream_waiter(self.protocol);
    }
}

impl ForegroundWaiter {
    /// Queues `requested_bytes` of foreground demand on the floor pool until
    /// dropped.
    pub(super) fn new(inner: Arc<MemoryControllerInner>, requested_bytes: u64) -> Self {
        let waiters = inner.foreground_waiters.fetch_add(1, Ordering::AcqRel) + 1;
        inner.metrics.update_foreground_memory_waiters(waiters);
        inner.floor_demand.begin_wait(
            inner.pools.transient_reserved_bytes() as u64,
            requested_bytes,
        );
        Self {
            inner,
            requested_bytes,
        }
    }
}

impl Drop for ForegroundWaiter {
    fn drop(&mut self) {
        let waiters = self.inner.foreground_waiters.fetch_sub(1, Ordering::AcqRel) - 1;
        self.inner.metrics.update_foreground_memory_waiters(waiters);
        self.inner.floor_demand.end_wait(self.requested_bytes);
    }
}

impl TransientMemoryReservation {
    /// A floor-backed reservation of `bytes` for a write's reply, never
    /// borrowed ceiling headroom: this reservation's floor-derived bytes when
    /// they cover it, else the floor slice set aside for replies, else this
    /// reservation's floor bytes plus the shared floor pool for the rest.
    /// Leaves this reservation untouched when none of them can cover it.
    fn try_split_off_floor_backed(&mut self, bytes: u64) -> Result<Self, ()> {
        let requested = usize::try_from(bytes).map_err(|_| ())?;
        let floor_held = self
            .permit
            .as_ref()
            .map_or(0, OwnedSemaphorePermit::num_permits);
        let (from_self, from_pool) = charges::split(requested, floor_held);
        if from_pool > 0 {
            if !self
                .controller
                .allow_transient_admission(AdmissionClass::Foreground)
            {
                return Err(());
            }
            // The shared floor refuses every try-only acquisition while a read
            // is queued on it, so a reply tries its own slice first. The whole
            // reply comes from the slice: permits of different semaphores
            // cannot merge.
            let permits = u32::try_from(requested).map_err(|_| ())?;
            if let Ok(permit) = self.controller.inner.pools.try_acquire_write_reply(permits) {
                return Ok(Self {
                    controller: self.controller.clone(),
                    permit: Some(permit),
                    elastic_permit: None,
                    elasticity: TransientElasticity::Fixed,
                    bytes,
                });
            }
        }
        let mut permit = match from_pool {
            0 => None,
            permits => {
                let permits = u32::try_from(permits).map_err(|_| ())?;
                Some(self.controller.inner.pools.try_acquire_transient(permits)?)
            }
        };
        if from_self > 0 {
            let split = self
                .permit
                .as_mut()
                .and_then(|held| held.split(from_self))
                .ok_or(())?;
            match permit.as_mut() {
                Some(permit) => permit.merge(split),
                None => permit = Some(split),
            }
            self.bytes -= from_self as u64;
        }
        Ok(Self {
            controller: self.controller.clone(),
            permit,
            elastic_permit: None,
            elasticity: TransientElasticity::Fixed,
            bytes,
        })
    }

    fn try_resize_foreground(&mut self, requested_bytes: u64) -> Result<(), ()> {
        if requested_bytes > self.bytes {
            if !self
                .controller
                .allow_transient_admission(AdmissionClass::Foreground)
            {
                return Err(());
            }
            let additional_bytes = requested_bytes - self.bytes;
            let additional_permits = u32::try_from(additional_bytes).map_err(|_| ())?;
            match self
                .controller
                .inner
                .pools
                .try_acquire_transient(additional_permits)
            {
                Ok(additional) => match self.permit.as_mut() {
                    Some(permit) => permit.merge(additional),
                    None => self.permit = Some(additional),
                },
                Err(()) => {
                    let additional = self.try_acquire_elastic(additional_permits)?;
                    match self.elastic_permit.as_mut() {
                        Some(permit) => permit.merge(additional),
                        None => self.elastic_permit = Some(additional),
                    }
                }
            }
        } else if requested_bytes < self.bytes {
            let mut remaining = usize::try_from(self.bytes - requested_bytes).map_err(|_| ())?;
            remaining = self.release_elastic(remaining)?;
            if remaining > 0 {
                let released = self
                    .permit
                    .as_mut()
                    .and_then(|permit| permit.split(remaining))
                    .ok_or(())?;
                drop(released);
            }
            if requested_bytes == 0 {
                self.permit = None;
            }
        }
        self.bytes = requested_bytes;
        Ok(())
    }

    fn try_acquire_elastic(&self, permits: u32) -> Result<OwnedSemaphorePermit, ()> {
        if self.elasticity != TransientElasticity::MayBorrowCeilingHeadroom {
            return Err(());
        }
        self.controller.try_acquire_elastic_transient(permits)
    }

    /// Gives back up to `released_bytes` of borrowed headroom, returning what
    /// still has to come out of the floor-derived pool.
    fn release_elastic(&mut self, released_bytes: usize) -> Result<usize, ()> {
        let Some(permit) = self.elastic_permit.as_mut() else {
            return Ok(released_bytes);
        };
        let held_bytes = permit.num_permits();
        let (released, from_floor) = charges::split(released_bytes, held_bytes);
        if released == held_bytes {
            self.elastic_permit = None;
        } else if released > 0 {
            drop(permit.split(released).ok_or(())?);
        }
        Ok(from_floor)
    }
}
